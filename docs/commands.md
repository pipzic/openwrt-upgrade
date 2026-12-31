# Commands

All commands are subcommands of `openwrt-upgrade`. Without a subcommand, the tool runs `status`.

Output goes to standard output as `key=value` lines or as tab separated values. Warnings go to standard error as `warning: ...` lines. Errors go to standard error as `openwrt-upgrade: <message>`.

Only one operation runs at a time. A second one that needs the lock stops with exit code 75 and the message `another operation is running`.

If the installed package was built for another OpenWrt release than the one the router runs, most commands refuse with exit code 1. See [install](install.md#supported-releases).

## Overview

```sh
openwrt-upgrade status
openwrt-upgrade check [--refresh]
openwrt-upgrade test-build [version]
openwrt-upgrade upgrade [--ignore-missing-feeds] <version>
openwrt-upgrade log [lines]

openwrt-upgrade packages
openwrt-upgrade add <package>
openwrt-upgrade remove <package>
openwrt-upgrade image add <package>
openwrt-upgrade image remove <package>
openwrt-upgrade analyze [--refresh]

openwrt-upgrade hooks
openwrt-upgrade hook show <name>
openwrt-upgrade hook save <NN-name> < script
openwrt-upgrade hook delete <name>
openwrt-upgrade hook restore <name>
openwrt-upgrade hook enable <name>
openwrt-upgrade hook disable <name>

openwrt-upgrade resume
openwrt-upgrade retry
openwrt-upgrade save
```

The system uses these itself, and you rarely run them by hand: `init`, `restore`, `firstboot`, `daemon`, `detect`.

## Look at the state

### status

Prints the state of the tool. It is cheap and works in every phase.

| Field | Meaning |
|---|---|
| `phase=` | `idle`, `prepared`, `staged`, `await-reboot`, `waiting-disk` or `failed`. See [phases](how-it-works.md#phases). |
| `release=` | The OpenWrt release the router runs, for example `25.12.5`. |
| `release_name=` | The full release text, for example `OpenWrt 25.12.5 r12345-abcdef`. |
| `built_for=` | The release the installed package was built for. It differs from `release=` only after a flash, until the restore has installed the package of the new release. |
| `profile_error=` | Why the firmware profile is unavailable. Empty when all is well. |
| `board=` | The model id of the router, for example `vendor,model`. |
| `baked=` | The number of packages you chose for the image. |
| `capacity=` | The flash capacity for the new image in bytes, or `unknown`. |
| `check_on_open=`, `size_check=`, `autosave=` | The settings of the same name. |
| `image_count=`, `reinstall_count=` | The number of packages in the image and the number reinstalled after the flash. They come from the analysis cache and are absent while the cache is cold. |
| `extroot_saved=` | `yes` or `no`. For `no`, also `extroot_device=` and `extroot_uuid=`. See [extroot](before-you-flash.md#extroot). |
| `packages=` | The number of packages in the profile. |
| `target_version=`, `from_release=`, `backup_id=` | The data of the last upgrade. |
| `result=` | The result of the last restore: `ok` or `warnings`. |
| `warnings=` | The number of lines in the warnings file. |
| `failed_packages=` | The number of packages of the last restore that could not be installed. `retry` installs them again. |

### log

```sh
openwrt-upgrade log [lines]
```

Prints the last lines of `/etc/openwrt-upgrade/upgrade.log`. The default is 50 lines. The log is cleared when a new `upgrade` starts.

### packages

Prints the profile, one package per line. See [the profile](how-it-works.md#the-profile).

### analyze

```sh
openwrt-upgrade analyze [--refresh]
```

Builds the list that the **Packages** page shows. The result is cached in RAM. `--refresh` calculates it again. The output has tab separated rows:

```text
R  <name>  list|hook:<hook>|stock
P  <name>  baked|restore  <size>  yes|no  official|third-party  <dependencies>  <file size>
D  <top-level package>  <depth>  <dependency>  <size>
```

- `R` is a required package: it goes into the image because of an image list, a hook or the stock firmware.
- `P` is a top-level package. The columns are: the name, whether it goes into the image (`baked`) or comes back after the flash (`restore`), its size with its dependencies, whether it is in the profile, whether an official repository offers it, the number of its dependencies and the size of the package files.
- `D` is one dependency in the tree under the `P` row before it.

Then `key=value` lines: `stock_source=`, `total_size=`, `restore_size=`, `capacity=`, `current_image=`, `estimate=` and `fits=yes|no|unknown`. The last line is `cache=hit` or `cache=miss`. Sizes are bytes or `unknown`.

## Look for a new firmware

### check

```sh
openwrt-upgrade check [--refresh]
```

The light check. It builds and downloads nothing, needs no lock and works in every phase. It reads the release data of `owut dump` and prints:

| Field | Meaning |
|---|---|
| `current_version=`, `current_branch=` | What the router runs. |
| `latest_in_branch=` | The latest release of the current branch. |
| `upgrade_available=` | `yes` or `no`. |
| `version=` | One line for each version the router can go to: the newer versions of the current branch, oldest first, then the latest version of the next branch if there is one. Snapshots and release candidates are never offered. |
| `feeds_missing=` | Third-party feeds without packages for a newer version, as `version:list` pairs separated by commas. Empty when there are none. |
| `extroot_saved=` | As in `status`. When it is `no`, a `warning:` line with the fix is printed too. |
| `cache=` | `hit` or `miss`. |

The answer is kept in RAM for 15 minutes. `--refresh` asks again. `check` exits with 1 only when the release data cannot be read.

### test-build

```sh
openwrt-upgrade test-build [version]
```

Builds the image and checks the size and the memory. It flashes nothing and keeps nothing. Without a version it uses the latest release of the current branch. When nothing newer exists, it uses the running version with `--force`, like `upgrade` does.

It takes the lock and needs the phase `idle`. It prints the extroot and size lines, then:

```text
target_version=...
feeds_missing=...
image_size=...
fits=yes|no|unknown
ram=ok|unknown
```

If the image does not fit, the lines are still printed and the exit code is 3. `upgrade` runs the same build function, so a `test-build` that passes gives you the same result as the build step of `upgrade`.

## Upgrade

### upgrade

```sh
openwrt-upgrade upgrade [--ignore-missing-feeds] <version>
```

Flashes the router with the image of that version. `<version>` has only digits and dots, such as `25.12.7`. The version of the router itself is allowed: it reinstalls the current release.

In this order the command:

1. Takes the lock and requires the phase `idle` and an existing profile.
2. Refuses if the extroot would not survive the flash (`extroot_not_saved:`).
3. Refuses if this project's own feed has no packages for the target release.
4. Refuses if a third-party feed has no packages for it (`feeds_missing:`), unless you pass `--ignore-missing-feeds`.
5. Runs the same build step as `test-build`: collects the image set, estimates the size, checks the memory, runs `owut check` and `owut download`, and checks the exact size.
6. Saves the profile and runs the `pre-upgrade` hooks. If one fails, nothing is flashed.
7. Sets the phase `prepared`, prints a line about the reboot and starts `owut install`.

If `owut install` fails, the phase goes back to `idle` and the message is `firmware installation failed`. See [before you flash](before-you-flash.md) for what you see from there.

### resume

Runs the first-boot hooks again after one of them failed. It works only in the phase `failed` and exits with 4 otherwise.

### retry

Installs the profile packages that are still missing after a restore. It works only in the phase `idle` and needs an official repository to be reachable (exit code 75 otherwise). It clears the warnings of the last restore first.

### save

Updates the profile now. It works only in the phase `idle`. The background service does this by itself once a minute when `autosave` is on.

## Change the profile and the image

### add and remove

```sh
openwrt-upgrade add <package>
openwrt-upgrade remove <package>
```

These put a package into the profile or take it out. They do not install or remove the package. Exit code 2 means the name is not valid, and 1 means the profile does not exist yet.

### image add and image remove

```sh
openwrt-upgrade image add <package>
openwrt-upgrade image remove <package>
```

`image add` includes a package in the image. A package that no official repository offers is refused with exit code 2 and the message `not_official: ...`. `image remove` makes it a package that is installed after the flash. It does not remove a required package from the image. See [settings](settings.md#packages-in-the-image).

## Hooks

```sh
openwrt-upgrade hooks
openwrt-upgrade hook show <name>
openwrt-upgrade hook save <NN-name> < script
openwrt-upgrade hook delete <name>
openwrt-upgrade hook restore <name>
openwrt-upgrade hook enable <name>
openwrt-upgrade hook disable <name>
```

`hooks` lists every hook as three tab separated columns: the name without the `NN-` prefix, `builtin`, `user` or `override`, and `enabled`, `disabled` or `deleted`.

`hook show` prints the lines `file=`, `name=`, `source=` and `state=`, then a line with `--`, then the script as it runs.

`<name>` may be the file name (`50-docker`) or the name without the number (`docker`). Hooks cannot be changed while an upgrade runs: the commands exit with 4 unless the phase is `idle` or `failed`. How hooks work is on the page [hooks](hooks.md).

## Commands for the system

| Command | What it does |
|---|---|
| `init` | Creates the first profile from the firmware profile of your model. It needs the network. It does nothing if the profile exists. The service runs it. |
| `detect` | Prints the packages installed on top of the stock firmware. It needs the network. |
| `firstboot` | Runs the first-boot hooks after a flash. The init script of the new image and the service run it. |
| `restore` | Restores the packages after a flash. It works only in the phase `staged`. The service runs it every minute. |
| `daemon` | The background loop of the service. |

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Success. |
| 1 | Failure. The message says why. |
| 2 | Invalid input. |
| 3 | Does not fit: the image is larger than the flash, or there is not enough free memory. |
| 4 | Wrong phase for this command. |
| 75 | Busy or try later: another operation holds the lock, or an official repository is not reachable. |
