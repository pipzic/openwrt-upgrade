# OpenWrt Upgrade

A package for OpenWrt 25.12 (`apk`) that upgrades the router by flashing a full image without large
packages such as Docker inside it. The image is the stock profile of the model plus a few packages the
owner explicitly chose to bake in. Everything else from the user's profile is installed from the
repositories after the flash. Every component saves and restores its own state through hooks; extroot,
third-party apk feeds and Docker are built in.

**Status:** blocks M1 (package layout, core) and M2 (hooks) are done. The image size check (M3), the feed
and installer (M5) and the full documentation (M5) come later. This code never flashes a router by
itself: installing the package and the checks are safe, and a flash starts only with the explicit command
`openwrt-upgrade upgrade <version>`.

## Layout

```text
packages/openwrt-upgrade/            package Makefile (package.mk, PKGARCH:=all, DEPENDS:=+owut)
  files/usr/sbin/openwrt-upgrade     core
  files/etc/init.d/openwrt-upgrade   procd service, START=98, runs `openwrt-upgrade daemon`
  files/etc/config/openwrt-upgrade   settings (UCI)
  files/etc/openwrt-upgrade/hooks.d/ user hooks
  files/lib/upgrade/keep.d/openwrt-upgrade   what survives a flash (instead of sysupgrade.conf)
  files/usr/libexec/openwrt-upgrade/ detect, extroot-stage, firstboot
  files/usr/share/openwrt-upgrade/hooks.d/   built-in hooks 10-extroot, 20-feeds, 50-docker
scripts/check.sh                     tests (sh and dash) and shellcheck
tests/run.sh                         tests on mocks
install.sh                           local install of the layout (until the feed exists)
versions.env, CHANGELOG.md           version of the package and its history
```

State lives in `/etc/openwrt-upgrade/`: `packages` (profile), `world`, `phase`, `target-version`,
`from-release`, `backup-id`, `upgrade.log`, `warnings`, `result`, `state/<hook>/`.

## Settings in `/etc/config/openwrt-upgrade`

| Option | Meaning |
|---|---|
| `autosave` | the daemon updates the profile once a minute and writes files only when something changed |
| `list image_package` | packages baked into the image; official feeds only |
| `list disabled_hook` | hook name without the `NN-` prefix |
| `hook_timeout` | time limit of one hook, in seconds |
| `retry_limit` | how many times a hook that returns 75 is retried |
| `size_check` | reserved for M3 |
| `extroot.keep` | directories that move to the external disk unchanged (default `/opt`) |

## Commands

```sh
openwrt-upgrade status | packages | analyze | hooks | log [lines]
openwrt-upgrade add <package> | remove <package>
openwrt-upgrade image add <package> | image remove <package>   # a third-party package cannot go to the image (exit 2)
openwrt-upgrade check [version]     # owut check, installs nothing
openwrt-upgrade upgrade <version>   # downloads the image and flashes it
openwrt-upgrade resume | restore | retry | save | detect
```

Output is `key=value` lines or tab separated values. Exit codes: 0 ok, 1 failure, 2 invalid input,
3 does not fit (M3), 4 wrong phase, 75 busy or try later.

## Hooks API

Files named `NN-name` in `/usr/share/openwrt-upgrade/hooks.d` (built in, or from other packages) and in
`/etc/openwrt-upgrade/hooks.d` (user hooks; a file with the same name replaces the built-in one). A hook
runs as `sh <file> <event>` in lexical order. Environment: `OU_EVENT`, `OU_STATE_DIR`, `OU_FROM_RELEASE`,
`OU_TO_RELEASE`, `OU_BACKUP_ID`, `OU_ROOT`. Output goes to `upgrade.log` with a `[name]` prefix; lines
starting with `warning:` also go to `warnings`. Exit 0 ok, 1 failure, 3 a reboot is needed (`firstboot`
only), 75 try again later. A hook must exit 0 on an unknown event, and its handlers must be repeatable.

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
  (`extroot-stage`) and asks for a reboot; until the disk is mounted it waits (75).
- `20-feeds` saves the `/etc/apk/keys` files that no package owns and the lists
  `/etc/apk/repositories.d/*.list` (except `distfeeds.list`); after the flash it puts them back, replacing
  whole path segments `/<old release>/` and `/<old series>/` in URLs with the new ones.
- `50-docker` saves the containers and the networks with static addresses; after the packages are
  installed it starts `dockerd`, waits for the containers and restores the addresses (75 until Docker is
  ready). The wait is limited to about 300 seconds per run.

## Upgrade and restore flow

`upgrade`: lock, check phase and profile, collect the image set (UCI and hooks), `owut download`, save the
profile, `pre-upgrade`, phase `prepared`, `owut install`. After the flash `firstboot` sets `staged` and
runs the hooks. The daemon (every 60 seconds) restores when the phase is `staged`: `pre-restore`,
`apk update`, install the packages one by one (`apk add --simulate`: a package that would upgrade base
packages is skipped with a warning), `post-restore`, phase `idle`. A failing package is a warning; it
stays in the profile and `openwrt-upgrade retry` installs it again. A failing third-party feed is a
warning too; only an official repository makes the restore wait. The reboot after the extroot is prepared
happens once `/sysupgrade.tgz` is gone.

## Development checks

```sh
sh scripts/check.sh
```

It runs `tests/run.sh` under `sh` and `dash`, and `shellcheck -s sh` on all shell files of the package.
`dash` and `shellcheck` are required. The repository contains only `example.org` and RFC 5737 addresses.

## Limitations

- No image size check yet (M3); `image_size=unknown`.
- The restore never upgrades installed base packages; they change only by flashing.
- Only official repositories can serve packages baked into the image.
