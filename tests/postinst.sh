#!/bin/sh
# Tests of the postinst of luci-app-openwrt-upgrade (taken from its Makefile). POSIX sh.
# The script runs with stub pidof, kill and rm in PATH: no real process or /tmp file is touched.

# shellcheck disable=SC2016  # the stub scripts are written in single quotes
set -eu

project=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
makefile="$project/packages/luci-app-openwrt-upgrade/Makefile"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}
pass() { printf 'ok: %s\n' "$1"; }

# Body of the define block; $$ is the Makefile escape of $.
awk '/^define Package\/.*\/postinst$/ {on = 1; next} /^endef/ {on = 0} on' "$makefile" | sed 's/\$\$/$/g' > "$work/postinst"
[ -s "$work/postinst" ] || fail 'postinst block not found in Makefile'

grep -q 'kill -HUP' "$work/postinst" || fail 'postinst has no kill -HUP'
grep -q 'pidof rpcd' "$work/postinst" || fail 'postinst has no pidof rpcd'
grep -q 'IPKG_INSTROOT' "$work/postinst" || fail 'postinst has no IPKG_INSTROOT guard'
if grep -q 'init.d/rpcd' "$work/postinst"; then fail 'postinst restarts rpcd through init.d (logs everyone out)'; fi
pass 'postinst content'

bin="$work/bin"
mkdir -p "$bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/kill.log"\n' "$work" > "$bin/kill"
printf '#!/bin/sh\n:\n' > "$bin/rm"
printf '#!/bin/sh\n[ -z "${FAKE_PIDS:-}" ] || printf "%%s\\n" "$FAKE_PIDS"\n' > "$bin/pidof"
chmod +x "$bin/kill" "$bin/rm" "$bin/pidof"

# kill is a shell builtin, so the run redefines it as a function that records its arguments.
run() {
	: > "$work/kill.log"
	{
		printf 'kill() { printf "%%s\\n" "$*" >> "%s/kill.log"; }\n' "$work"
		cat "$work/postinst"
	} > "$work/run.sh"
	env PATH="$bin:$PATH" "$@" sh "$work/run.sh"
}

run FAKE_PIDS= || fail 'postinst failed without rpcd'
[ ! -s "$work/kill.log" ] || fail 'kill called without rpcd'
pass 'no rpcd: exit 0, no kill'

run FAKE_PIDS='123 456' || fail 'postinst failed with rpcd'
[ "$(cat "$work/kill.log")" = '-HUP 123
-HUP 456' ] || fail "unexpected kill calls: $(cat "$work/kill.log")"
pass 'rpcd running: kill -HUP per pid'

run FAKE_PIDS='123 456' IPKG_INSTROOT=/x || fail 'postinst failed with IPKG_INSTROOT'
[ ! -s "$work/kill.log" ] || fail 'kill called with IPKG_INSTROOT'
pass 'IPKG_INSTROOT: exit 0, no kill'

# ---------- preinst of both packages: another release is refused ----------
# apk 3 does not abort an installation when a pre-install script fails (it prints the message, unpacks
# the files and exits with 1): the refusal is the message and the exit code.
core_makefile="$project/packages/openwrt-upgrade/Makefile"
grep -q "usr/share/openwrt-upgrade/release" "$core_makefile" || fail 'the core Makefile does not install the release file'
if grep -Eq '^[[:space:]]*(EXTRA_)?DEPENDS.*base-files' "$core_makefile" "$makefile"; then fail 'the packages must not pin base packages'; fi

# Build the script the way the build does: the release substituted, the release file replaced by a test file.
# script_run <Makefile> <block: preinst|postinst> <built release> <env...>
script_run() {
	awk -v kind="$2" '$0 ~ "^define Package/.*/" kind "$" {on = 1; next} /^endef/ {on = 0} on' "$1" | sed 's/\$\$/$/g' > "$work/block"
	[ -s "$work/block" ] || fail "$2 block not found in $1"
	sed -e "s/\$(OU_RELEASE)/$3/g" -e "s#/etc/openwrt_release#$work/openwrt_release#g" "$work/block" > "$work/block.sh"
	shift 3
	rc=0
	env "$@" sh "$work/block.sh" > "$work/block.out" 2>&1 || rc=$?
}

for mk in "$core_makefile" "$makefile"; do
	name=${mk%/Makefile}
	name=${name##*/}
	grep -q '^OU_RELEASE:=' "$mk" || fail "$name: the Makefile has no OU_RELEASE"
	printf "DISTRIB_RELEASE='25.12.5'\n" > "$work/openwrt_release"
	script_run "$mk" preinst 25.12.5 X=1
	[ "$rc" = 0 ] || fail "$name: preinst refused the release it is built for: $(cat "$work/block.out")"
	[ ! -s "$work/block.out" ] || fail "$name: preinst prints something on success"
	pass "$name preinst: the built release installs"

	script_run "$mk" preinst 25.12.6 X=1
	[ "$rc" = 1 ] || fail "$name: preinst accepted another release"
	grep -q 'built for OpenWrt 25.12.6' "$work/block.out" || fail "$name: the refusal does not name the built release"
	grep -q 'runs OpenWrt 25.12.5' "$work/block.out" || fail "$name: the refusal does not name the running release"
	grep -q 'install.sh' "$work/block.out" || fail "$name: the refusal does not point to install.sh"
	[ "$(wc -l < "$work/block.out" | tr -d ' ')" = 1 ] || fail "$name: the refusal is not one line"
	pass "$name preinst: another release is refused with one line"

	script_run "$mk" preinst unset X=1
	[ "$rc" = 1 ] || fail "$name: a build without a substituted release must refuse"
	pass "$name preinst: an unsubstituted build refuses"

	script_run "$mk" preinst 25.12.6 IPKG_INSTROOT=/x
	[ "$rc" = 0 ] || fail "$name: preinst refused an image build"
	pass "$name preinst: image builds (IPKG_INSTROOT) are skipped"

	rm -f "$work/openwrt_release"
	script_run "$mk" preinst 25.12.5 X=1
	[ "$rc" = 1 ] || fail "$name: preinst accepted a router without a release file"
	grep -q 'runs OpenWrt unknown' "$work/block.out" || fail "$name: a missing release file is not said"
	pass "$name preinst: an unreadable release refuses"
done

printf 'All postinst tests passed.\n'
