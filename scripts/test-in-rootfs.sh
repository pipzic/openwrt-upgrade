#!/bin/sh
# shellcheck shell=dash
# One test case, run inside a fresh, disposable OpenWrt rootfs container.
#   test-in-rootfs.sh <case> <release> [<feed release>]
# <release> is the release of the rootfs; the feed is the one of <feed release> (default: the same).
#
# The container is not a booted router: there is no procd, ubus, or LuCI daemon.
set -eu

test_case="$1"
release="$2"
FEED="/feed/${3:-$release}"
LIST=/etc/apk/repositories.d/openwrt-upgrade.list
KEY=/etc/apk/keys/openwrt-upgrade.pem

fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# OpenWrt's download server drops a transfer now and then; that says nothing about the packages.
retry() {
	tries=1
	until "$@"; do
		[ "$tries" -lt 5 ] || return 1
		tries=$((tries + 1))
		echo "failed, trying again ($tries): $*"
		sleep 5
	done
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
	retry apk update
	# With the package scripts: the preinst guard must let the release it is built for through.
	apk add openwrt-upgrade luci-app-openwrt-upgrade

	for f in /usr/sbin/openwrt-upgrade /etc/init.d/openwrt-upgrade /etc/config/openwrt-upgrade \
		/usr/libexec/openwrt-upgrade/detect /usr/libexec/openwrt-upgrade/firstboot \
		/usr/libexec/openwrt-upgrade/profile-key /usr/libexec/openwrt-upgrade/rewrite-release /usr/share/openwrt-upgrade/release \
		/usr/libexec/openwrt-upgrade/extroot-stage /usr/libexec/openwrt-upgrade/extroot-lib /usr/share/openwrt-upgrade/hooks.d/10-extroot \
		/usr/share/openwrt-upgrade/hooks.d/20-feeds /usr/share/openwrt-upgrade/hooks.d/50-docker \
		/usr/libexec/rpcd/openwrt-upgrade /www/luci-static/resources/view/openwrt-upgrade/status.js \
		/www/luci-static/resources/view/openwrt-upgrade/hooks.js; do
		[ -f "$f" ] || fail "missing file: $f"
	done
	[ -x /usr/sbin/openwrt-upgrade ] || fail "the command is not executable"
	[ -s /usr/lib/lua/luci/i18n/openwrt-upgrade.ru.lmo ] || fail "the translation is missing"

	openwrt-upgrade status > /tmp/status.out || fail "openwrt-upgrade status failed"
	# The package reports the release it was built for, and it is the release of this rootfs.
	grep -qx "built_for=$release" /tmp/status.out || fail "status does not say built_for=$release: $(grep built_for /tmp/status.out)"
	grep -qx "release=$release" /tmp/status.out || fail "status does not say release=$release: $(grep '^release=' /tmp/status.out)"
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

	# The stock owut of this release: the capability detection must agree with what owut really accepts.
	# Without a ubus daemon "owut dump" fails after it has read its options, so the only message that
	# means "unknown option" is the parser's own.
	apk add owut || fail "owut is not installable from the official repositories of $release"
	if owut dump --repositories-mode disable 2>&1 | grep -q "not a valid command or option"; then expected=no; else expected=yes; fi
	found=$(OU_SOURCE_ONLY=1 sh -c '. /usr/sbin/openwrt-upgrade; if owut_has_repositories_mode; then echo yes; else echo no; fi')
	[ "$found" = "$expected" ] || fail "owut $(apk list -I owut | cut -d' ' -f1) accepts --repositories-mode: $expected, the detection says: $found"
	echo "owut $(apk list -I owut | cut -d' ' -f1): --repositories-mode supported: $found"
}

# The packages of another release are refused: apk exits with an error and prints the message of the
# pre-install script, which names both releases. #!NOTE: apk 3 does not abort the installation when a
# pre-install script fails: the files are installed anyway and the package is listed. So the test checks
# the refusal: the exit code and the message of both packages.
# The feed is the one of that other release; the rootfs is $release.
case_refuse() {
	prepare
	trust_feed
	use_feed "$FEED"
	retry apk update
	if apk add openwrt-upgrade > /tmp/refuse.out 2>&1; then fail "the package of another release installed without an error"; fi
	grep -q "built for OpenWrt ${3:?feed release needed}, but this router runs OpenWrt $release" /tmp/refuse.out \
		|| fail "the refusal does not name both releases: $(cat /tmp/refuse.out)"
	if apk add luci-app-openwrt-upgrade > /tmp/refuse-luci.out 2>&1; then fail "the LuCI app of another release installed without an error"; fi
	grep -q "built for OpenWrt $3, but this router runs OpenWrt $release" /tmp/refuse-luci.out \
		|| fail "the LuCI refusal does not name both releases: $(cat /tmp/refuse-luci.out)"
	# apk installs the files anyway, but the service must stay off.
	[ ! -e /etc/rc.d/S98openwrt-upgrade ] || fail "the refused package enabled its service"
}

case_wrong_key() {
	prepare
	# The feed key stays out: only OpenWrt's own keys are trusted, so the signed index is untrusted.
	#!NOTE: the rootfs apk has no --sign-key, so a second index cannot be signed in the container.
	use_feed "$FEED"
	apk update || true
	if apk add openwrt-upgrade; then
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
	retry apk update
	apk list openwrt-upgrade | grep -q '^openwrt-upgrade-' \
		|| fail "the index was not readable, so the check proved nothing"
	if apk add --no-cache openwrt-upgrade; then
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
	refuse)    case_refuse "$@" ;;
	*)         fail "unknown test case: $test_case" ;;
esac
echo "PASS: $test_case on $release"
