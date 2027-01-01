# Changelog

## 0.7.8-r20 - 2027-01-01

- Fix: an external disk (extroot) whose `/overlay` mount in `/etc/config/fstab` names it by `label` or `device`, or by a
  `uuid` in other letter case than `block info` prints, is now prepared for the new firmware. `upgrade` accepted such a
  mount, but the `10-extroot` hook looked only for an exact `uuid`: the old root layer stayed on the disk and covered the
  new firmware. The check and the hook now use the same code to find the disk. The UUID of the disk is recorded before
  the flash, whatever the mount names.
- A `device` without `/dev/` (`sda1`) is accepted too, as OpenWrt does.
- `upgrade` stops before the flash if the external disk has no UUID, because it could not be found again after it.

## 0.7.7-r19 - 2026-12-30

- The extroot refusal names the reason more accurately: a switched-off `/overlay` section for another disk (OpenWrt
  ships such placeholders) now reads "has no /overlay mount for it" instead of "names a different disk".

## 0.7.6-r18 - 2026-12-29

- `upgrade` now refuses to flash when the router runs on an external disk (extroot) but the saved settings would not
  mount it again. A flash keeps only the visible `/etc/config` files; if the `fstab` has no enabled `/overlay` mount for
  the disk (typical when extroot was set up by copying the overlay before `uci commit fstab`), the new system booted on
  the small internal storage, could not reinstall the packages and lost the extroot (and, for example, Docker). The
  refusal comes before anything is downloaded or changed: exit code 1, a message starting with `extroot_not_saved:` that
  names the disk and the `uci` commands that fix it. There is no override. Routers without extroot are not affected.
- `check`, `test-build` and `status` report `extroot_saved=yes|no` (with `extroot_device=` and `extroot_uuid=` for `no`);
  `check` and `test-build` also print a warning with the fix.
- LuCI Status page: a warning next to the Firmware block, and **Upgrade now** stays disabled while the extroot is not
  saved. rpcd answers the refusal with the error code `extroot_not_saved`.
- README: the right order of the extroot setup steps and the new check.

## 0.7.5-r17 - 2026-12-29

- Status page: feeds without packages for a newer release are named in words, one line per release ("These feeds
  have no packages for OpenWrt 25.12.8 yet: example.list"), instead of the raw `release:list` pairs.

## 0.7.4-r16 - 2026-12-29

- Fix: `test-build` and `upgrade` work with the stock `owut` of OpenWrt 25.12.6 (2026.08.30) when a third-party feed
  is configured (this project's own feed included). That `owut` has no `--repositories-mode` and sends every repository
  of `/etc/apk/repositories.d` to the image server, which answered 400 "Repository not allowed" and the tool only said
  "firmware download failed". Now, for an `owut` without the option and only when a third-party list exists, a temporary
  directory with a copy of `distfeeds.list` is bind-mounted over `/etc/apk/repositories.d` for the duration of
  `owut check` and `owut download` only, and unmounted right after, in the exit trap and on `HUP`/`INT`/`TERM`. The files are never changed and a bind mount does not
  survive a reboot, so a crash cannot leave the feeds hidden. A mount already on that path is refused with a message.
  With `--repositories-mode` (2026.10.25 and newer) nothing changes. System utilities are not touched.
- The error of a failed `owut check` or `owut download` now carries the cause from the `owut` output (the `Repository not
  allowed: <url>` line of the image server, else the first `ERROR` lines). The output of `owut check` now goes to stderr
  with the rest of the `owut` output.
- README: the claim that the stock `owut` of 25.12.0 to 25.12.6 works was wrong for 25.12.6; the `owut` versions of 25.12.x and
  what each does with third-party repositories are in a table (read from the `owut` sources).

## 0.7.3-r15 - 2026-12-29

- Packages of the official release image that `profiles.json` does not list (LuCI and its parts, `luci-ssl`,
  `luci-app-attendedsysupgrade`, `owut`, on x86 `grub2`) now go into the new image automatically, like the required
  packages. Before, the image server did not know them, so they were reinstalled after the flash and LuCI was missing
  for minutes (on a clean x86: 38 "reinstall" rows). The list comes from the official image manifest of the target
  release (`openwrt-<version>-<target>.manifest`; only when it is missing, the manifest of the profile found
  through `profiles.json`), not from `/rom`: the `/rom` of a router that this tool flashed is the reduced image
  without LuCI, so it could not bring them back. A manifest name is added when it is not in the `profiles.json`
  closure, is still installed (a package you removed is not added back), is offered by an official repository and is
  not a dependency of another such package. The manifest is kept in RAM like `profiles.json`. Only when it cannot be
  fetched the list of the running image (`/rom/etc/apk/world`, else the `/rom` package database) is used, and a build
  says so. The Packages page shows them locked and ticked with the reason "stock firmware package" (Russian
  translation included), `analyze` prints `R <name> stock`, the size check and the status counts include them. A stock
  package that no official repository offers is not added (the image server would reject the build), and a build
  without the firmware profile says that the stock packages are not added.
- `upgrade` now refuses by default when any third-party feed (a list in `/etc/apk/repositories.d` except
  `distfeeds.list`) has no packages for the target release, naming each feed (exit code 1, message `feeds_missing: ...`;
  before, only this project's own feed refused and others were a warning). `upgrade --ignore-missing-feeds` flashes
  without those feeds; this project's own feed missing stays a refusal. `test-build` and `check` only report
  `feeds_missing`. rpcd: `upgrade` takes the boolean `ignore_missing_feeds` (default false) and the refusal has the
  error code `feeds_missing`. LuCI, Status page, Upgrade dialog: the missing feeds are listed, **Upgrade now** stays
  disabled until you tick "Flash without these feeds" (Russian: «Прошить без этих фидов»), and ticking it opens a
  confirmation with a warning.
- Repository (no package change): a daily workflow `new-releases.yml` finds a new, completely published OpenWrt 25.12.N,
  builds, signs and tests it, deploys the feed and only then adds it to `RELEASES` (see the README, "New releases").
  The README no longer lists the supported releases; it points at `versions.env`.

## 0.7.2-r14 - 2026-12-28

- After a restore, the packages that were listed by name in the package selection before the upgrade (for example
  `openwrt-upgrade`, `owut`, or a daemon that a LuCI app depends on) are listed by name again, also when another restored package depends
  on them. Before, they came back only as dependencies, and removing that package later would have removed them too.
  Version pins and `kernel` are not touched, packages that are not installed are skipped, and nothing is upgraded.

## 0.7.1-r13 - 2026-12-28

- `test-build` and `upgrade`: when the image server (ASU) is overloaded (HTTP 529, "queue contains too many build
  requests"), the error now says so and asks to try again later, instead of only "firmware download failed". The
  output of `owut download` is still shown as it comes.

## 0.7.0-r12 - 2026-12-19

- **One package per OpenWrt release.** A package is built and tested for one release (25.12.0 to 25.12.7; 25.12.7 was added on 2026-12-21). Installed
  on any other, `apk add` ends with an error and a one-line message that names both releases. Every release has its
  own feed:
  `https://pipzic.github.io/openwrt-upgrade/<release>/packages.adb`. The old feed `.../25.12/` is gone: **run
  `install.sh` again** on every router to switch to the feed of its release and upgrade the installed packages (the
  package list and your settings are kept). `openwrt-upgrade status` shows the release the package was built for (`built_for`).
- Before an upgrade, `check`, `test-build` and `upgrade` look whether the third-party feeds already have packages for
  the target release. A missing feed is a warning. If the feed of this project is missing, `upgrade` refuses, because
  the restore would lose the newer packages of this tool; try again when the new release is in the feed.
- Works with the stock `owut` of OpenWrt 25.12.0 to 25.12.6 (versions before 2026.10.25), which rejects
  `--repositories-mode`: the option is now passed only when the installed `owut` supports it. When `owut` fails, its message is shown in the error instead of
  only "cannot read the release data".
- x86 and other boards whose board name is not a firmware profile name (x86/64 has the single profile `generic`) are
  detected the way `owut` does. Every failure of the profile detection now says why: in the command output, in the
  system log (once per reason) and as `profile_error` in `openwrt-upgrade status`.
- `upgrade` prints one line before the flash: the router flashes and reboots (twice when extroot is used), the SSH
  session drops and the restore continues by itself. The same is said in the steps of the status page.
- README: Docker with extroot needs its data directory on the external disk outside the root overlay.

## 0.6.4-r11 - 2026-12-15

- Status page: opening the page again while a check for updates is still running no longer shows "Another operation
  is still running". The page joins the running check, as it already did for the package analysis.

## 0.6.3-r10 - 2026-12-15

- Status and Packages pages: opening a page while the package analysis is already running no longer shows "Another
  operation is still running". The page joins the running analysis and shows its result.
- Upgrading the LuCI app no longer logs you out of LuCI: the web service reloads its plugins in place instead of
  restarting.

## 0.6.2-r9 - 2026-12-15

- Status page: the automatic update check no longer fails with "Another operation is still running" while the
  package analysis runs. The light check is read-only, so the rpcd plugin gives it a lock of its own: it runs next to
  an analysis or a build, and only two checks at once are refused.
- Status page: "Upgrade steps" is a numbered list, matching the note about steps 1 and 2.
- The Log tab is named "Upgrade log" (it no longer collides with the LuCI system log) and its button is
  "Reload log".
- Sizes use B, KiB, MiB or GiB with one decimal everywhere (a small package no longer shows "0.0 MiB").
- Packages table: on screens up to 600 px wide each row is a stacked block with labels, and words are no longer
  broken letter by letter.
- Hooks table: the source "User" reads "Пользовательский" in Russian (the text is "User-defined" in English, so it
  no longer picks up the LuCI translation of "User"); a hook that never ran shows "—" with the title "Not run yet".
- Package descriptions and the README use the terms "include in the image", "reinstall after flashing" and "hooks
  save and restore component data".

## 0.6.1-r8 - 2026-12-14

- Status page: when nothing is newer it reads "You have the latest version (25.12.6)" with the full version.
  "Installed" shows only `OpenWrt 25.12.6`: no revision and no board.
- Status page: an idle router no longer shows "No upgrade in progress". While an upgrade runs a banner names the
  stage. After an upgrade one line reads "Last upgrade: from -> to, done" (or "with warnings") with a link to the log;
  **Retry failed packages** moved here from the Log page and shows only when packages could not be installed.
- Log page: a read-only journal ("What the last upgrade and restore did, step by step") with warnings highlighted.
- Packages page: switches, add and remove only change a draft; **Save** applies them in one call and recalculates once,
  **Reset** drops them, and leaving with unsaved changes asks first. New rpcd method `packages_apply`.
- Packages page: the hint under the title is gone; baked rows use the colour of the positive button of the active
  theme. The layout of every page was reworked with the standard LuCI sections, tables and button rows, so buttons
  no longer overlap tables and narrow screens work.
- Unticking "Bake into image" works for packages you chose. Packages that are baked because they are required show a
  locked, ticked switch with the reason as a tooltip.
- New file `/usr/share/openwrt-upgrade/image-packages`: packages that are baked into the firmware automatically when
  they are installed (USB disk drivers and file systems, `kmod-macvlan`, `nftables-json`). Your own additions go to
  `/etc/openwrt-upgrade/image-packages` and are kept across the flash.
- The profile is every package installed on top of the stock firmware (world minus the stock closure), also after an
  autosave; an older profile is recomputed once. `analyze` prints `R` rows for required packages; `status` prints
  `failed_packages=`.
- Packages page: translations (`luci-i18n-*`) are not metapackages. Their dependency edges no longer hide the
  app they translate, so `luci-app-dockerman` (with its tree) and `luci-i18n-dockerman-ru` are both top-level rows.
  The tree of a translation lists only packages that are no rows themselves; sizes still count once in the totals.

## 0.6.0-r7 - 2026-12-14

- **Check no longer builds anything.** `openwrt-upgrade check [--refresh]` only reads the release data of `owut dump` and
  lists the versions the router can go to (`current_version=`, `current_branch=`, `latest_in_branch=`,
  `upgrade_available=`, `version=` lines: newer versions of the branch and the latest of the next branch). The answer is
  kept in RAM for 15 minutes. It takes no version argument any more.
- New `openwrt-upgrade test-build [version]`: the old heavy check (image build, exact size, memory check, flashes nothing).
  `upgrade` runs the same shared function before anything is flashed; it now also runs `owut check` like the test build.
- New UCI option `check_on_open` (default `1`): the Status page checks for updates when it opens. `status` also prints
  `release_name=`, `board=`, `baked=`, `capacity=` and `check_on_open=`.
- Status page reworked: installed and available version, a version list, plain-words upgrade state (the old "Idle" is
  now "No upgrade in progress"), buttons **Check for updates**, **Test build** and **Upgrade…**, and a block that
  explains what happens when you press Upgrade, with real numbers. A confirmation dialog repeats the steps and offers
  to reinstall the current version.
- rpcd: `check` takes `refresh` and returns the version list; new read method `test_build`. The ACL is updated.
- The app moved from System to **Services** in the LuCI menu (`admin/services/openwrt-upgrade`).
- Russian translation updated; stale texts removed.

## 0.5.0-r6 - 2026-12-14

- Packages page: baked packages are whole green rows (works in the light and dark LuCI themes). The list of baked
  packages is no longer in Settings; baking is chosen on the Packages page only.
- Metapackages: only top-level packages are listed. Their dependencies are counted in every size (a shared
  dependency once) and can be shown as a tree with the new **Show dependencies** checkbox. Names are resolved
  through `provides`, so a name such as `libelf` is no longer reported as third-party. `analyze` rows are now
  `P` (package) and `D` (dependency) lines, and `analyze` prints `total_size=`, `restore_size=` and
  `stock_source=`.
- The package analysis is cached in RAM until a package, the profile, the image list, a hook or an option changes,
  or one hour passes. `openwrt-upgrade analyze --refresh` and the new **Recalculate** button recompute it;
  `analyze` ends with `cache=hit` or `cache=miss`.
- Hooks: new **Hooks** page with a help text, an editor and a template. You can create a hook from scratch, edit a
  built-in hook (a user copy overrides it, **Reset to default** removes the copy), delete any hook (a built-in
  hook is hidden and disabled and can be restored) and switch hooks on and off at once. New commands
  `hook show|save|delete|restore|enable|disable`, UCI list `deleted_hook`; `hooks` now reports
  `builtin|user|override` and `enabled|disabled|deleted`.
- The image size estimate counts dependencies of packages that move between the image and the restore list.
- All texts of the LuCI app were reviewed in English and Russian; fixes include "Warnings: %d" (no more "1 warnings"),
  separate wording for the **Upgrade now** button and the menu item, and one Russian term per concept.

## 0.4.1-r5 - 2026-12-14

- Fix: `check` and a failed `upgrade` now also remove the files `owut` writes next to the image
  (`<image>-manifest.json`, `<image>.sha256sums`), so nothing stays in `/tmp`.

## 0.4.0-r4 - 2026-12-14

- Signed apk feed, one index per release series (`<pages>/25.12/packages.adb`, key `<pages>/openwrt-upgrade.pem`):
  SDK build (`scripts/build.sh`), signing (`scripts/sign-feed.sh`), container tests of install, wrong key and a
  tampered package, and a GitHub Actions workflow that lints, builds, signs, tests and publishes.
- `install.sh` is now the feed installer (pinned key checksum); the old local copy is `scripts/install-local.sh`.
- The feed list and key of this feed are kept through a flash (`keep.d`).
- Apache-2.0 license and NOTICE; runtime-only dependencies (`owut`, `jsonfilter`, `luci-base`) no longer pull
  their build into the SDK.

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
