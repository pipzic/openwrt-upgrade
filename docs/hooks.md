# Hooks

A hook is a small shell script that saves or restores the data of one component around an upgrade. The tool has hooks for extroot, third-party feeds and Docker. You can add your own, for example to keep a file that a flash would erase. Hooks run as root in the middle of an upgrade, so write one only if you are comfortable with shell scripts. `test-build` does not run the `pre-upgrade` event, so it does not test your hook.

## How hooks run

- A hook is a file named `NN-name`: two digits, a dash, and a name. The number sets the order. Hooks run in the order of their file names.
- Built-in hooks are in `/usr/share/openwrt-upgrade/hooks.d`. They belong to this package or to other packages that put a file there. Your hooks are in `/etc/openwrt-upgrade/hooks.d`. That folder is kept through a flash.
- The tool runs a hook as `sh <file> <event>`. It does not run the file directly, so the first line of the script is not used.
- A hook gets the name of the event as its first argument. A hook must exit with 0 on an event it does not know.
- A hook can run more than once for the same event. Write its handlers so that a second run does no harm.
- One hook has `hook_timeout` seconds (default 600). When the time is over, the tool stops it, counts it as exit code 1 and writes `timed out after N seconds` to the log.

### Environment

| Variable | Value |
|---|---|
| `OU_EVENT` | The event name, the same as the first argument. |
| `OU_STATE_DIR` | A folder for this hook only: `/etc/openwrt-upgrade/state/<name>`, with the name without the `NN-` prefix. It is kept through a flash. |
| `OU_FROM_RELEASE`, `OU_TO_RELEASE` | The release before and after the upgrade. |
| `OU_BACKUP_ID` | The identifier of this upgrade, such as `25.12.6-1767000000`. |
| `OU_ROOT` | Empty on a router. The tests set it to run the hooks in a copy of the file system. |

`OU_FROM_RELEASE`, `OU_TO_RELEASE` and `OU_BACKUP_ID` are meant for the upgrade events. In the `image-packages` event they can be empty, or have the values of the last upgrade. Do not use them there.

### Output

Everything a hook writes to standard error goes into the log (`openwrt-upgrade log`) with the prefix `[name]`. So does standard output, except in the `image-packages` event, where it is the list of packages. A line that starts with `warning:` also goes into the warnings file, which `status` counts and LuCI shows.

## Events

| Event | When | What a hook does | Exit codes |
|---|---|---|---|
| `image-packages` | When the set of packages for the image is collected. This happens in `analyze`, `test-build` and `upgrade`. | Prints package names on standard output, separated by spaces or new lines. | 0 ok. Anything else: the set cannot be built and the upgrade is refused. |
| `pre-upgrade` | After the image is downloaded and checked, before the flash. | Saves data into `OU_STATE_DIR`. | 0 ok. Anything else: nothing is flashed and the phase stays `idle`. |
| `firstboot` | On the first boot after the flash. The init script of the new image and the service run it. | Prepares what must exist before the packages are installed. | 0 ok. 3: a reboot is needed (the phase becomes `await-reboot`). 75: try again later, up to `retry_limit` times, then the phase becomes `failed`. 1 or anything else: the phase becomes `failed` until you run `resume`. |
| `pre-restore` | Before `apk update` in the restore. | Waits for what the restore needs. | 0 ok. 75: the restore waits without a limit and tries again a minute later. 1: a warning only. |
| `post-restore` | After the packages are installed. | Restores the data from `OU_STATE_DIR`. | 0 ok. 75: after all hooks have run, the restore waits and tries again, up to `retry_limit` times, then writes a warning. 1: a warning only, the other hooks still run. |

An exit code that is not in the row of its event counts as 1. In `firstboot`, the first hook that does not return 0 stops the run. The hooks after it do not run in that pass.

`hook_timeout` and `retry_limit` are in [settings](settings.md#options).

## Write your own hook

A name is two digits, a dash and a name made of `a-z`, `0-9`, `_` and `-`, for example `60-mine`. The whole file name is at most 64 characters. Two hooks cannot share the same name after the number.

This hook remembers a file across the flash:

```sh
#!/bin/sh
set -eu
case ${1-} in
	pre-upgrade) cp /etc/myapp.conf "$OU_STATE_DIR/myapp.conf" ;;
	post-restore) [ -f "$OU_STATE_DIR/myapp.conf" ] && cp "$OU_STATE_DIR/myapp.conf" /etc/myapp.conf ;;
esac
exit 0
```

Save it from the command line:

```sh
openwrt-upgrade hook save 60-mine < myhook.sh
```

Or open the **Hooks** page in LuCI and press **Create hook**. The editor starts from a template.

The tool checks the syntax with `sh -n` first. It refuses an empty script and a script larger than 64 KiB, and it writes nothing in that case. Hooks cannot be saved or changed while an upgrade runs.

### Change, disable and delete

- **Edit a built-in hook.** The built-in file belongs to the package. Saving a hook under the same file name writes a copy in `/etc/openwrt-upgrade/hooks.d` that overrides it. `hooks` then shows `override`. `hook restore <name>` removes the copy, and the built-in text is back.
- **Delete a hook.** A user hook is removed. A built-in hook cannot be deleted for good, because `apk` would bring the file back on the next upgrade. Its name goes into the `deleted_hook` list, which hides and disables it. `hook restore <name>` brings it back. Saving a hook under the name of a deleted one brings it back too.
- **Disable a hook** without deleting it: `hook disable <name>`. The name goes into the `disabled_hook` list. `hook enable <name>` switches it on.

`openwrt-upgrade hooks` lists every hook. See [commands](commands.md#hooks).

## Built-in hooks

### 10-extroot

Works with the external overlay (extroot) on a USB or SATA disk. It is active when the disk is mounted on `/overlay` and an enabled `fstab` mount with the target `/overlay` names it by `uuid`, `label` or `device`. It finds the mount by its target, not by its position. Before all of this, the tool checks that the extroot survives the flash. See [extroot](before-you-flash.md#extroot).

| Event | What the hook does |
|---|---|
| `image-packages` | Offers `block-mount` and the file system module of the disk (`kmod-fs-ext4` for ext2, ext3 and ext4, otherwise `kmod-fs-<type>`). For a USB disk it offers `kmod-usb-storage` and `kmod-usb3`. |
| `pre-upgrade` | Requires at least 32 MiB of free space on the disk, and that no backup folder for this upgrade exists. Remembers the UUID of the disk, and stops the upgrade if the disk has none. |
| `firstboot` | Waits until the disk is visible (75). Mounts it on a temporary folder, moves the old layer into `.openwrt-upgrade-backup-<id>`, starts a new layer from the saved settings, moves the `extroot.keep` folders into it and enables the mount in the new layer. Then it exits with 3, so that the router reboots into the prepared disk. |
| `pre-restore` | Waits (75) until the external overlay is mounted. |

### 20-feeds

Saves and restores third-party package feeds.

| Event | What the hook does |
|---|---|
| `pre-upgrade` | Saves the files in `/etc/apk/keys` that no package owns, and the lists `/etc/apk/repositories.d/*.list` except `distfeeds.list`. Remembers the release. |
| `pre-restore` | Puts the keys and lists back. In the URLs it replaces the whole path segments `/<old release>/` with `/<new release>/`, and `/<old series>/` with `/<new series>/`. This also moves the feed of this project. |

### 50-docker

Saves and restores the containers and their networks.

| Event | What the hook does |
|---|---|
| `image-packages` | When `dockerd` is installed and a macvlan network exists, offers `kmod-macvlan`. |
| `pre-upgrade` | Saves the names of the running containers and, for each, its networks with their static addresses. |
| `post-restore` | Starts `dockerd`. Waits for each saved container to run and be healthy, and starts a stopped one. Attaches the saved networks again with their addresses. Exits with 75 while Docker or a container is not ready. One run waits at most about 300 seconds in total. |

The hook does not save the data of Docker. See [Docker](before-you-flash.md#docker).
