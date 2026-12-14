#!/bin/sh
# Local installer of the package layout (used by the tests; copies files into a root).
# It copies the files of the package and starts the service. It never flashes anything.

set -eu

project=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
ROOT=${OU_ROOT:-}
files="$project/packages/openwrt-upgrade/files"

[ -d "$files" ] || { echo 'The package files are missing.' >&2; exit 1; }
mkdir -p "$ROOT/etc/config"
# A configuration edited by the user stays, as a package upgrade keeps it.
config="$ROOT/etc/config/openwrt-upgrade"
saved=
if [ -f "$config" ]; then
	saved=$(mktemp)
	cp "$config" "$saved"
fi
cp -R "$files/." "$ROOT/"
if [ -n "$saved" ]; then
	cat "$saved" > "$config"
	rm -f "$saved"
fi
if [ -z "$ROOT" ]; then
	/etc/init.d/openwrt-upgrade enable
	/etc/init.d/openwrt-upgrade restart
fi
printf 'Installed. Firmware has not been changed.\n'
