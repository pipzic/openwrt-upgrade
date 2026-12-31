#!/bin/sh
# shellcheck shell=dash
# Add the openwrt-upgrade feed and install its packages on OpenWrt.
#   install.sh [package...]
# Without arguments it installs openwrt-upgrade, and luci-app-openwrt-upgrade when
# LuCI (luci-base) is installed.
set -eu

FEED=https://pipzic.github.io/openwrt-upgrade
KEY_NAME=openwrt-upgrade.pem
# SHA-256 of keys/openwrt-upgrade.pem; the downloaded key is trusted only if it matches.
KEY_SHA256=2c5d8b123ab3ab05f7e650f02614e0a2f118380d8e50d6cf6f358e5d92f8a5dd

case "$KEY_SHA256" in
	[0-9a-f]*) [ "${#KEY_SHA256}" = 64 ] || KEY_SHA256= ;;
	*) KEY_SHA256= ;;
esac
[ -n "$KEY_SHA256" ] || {
	echo "The pinned key checksum is not set in this script; refusing to install." >&2
	exit 1
}

if [ ! -r /etc/openwrt_release ] || ! command -v apk >/dev/null 2>&1; then
	echo "This script needs OpenWrt 25.12.x with the apk package manager." >&2
	exit 1
fi
# shellcheck source=/dev/null
. /etc/openwrt_release
# The feed has one index per OpenWrt release, such as 25.12.6: the packages are built for one
# release and refuse to install on another.
[ -n "${DISTRIB_RELEASE-}" ] || {
	echo "Unsupported OpenWrt release." >&2
	exit 1
}
REPO="$FEED/$DISTRIB_RELEASE/packages.adb"

uclient-fetch -q -O /dev/null "$REPO" || {
	echo "No packages for OpenWrt $DISTRIB_RELEASE." >&2
	exit 1
}

# A private file with a name nobody can guess, removed however the script ends.
umask 077
TMP_KEY="$(mktemp /tmp/openwrt-upgrade-key.XXXXXX)"
trap 'rm -f "$TMP_KEY"' EXIT INT TERM
uclient-fetch -q -O "$TMP_KEY" "$FEED/$KEY_NAME"
echo "$KEY_SHA256  $TMP_KEY" | sha256sum -c -
umask 022
mkdir -p /etc/apk/keys /etc/apk/repositories.d
mv "$TMP_KEY" "/etc/apk/keys/$KEY_NAME"
chmod 0644 "/etc/apk/keys/$KEY_NAME"
echo "$REPO" > /etc/apk/repositories.d/openwrt-upgrade.list

# apk only warns about an index it cannot verify, so look for that in its output.
UPDATE_LOG="$(mktemp /tmp/openwrt-upgrade-update.XXXXXX)"
trap 'rm -f "$TMP_KEY" "$UPDATE_LOG"' EXIT INT TERM
apk update > "$UPDATE_LOG" 2>&1 || {
	cat "$UPDATE_LOG" >&2
	rm -f /etc/apk/repositories.d/openwrt-upgrade.list
	echo "apk update failed; removed the feed list." >&2
	exit 1
}
cat "$UPDATE_LOG"
if grep -qi 'untrusted' "$UPDATE_LOG"; then
	rm -f /etc/apk/repositories.d/openwrt-upgrade.list
	echo "An index is signed with a key that is not trusted; removed the feed list and stopping." >&2
	exit 1
fi

if [ "$#" -eq 0 ]; then
	set -- openwrt-upgrade
	if apk info -e luci-base >/dev/null 2>&1; then set -- "$@" luci-app-openwrt-upgrade; fi
fi
apk add "$@"
# A rerun (e.g. after the feed moved) also brings installed packages to the feed's version: apk add
# leaves an installed package as it is. apk upgrade with names touches only those packages, never
# the base packages around them.
installed=
for pkg in "$@"; do
	if apk info -e "$pkg" >/dev/null 2>&1; then installed="$installed $pkg"; fi
done
# shellcheck disable=SC2086  # package names never contain spaces
[ -z "$installed" ] || apk upgrade $installed
