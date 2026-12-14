#!/bin/sh
# shellcheck shell=dash
# One test case, run inside a fresh, disposable OpenWrt rootfs container.
#   test-in-rootfs.sh <case> <release>
#
# The container is not a booted router: there is no procd, ubus, or LuCI daemon.
# The feed is installed without running package scripts.
set -eu

test_case="$1"
release="$2"
SERIES="${release%.*}"
FEED="/feed/$SERIES"
LIST=/etc/apk/repositories.d/openwrt-upgrade.list
KEY=/etc/apk/keys/openwrt-upgrade.pem

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# Prepare what a boot would have created.
prepare() {
	mkdir -p /var/lock /var/run /var/log /tmp/.uci
}

use_feed() {
	echo "$1/packages.adb" > "$LIST"
}

trust_feed() {
	cp /feed/openwrt-upgrade.pem /etc/apk/keys/
}

case_install() {
	prepare
	trust_feed
	use_feed "$FEED"
	apk update
	apk add --no-scripts openwrt-upgrade luci-app-openwrt-upgrade

	for f in /usr/sbin/openwrt-upgrade /etc/init.d/openwrt-upgrade /etc/config/openwrt-upgrade \
		/usr/libexec/openwrt-upgrade/detect /usr/libexec/openwrt-upgrade/firstboot \
		/usr/libexec/openwrt-upgrade/extroot-stage /usr/share/openwrt-upgrade/hooks.d/10-extroot \
		/usr/share/openwrt-upgrade/hooks.d/20-feeds /usr/share/openwrt-upgrade/hooks.d/50-docker \
		/usr/libexec/rpcd/openwrt-upgrade /www/luci-static/resources/view/openwrt-upgrade/status.js \
		/www/luci-static/resources/view/openwrt-upgrade/hooks.js; do
		[ -f "$f" ] || fail "missing file: $f"
	done
	[ -x /usr/sbin/openwrt-upgrade ] || fail "the command is not executable"
	[ -s /usr/lib/lua/luci/i18n/openwrt-upgrade.ru.lmo ] || fail "the translation is missing"

	openwrt-upgrade status || fail "openwrt-upgrade status failed"
	/usr/libexec/rpcd/openwrt-upgrade list | jsonfilter -e '@.status' >/dev/null || fail "rpcd list is not valid JSON"
	for f in /usr/share/luci/menu.d/luci-app-openwrt-upgrade.json /usr/share/rpcd/acl.d/luci-app-openwrt-upgrade.json; do
		jsonfilter -i "$f" -e '@' >/dev/null || fail "invalid JSON: $f"
	done

	# This feed and its key must survive a flash.
	for entry in "$LIST" "$KEY"; do
		grep -qx "$entry" /lib/upgrade/keep.d/openwrt-upgrade || fail "keep.d does not list $entry"
	done
	if command -v sysupgrade >/dev/null 2>&1; then
		kept="$(sysupgrade -l 2>/dev/null)" || kept=
		for entry in "$LIST" "$KEY" /etc/config/openwrt-upgrade; do
			echo "$kept" | grep -qx "$entry" || fail "sysupgrade -l does not list $entry"
		done
	else
		echo "note: sysupgrade is not in this rootfs; only keep.d was checked"
	fi

	apk list -I openwrt-upgrade | grep -q '^openwrt-upgrade-' || fail "apk lost the installed package"
}

case_wrong_key() {
	prepare
	# The feed key stays out: only OpenWrt's own keys are trusted, so the signed index is untrusted.
	#!NOTE: the rootfs apk has no --sign-key, so a second index cannot be signed in the container.
	use_feed "$FEED"
	apk update || true
	if apk add --no-scripts openwrt-upgrade; then
		fail "installed from an index signed by an untrusted key"
	fi
	# Prove the failure came from trust, not from an unreadable index.
	apk --allow-untrusted list openwrt-upgrade | grep -q '^openwrt-upgrade-' \
		|| fail "the index was not readable, so the check proved nothing"
}

case_tampered() {
	prepare
	trust_feed
	mkdir -p /tmp/feed
	cp "$FEED"/* /tmp/feed/
	for package in /tmp/feed/openwrt-upgrade-*.apk; do
		printf 'tampered' >> "$package"
	done
	use_feed /tmp/feed
	apk update
	apk list openwrt-upgrade | grep -q '^openwrt-upgrade-' \
		|| fail "the index was not readable, so the check proved nothing"
	if apk add --no-cache --no-scripts openwrt-upgrade; then
		fail "installed a modified package"
	fi
	if apk list -I openwrt-upgrade | grep -q '^openwrt-upgrade-'; then
		fail "a modified package is recorded as installed"
	fi
}

case "$test_case" in
	install)   case_install ;;
	wrong-key) case_wrong_key ;;
	tampered)  case_tampered ;;
	*)         fail "unknown test case: $test_case" ;;
esac
echo "PASS: $test_case on $release"
