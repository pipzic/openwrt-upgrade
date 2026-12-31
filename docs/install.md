# Install, update and remove

This page covers the packages: where they come from, how to install them, how to update them and how to remove them. Installing does not flash anything. A flash starts only when you run `openwrt-upgrade upgrade <version>` or press **Upgrade now** in LuCI.

## What you need

- A router that runs OpenWrt 25.12.x with the `apk` package manager.
- Internet access from the router.
- The official OpenWrt repositories switched on. The tool needs `owut` and `jsonfilter` from them, and LuCI comes from them too.

Check the release your router runs:

```sh
cat /etc/openwrt_release
```

## Supported releases

One package pair is built for each exact OpenWrt release. The package for 25.12.5 installs on 25.12.5 and on nothing else. The current list is the `RELEASES` of [`versions.env`](../versions.env). A new 25.12.x is added there automatically, see [new releases](development.md#new-releases).

If you install a package built for another release:

- `apk add` ends with an error and one line that names both releases.
- apk 3 does not stop the installation when a pre-install script fails. The files are unpacked anyway, and `apk del` takes them off again.
- The service stays disabled, and the commands refuse to run with the same message. Run the installer again to get the package for your release.

A real block would need a version dependency on a base package. This project does not use one, because apk would then upgrade base packages after an extroot flash.

Each release has its own feed index. The installer picks the feed of the release the router runs now. After an upgrade to another release, the `20-feeds` hook moves the feed list to the new release. The new release must already be in the feed. If it is not, `openwrt-upgrade upgrade` refuses. See [third-party feeds](before-you-flash.md#third-party-feeds).

## Install with the script

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-upgrade/main/install.sh | sh
```

The script, in order:

1. Reads the release from `/etc/openwrt_release` and stops if the feed has no index for it.
2. Downloads the feed key into a private temporary file and compares its SHA-256 checksum with the value pinned in the script. If they differ, nothing is installed.
3. Puts the key into `/etc/apk/keys` and writes the feed list `/etc/apk/repositories.d/openwrt-upgrade.list`.
4. Runs `apk update`. If apk reports an untrusted index or fails, the script removes the feed list and stops.
5. Installs `openwrt-upgrade`, and `luci-app-openwrt-upgrade` when LuCI (`luci-base`) is installed.
6. Runs `apk upgrade` for the named packages that were already installed. This way a second run also brings them to the version in the feed.

To read the script before you run it, download it and open it:

```sh
uclient-fetch -q -O /tmp/install.sh https://raw.githubusercontent.com/pipzic/openwrt-upgrade/main/install.sh
cat /tmp/install.sh
sh /tmp/install.sh
```

### Choose the packages

Pass the package names as arguments. This installs only the command, without the web interface:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-upgrade/main/install.sh | sh -s -- openwrt-upgrade
```

| Package | What it is |
|---|---|
| `openwrt-upgrade` | The command, the background service, the hooks and the settings. |
| `luci-app-openwrt-upgrade` | The LuCI pages. It needs `openwrt-upgrade` and installs it if it is missing. |

## Install by hand

Use this if you do not want to run a script from the internet, or if you want to see every check. Paste it into an SSH session on the router.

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

What each check does:

- **Key checksum.** `KEY_SHA256` is the SHA-256 checksum of the public key `keys/openwrt-upgrade.pem` in this repository. The same value is pinned in [`install.sh`](../install.sh). If the downloaded key has another checksum, `sha256sum -c` fails and the block stops before the key is stored.
- **Private temporary file.** The key is first written to a file that only root can read, with a name nobody can guess. The `trap` removes it however the block ends.
- **Signed index.** The index of the feed is signed with that key. `apk` checks the signature and the hash of every package.
- **Untrusted index.** apk only warns about an index it cannot verify. The block looks for that word in the output of `apk update`, removes the feed list and stops.

If `apk update` itself fails in the by-hand block, the feed list stays in place. Remove it before you try again:

```sh
rm -f /etc/apk/repositories.d/openwrt-upgrade.list
```

A valid signature shows only that this repository published the package. It does not show that the code is safe. All scripts are in this repository, and you can read them before you install.

## After the install

```sh
openwrt-upgrade status
```

The background service starts at once. It builds the first profile of your packages (see [how it works](how-it-works.md#the-profile)). This step downloads the firmware profile of your device from `downloads.openwrt.org`. If it fails, for example because the router is offline, the service tries again every minute. `status` shows the reason in `profile_error=`.

The feed list and the key stay on the router through a flash, because they are listed in `/lib/upgrade/keep.d/openwrt-upgrade`.

Next, read [before you flash](before-you-flash.md).

## Update

```sh
apk update
apk add --upgrade openwrt-upgrade luci-app-openwrt-upgrade
```

Leave out `luci-app-openwrt-upgrade` if you do not use the web interface. Running the install script again does the same.

Versions 0.6.x used one feed for the whole 25.12 series. That feed is no longer published. If you have such a version, run the install script again: it replaces the feed list with the one of your release.

## Remove

```sh
apk del luci-app-openwrt-upgrade openwrt-upgrade
rm /etc/apk/repositories.d/openwrt-upgrade.list /etc/apk/keys/openwrt-upgrade.pem
```

Removing the package stops and disables the service. The package does not own the files it creates while it runs, so the profile, the log and the hook state stay in `/etc/openwrt-upgrade`. Delete that folder if you want them gone:

```sh
rm -r /etc/openwrt-upgrade
```
