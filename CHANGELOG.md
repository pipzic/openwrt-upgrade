# Changelog

## 0.3.0-r3 - 2026-12-14

- New package `luci-app-openwrt-upgrade`: LuCI pages under System, Upgrade (Status, Packages, Settings,
  Log) on top of an rpcd plugin that adapts the `openwrt-upgrade` command; ACL `luci-app-openwrt-upgrade`;
  Russian translation.
- `analyze` rows now carry two more tab separated columns: whether the package is in the profile
  (`yes`/`no`) and its source (`official`/`third-party`).

## 0.2.0-r2 - 2026-12-14

- Image size check: flash capacity (UBI and NOR), size of the current image, an estimate before the build
  (warning), a memory check before the download and an exact check after it. An image that does not fit,
  or too little free memory, stops the upgrade with exit 3 before anything is flashed.
- `analyze` and `check` print `capacity=`, `current_image=`, `estimate=` and `fits=`; `check` also does a
  test download and uses the latest release of the current branch when no version is given.
- New option `min_overlay_kb` (default 2048); `size_check 0` turns the refusal into a warning.
- Fix: every `owut` call now passes `--repositories-mode disable`, so a third-party apk feed without
  `index.json` no longer makes `owut check` and `owut download` fail.
- The package now depends on `jsonfilter`.

## 0.1.0-r1 - 2026-12-14

- First version of the `openwrt-upgrade` package: upgrades the router with a stock image plus a few
  packages chosen to be baked in, then restores the other packages of the profile from the repositories.
- `openwrt-upgrade` command and procd service: package profile with autosave, image or restore choice per
  package, upgrade phases, lock, one-by-one restore where a failing package is a warning, not a stop.
- Hooks API: scripts in `/usr/share/openwrt-upgrade/hooks.d` (packages) and `/etc/openwrt-upgrade/hooks.d`
  (user) save and restore their components around the flash.
- Built-in hooks: `10-extroot` (external overlay disk), `20-feeds` (third-party feed keys and lists, release
  in the feed URL rewritten), `50-docker` (containers and networks).
- The package survives the flash through `/lib/upgrade/keep.d`.
