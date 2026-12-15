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

printf 'All postinst tests passed.\n'
