# Changelog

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
