# OpenWrt Upgrade

A package for OpenWrt 25.12.x (`apk`) that upgrades the router by flashing a full image without large
packages such as Docker inside it. The image is the stock profile of the model plus a few packages the
owner explicitly chose to include in the image. Everything else from the user's profile is reinstalled from the
repositories after flashing. Hooks save component data before the upgrade and restore it afterwards; extroot,
third-party apk feeds and Docker are built in.

**Status:** package layout, hooks, image size check, LuCI app, signed apk feed, CI and installer are done. The
feed is published at `https://pipzic.github.io/openwrt-upgrade/<release>/packages.adb`, one index per OpenWrt
release (see [Supported releases](#supported-releases)). This code never flashes a router by
itself: installing the package and the checks are safe, and a flash starts only with the explicit command
`openwrt-upgrade upgrade <version>`.

## Layout

```text
packages/openwrt-upgrade/            package Makefile (package.mk, PKGARCH:=all, EXTRA_DEPENDS:=owut, jsonfilter)
  files/usr/sbin/openwrt-upgrade     core
  files/etc/init.d/openwrt-upgrade   procd service, START=98, runs `openwrt-upgrade daemon`
  files/etc/config/openwrt-upgrade   settings (UCI)
  files/etc/openwrt-upgrade/hooks.d/ user hooks
  files/lib/upgrade/keep.d/openwrt-upgrade   what survives a flash (instead of sysupgrade.conf)
  files/usr/libexec/openwrt-upgrade/ detect, profile-key, rewrite-release, extroot-stage, firstboot
  files/usr/share/openwrt-upgrade/hooks.d/   built-in hooks 10-extroot, 20-feeds, 50-docker
packages/luci-app-openwrt-upgrade/  LuCI app (PKGARCH:=all), see "LuCI app"
  root/usr/libexec/rpcd/openwrt-upgrade      rpcd plugin, an adapter over the command
  root/usr/share/{rpcd/acl.d,luci/menu.d}/   ACL and menu
  htdocs/luci-static/resources/              the five views and a shared module
  po/ru/openwrt-upgrade.po                   Russian translation
scripts/check.sh                     tests (sh and dash), LuCI file checks and shellcheck
scripts/build.sh, sign-feed.sh       SDK build and apk index signing (build host, bash)
scripts/test.sh, test-in-rootfs.sh   container tests of the signed feed, unit tests under BusyBox
scripts/install-local.sh             copies the layout into a root (used by the tests)
tests/run.sh, tests/rpcd.sh          tests of the command and of the rpcd plugin, on mocks
install.sh                           feed installer for routers
keys/                                public keys: OpenWrt usign key for the SDK check, the feed key
Dockerfile, .github/workflows/       builder image and CI
versions.env, CHANGELOG.md           versions and history
LICENSE, NOTICE                      Apache-2.0 and notices
```

State lives in `/etc/openwrt-upgrade/`: `packages` (profile), `profile-rule`, `image-packages` (optional, see below), `world`, `phase`, `target-version`,
`from-release`, `backup-id`, `upgrade.log`, `warnings`, `result`, `state/<hook>/`, `hooks.d/` (user hooks). The
analysis cache lives in RAM only: `/var/run/openwrt-upgrade/cache/`.

## Supported releases

A package is built for one OpenWrt release and works on it only: the package for 25.12.5 installs on 25.12.5.
Installed on any other release, `apk add` ends with an error and a one-line message that names both releases.
apk 3 itself does not abort an installation when a pre-install script fails, so the files are still unpacked
(`apk del` takes them off); a real block would need a version dependency on a base package, which this project
does not use, because apk would then upgrade base packages after an extroot flash. A separate
pair of packages (`openwrt-upgrade`, `luci-app-openwrt-upgrade`) is built and tested for every release listed in
`RELEASES` of [`versions.env`](versions.env): see the file for the current list.
Each release has its own feed index. A new 25.12.x is added to `RELEASES` automatically, see [New releases](#new-releases).

The installer picks the feed of the release the router runs. After you upgrade the router to another release,
the feed list moves to the new release by itself (the `20-feeds` hook); the new release must already have its
packages in the feed, otherwise `openwrt-upgrade upgrade` refuses (see below).

## Install

The official OpenWrt repositories must stay enabled: they supply `owut`, `jsonfilter` and LuCI. With
[`install.sh`](install.sh):

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-upgrade/main/install.sh | sh
```

It installs `openwrt-upgrade`, and `luci-app-openwrt-upgrade` when LuCI is installed. To choose the
packages, pass them as arguments (`sh -s -- openwrt-upgrade`). To review the script first, download it and read it.

Or paste the steps over SSH. `KEY_SHA256` is the checksum from the [Security](#security) section:

```sh
(
  set -e
  . /etc/openwrt_release
  FEED=https://pipzic.github.io/openwrt-upgrade
  KEY_SHA256=2c5d8b123ab3ab05f7e650f02614e0a2f118380d8e50d6cf6f358e5d92f8a5dd
  umask 077
  TMP_KEY=$(mktemp /tmp/openwrt-upgrade-key.XXXXXX)
  trap 'rm -f "$TMP_KEY"' EXIT INT TERM
  uclient-fetch -q -O "$TMP_KEY" "$FEED/openwrt-upgrade.pem"
  echo "$KEY_SHA256  $TMP_KEY" | sha256sum -c -
  umask 022
  mkdir -p /etc/apk/keys /etc/apk/repositories.d
  mv "$TMP_KEY" /etc/apk/keys/openwrt-upgrade.pem
  echo "$FEED/$DISTRIB_RELEASE/packages.adb" > /etc/apk/repositories.d/openwrt-upgrade.list
  apk update > /tmp/apk-update.log 2>&1 || { cat /tmp/apk-update.log; exit 1; }
  cat /tmp/apk-update.log
  if grep -qi untrusted /tmp/apk-update.log; then rm -f /etc/apk/repositories.d/openwrt-upgrade.list; echo untrusted index >&2; exit 1; fi
  apk add openwrt-upgrade                       # optional: luci-app-openwrt-upgrade
)
```

## Update

```sh
apk update
apk add --upgrade openwrt-upgrade luci-app-openwrt-upgrade
```

Leave out `luci-app-openwrt-upgrade` if you do not use the web interface. The feed list and key are kept through a
flash (`/lib/upgrade/keep.d`); the `20-feeds` hook moves the release in the list to the new one.

Coming from 0.6.x (one feed for the whole 25.12 series): run `install.sh` again. It replaces the feed list with the
one of your release. Nothing else changes.

## Remove

```sh
apk del luci-app-openwrt-upgrade openwrt-upgrade
rm /etc/apk/repositories.d/openwrt-upgrade.list /etc/apk/keys/openwrt-upgrade.pem
```

## Settings in `/etc/config/openwrt-upgrade`

| Option | Meaning |
|---|---|
| `check_on_open` | `1` (default): the Status page looks for a newer firmware when it opens (UI only, the command ignores it) |
| `autosave` | the daemon updates the profile once a minute and writes files only when something changed |
| `list image_package` | packages the user chose to include in the image; official feeds only |
| `list disabled_hook` | hooks that are skipped, by name without the `NN-` prefix |
| `list deleted_hook` | built-in hooks that were deleted (hidden and disabled), by name without the `NN-` prefix |
| `hook_timeout` | time limit of one hook, in seconds |
| `retry_limit` | how many times a hook that returns 75 is retried |
| `size_check` | `1` (default): an image larger than the flash capacity is refused; `0`: only a warning |
| `min_overlay_kb` | room kept for the new overlay when the flash capacity is computed (default `2048`) |
| `extroot.keep` | directories that move to the external disk unchanged (default `/opt`) |

## Profile and required packages

**The profile** is every package installed on top of the stock firmware: the world file (`/etc/apk/world`)
minus the dependency closure of the stock default and device packages (`profiles.json` of the release).
The autosave keeps it that way: a package you install joins the profile, a package you remove leaves it, and
a stock package never joins. A package added by hand with `add` stays until you remove it or it was installed
and removed again. Without network the closure of the stock packages is unknown, and the profile then only
follows the changes of the world file. `/etc/openwrt-upgrade/profile-rule` records that the profile was
computed by the stock rule; a profile without it is recomputed once.

**Required packages.** Some packages must be in the firmware, not reinstalled after flashing, when they are
installed: drivers, file systems and everything the router needs to boot (an external USB disk, Docker).
The file `/usr/share/openwrt-upgrade/image-packages` lists them, one name per line, `#` starts a comment:

```text
block-mount kmod-fs-ext4 kmod-fs-f2fs kmod-usb-storage kmod-usb3    # an external USB disk
kmod-macvlan nftables-json                                          # Docker
```

(the real file has one name per line and a comment per group). A name whose package is not installed is
ignored; an installed one is included in every new image. To add your own, create
`/etc/openwrt-upgrade/image-packages` in the same format: it is merged with the shipped list and is kept
across the flash. The packages that the `image-packages` hooks print are required in the same way. A required
package shows a locked, ticked switch on the Packages page with the reason as a tooltip, and
`openwrt-upgrade image remove` does not make it a package reinstalled after flashing. The packages you chose yourself
(`image add`) can be switched off again at any time.

**Stock firmware packages.** A release image ships packages that `profiles.json` does not list (LuCI and its parts,
`luci-ssl`, `luci-app-attendedsysupgrade`, `owut`, on x86 `grub2`). The image server builds only from the list it gets,
so they used to be reinstalled after the flash. Now the packages of the official image of the target release are
included in the new image like required packages (reason `stock`: locked and ticked on the Packages page, rows
`R <name> stock` in `analyze`). The source is the release image manifest of this device,
`https://downloads.openwrt.org/releases/<version>/targets/<target>/<name>.manifest` (one `name - version` line per
package): the manifest of the whole target, `openwrt-<version>-<target with - for />.manifest` (for example
`openwrt-25.12.7-x86-64.manifest`; the official releases have only this one), and only when it is missing
`<image_prefix>.manifest` of the profile of `profiles.json`. A manifest name is added when it is not in the `profiles.json` closure, is still
installed (a package you removed is not added back), is offered by an official repository and is not a dependency of
another such package (the manifest also lists libraries with release specific names, such as `libubox<date>`; they
come with their packages). The manifest is kept in RAM per release and target. It does not depend on what the
running image holds, so it also works on a router that this tool flashed before: the `/rom` of that router is the
image the server built from the reduced request and has no LuCI. The size check counts the stock packages. A
package that no official repository offers any more (or that comes from a third-party feed) is not added: the image
server would reject the whole build.
Only when the manifest cannot be fetched the list of the running image is used instead: its own
`/rom/etc/apk/world` (else the packages of `/rom/lib/apk/db/installed` that no other package of it depends on; version
pins and `kernel` are skipped; the packages you chose with `image add` are left out), and a build says so ("the
official image manifest cannot be fetched; the stock packages are taken from the running image"). Without `/rom` too,
or without the firmware profile (no network), nothing is added and a build says "stock firmware packages not added".

## Commands

```sh
openwrt-upgrade status | packages | analyze [--refresh] | hooks | log [lines]
openwrt-upgrade add <package> | remove <package>
openwrt-upgrade image add <package> | image remove <package>   # a third-party package cannot go to the image (exit 2)
openwrt-upgrade hook show <name>               # file=, name=, source=, state= lines, a line --, then the script
openwrt-upgrade hook save <NN-name> < script    # create or change a user hook; the syntax is checked first
openwrt-upgrade hook delete|restore <name>      # delete a hook; bring back a deleted or modified built-in one
openwrt-upgrade hook enable|disable <name>
openwrt-upgrade check [--refresh]   # light check: is newer firmware available? builds and downloads nothing
openwrt-upgrade test-build [version] # builds the image and checks size and memory, flashes nothing; default: latest of the current branch
openwrt-upgrade upgrade [--ignore-missing-feeds] <version>   # the same build and size steps as test-build, then flashes
openwrt-upgrade resume | restore | retry | save | detect
```

`status` prints `key=value` lines: `phase=`, `release=`, `release_name=` (the full release text), `board=`, `packages=` (the profile),
`baked=` (packages chosen for the image), `size_check=`, `image_count=` and `reinstall_count=` (packages in the image and packages reinstalled after flashing, from the analysis cache; absent while the cache is cold), `capacity=` (flash capacity in bytes or `unknown`), `check_on_open=`, `autosave=`,
`target_version=`, `from_release=`, `backup_id=`, `result=`, `warnings=` and `failed_packages=` (packages of the last
restore that could not be installed; `retry` installs them again), and `extroot_saved=` (see "Extroot must be in the saved settings").

Output is `key=value` lines or tab separated values. Exit codes: 0 ok, 1 failure, 2 invalid input,
3 does not fit (image larger than the flash, or not enough free memory), 4 wrong phase, 75 busy or try later.

## Hooks API

Files named `NN-name` in `/usr/share/openwrt-upgrade/hooks.d` (built-in hooks, from this or other packages) and
in `/etc/openwrt-upgrade/hooks.d` (user hooks, kept through a flash). A hook runs as `sh <file> <event>` in
lexical order. Environment: `OU_EVENT`, `OU_STATE_DIR`, `OU_FROM_RELEASE`, `OU_TO_RELEASE`, `OU_BACKUP_ID`,
`OU_ROOT`. Output goes to `upgrade.log` with a `[name]` prefix; lines starting with `warning:` also go to
`warnings`. Exit 0 ok, 1 failure, 3 a reboot is needed (`firstboot` only), 75 try again later. A hook must exit 0
on an unknown event, and its handlers must be repeatable.

Managing hooks (the **Hooks** page of LuCI does the same):

- **Create your own hook.** A file name is two digits, a dash and a name of `a-z`, `0-9`, `_`, `-` (for example
  `60-mine`); the number sets the order. Save a script with `openwrt-upgrade hook save 60-mine < script` or in
  the editor of the Hooks page, which starts from a template. The syntax is checked with `sh -n` first and a
  script of more than 64 KiB is refused. For example, a hook that remembers a file across the flash:

  ```sh
  #!/bin/sh
  set -eu
  case ${1-} in
  	pre-upgrade) cp /etc/myapp.conf "$OU_STATE_DIR/myapp.conf" ;;
  	post-restore) [ -f "$OU_STATE_DIR/myapp.conf" ] && cp "$OU_STATE_DIR/myapp.conf" /etc/myapp.conf ;;
  esac
  exit 0
  ```

- **Edit a built-in hook.** The built-in file belongs to the package, so saving a hook under the same file name
  writes a user copy that overrides it (`source` is `override`). `hook restore <name>` removes the copy and the
  built-in text is back.
- **Delete a hook.** A user hook is removed. A built-in hook cannot be removed for good, because `apk` would
  bring the file back on the next upgrade; it is added to `deleted_hook` (UCI, kept through a flash), which
  hides and disables it. `hook restore <name>` brings it back. Saving a hook under the name of a deleted one
  also brings it back.
- **Disable a hook** without deleting it: `hook disable <name>` (the UCI list `disabled_hook`).
- Hooks cannot be changed while an upgrade is running (exit 4).

`openwrt-upgrade hooks` lists every hook as `name`, `builtin|user|override` and `enabled|disabled|deleted`.

| Event | When | On failure |
|---|---|---|
| `image-packages` | collecting the image set; stdout lists packages | the upgrade is refused |
| `pre-upgrade` | after the download, before the flash | no flash, phase `idle` |
| `firstboot` | first boot after the flash | 3: wait for a reboot; 75: retry up to `retry_limit`; 1: phase `failed` until `resume` |
| `pre-restore` | before `apk update` | 75: wait without a limit; 1: warning |
| `post-restore` | after the packages are installed | 75: retry up to `retry_limit`, then a warning; 1: warning |

Built-in hooks:

- `10-extroot` is active when an enabled fstab mount on `/overlay` is mounted (found by `target`, not by
  index). It offers `block-mount`, `kmod-fs-<type>` and, for a USB disk, `kmod-usb-storage` and `kmod-usb3`.
  Before the flash it remembers the UUID and checks the free space; after the flash it prepares the disk
  (`extroot-stage`) and asks for a reboot; until the disk is mounted it waits (75). Before all of that the
  tool checks that the extroot survives the flash (see "Extroot must be in the saved settings" below).
- `20-feeds` saves the `/etc/apk/keys` files that no package owns and the lists
  `/etc/apk/repositories.d/*.list` (except `distfeeds.list`); after the flash it puts them back, replacing
  whole path segments `/<old release>/` and `/<old series>/` in URLs with the new ones. This also moves the feed of
  this project (`.../openwrt-upgrade/<release>/packages.adb`).
- `50-docker` saves the containers and the networks with static addresses; after the packages are
  installed it starts `dockerd`, waits for the containers and restores the addresses (75 until Docker is
  ready). The wait is limited to about 300 seconds per run.

## Upgrade and restore flow

Before an upgrade, `check`, `test-build` and `upgrade` look whether the third-party feeds (every list in
`/etc/apk/repositories.d` except `distfeeds.list`) already have an index for the target release: one download of
the index with the release moved in the URL. A feed that is not ready is reported (`feeds_missing=` in the output of
`check` and `test-build`, as `release:list` pairs in `check`). `test-build` only reports: it flashes nothing.
`upgrade` refuses by default while any third-party feed has no index for the target release: the packages of that
feed could not be reinstalled after the flash, so the services that need them would silently be gone. The refusal
names each feed (exit code 1, message starting with `feeds_missing:`); try again when the feeds have the release.
`upgrade --ignore-missing-feeds <version>` is the explicit decision to flash without those feeds (the log gets a
warning for each). The feed of this project is never skipped: without it the restore could not install the tool and its
newer packages again, so `upgrade` refuses even with the option (and `test-build` warns loudly).

### Extroot must be in the saved settings

A flash keeps only the saved settings: the `/etc/config` files that are visible while the router runs. With
extroot those come from the external disk, so the `fstab` that the new system boots with is the one you see now.
If it has no enabled `/overlay` mount for the disk, the new system starts on the small internal storage, finds
no room for the packages it reinstalls and the extroot is gone. This happens when extroot is set up in the wrong
order: the overlay copied to the disk **before** `uci commit fstab`, so the mount section exists only in the
internal flash overlay. The right order is: format the disk, add the `/overlay` mount section and
`uci commit fstab`, **then** copy the overlay to the disk (`tar -C /overlay -cvf - . | tar -C /mnt/disk -xf -`) and reboot.

`check`, `test-build`, `status` and `upgrade` therefore look at the disk mounted on `/overlay` now. When it is an
external disk (not an mtd or UBI device, and not the `rootfs_data` partition that OpenWrt makes itself), the
visible `fstab` must have an **enabled** mount section with target `/overlay` that names that disk by `uuid`,
`label` or `device` (the same way `block-mount` finds it; the UUID compare ignores letter case; a section without
the `enabled` option counts as enabled). With no extroot in use there is nothing to keep and the check passes.

- `check`, `test-build` and `status` print `extroot_saved=yes|no`; for `no` also `extroot_device=` and
  `extroot_uuid=`. `check` and `test-build` also print a `warning:` line with the fix; they flash nothing.
- `upgrade` refuses before anything is changed (phase stays `idle`, nothing is downloaded or flashed): exit code 1,
  message starting with `extroot_not_saved:`, naming the disk and the fix. Example (placeholder values):
  `extroot_not_saved: the router runs from the external disk /dev/sda1, but /etc/config/fstab has no /overlay mount for it. ... In the running system run: uci add fstab mount; uci set fstab.@mount[-1].uuid='1234-ABCD'; uci set fstab.@mount[-1].target='/overlay'; uci set fstab.@mount[-1].enabled='1'; uci commit fstab (...), then try again. Nothing was flashed`.
  There is no option to override it: flashing in this state loses the extroot. The same refusal is the rpcd error
  code `extroot_not_saved`; the Status page shows a warning next to the Firmware block and keeps **Upgrade now**
  disabled.

`upgrade` prints one line before the flash: the router flashes and reboots (twice when extroot is used), the SSH
session drops and the package restore continues by itself. Follow it with `openwrt-upgrade log`.

`upgrade`: lock, check phase and profile, then the same build step as `test-build` (collect the image set (UCI and hooks), size estimate and memory
check, `owut check`, `owut download`, exact size check), save the profile, `pre-upgrade`, phase `prepared`, `owut install`. After the flash `firstboot` sets `staged` and
runs the hooks. The daemon (every 60 seconds) restores when the phase is `staged`: `pre-restore`,
`apk update`, install the packages one by one (`apk add --simulate`: a package that would upgrade base
packages is skipped with a warning), `post-restore`, phase `idle`. A failing package is a warning; it
stays in the profile and `openwrt-upgrade retry` installs it again. A failing third-party feed is a
warning too; only an official repository makes the restore wait. The reboot after the extroot is prepared
happens once `/sysupgrade.tgz` is gone.

## Image size check

An image that is larger than the flash would brick the upgrade, so the size is checked twice. Sizes are
bytes or `unknown`.

**Flash capacity** (`capacity=`), the room for the new kernel and rootfs:

- UBI (an mtd named `ubi` and `/sys/class/ubi/ubi0`): `(total_eraseblocks - reserved_for_bad - 4) *
  eraseblock_size`, minus `min_overlay_kb`. The 4 blocks stand for the UBI layout and wear levelling
  overhead; it is a conservative constant, not a measured value.
- NOR or SPI flash (an mtd named `firmware`): the size of `firmware` minus `min_overlay_kb`.
- Anything else (eMMC, x86 with ext4, unknown layouts): `unknown`. The checks below then only warn.

**Current image** (`current_image=`): on UBI the `kernel` and `rootfs` volumes; on NOR the `firmware` size
minus the `rootfs_data` partition, if there is one; otherwise `unknown`.

**Estimate before the build** (`estimate=`, a warning only). There is no image size before the build, so
the estimate is the current image, minus the package files (`S:` in `/rom/lib/apk/db/installed`) of
profile packages (and their dependencies) that the new image does not include, plus the package file sizes of
packages (and their dependencies) that are included in the image but are not in the current image. Packages of the stock
image are never counted. Package files are larger than the squashfs they end up in, so the number is conservative. If
a size is not known, the estimate is `unknown` and the package is named. When the estimate is above the
capacity, a warning says which packages to move from the image to reinstall after flashing (`openwrt-upgrade image remove <pkg>`).

**Memory check** (before the download): the image is built and kept in RAM, so `MemAvailable` must exceed
1.5 times the larger of the estimate and the current image, plus 16 MiB (32 MiB when both are unknown).
Otherwise the command stops with exit 3 and downloads nothing.

**Exact check** (after the download, before the `pre-upgrade` hooks): the image file is compared with the
capacity. A larger image stops the upgrade with exit 3, the phase stays `idle` and the image is removed.
With `size_check 0` this is a warning. An unknown capacity is always a warning.

`analyze` prints the package rows (see below), `capacity=`, `current_image=`, `estimate=` and `fits=yes|no|unknown`. `test-build` does the same
and then builds and downloads the image (removed afterwards; `upgrade` builds it again, with the same function, so the two cannot differ), and prints
`target_version=`, `image_size=`, `fits=` for the real file and `ram=ok|unknown`. Without a version `test-build` uses the latest
release of the current branch; when nothing newer exists it uses the running version with `--force`, like `upgrade`.

**Light check.** `check` builds and downloads nothing. It reads the release data of `owut dump` and prints `current_version=`,
`current_branch=`, `latest_in_branch=`, `upgrade_available=yes|no`, one `version=` line per newer version the router can go to
(newer versions of the current branch, oldest first, then the latest version of the next branch if there is one; snapshots and
release candidates are never offered) and `cache=hit|miss`. The answer is kept in RAM for 15 minutes
(`/var/run/openwrt-upgrade/cache`); `check --refresh` asks again. It needs no lock and works in every phase. It exits with 1 only when
the release data cannot be read.

**`owut` and third-party feeds.** The image server builds only from official repositories, and third-party
packages are never put into the image (they are reinstalled after the flash). What the stock `owut` does with the
repository lists in `/etc/apk/repositories.d` depends on its version (read from the `owut` sources):

| `owut` | comes with (inferred) | third-party repositories | what the tool does |
| --- | --- | --- | --- |
| 2026.01.13 to 2026.07.08 | 25.12.0 to 25.12.5 | not handled, nothing is sent | nothing special |
| 2026.08.30, 2026.10.20 | 25.12.6 | `check` and `download` send them to the image server, which refuses the build with `Repository not allowed`; no option, and the uci setting `attendedsysupgrade.owut.repositories_mode` has no usable "disable" | while `owut check` and `owut download` run, only `distfeeds.list` is visible to `owut` (below) |
| 2026.10.25 and newer | 25.12.7, newer feed updates | option `--repositories-mode append\|replace\|disable` | passes `--repositories-mode disable` to every call |

The "comes with" column is inferred from the commit dates of the `owut` versions on the `openwrt-25.12` branch, not checked
release by release; a later `apk upgrade` can bring a newer `owut`. `owut install --image` and `owut dump` send nothing to
the image server (on 25.12.6 `owut dump` still fetches the `index.json` of each third-party repository and may print an
error line for a missing one; the tool does not hide the lists for it). `owut` reads only
`/etc/apk/repositories.d/*.list`, not `/etc/apk/repositories`.

Without the option, and only when a third-party list exists, the tool bind-mounts a temporary directory that holds a
copy of `distfeeds.list` over `/etc/apk/repositories.d` for the duration of each `owut check` and `owut download` call
and unmounts it right after (also on failure, `Ctrl-C` and `TERM`). The list files are never changed, a bind mount does
not survive a reboot, so a crash or a power loss cannot make the hiding last past the next boot (a `SIGKILL` of the tool
leaves it until then), and `apk` run at the same time sees the official feeds only. Known limit: the hiding lasts for
the whole of `owut check` and `owut download`, which can wait many minutes in the image server queue; an `apk` call from
a shell, LuCI or cron during that time does not see third-party feeds. The tool looks for third-party lists among
`*.list` files only, as `apk` does. If something is already mounted on that directory the tool refuses with a message. When a build
fails, the error carries the cause from the `owut` output (for example `Repository not allowed: <url>`).
Nothing changes the system utilities: the stock `owut` of the release is used as it is. If the running image was built
with an ASU defaults script (`99-asu-defaults`), the first-boot
script of this package replaces it.

## Package analysis

`openwrt-upgrade analyze` builds the list the Packages page shows. Rows are tab separated:

```text
R  <name>  list|hook:<hook>|stock   (a required package: included in the image because of an image list, a hook, or because the stock firmware installed it)
P  <name>  baked|restore  <size>  yes|no (in profile)  official|third-party  <number of dependencies>  <file size>
D  <top-level package>  <depth>  <dependency>  <size>
```

Then `key=value` lines (`stock_source=`, `total_size=`, `restore_size=`, the size lines, `fits=`) and the last line
`cache=hit` or `cache=miss`. Sizes are bytes or `unknown`.

**Names and metapackages.** Names are resolved through the packages and through the `p:` provides of the
installed database (`/lib/apk/db/installed`), so a name of the world file that is only a provides name (`libelf`
for `libelf1`) is not reported as third-party. Only top-level packages are rows: a package that another
profile package depends on (transitively) is shown under it as a `D` row, in a tree. The size of a row is the
package plus its dependencies (installed size, and file size in the last column); the dependencies that belong
to the stock image are not counted. A shared dependency appears under every parent but is counted once in
`total_size` and `restore_size`. A package that is included in the image on purpose (in the image list) stays a row of its own.
Translation packages (`luci-i18n-*`) are not metapackages: their dependency edges never hide another package, so
`luci-app-dockerman` and `luci-i18n-dockerman-ru` are both rows, and the tree of a translation lists only packages
that are no rows themselves.
Including a package in the image includes its dependencies with it, and the dependencies have no switch.

**Stock image.** The stock set is the dependency closure of the default and device packages from `profiles.json`
of the release (downloaded once per boot and kept in RAM per release). Without network the packages of the running
image that the profile does not name stand in for it (`stock_source=image`).

**Analysis cache.** The analysis (hooks, `apk policy`, the dependency graph) is slow, so the result is kept in
`/var/run/openwrt-upgrade/cache/` (RAM, no flash writes). The key is the md5 of a fingerprint: modification time and
size of `/lib/apk/db/installed` (install, remove, upgrade), `/etc/apk/world` (add, delete, pin),
`/etc/openwrt-upgrade/packages` (profile), both image lists, `/etc/config/openwrt-upgrade` (image list, deleted and disabled
hooks, options), `/etc/openwrt_release`, the repository lists, `/rom/lib/apk/db/installed` and the files in both
`hooks.d` directories. Every command that changes the list (`add`, `remove`, `image add|remove`, `hook ...`,
autosave) writes one of these files, so none of them invalidates the cache by hand; a change from LuCI or an
editor does the same. What is not covered is state outside these files that a hook reports (for example a new
Docker network): the entry also expires after one hour, and `openwrt-upgrade analyze --refresh` (the
**Recalculate** button) recomputes it at once. The time has a one second granularity.

## LuCI app

Install both packages: `apk add openwrt-upgrade luci-app-openwrt-upgrade` (the second pulls in the first).
The pages appear under Services, Upgrade: Status, Packages, Hooks, Settings and Upgrade log. The texts are in English with a
Russian translation.

| Page | What it does |
|---|---|
| Status | the **Firmware** block: `OpenWrt <version>` as installed (no revision, no board), the available version (bold) or "You have the latest version (25.12.6)" (for SNAPSHOT and release candidates: "Updates are not checked for this version"), a version list when several newer versions exist; **Check for updates** (the light check, no build; it also runs when the page opens, see the `check_on_open` setting), **Test build** (builds the image and shows its size, the flash space for the image, whether it fits in flash and the RAM check; the router is not flashed) and **Upgrade…** (a confirmation with the numbered steps below, the chosen version and a "Reinstall the current version" option; when the last check or test build found third-party feeds without packages for that version, the dialog names them and keeps **Upgrade now** disabled until you tick **Flash without these feeds**, which opens a confirmation with a warning that the packages of these feeds cannot be reinstalled after the flash; **Cancel** unticks it, **Confirm** keeps it ticked and sends `ignore_missing_feeds`; a progress window and a reconnect when the router is back). While an upgrade runs a banner names the stage (image ready, waiting for a reboot, reinstalling packages after flashing, stopped with **Resume**); an idle router shows no state line. After an upgrade one line says "Last upgrade: from → to, completed" or "completed with warnings" with a link to the log, and, when packages could not be installed, their number and **Retry package installation**. The block **Upgrade steps** lists the steps with real numbers (packages included in the image, flash space for the image, enabled hooks, packages reinstalled after flashing; both counts come from the package analysis, through its cache: the image holds the required (including stock firmware), chosen and hook packages, and the profile packages that are not in the image are reinstalled). The size step says so when the size check only warns (`size_check 0`) or the flash space is unknown |
| Packages | the top-level packages of the profile and of the image: source (official or third-party), size with dependencies, in the profile, a switch **Include in image** or reinstall after flashing (off for third-party packages; locked and ticked, with the reason as a tooltip, for required packages), add and remove for the profile, a summary bar of the estimate against the capacity. Rows included in the image use the colour of the positive button of the active theme (read at runtime; a fixed green when it cannot be read). **Show dependencies** (off by default) shows the dependency tree under each row; **Recalculate** recomputes the cached list. Switches, add and remove only change a draft (changed rows are marked with a star); **Save** applies everything in one call and recalculates once, **Reset** drops the draft, and leaving the page with unsaved changes asks for confirmation. This is the only place where the packages for the image are chosen |
| Hooks | how hooks work (events, exit codes, variables); every hook with its source (built-in, user, built-in modified), an enabled switch that applies at once, its last result, **Edit**, **Delete** and **Reset to default**; **Create hook** opens the editor with a template; deleted built-in hooks are listed in a collapsed section with **Restore** (hooks save and restore component data) |
| Settings | the UCI options of `/etc/config/openwrt-upgrade` (check for updates when the page opens, autosave, room for the overlay, size check, hook time limit, retry limit, the directories of the external disk) |
| Upgrade log | a read-only journal of the last upgrade and package reinstallation, with warnings highlighted |

The pages talk to the ubus object `openwrt-upgrade`, served by `/usr/libexec/rpcd/openwrt-upgrade`. It only
adapts the command: it parses the `key=value` and tab separated output into JSON and maps exit codes to
error codes (2 `invalid`, 75 `busy`, 3 `too_big`, 4 `phase`, anything else `failed`; a failed `upgrade` whose message starts with `feeds_missing:` or `extroot_not_saved:` gets that name as its code). Methods: `status`,
`packages`, `hooks`, `hook_get`, `log`, `job_status`, `analyze` (`refresh`: true recomputes), `check` (`refresh`: true asks again), `test_build` (`version`, optional), `package_add`, `package_remove`,
`image_set`, `packages_apply` (all changes of the Packages page in one call: lists `remove`, `add`, `image_remove` and `image_add`; every name is checked before anything runs, the first failure stops the call), `hook_save`, `hook_delete`, `hook_restore`, `hook_enable`, `upgrade`, `retry`, `resume`. The result of `analyze` also carries `required` (package to reason). `analyze`, `check`, `test_build`, `upgrade` and `retry` run in the background (`check` too, because `owut dump` asks the network and a cold cache can be slow; a cached answer is ready at the first poll; LuCI gives up after
about 20 seconds); they answer with a job id, and `job_status` reports `running` or `done` with the exit code,
the parsed result and the log tail. One job runs at a time, except `check`: it is read-only, has a lock of its own and runs next to an analysis or a build (a second `analyze` or `check` while one runs answers with the id of the running job); its files live in `/var/run/openwrt-upgrade-job`
(RAM). An upgrade ends with a reboot, so its job disappears and the page waits for the router to return.

The ACL `luci-app-openwrt-upgrade` grants read access to `status`, `packages`, `hooks`, `hook_get`, `log`,
`job_status`, `analyze`, `check`, `test_build` and the UCI config (`test_build` is a read method: it changes nothing on the router, it only uses the network and RAM); write access to `package_add`, `package_remove`, `image_set`, `packages_apply`,
`hook_save`, `hook_delete`, `hook_restore`, `hook_enable`, `upgrade`, `retry`, `resume` and the UCI config.

## Feed layout

One signed index per OpenWrt release; both packages are architecture independent (`noarch`) and have the same
version in every index:

```text
<pages>/<release>/packages.adb          signed index, for every release of RELEASES (see `RELEASES`)
<pages>/<release>/*.apk                 openwrt-upgrade, luci-app-openwrt-upgrade, built for that release
<pages>/openwrt-upgrade.pem             the public key
```

The installer uses `DISTRIB_RELEASE` as it is (`25.12.6` gives `25.12.6`). The old per-series directory `25.12/`
is no longer published. The release a package was built for is in `/usr/share/openwrt-upgrade/release` (and
`built_for=` of `openwrt-upgrade status`); the `preinst` of both packages compares it with `DISTRIB_RELEASE`. The package does not
pin base packages by version: after an extroot flash apk would otherwise upgrade them, which this project forbids.
Versions are in `versions.env`; bump `PACKAGE_RELEASE` for every change, because `apk` only upgrades to a higher version.

## Build

On a Linux x86_64 host with Docker (the SDK runs only on linux/amd64):

```sh
docker build --platform linux/amd64 --tag openwrt-upgrade-builder .
docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" --env HOME=/tmp \
  --volume "$PWD/out:/out" openwrt-upgrade-builder /opt/openwrt-upgrade/scripts/build.sh
```

`build.sh` downloads the SDK of `SDK_RELEASE` (one SDK serves every release: the packages are shell and JS files
and only the release written into them differs), verifies it against OpenWrt's signed checksums, builds both
packages for every release of `RELEASES` and checks that the official repositories of that release satisfy their
dependencies. Signing needs the private key
and happens in CI only (`scripts/sign-feed.sh`, secret `APK_SIGNING_KEY` in the `github-pages` environment). CI
(`.github/workflows/build.yml`) runs `scripts/check.sh`, builds, signs, and tests each release in a fresh official
rootfs container: the package of the release installs from its own feed, reports its release and works with
the release's stock `owut`. The newest release gets the full set (wrong key, tampered package, the unit tests
under the release's BusyBox); one more case checks that the package of the oldest release is refused on the newest.
Only then the feeds of all releases are published to GitHub Pages. If the first deployment fails with "No artifacts
named github-pages" (a GitHub race), the deploy job waits 30 seconds and tries once more.

### New releases

When OpenWrt publishes a new stable 25.12.N, nobody has to touch the repository. The workflow
`.github/workflows/new-releases.yml` runs daily (and on demand: Actions, new-releases, Run workflow):

1. `scripts/new-releases.sh` reads the release listing of downloads.openwrt.org. A release is new when it is
   newer than every release of `RELEASES` (release candidates, snapshots and other series are ignored) and is
   published completely: the signed `sha256sums` with the x86/64 rootfs archive, the archive itself and the
   package indexes of the target, its `kmods` directory, `base`, `luci`, `packages`, `routing`, `telephony` and `video`
   (everything `apk update` in the test rootfs reads). A half-uploaded release
   waits for the next day. A network error or an unexpected page is an error, never "nothing new".
2. If there is a new release, the same `build.yml` as for a push runs with the release added to `RELEASES` in the
   working copy only: `scripts/check.sh`, build, signing (the same secret), the install test of every release, and
   the full set for the newest release, which is the new one by construction.
3. Only when all of that has passed, the feed is deployed and then the release is added to `versions.env` on `main`
   (commit "Packages for OpenWrt 25.12.N" by `github-actions[bot]`; it starts no other workflow, the feed is already
   live). If `main` moved during the run (someone pushed), the job still commits and then starts a full build of
   `main` itself, so that the last deployed feed has the new release too. If that last commit fails, the next run finds
   the release new again and repeats the build and the commit.

When the run fails, nothing is committed or deployed, GitHub emails the owner of the schedule, and the next daily run
tries again. Open the failed run: a red `build`, `sign` or `test` job for the new release means the new release
needs a change in this repository (fix it, push; the push build does not know the release yet, so start
new-releases again or add the word to `RELEASES` by hand); a red `detect` job means downloads.openwrt.org could not
be read. If the branch is protected, allow `github-actions[bot]` to push `versions.env`, or add the release by hand
after the green run (`scripts/add-releases.sh versions.env 25.12.N`). GitHub switches scheduled workflows off after
60 days without repository activity, silently and without an email: if you have seen no run for about two months,
enable the workflow again in the Actions tab. A scheduled run that waits behind a deployment can be cancelled by a
newer push build (it shows as cancelled, without an email); the next day's run tries again.
`tests/releases.sh` tests both scripts against a fake copy of the download server (new release, release
candidate, half-uploaded release, known release, several new releases, network error).

## Security

Each package index is signed with this project's key; `apk` checks the signature and the package hashes. The
private key is used only by the signing job. The public key is in [`keys/`](keys/) and published next to the
feed; its SHA-256 is pinned in `install.sh`:

```text
KEY_SHA256=2c5d8b123ab3ab05f7e650f02614e0a2f118380d8e50d6cf6f358e5d92f8a5dd
```

A valid signature shows only that this repository published the package, not that the code is safe; the
scripts are all in this repository. `openwrt-upgrade` is a separate project from OpenWrt and `owut` and is not
affiliated with them.

## License

[Apache License 2.0](LICENSE). See [NOTICE](NOTICE).

## Development checks

```sh
sh scripts/check.sh
```

It runs `tests/run.sh` and `tests/rpcd.sh` under `sh` and `dash` (the rpcd tests need `jq`, which stands in
for the OpenWrt-only `jsonfilter`), checks the LuCI files (`jq empty` on the JSON, `node --check` on the views,
`msgfmt -c` on the translation, and `sh -n` and a run of the hook template of the Hooks page; the last two are skipped with a note when the tool is missing) and runs
`shellcheck -s sh` on all shell files of the package. `dash`, `jq` and `shellcheck` are required. The repository contains only `example.org`, RFC 5737 addresses and the public project URLs.

To run the checks and the build on another Linux machine instead of your own, use
[offlap](https://github.com/pipzic/offlap); `offlap.toml` holds the tasks:

```sh
offlap run --on SERVER check     # scripts/check.sh
offlap run --on SERVER busybox   # the unit tests under OpenWrt's own shell
offlap run --on SERVER build     # the packages of every release, into out/
```

## Docker notes

Docker keeps its data in `data_root`. With extroot, put it on the external disk **outside the root overlay**, for
example `/overlay/docker` or a separate mount. A path on the overlay root such as `/opt/docker` fails
("overlay ... not supported as upperdir"), because Docker's overlay2 cannot sit on an overlayfs. `extroot.keep` is
for plain data that moves to the disk unchanged (default `/opt`), not for the Docker data directory.

## Limitations

- The flash capacity is known only for UBI and NOR layouts; elsewhere the size check is a warning.
- The restore never upgrades installed base packages; they change only by flashing.
- Only official repositories can serve packages included in the image.
