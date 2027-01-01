# Development

This page is for people who change the code, build the packages or run the release pipeline.

Contents: [layout](#layout) · [versions](#versions) · [build](#build) · [CI](#ci) · [new releases](#new-releases) · [feed layout](#feed-layout) · [tests](#tests) · [rpcd methods and ACL](#rpcd-methods-and-acl) · [offlap](#offlap) · [security](#security)

## Layout

```text
packages/openwrt-upgrade/            package Makefile (PKGARCH:=all, EXTRA_DEPENDS:=owut, jsonfilter)
  files/usr/sbin/openwrt-upgrade     the command
  files/etc/init.d/openwrt-upgrade   procd service, START=98, runs `openwrt-upgrade daemon`
  files/etc/config/openwrt-upgrade   settings (UCI)
  files/etc/openwrt-upgrade/hooks.d/ user hooks (a .keep file)
  files/lib/upgrade/keep.d/openwrt-upgrade   what survives a flash
  files/usr/libexec/openwrt-upgrade/ detect, profile-key, rewrite-release, extroot-lib, extroot-stage,
                                     firstboot
  files/usr/share/openwrt-upgrade/   image-packages (the shipped required list)
    hooks.d/                         built-in hooks 10-extroot, 20-feeds, 50-docker
packages/luci-app-openwrt-upgrade/   LuCI app (PKGARCH:=all)
  root/usr/libexec/rpcd/openwrt-upgrade      rpcd plugin, an adapter over the command
  root/usr/share/{rpcd/acl.d,luci/menu.d}/   ACL and menu
  htdocs/luci-static/resources/              the five views and a shared module
  po/ru/openwrt-upgrade.po                   Russian translation
scripts/check.sh                     all checks: tests, LuCI file checks, shellcheck
scripts/build.sh, sign-feed.sh       SDK build and apk index signing (build host, bash)
scripts/test.sh, test-in-rootfs.sh   container tests of the signed feed, unit tests under BusyBox
scripts/new-releases.sh, add-releases.sh   find new OpenWrt releases, add them to versions.env
scripts/install-local.sh             copies the layout into a root (used by the tests)
scripts/common.sh                    helpers for the build scripts (sourced)
tests/run.sh, rpcd.sh, postinst.sh   tests of the command, of the rpcd plugin and of the LuCI postinst
tests/releases.sh                    tests of the two release scripts
install.sh                           feed installer for routers
keys/                                the OpenWrt usign key for the SDK check, the key of the feed
Dockerfile, .github/workflows/       builder image and CI
offlap.toml, offlap/                 tasks for running checks and builds on another machine
versions.env, CHANGELOG.md           versions and history
LICENSE, NOTICE                      Apache-2.0 and notices
```

The packages are shell and JavaScript files and have no compiled code. Both are architecture independent (`noarch`).

## Versions

`versions.env` holds the inputs of every build:

- `RELEASES`: the OpenWrt releases to build for, as words in ascending order. The newest gets the full test set. Every release gets the install smoke test. Tests require that each is `25.12.N`.
- `SDK_RELEASE`: the release whose SDK is used. It must be one of `RELEASES`. One SDK serves all releases, because only the release written into the package differs.
- `TARGET` and `SDK_ARCH`: `x86/64` and `x86_64`. The container tests run on the same target.
- `PACKAGE_VERSION` and `PACKAGE_RELEASE`: the version of both packages. Raise `PACKAGE_RELEASE` for every change of a package, because `apk` upgrades only to a higher version. The Makefiles must carry the same numbers. A test checks it.

## Build

On a Linux x86_64 host with Docker. The SDK runs only on linux/amd64.

```sh
docker build --platform linux/amd64 --tag openwrt-upgrade-builder .
docker run --rm --platform linux/amd64 --user "$(id -u):$(id -g)" --env HOME=/tmp \
  --volume "$PWD/out:/out" openwrt-upgrade-builder /opt/openwrt-upgrade/scripts/build.sh
```

`build.sh`:

1. Downloads the SDK of `SDK_RELEASE` and verifies it against the signed checksums of OpenWrt.
2. Builds both packages for every release of `RELEASES`, with the release substituted into the package (`OU_RELEASE` in the Makefile).
3. Checks that the official repositories of that release satisfy the dependencies of the packages.

Downloads from `downloads.openwrt.org` go on from where they stopped when a transfer drops, and a file gets its final name only when it is complete.

Signing needs the private key. It happens in CI only (`scripts/sign-feed.sh`, the secret `APK_SIGNING_KEY` in the `github-pages` environment).

## CI

`.github/workflows/build.yml` runs on a push to `main` that changes more than Markdown, `LICENSE` and `NOTICE`, on demand, and when `new-releases.yml` calls it. The jobs, in order:

1. `config` reads the releases.
2. `lint` runs `scripts/check.sh`.
3. `build` builds the packages in the builder image.
4. `sign` signs the index of every release.
5. `test` tests each release in a fresh official rootfs container: the package of the release installs from its own feed, reports its release and works with the stock `owut` of that release. The newest release gets the full set: a wrong key, a tampered package and the unit tests under the BusyBox of the release. One more case checks that the package of the oldest release is refused on the newest.
6. `deploy` publishes the feeds of all releases to GitHub Pages, only when all tests have passed. If the first deployment fails with "No artifacts named github-pages" (a GitHub race), the job waits 30 seconds and tries once more.
7. `commit` runs only for new releases. See below.

Runs queue and are never cancelled, because a cancelled deployment may already be live.

## New releases

When OpenWrt publishes a new stable 25.12.N, nobody has to change the repository. The workflow `.github/workflows/new-releases.yml` runs daily, and on demand (Actions, new-releases, Run workflow).

1. `scripts/new-releases.sh` reads the release listing of `downloads.openwrt.org`. A release is new when it is newer than every release of `RELEASES`, and it is published completely. Release candidates, snapshots and other series are ignored. "Published completely" means: the signed `sha256sums` with the x86/64 rootfs archive, the archive itself, and the package indexes of the target, its `kmods` folder, `base`, `luci`, `packages`, `routing`, `telephony` and `video`. These are all files that `apk update` in the test rootfs reads. A half-uploaded release waits for the next day. A network error or an unexpected page is an error, never "nothing new".
2. If there is a new release, the same `build.yml` as for a push runs, with the release added to `RELEASES` in the working copy only: `scripts/check.sh`, build, signing with the same secret, the install test of every release and the full set for the newest release, which is the new one by construction.
3. Only when all of that passed, the feed is deployed. Then the release is added to `versions.env` on `main` (the commit "Packages for OpenWrt 25.12.N" by `github-actions[bot]`). This commit starts no other workflow, because the feed is already live. If `main` moved during the run, the job still commits and then starts a full build of `main` itself, so that the last deployed feed has the new release too. If that last commit fails, the next run finds the release new again and repeats the build and the commit.

When a run fails, nothing is committed or deployed. GitHub sends an email about the failed run, and the next daily run tries again. Open the failed run:

- A red `build`, `sign` or `test` job for the new release means the release needs a change in this repository. Fix it and push. The push build does not know the new release yet, so start new-releases again, or add the release to `RELEASES` by hand.
- A red `detect` job means `downloads.openwrt.org` could not be read.

If the branch is protected, allow `github-actions[bot]` to push `versions.env`, or add the release by hand after the green run:

```sh
scripts/add-releases.sh versions.env 25.12.N
```

GitHub switches scheduled workflows off after 60 days without repository activity. It does this silently and without an email. If you have seen no run for about two months, enable the workflow again in the Actions tab. A scheduled run that waits behind a deployment can be cancelled by a newer push build. It shows as cancelled, without an email, and the next day's run tries again.

`tests/releases.sh` tests both scripts against a fake copy of the download server: a new release, a release candidate, a half-uploaded release, a known release, several new releases and a network error.

## Feed layout

One signed index per OpenWrt release. Both packages are architecture independent and have the same version in every index.

```text
<pages>/<release>/packages.adb          signed index, for every release of RELEASES
<pages>/<release>/*.apk                 openwrt-upgrade, luci-app-openwrt-upgrade, built for that release
<pages>/openwrt-upgrade.pem             the public key
```

The installer uses `DISTRIB_RELEASE` as it is: `25.12.6` gives `25.12.6`. The release a package was built for is in `/usr/share/openwrt-upgrade/release`, and `built_for=` of `openwrt-upgrade status` shows it. The `preinst` of both packages compares it with `DISTRIB_RELEASE`.

## Tests

```sh
sh scripts/check.sh
```

The script runs these steps and exits with 0 only when all pass:

- `tests/run.sh` and `tests/rpcd.sh` under `sh`, and under `dash` when `dash` is installed (otherwise it prints a note and skips them).
- `tests/releases.sh` under `bash`, and `tests/postinst.sh`.
- Checks of the LuCI files: `jq empty` on the JSON, `node --check` on the views, `msgfmt -c` on the translation, and `sh -n` plus a run of the hook template of the Hooks page. The checks that need `node` or `msgfmt` are skipped with a note when the tool is missing.
- `actionlint` on the workflows, when it is installed.
- `shellcheck -s sh` on the shell files of the packages, scripts, tests and installer, and `shellcheck -s bash` on the build scripts.

Required tools: `jq` and `shellcheck` (the script fails without them), and `bash`. `dash`, `node`, `msgfmt` and `actionlint` are optional. The rpcd tests need `jq`, which stands in for `jsonfilter`, the tool that exists on OpenWrt only.

The tests run on mocks, not on a router. They check, among other things, that:

- `install.sh` and [`docs/install.md`](install.md) pin the checksum of `keys/openwrt-upgrade.pem`.
- The Makefiles carry the version of `versions.env`.
- [`docs/install.md`](install.md) points at `versions.env` for the supported releases.
- `keep.d` lists everything the package needs after a flash.

The repository contains only `example.org` names, addresses from the RFC 5737 ranges, and the public URLs of the project.

The scripts `scripts/test.sh` and `scripts/test-in-rootfs.sh` run the container tests of the CI: one test case in a fresh, disposable OpenWrt rootfs. The container is not a booted router. It has no procd, ubus or LuCI daemon.

## rpcd methods and ACL

The LuCI pages talk to the ubus object `openwrt-upgrade`, served by `/usr/libexec/rpcd/openwrt-upgrade`. The plugin only adapts the command. It turns the `key=value` and tab separated output into JSON, and it maps the exit codes to error codes:

| Exit code | Error code |
|---|---|
| 2 | `invalid` |
| 75 | `busy` |
| 3 | `too_big` |
| 4 | `phase` |
| anything else | `failed` |

A failed `upgrade` whose message starts with `feeds_missing:` or `extroot_not_saved:` gets that name as its error code.

**Methods.** Read methods: `status`, `packages`, `hooks`, `hook_get`, `log`, `job_status`, `analyze`, `check`, `test_build`. Write methods: `package_add`, `package_remove`, `image_set`, `packages_apply`, `hook_save`, `hook_delete`, `hook_restore`, `hook_enable`, `upgrade`, `retry`, `resume`.

- `analyze` and `check` take `refresh`: true to calculate again. `test_build` takes an optional `version`. `upgrade` takes `version` and `ignore_missing_feeds`.
- `packages_apply` applies all changes of the Packages page in one call, with the lists `remove`, `add`, `image_remove` and `image_add`. Every name is checked before anything runs, and the first failure stops the call.
- The result of `analyze` also carries `required`: the packages that must be in the image, with the reason.
- `test_build` is a read method. It changes nothing on the router. It uses the network and RAM.

**Background jobs.** `analyze`, `check`, `test_build`, `upgrade` and `retry` run in the background, because they can take longer than the 20 seconds LuCI waits. They answer with a job id, and `job_status` reports `running`, or `done` with the exit code, the parsed result and the tail of the log. A cached answer of `check` is ready at the first poll.

- One job runs at a time. `check` is the exception: it is read-only, has a lock of its own and runs next to an analysis or a build.
- A second `analyze` or `check` while one runs answers with the id of the running job.
- The job files live in `/var/run/openwrt-upgrade-job` (RAM).
- An upgrade ends with a reboot, so its job disappears, and the page waits for the router to return.

**ACL.** The file `luci-app-openwrt-upgrade` in `rpcd/acl.d` grants read access to the read methods and the UCI config `openwrt-upgrade`, and write access to the write methods and the same config. The menu is `admin/services/openwrt-upgrade` with the title "Upgrade", and it depends on this ACL.

## offlap

[offlap](https://github.com/pipzic/offlap) runs the checks and the build on another Linux machine instead of your own, over SSH. `offlap.toml` holds the tasks:

```sh
offlap run --on SERVER check     # scripts/check.sh
offlap run --on SERVER busybox   # the unit tests under the BusyBox of one release
offlap run --on SERVER build     # the packages of every release, into out/
```

The `busybox` task builds its rootfs for the release in `build_args` of `offlap.toml`. Raise it when you want to test against a newer release.

## Security

Each package index is signed with the key of this project. `apk` checks the signature and the package hashes. The private key is used only by the signing job. The public key is in [`keys/`](../keys/) and published next to the feed. Its SHA-256 checksum is pinned in [`install.sh`](../install.sh) and in [install](install.md#install-by-hand). A test compares both with the key file.

A valid signature shows only that this repository published the package, not that the code is safe. All scripts are in this repository.

`openwrt-upgrade` is a separate project from OpenWrt and `owut`. It is not affiliated with them. The license is [Apache 2.0](../LICENSE), see also [NOTICE](../NOTICE).
