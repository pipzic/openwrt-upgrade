# openwrt-upgrade

[![build](https://github.com/pipzic/openwrt-upgrade/actions/workflows/build.yml/badge.svg)](https://github.com/pipzic/openwrt-upgrade/actions/workflows/build.yml)
[![OpenWrt 25.12](https://img.shields.io/badge/OpenWrt-25.12-00a3e0)](docs/install.md#supported-releases)
[![license](https://img.shields.io/github/license/pipzic/openwrt-upgrade)](LICENSE)

**Upgrade OpenWrt even when your packages do not fit into the firmware image.**

OpenWrt can build you an image with all your packages inside. Add Docker, and on many routers that image is bigger than the flash. openwrt-upgrade flashes a small image instead and installs the big packages again after the reboot. You do not have to be there for that.

```mermaid
flowchart LR
  before[your router] --> save[save what<br>must survive] --> flash[flash a<br>small image] --> reboot[reboot] --> restore[install<br>the rest] --> after[your router,<br>new OpenWrt]
```

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/packages-dark.png">
  <img alt="The Packages page in the router's web interface. Green rows go into the image, the others are installed again afterwards" src="docs/images/packages-light.png" width="700">
</picture>

## What it does

- **It shows what goes where.** Green packages go into the image, the others come back after the reboot. You decide with a checkbox. Packages that the tool knows your router needs, such as disk drivers and LuCI, go into the image on their own, and you can [add more](docs/settings.md#your-own-required-packages).
- **You can try before you flash.** **Test build** makes the real image and tells you its size. Nothing is flashed.
- **It stops before the flash, not after it.** For example when the image is too big for the flash (on some routers it [cannot tell](docs/before-you-flash.md#size-and-memory) and only warns), when the new system would start without your external disk, or when a package feed has nothing for the new release yet.
- **It brings Docker back.** Containers that were running start again, if [their data is on an external disk](docs/before-you-flash.md#docker).
- **It works with extroot,** a router that runs from a USB disk.
- **You can add your own steps.** A small script saves something before the flash and puts it back after it.

## Install

You need official OpenWrt 25.12 with its standard package feeds, which are on by default. Run this on the router over SSH:

```sh
uclient-fetch -q -O - https://raw.githubusercontent.com/pipzic/openwrt-upgrade/main/install.sh | sh
```

The script adds this project's package feed with its key and installs the tool. It does not touch the firmware. You can also [do each step yourself](docs/install.md#install-by-hand).

## Upgrade

> [!WARNING]
> A flash erases the internal storage of the router. Saved settings stay and packages are installed again. Your own files there and Docker data there are lost. Before the first upgrade, make a backup, find out how to recover your router model if it does not start, and read [Before you flash](docs/before-you-flash.md).

In the web interface open **Services > Upgrade** and press **Test build**. Read what it says, then press **Upgrade**. Or do the same over SSH:

```sh
openwrt-upgrade check                # is there a newer OpenWrt?
openwrt-upgrade test-build 25.12.7   # build the image and check it, flash nothing
openwrt-upgrade upgrade 25.12.7      # flash
openwrt-upgrade log                  # after the reboot: what is done
```

The router restarts, twice with an external disk, and the network is gone for a few minutes. Do not switch it off. Then the packages come back one by one. If one of them cannot be installed, the router still works, and **Upgrade log** tells you which one it is.

## Read more

| Page | What you find there |
|---|---|
| [Before you flash](docs/before-you-flash.md) | What survives, external disks, Docker, routers where the size cannot be checked |
| [Settings and packages](docs/settings.md) | Every option, and how packages get into the image |
| [Commands](docs/commands.md) | All commands and exit codes |
| [Hooks](docs/hooks.md) | Your own steps before and after the flash |
| [Install, update, remove](docs/install.md) | Also by hand |
| [How it works](docs/how-it-works.md) and [development](docs/development.md) | For the curious and for contributors |

What is new: [changelog](CHANGELOG.md). Questions and bug reports are welcome in the [issues](https://github.com/pipzic/openwrt-upgrade/issues).

## License

[Apache-2.0](LICENSE), see also [NOTICE](NOTICE). OpenWrt's image server builds the image, and [`owut`](https://github.com/efahl/owut) requests it. This is an independent project, not affiliated with OpenWrt or `owut`.
