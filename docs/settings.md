# Settings, packages and LuCI

This page covers the options of the tool, how packages are sorted into "in the image" and "installed after the flash", and the pages in LuCI.

## Options

The options live in `/etc/config/openwrt-upgrade`. You can change them in LuCI on the **Settings** page or with `uci`:

```sh
uci set openwrt-upgrade.main.check_on_open=0
uci commit openwrt-upgrade
```

| Option | Default | Meaning |
|---|---|---|
| `check_on_open` | `1` | The **Status** page looks for newer firmware when it opens. This affects only the web interface. The command ignores it. |
| `autosave` | `1` | The background service updates the profile once a minute. It writes files only when something changed. |
| `list image_package` | none | Packages you chose to include in the image. Only packages from the official repositories can be chosen. |
| `list disabled_hook` | none | Hooks that are skipped. The value is the hook name without the `NN-` prefix. |
| `list deleted_hook` | none | Built-in hooks that you deleted. They are hidden and disabled. The value is the hook name without the `NN-` prefix. |
| `hook_timeout` | `600` | The time limit of one hook, in seconds. |
| `retry_limit` | `10` | How many times a hook that exits with 75 is run again. |
| `size_check` | `1` | `1`: an image larger than the flash capacity stops the upgrade. `0`: only a warning. |
| `min_overlay_kb` | `2048` | Space in KiB kept for the new overlay when the flash capacity is calculated. |
| `extroot.keep` | `/opt` | Folders that move from the old layer of the external disk to the new one unchanged. |

A number option with a value that is not a number falls back to its default.

`extroot.keep` is a list in its own section:

```sh
uci add_list openwrt-upgrade.extroot.keep='/srv/data'
uci commit openwrt-upgrade
```

A folder in this list must be an absolute path made of letters, digits and the characters `/ _ . -`, without `..`. If the new layer already has a file or folder at that path, the preparation of the disk stops, and the first boot ends in the phase `failed`. `extroot.keep` is for plain data. Do not use it for Docker's data. See [Docker](before-you-flash.md#docker).

Hooks are changed with the `hook` commands or on the **Hooks** page, which edit the `disabled_hook` and `deleted_hook` lists for you. See [hooks](hooks.md).

## Packages in the image

The new image is built by the OpenWrt image server. It builds only from official repositories: the stock package list of your model plus the packages the tool asks for. Every other package of your profile is installed from the repositories after the flash. This keeps the image small, so that it fits in the flash.

The set of packages that the tool asks for has four sources:

| Source | What it is | Can you switch it off? |
|---|---|---|
| **Chosen** | Packages you put in the image with the **Include in image** switch or with `openwrt-upgrade image add <package>`. They are stored in `image_package`. | Yes, at any time. |
| **Required, from a list** | Packages named in an image list: drivers, file systems and everything the router needs at an early boot, such as an external USB disk or Docker. Installed ones are included in every image. | No. |
| **Required, from a hook** | Packages that a hook prints for the `image-packages` event. | No. |
| **Required, stock** | Packages of the official image of the target release that the firmware profile does not list, such as LuCI and its parts, `owut` and, on x86, `grub2`. Without them the new system would start without them. | No. |

A required package is shown on the **Packages** page as a ticked and locked switch, and the reason is in a tooltip. In `analyze` it is a row `R <name> <reason>`, where the reason is `list`, `hook:<name>` or `stock`. `openwrt-upgrade image remove` does not move it out of the image.

When you include a package, its dependencies go into the image with it. The dependencies have no switch of their own.

### The shipped list

The file `/usr/share/openwrt-upgrade/image-packages` has one package name per line. A `#` starts a comment. A name whose package is not installed is ignored. These packages are on the list:

| Why | Packages |
|---|---|
| An external USB disk must be readable early in the boot, before the packages are restored. | `block-mount`, `kmod-fs-ext4`, `kmod-fs-f2fs`, `kmod-usb-storage`, `kmod-usb3` |
| Docker networks of type macvlan need their kernel module as soon as the network starts. The firewall of Docker needs the nftables JSON interface. | `kmod-macvlan`, `nftables-json` |

### Your own required packages

Create `/etc/openwrt-upgrade/image-packages` in the same format. It is merged with the shipped list and is kept through the flash.

```text
# my required packages
kmod-fs-ntfs3
```

### Stock packages

The tool downloads the manifest of the official image for your target and release. A manifest name becomes a stock package when all of this is true:

- The firmware profile of the release does not list it.
- It is installed on your router now. A package you removed is not added back.
- An official repository offers it. The image server rejects the whole build for a name it does not know.
- No other such package depends on it.

If the manifest cannot be downloaded, the tool falls back to the list of the running image. A build says so. Without the firmware profile (no network), no stock packages are added, and a build says `stock firmware packages not added`. How the manifest is found is on the page [how it works](how-it-works.md#stock-packages).

## Packages after the flash

Every package in the profile that is not in the image is installed after the flash. Third-party packages are always in this group.

The restore works like this:

- It installs the packages one by one, and this tool last.
- Before it installs one, it simulates the installation. If the package would upgrade packages that are already installed, the restore skips it and writes a warning. Base packages change only by flashing.
- A package that fails is a warning. It stays in the profile, and `openwrt-upgrade retry` installs it again.
- Names that were explicit before the flash are written into `/etc/apk/world` again, so that removing a package later does not leave its dependency behind as an orphan.

## LuCI

Install `luci-app-openwrt-upgrade` ([install](install.md#choose-the-packages)). The pages are under **Services**, **Upgrade**. The texts are in English with a Russian translation.

### Status

Shows the firmware block: the installed version, and the available version or the message that you have the latest one. For snapshots and release candidates it says that updates are not checked. **Check for updates** runs the light check and **Test build** runs `test-build`. **Upgrade...** opens a dialog with the numbered steps, the version to flash and an option to reinstall the current version.

The dialog keeps **Upgrade now** disabled when the extroot is not in the saved settings. It also keeps it disabled when a third-party feed has no packages for that version, until you tick **Flash without these feeds** and confirm. While an upgrade runs, a banner names the stage. After an upgrade, one line shows the result and links to the log. If packages could not be installed, it shows their number and a **Retry package installation** button.

### Packages

Lists the top-level packages of the profile and of the image: the source (official or third-party), the size with dependencies, and a switch **Include in image** or install after the flash. Third-party packages cannot be switched on. A bar shows the estimated image size against the capacity. **Show dependencies** shows the tree under each row. **Recalculate** calculates the list again.

Changes are a draft until you press **Save**, which applies them all at once. **Reset** drops the draft. This is the only place in LuCI where you choose the packages for the image.

### Hooks

Lists every hook with its source, an enabled switch that applies at once and the last result. You can edit, delete and reset a hook there, and create a new one from a template. Deleted built-in hooks are in a collapsed section with **Restore**. See [hooks](hooks.md).

### Settings

The options of the table above.

### Upgrade log

A read-only view of the log of the last upgrade and restore. Warnings are highlighted.
