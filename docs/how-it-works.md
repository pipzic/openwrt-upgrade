# How it works

This page describes what the tool does inside. You do not need it to run an upgrade. Read it if you want to know why a package is in the image, what a phase means, or where a file comes from.

Contents: [the idea](#the-idea) · [the profile](#the-profile) · [stock packages](#stock-packages) · [package analysis](#package-analysis) · [phases](#phases) · [what upgrade does](#what-upgrade-does) · [what the restore does](#what-the-restore-does) · [state files](#state-files) · [one package per release](#one-package-per-release) · [owut and third-party feeds](#owut-and-third-party-feeds) · [size formulas](#size-formulas) · [network use](#network-use)

## The idea

OpenWrt's usual image builds include every package you want in the firmware. With Docker and a few more packages, such an image does not fit in the flash of many routers. This tool works the other way round:

1. It asks the OpenWrt image server for a small image: the stock firmware of your model, plus a few packages that must be in the image.
2. It flashes that image with the usual OpenWrt flash step.
3. After the first boot it installs all your other packages from the repositories, one by one.

The tool needs to know three things for that: which packages you added to the stock firmware (the profile), which of them must be in the image, and what to save and restore around the flash (the hooks).

## The profile

The profile is the list of packages you installed on top of the standard firmware. The tool takes the packages that were asked for by name (`apk` keeps them in the world file, `/etc/apk/world`) and leaves out the standard ones together with everything they depend on. The standard ones come from the `profiles.json` of your release. `openwrt-upgrade packages` prints the profile.

The background service keeps the profile current (autosave):

- A package you install joins the profile. A package you remove leaves it. A stock package never joins.
- The service works from a snapshot of the world file (`/etc/openwrt-upgrade/world`). When the world file and the snapshot are equal, the service does nothing and does not write to the flash.
- The file `/etc/openwrt-upgrade/profile-rule` records that the profile follows the stock rule. A profile without that file is calculated again once.
- A name added with `add` stays in the profile until you remove it, even when the package is not installed.
- Without a network, the closure of the stock packages is unknown. The profile then follows only the changes of the world file.
- The version pins in the world file, such as `kernel`, are not packages and never enter the profile.

`openwrt-upgrade init` makes the first profile with `detect`, which needs the network. The service runs it until it works.

## Stock packages

The stock set is the dependency closure of the default and device packages of your model, from `profiles.json` of the release. The tool downloads that file once per boot and keeps it in RAM, per release. Without a network, the tool uses the packages of the running image that the profile does not name (`stock_source=image`).

A release image also ships packages that `profiles.json` does not list: LuCI and its parts, `luci-ssl`, `luci-app-attendedsysupgrade`, `owut`, and on x86 `grub2`. The image server builds only from the list it gets, so without extra work they would be missing after the flash. The tool therefore adds the packages of the official image of the target release to the new image. They are required packages with the reason `stock`.

Where the list comes from, in this order:

1. **The manifest of the whole target**: `https://downloads.openwrt.org/releases/<version>/targets/<target>/openwrt-<version>-<target with - for />.manifest`, for example `openwrt-25.12.7-x86-64.manifest`. Each line is `name - version`. The official releases publish this one.
2. **The manifest of the profile**: only when the first is missing. The tool looks up the profile of your model in `profiles.json` and takes `<image_prefix>.manifest`.
3. **The running image**: only when no manifest can be downloaded. The tool uses `/rom/etc/apk/world`, or else the packages of `/rom/lib/apk/db/installed` that no other package of it depends on. Version pins and `kernel` are skipped, and packages you chose with `image add` are left out. A build says that the stock packages are taken from the running image.
4. **Nothing**: without `/rom` and without the firmware profile, no stock packages are added, and a build says `stock firmware packages not added`.

The `/rom` list is only the last fallback. On a router that this tool flashed before, `/rom` is the image that the server built from the reduced request, so it has no LuCI.

A manifest name becomes a stock package only when it is not in the closure of `profiles.json`, is still installed, is offered by an official repository, and is not a dependency of another such package. The manifest also lists libraries with release specific names, such as `libubox<date>`. They come with their packages. The manifest is kept in RAM per release and target.

A package that no official repository offers any more, or that comes from a third-party feed, is not added. The image server would reject the whole build.

## Package analysis

`openwrt-upgrade analyze` builds the list that the **Packages** page shows. The output format is in [commands](commands.md#analyze).

**Names and metapackages.** The tool resolves names through the packages and through the `p:` (provides) entries of the installed database `/lib/apk/db/installed`. A name in the world file that is only a provides name, such as `libelf` for `libelf1`, is not reported as third-party.

Only top-level packages are rows. A package that another profile package depends on, directly or not, appears under that package as a `D` row, in a tree. The size of a row is the package plus its dependencies. The dependencies that belong to the stock image are not counted. A shared dependency appears under every parent but is counted once in `total_size` and `restore_size`. A package that is in the image on purpose stays a row of its own.

Translation packages (`luci-i18n-*`) are not metapackages. Their dependency edges never hide another package, so `luci-app-dockerman` and `luci-i18n-dockerman-ru` are both rows.

Including a package in the image includes its dependencies with it, and the dependencies have no switch.

**The cache.** The analysis (hooks, `apk policy`, the dependency graph) is slow. The result is kept in RAM in `/var/run/openwrt-upgrade/cache/`, so it never writes to the flash. The key is the md5 of a fingerprint: the modification time and size of these files:

- `/lib/apk/db/installed`: install, remove, upgrade.
- `/etc/apk/world`: add, delete, pin.
- `/etc/openwrt-upgrade/packages`: the profile.
- Both image lists.
- `/etc/config/openwrt-upgrade`: the image list, deleted and disabled hooks, options.
- `/etc/openwrt_release`.
- The repository lists.
- `/rom/lib/apk/db/installed` and `/rom/etc/apk/world`.
- The files in both `hooks.d` folders.

Every command that changes the list writes one of these files, so none of them has to clear the cache by hand. A change from LuCI or from an editor does the same. The time has a granularity of one second.

State outside these files that a hook reports, for example a new Docker network, is not covered. An entry expires after one hour. `openwrt-upgrade analyze --refresh`, or **Recalculate** in LuCI, calculates it again at once. A result that is built without a network (`stock_source=image`) or from the `/rom` fallback is never cached, so the next call tries the download again.

Other short caches in RAM: the answer of `check` (15 minutes), the `profiles.json` data (per release, per boot) and the manifest (per release and target).

## Phases

The phase is the word in `/etc/openwrt-upgrade/phase`. No file means `idle`. The background service looks at it every 60 seconds.

| Phase | Meaning | What the service does |
|---|---|---|
| `idle` | Nothing is pending. | Creates the profile if it does not exist (`init`). Otherwise, if `autosave` is on, updates it (`save`). |
| `prepared` | `upgrade` has prepared the flash. | After the flash, when the release is the target version, runs `firstboot`. If the phase file has not changed for 30 minutes and the release is still the old one, it writes the warning `upgrade did not happen: the release is unchanged` and sets `idle`. |
| `staged` | The new system runs. The first-boot hooks run or have run. | Runs `firstboot` again while hooks are pending. Then runs `restore`. |
| `await-reboot` | A first-boot hook asked for a reboot (exit code 3). | When the file `/sysupgrade.tgz` is gone, sets `waiting-disk` and reboots. The wait is there because a reboot while the archive of the saved settings still exists would unpack it a second time. |
| `waiting-disk` | The router asked for the reboot into the prepared external disk. | Nothing. After the reboot, the new overlay of the disk carries the phase `staged`. If the disk does not mount, the router stays on the internal storage with this phase, and the service does nothing until you fix the disk. |
| `failed` | A first-boot hook failed. | Nothing. `resume` sets `staged` and runs the hooks again. |

## What upgrade does

In this order:

1. Takes the lock. Needs the phase `idle` and a profile.
2. Checks the extroot in the saved settings, and the feeds of the target release. See [before you flash](before-you-flash.md).
3. Clears the log, the warnings and the result of the last upgrade.
4. Builds the image (the same function as `test-build`): collects the image set, estimates the size, checks the memory, runs `owut check` and `owut download`, and checks the exact size.
5. Saves the profile and runs the `pre-upgrade` hooks.
6. Writes `target-version`, `from-release` and `backup-id`, sets `prepared` and runs `owut install` with the downloaded image.

The image set is the union of: the packages in `image_package`, the output of the `image-packages` hooks, the names of the image lists that are installed, and the stock packages.

The `owut` calls are `owut check` and `owut download` with `--clean-slate`, `--init-script /usr/libexec/openwrt-upgrade/firstboot`, `--add "<image set>"`, `--version-to <version>` and, for a reinstall of the current release, `--force`. With an `owut` that has the option, they also get `--repositories-mode disable`.

The init script of the image runs once, on the first boot: it calls `openwrt-upgrade firstboot`. If the running image was built with an ASU defaults script (`99-asu-defaults`), the first-boot script of this package replaces it.

## What the restore does

After the flash, `firstboot` sets the phase `staged` and runs the `firstboot` hooks. The result of the hooks decides the next phase. See [hooks](hooks.md#events). With no reboot pending and no hook pending, the service runs `restore`:

1. The `pre-restore` hooks. A code 75 makes the restore wait.
2. `apk update`. A failure of an official repository makes the restore wait. A failure of a third-party feed is a warning.
3. For each package of the profile, with this tool last: if it is not installed, `apk add --simulate`. When the simulation fails, the package is a warning. When it would upgrade installed packages, it is skipped with a warning. Otherwise the package is installed.
4. The explicit names of the old world file that are installed now but missing from `/etc/apk/world` are recorded there again. The restore does this once, because a later `retry` must not undo a deletion you made.
5. If the package was built for another release than the one that runs now, it is reinstalled from the new feed. Every release builds the same package version, so apk would not replace the old files by itself.
6. The `post-restore` hooks. A code 75 repeats the whole restore up to `retry_limit` times.
7. The snapshot `world` is written again, the result `ok` or `warnings` is recorded and the phase becomes `idle`.

The restore waits by exiting with 75, and the service tries again a minute later. A wait that repeats the previous one is logged only once, so a long wait does not write the flash every minute.

## State files

On the flash, in `/etc/openwrt-upgrade/` (kept through a flash):

| File | Content |
|---|---|
| `packages` | The profile. |
| `profile-rule` | Marks a profile that follows the stock rule. |
| `image-packages` | Your own required packages (optional). |
| `world` | The snapshot of `/etc/apk/world` without versions. |
| `phase` | The phase. |
| `target-version`, `from-release`, `backup-id` | The data of the upgrade in progress or the last one. |
| `upgrade.log` | The log. |
| `warnings` | One line per warning. |
| `result` | `ok` or `warnings`. |
| `firstboot-pending` | A counter. It exists while the first-boot hooks are not finished. |
| `restore-retries` | A counter of the restore retries. |
| `state/<hook>/` | The state of each hook. |
| `hooks.d/` | Your hooks. |

Other files:

- `/etc/config/openwrt-upgrade`: the settings.
- `/usr/share/openwrt-upgrade/release`: the release this package was built for.

In RAM, in `/var/run` (gone after a reboot):

- `openwrt-upgrade.lock/`: the lock, a folder that holds the process id of its owner. A lock whose owner is gone is taken over. A lock without a process id counts as busy until the next boot.
- `openwrt-upgrade/cache/`: the caches.
- `openwrt-upgrade.wait`, `openwrt-upgrade.sub-error`: the last wait and the last error of the service, so that the same message is not logged every minute.
- `openwrt-upgrade-job/`: the background jobs of LuCI. See [development](development.md#rpcd-methods-and-acl).

## One package per release

Each package is built for one exact release and written into `/usr/share/openwrt-upgrade/release`. The `preinst` of both packages compares it with `DISTRIB_RELEASE`. On a mismatch it prints a message that names both releases and exits with 1. apk 3 does not stop the installation for that: the files are unpacked, the post-install script runs and apk exits with 1. The post-install script disables the service. Most commands check the same file and refuse to run.

After a flash to a new release, the packages of the old release are still installed, because the file system is carried over. The commands that drive the restore (`daemon`, `firstboot`, `restore`, `retry`, `resume`) stay open for this reason. The restore reinstalls the tool from the feed of the new release.

The package does not pin base packages by version. A version dependency would make apk upgrade them after an extroot flash, which this project does not allow.

## owut and third-party feeds

The image server builds only from official repositories, and third-party packages never go into the image. What the stock `owut` does with the repository lists in `/etc/apk/repositories.d` depends on its version. This table is read from the `owut` sources:

| `owut` | Comes with (inferred) | Third-party repositories | What the tool does |
|---|---|---|---|
| 2026.01.13 to 2026.07.08 | 25.12.0 to 25.12.5 | Not handled. Nothing is sent. | Nothing special. |
| 2026.08.30, 2026.10.20 | 25.12.6 | `check` and `download` send them to the image server, which refuses the build with `Repository not allowed`. There is no option, and the UCI setting `attendedsysupgrade.owut.repositories_mode` has no usable "disable". | While `owut check` and `owut download` run, only `distfeeds.list` is visible to `owut`. |
| 2026.10.25 and newer | 25.12.7, newer feed updates | The option `--repositories-mode append\|replace\|disable` exists. | Passes `--repositories-mode disable` to every call. |

The column "Comes with" is inferred from the commit dates of the `owut` versions on the `openwrt-25.12` branch. It is not checked release by release, so treat it as a guide only. A later `apk upgrade` can bring a newer `owut`. The tool does not read the version number: it passes the option when `owut --help` lists `--repositories-mode`.

Other facts about `owut`:

- `owut install --image` and `owut dump` send nothing to the image server. On 25.12.6, `owut dump` still fetches the `index.json` of each third-party repository and may print an error line for a missing one. The tool does not hide the lists for it.
- `owut` reads only `/etc/apk/repositories.d/*.list`, not `/etc/apk/repositories`.
- The tool uses the stock `owut` of the release as it is. It changes no system utility.

**How the tool hides the lists.** Without the option, and only when a third-party list exists, the tool bind-mounts a temporary folder over `/etc/apk/repositories.d`. The folder holds a copy of `distfeeds.list` only. The mount lasts for each `owut check` and `owut download` call. It is removed right after, also on failure, `Ctrl-C` and `TERM`.

- The list files are never changed.
- A bind mount does not survive a reboot, so a crash or a power loss cannot make the hiding last past the next boot. A `SIGKILL` of the tool leaves the mount until then. The next run refuses and says how to unmount it.
- `apk` that runs at the same time sees the official feeds only.
- **Known limit:** the hiding lasts for the whole of `owut check` and `owut download`. They can wait many minutes in the queue of the image server. An `apk` call from a shell, LuCI or cron during that time does not see third-party feeds.
- The tool looks for third-party lists among the `*.list` files only, as `apk` does.
- If something is already mounted on that folder, the tool refuses with a message.

When a build fails, the error carries the cause from the `owut` output, for example `Repository not allowed: <url>`. When the image server is overloaded, the message says to try later.

## Size formulas

All sizes are bytes or `unknown`.

**Flash capacity** (`capacity=`): the room for the new kernel and root file system.

- **UBI** (an mtd named `ubi` and `/sys/class/ubi/ubi0`): `(total_eraseblocks - reserved_for_bad - 4) * eraseblock_size - min_overlay_kb * 1024`. The 4 blocks stand for the UBI layout and the wear levelling. It is a conservative constant, not a measured value.
- **NOR or SPI flash** (an mtd named `firmware`): the size of `firmware` minus `min_overlay_kb * 1024`.
- **Anything else** (eMMC, x86 with ext4, unknown layouts): `unknown`. The checks against it only warn.

The result is never below 0.

**Current image** (`current_image=`): on UBI, the `data_bytes` of the volumes `kernel` and `rootfs` added up. Both must be known. On NOR, the size of `firmware` minus the size of the `rootfs_data` partition, if there is one. Otherwise `unknown`.

**Estimate before the build** (`estimate=`, a warning only). No image size exists before the build, so the estimate is:

```text
current image
  - package file sizes of the profile packages (and their dependencies) that the new image does not include
  + package file sizes of the packages (and their dependencies) that the new image includes and the current image does not
```

The "minus" sizes come from the field `S:` of `/rom/lib/apk/db/installed`. The "plus" sizes come from the repository index. Packages of the stock image are never counted. Package files are larger than the squashfs they end up in, so the number is on the safe side. If any size is unknown, or `/rom/lib/apk/db/installed` is missing, the estimate is `unknown` and the warning names the package. When the estimate is above the capacity, a warning tells you to move packages with `openwrt-upgrade image remove <package>`.

**Memory check** (before the download). The image is built and kept in RAM. `MemAvailable` in `/proc/meminfo` must be greater than:

```text
1.5 * max(estimate, current image) + 16 MiB
```

If both sizes are unknown, the need is 32 MiB. If `MemAvailable` cannot be read, the check is skipped with a warning (`ram=unknown`). Otherwise the command stops with exit code 3 and downloads nothing.

**Exact check** (after the download, before the `pre-upgrade` hooks). The image file is compared with the capacity. A larger image stops the upgrade with exit code 3, the phase stays `idle` and the image is removed. With `size_check` set to 0 this is a warning. An unknown capacity is always a warning.

## Network use

During normal work the router talks to these places:

| Where | What for |
|---|---|
| `https://pipzic.github.io/openwrt-upgrade/` | The feed of this project: the key, the signed index and the packages. |
| `downloads.openwrt.org` | `profiles.json` and the manifests of the release, and the official package repositories. |
| The image server (the one `owut` is set to use, by default the official OpenWrt server) | `owut check` and `owut download` send the list of packages, your model and the release, and download the image that comes back. |
| Your third-party feeds | One download of the index per feed, to check that it has the target release. Their packages after the flash. |

So the list of packages in the image leaves the router, and your router needs internet access during the build and the restore.
