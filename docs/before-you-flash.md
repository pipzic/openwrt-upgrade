# Before you flash

Read this page before your first real upgrade. Installing the package and running `status`, `check` or `test-build` do not touch the firmware. The upgrade does: the router erases its system, writes a new firmware and reboots.

## The short list

1. Take a backup of the router and copy it off the router. See [backup and recovery](#backup-and-recovery).
2. Run `openwrt-upgrade check` and `openwrt-upgrade test-build`. Read every `warning:` line.
3. If the router runs from an external disk (extroot), make sure the disk is in the saved settings: `/etc/config/fstab` needs an enabled `/overlay` mount for it. The tool checks this for you. See [extroot](#extroot).
4. If you run Docker, check where its data lives. See [Docker](#docker).
5. If you use third-party package feeds, make sure they already have packages for the new release. See [third-party feeds](#third-party-feeds).
6. Make sure the router has internet access. The packages come back from the repositories after the flash.
7. Do not power the router off while it upgrades.

## What a flash erases and what survives

A flash replaces the whole system on the internal flash. The new firmware is built from the stock image of your model plus the packages in the [image](settings.md#packages-in-the-image). Only the files that the system saves before the flash are put back.

**What survives:**

- **Saved settings.** OpenWrt's flash step (`sysupgrade`) keeps the configuration files that packages mark as configuration, such as most files in `/etc/config`, and the paths you list in `/etc/sysupgrade.conf`. This is how OpenWrt works in general, and this tool does not change it. On your router, `sysupgrade -l` prints the files that would be kept.
- **The files of this tool.** The package lists its own files in `/lib/upgrade/keep.d/openwrt-upgrade`. They are: the command, the helper scripts, the hooks, the init script, `/etc/config/openwrt-upgrade`, the folder `/etc/openwrt-upgrade` (profile, state, your hooks) and the feed list and key of this project's feed.
- **What the hooks save.** Before the flash the hooks write what they need into `/etc/openwrt-upgrade/state/`. The `20-feeds` hook saves your third-party feed lists and their keys. The `50-docker` hook saves the names of your running containers and the static addresses of their networks. See [hooks](hooks.md#built-in-hooks).
- **Packages in the profile.** These are all packages you installed on top of the stock firmware. The image includes some of them. The rest are installed again from the repositories after the flash. Their settings come back with the saved settings.
- **With extroot: the files on the external disk that are outside the root overlay.** See [extroot](#extroot).

**What is erased:**

- Files you put on the internal flash by hand and did not save. Examples: scripts in `/root`, programs in `/usr/local`, data in `/srv`. Add them to `/etc/sysupgrade.conf`, or write a [hook](hooks.md) that saves and restores them.
- Files that a package installs but does not mark as configuration, if you edited them. The new package version brings its own copy.
- Packages that no repository offers any more, and packages you installed from a local `.apk` file. The restore cannot download them. It writes a warning and goes on.
- Docker images, volumes and container data that are on the internal flash. The tool saves only the names of the containers and their network addresses, never Docker's data. See [Docker](#docker).
- The state of the system in RAM, such as `/tmp` and `/var`. A reboot clears it in any case.

If you are not sure whether a file survives, copy it off the router first.

## Backup and recovery

Take a backup before you flash and keep it on another machine, not on the router. OpenWrt can make an archive of its configuration:

- In LuCI: **System**, **Backup / Flash Firmware**, **Generate archive**.
- On the command line: `sysupgrade -b /tmp/backup.tar.gz`, then copy the file off with `scp`.

A backup holds the configuration. It does not hold programs, so keep a list of what you installed: `openwrt-upgrade packages` prints the profile.

Before you rely on any upgrade, find out how you would recover the router if it did not boot. OpenWrt has a failsafe mode, and many models have a recovery mode or TFTP recovery in their bootloader. How this works depends on the model. Look up your model in the OpenWrt wiki and keep the steps at hand. If the router sits far away, think twice before you flash it.

With extroot the tool also keeps the old layer of the disk. See [extroot](#extroot).

## Extroot

Extroot is the OpenWrt feature that runs the system from an external disk, a USB or SATA disk mounted on `/overlay`, so that you have room for many packages.

### The disk must be in the saved settings

A flash keeps only the saved settings. With extroot those are the `/etc/config` files you see now, and the mount of the disk is in `/etc/config/fstab`. If the `fstab` that you see now has no enabled `/overlay` mount for the disk, the new system starts on the small internal storage. It then has no room to install your packages, and the extroot is gone.

This happens when extroot was set up in the wrong order: the overlay was copied to the disk before `uci commit fstab`, so the mount section exists only in the internal overlay.

If your extroot already works, only correct the mount entry as shown below. Do not format the disk and do not copy the overlay again. The right order for a new, empty disk:

1. Format the disk.
2. Add the `/overlay` mount section and run `uci commit fstab`.
3. Only then copy the overlay to the disk and reboot:

   ```sh
   tar -C /overlay -cvf - . | tar -C /mnt/disk -xf -
   ```

The tool checks this for you. If the disk mounted on `/overlay` is an external disk (not an mtd or UBI device, and not the `rootfs_data` partition that OpenWrt creates itself), `/etc/config/fstab` must have an enabled mount section with target `/overlay` that names the disk by `uuid`, `label` or `device`. A section without the `enabled` option counts as enabled. Without extroot there is nothing to check.

- `status`, `check` and `test-build` print `extroot_saved=yes` or `extroot_saved=no`. For `no` they also print `extroot_device=` and `extroot_uuid=`. `check` and `test-build` add a `warning:` line with the fix.
- `upgrade` refuses before it changes anything. Nothing is downloaded, the phase stays `idle`, the exit code is 1 and the message starts with `extroot_not_saved:`. There is no option to override this, because flashing in this state loses the extroot. In LuCI the Status page shows a warning next to the **Firmware** block and keeps **Upgrade now** disabled.

Example of the refusal, with placeholder values:

```text
extroot_not_saved: the router runs from the external disk /dev/sda1, but /etc/config/fstab has no /overlay mount for it. ... In the running system run: uci add fstab mount; uci set fstab.@mount[-1].uuid='1234-ABCD'; uci set fstab.@mount[-1].target='/overlay'; uci set fstab.@mount[-1].enabled='1'; uci commit fstab (...), then try again. Nothing was flashed
```

`block info` shows the UUID of your disk. You can also add the mount in LuCI under **System**, **Mount Points**.

### What happens to the disk

During the first boot after the flash, the `10-extroot` hook prepares the disk:

- The old root layer of the disk (`upper` and `work`) is moved into `.openwrt-upgrade-backup-<id>` on the disk. The tool does not delete it. It takes disk space until you delete it yourself.
- A new layer starts from the saved settings of the new system. The packages are installed into it afterwards, from the repositories.
- The folders listed in `extroot.keep` (default `/opt`) move from the old layer into the new one unchanged. See [settings](settings.md#options).
- Files on the disk that are outside `upper` and `work` are not touched.

Before the flash the hook requires at least 32 MiB of free space on the disk. With less, the hook fails and nothing is flashed.

After this preparation the router reboots a second time, to start from the prepared disk.

The mount section may name the disk by `uuid`, `label` or `device`. A `uuid` is the safest choice: a label can exist twice, and a device name such as `/dev/sda1` can change when you plug in another disk. If the device name changes during the upgrade, the hook finds the disk but no mount for it, and the first boot ends in the phase `failed` without touching the disk. Correct the mount in `/etc/config/fstab` and run `openwrt-upgrade resume`.

## Docker

The tool saves the names of the running containers and the static addresses of their networks. After the packages are back, it starts `dockerd`, starts the containers that did not come up and attaches the networks again. It does not save the data of Docker: images, volumes and the writable layers of the containers.

Docker keeps all of that in its `data_root`. Where it is decides what happens:

- **On the external disk, outside the root overlay.** For example `/overlay/docker`. This survives the flash, because the tool does not touch files on the disk outside `upper` and `work`. Check the current location with `docker info | grep 'Docker Root Dir'`, and set it in the `data_root` option of `/etc/config/dockerd`.
- **Inside the root overlay.** A path such as `/opt/docker` on an extroot router does not work: Docker's `overlay2` storage cannot sit on top of an overlay file system, and Docker fails with `overlay ... not supported as upperdir`. `extroot.keep` is for plain data, not for Docker's data.
- **On the internal flash, without an external disk.** A flash erases it. After the flash Docker starts empty, and you pull the images and create the containers again.

The restore waits up to about 300 seconds in one run for the containers to be ready. If they are not ready by then, the service tries again a minute later, up to `retry_limit` times (default 10), and then writes a warning.

## Third-party feeds

A third-party feed is every list in `/etc/apk/repositories.d` except `distfeeds.list`. The flash drops these lists and their keys, and the `20-feeds` hook puts them back. It changes the release in their URLs to the new one: whole path segments such as `/25.12.5/` become `/25.12.6/`. A URL without the release in it is copied unchanged and is not checked.

Packages from such a feed can come back only if the feed already has an index for the new release. So `check`, `test-build` and `upgrade` try to download that index, with the release changed in the URL.

- `check` and `test-build` only report. `feeds_missing=` lists the feeds that are not ready. `test-build` flashes nothing.
- `upgrade` refuses while any third-party feed has no index for the target release. The exit code is 1 and the message starts with `feeds_missing:` and names each feed. The reason: the packages of that feed could not be installed after the flash, and the services that need them would be gone. Try again when the feeds have the release.
- `upgrade --ignore-missing-feeds <version>` flashes anyway. The packages of those feeds are not installed after the flash, and the log gets a warning for each feed. In LuCI the upgrade dialog lists the missing feeds and keeps **Upgrade now** disabled until you tick **Flash without these feeds** and confirm.
- This project's own feed can never be skipped. Without it the restore could not install the tool and its newer packages again, so `upgrade` refuses even with the option. `test-build` warns loudly.

Third-party packages never go into the image, because the image server accepts only the official repositories. They are always installed from their feed after the flash. If the feed or the network is down at that moment, they are missing, and the restore writes a warning. A failing third-party feed does not stop the restore. A failing official repository does: the restore waits until it works.

The official OpenWrt repositories must stay enabled on your router.

## Size and memory

An image larger than the flash cannot be written. The tool checks the size twice and checks the memory once. Details and formulas are in [how it works](how-it-works.md#size-formulas).

| Check | When | What happens when it fails |
|---|---|---|
| Estimate of the image size | Before the build | Only a warning. It names the packages you can move out of the image. |
| Free memory (the image is built in RAM) | Before the download | The command stops with exit code 3. Nothing is downloaded. |
| Exact size of the downloaded image | After the download, before the `pre-upgrade` hooks | The command stops with exit code 3, the phase stays `idle` and the image is deleted. |

When the checks only warn:

- **The flash capacity is `unknown`.** The tool knows the capacity only for UBI and NOR flash. On eMMC, on x86 with an ext4 disk and on other layouts it prints `capacity=unknown`, and the checks against it only warn. On such a router the tool cannot protect you from an image that is too big. Compare `image_size=` from `test-build` with the space your device has.
- **You set `size_check` to 0.** The exact check then writes a warning instead of stopping. See [settings](settings.md#options).
- **A size is unknown.** The estimate is `unknown` when the size of the current image or of a package cannot be read. The warning names the package.
- **The free memory cannot be read.** The memory check is skipped with a warning, and `test-build` prints `ram=unknown`.

If the image is too big, move packages from the image to the reinstall list: `openwrt-upgrade image remove <package>`. They are then installed after the flash instead. Required packages stay in the image. See [settings](settings.md#packages-in-the-image).

`test-build` makes the same image and the same size and memory checks as `upgrade`: it builds and downloads the image into RAM, prints the sizes and removes the image. It does not run the `pre-upgrade` hooks, and it cannot test the reboot or the restore. A missing feed or an extroot problem is only a warning there, while `upgrade` refuses. Run it before you upgrade, with the same version.

## What you see during the upgrade

`upgrade` prints one line before it flashes:

```text
The router now flashes and reboots (twice when extroot is used). The SSH session drops; the package restore then continues by itself (follow it with: openwrt-upgrade log).
```

Then:

1. The SSH session drops and the router reboots into the new firmware. Wait until it answers again.
2. With extroot, the router prepares the external disk and reboots a second time.
3. Without any action from you, the service reinstalls the packages. This can take minutes, because it downloads each package.
4. When it ends, `openwrt-upgrade status` shows `phase=idle`, and `result=ok` or `result=warnings`.

Log in again and follow the progress with `openwrt-upgrade log`, or open **Upgrade log** in LuCI. In LuCI, a banner on the Status page names the stage: image ready, waiting for a reboot, reinstalling packages, or stopped.

A package that was not part of the image is missing until the restore step installs it. This is expected.

## If something went wrong

Start with the state of the tool:

```sh
openwrt-upgrade status
openwrt-upgrade log 100
```

**A package did not come back.** `status` shows `failed_packages=` and `warnings=`, and the log names each package and the reason. Check that the router has internet access, then run:

```sh
openwrt-upgrade retry
```

`retry` installs the missing packages of the profile again. It works only when the phase is `idle`. A package that would upgrade installed packages is skipped with a warning, because base packages change only by flashing. `retry` skips it again. Include it in the image for the next upgrade if an official repository offers it (`openwrt-upgrade image add <package>`), or install a version that fits by hand.

**The phase is `failed`.** A hook failed on the first boot. The log names it. Fix the cause, then run `openwrt-upgrade resume`. The first-boot hooks run again.

**The phase is `staged` for a long time.** The restore waits. It waits without a limit while an official repository is not reachable or while the external disk is not mounted, and it tries again every minute. Check the network, DNS and the disk. The log has a line that starts with `restore waits`.

**The phase is `prepared` and the release did not change.** The flash did not start or did not finish. When the phase has not changed for 30 minutes and the release is the old one, the service sets it back to `idle` and writes a warning: `upgrade did not happen: the release is unchanged`. If `upgrade` itself printed `firmware installation failed`, the phase is already back to `idle`.

**A hook refused the upgrade.** The message is `hook <name> refused the upgrade; nothing was flashed`. The router is as before. Fix the hook, or disable it with `openwrt-upgrade hook disable <name>`.

**The router does not boot.** Use the recovery steps for your model. See [backup and recovery](#backup-and-recovery).
