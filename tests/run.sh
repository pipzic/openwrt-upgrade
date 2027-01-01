#!/bin/sh
# Test suite for openwrt-upgrade. POSIX sh; run it with sh or dash (scripts/check.sh runs both).
# Everything happens in a temporary root with mocks for uci, apk, owut, docker, block and mount.
# TEST_SH names the shell that runs the package scripts (they call "sh"; a shim on PATH maps it).

# shellcheck disable=SC1090,SC1091,SC2016,SC2034,SC2086,SC2115  # sourcing the tool, mock scripts in quotes, $ROOT-relative globs
set -eu

project=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
files="$project/packages/openwrt-upgrade/files"
core_rel=usr/sbin/openwrt-upgrade
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT HUP INT TERM

root="$test_dir/root"
bin="$test_dir/bin"
sleepfail="$test_dir/bin-sleepfail"
MOCK_DIR="$test_dir/mock"
MOCK_DISK="$test_dir/disk"
MOCK_DISK_OUT="$test_dir/disk-out"
out="$test_dir/out"
err="$test_dir/err"
mkdir -p "$bin" "$sleepfail" "$MOCK_DIR"
core="$root/$core_rel"
rc=0

# ---------- mocks ----------

shell_path=$(command -v "${TEST_SH:-sh}")
printf '#!/bin/sh\nexec "%s" "$@"\n' "$shell_path" > "$bin/sh"

cat > "$bin/uci" <<'EOF'
#!/bin/sh
d=$MOCK_DIR
db=$d/uci.db
printf 'uci %s\n' "$*" >> "$d/uci.calls"
alt=
while :; do
	case ${1-} in
		-q) shift ;;
		-c) alt=1; shift 2 ;;
		*) break ;;
	esac
done
cmd=${1-}
[ $# -eq 0 ] || shift
touch "$db"
current() { awk -v k="$1" 'index($0, k "=") == 1 { v = substr($0, length(k) + 2); f = 1 } END { if (!f) exit 1; print v }' "$db"; }
case $cmd in
	get) current "$1"; exit $? ;;
	show) cat "$d/$1.show" 2> /dev/null ;;
	set) [ -z "$alt" ] || exit 0; printf '%s=%s\n' "${1%%=*}" "${1#*=}" >> "$db" ;;
	add_list)
		key=${1%%=*}
		cur=$(current "$key" || :)
		printf '%s=%s\n' "$key" "${cur:+$cur }${1#*=}" >> "$db"
		;;
	del_list)
		key=${1%%=*}
		cur=$(current "$key" || :)
		new=$(printf '%s' "$cur" | tr ' ' '\n' | grep -vx "${1#*=}" | tr '\n' ' ' | sed 's/ $//')
		printf '%s=%s\n' "$key" "$new" >> "$db"
		;;
esac
exit 0
EOF

cat > "$bin/apk" <<'EOF'
#!/bin/sh
d=$MOCK_DIR
printf 'apk %s\n' "$*" >> "$d/apk.calls"
case ${1-} in
	update)
		[ ! -f "$d/apk.update-out" ] || cat "$d/apk.update-out"
		exit "$(cat "$d/apk.update-rc" 2> /dev/null || echo 0)"
		;;
	info)
		case $2 in
			-e) grep -qx -- "$3" "$d/apk.installed" 2> /dev/null; exit $? ;;
			--who-owns)
				if grep -qx -- "${3##*/}" "$d/apk.owned-keys" 2> /dev/null; then
					echo "$3 is owned by some-package-1.0"
				else
					echo "ERROR: $3: Could not find owner package" >&2
					exit 1
				fi
				;;
		esac
		;;
	add)
		if [ "$2" = --force-reinstall ]; then shift; printf '%s\n' "$@" >> "$d/apk.reinstalled"; exit 0; fi
		if [ "$2" = --simulate ]; then
			echo "(1/1) Installing $3 (1.0-r1)"
			if grep -qx -- "$3" "$d/apk.upgrading" 2> /dev/null; then echo '(2/2) Upgrading libbase (1.0-r1 -> 1.1-r1)'; fi
			exit 0
		fi
		if grep -qx -- "$2" "$d/apk.fail-add" 2> /dev/null; then echo "ERROR: unable to select packages: $2" >&2; exit 1; fi
		printf '%s\n' "$2" >> "$d/apk.installed"
		;;
	policy) cat "$d/apk.policy.$2" 2> /dev/null ;;
	query) cat "$d/apk.query.$4" 2> /dev/null ;;
esac
exit 0
EOF

# jsonfilter mock: the expressions used by the tool are valid jq filters once the leading @ is dropped
# and "[*]" is written "[]". It reads a string (-s) or a file (-i).
cat > "$bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "$3" = -e ] || exit 2
expr=$(printf '%s' "${4#@}" | sed 's/\[\*\]/[]/g')
# The filter that picks a profile by its supported_devices.
case $expr in
	'['*) expr=".$expr" ;;
	'.profiles[@.supported_devices[]="'*'"].image_prefix')
		want=${expr#'.profiles[@.supported_devices[]="'}
		want=${want%'"].image_prefix'}
		expr=".profiles[] | select(.supported_devices[]? == \"$want\") | .image_prefix"
		;;
esac
case $1 in
	-s) printf '%s\n' "$2" | jq -er "$expr" ;;
	-i) jq -er "$expr" "$2" ;;
	*) exit 2 ;;
esac
EOF

# ubus and wget answer only when the test provides the data: no network in the tests.
cat > "$bin/ubus" <<'EOF'
#!/bin/sh
[ "$*" = 'call system board' ] && [ -f "$MOCK_DIR/ubus.board" ] || exit 1
cat "$MOCK_DIR/ubus.board"
EOF

cat > "$bin/wget" <<'EOF'
#!/bin/sh
d=$MOCK_DIR
while [ $# -gt 0 ]; do
	case $1 in
		-O) out=$2; shift ;;
		-T) shift ;;
		-q) ;;
		*) url=$1 ;;
	esac
	shift
done
printf '%s\n' "$url" >> "$d/wget.log"
# A manifest answers from wget.manifests/<file name> only (the directory of the test), else it is missing.
case $url in
	*.manifest)
		[ -f "$d/wget.manifests/${url##*/}" ] || exit 1
		cp "$d/wget.manifests/${url##*/}" "$out"
		exit 0
		;;
esac
# URLs listed in wget.ok answer with an empty file (a feed index that exists).
if grep -qxF -- "$url" "$d/wget.ok" 2> /dev/null; then : > "$out"; exit 0; fi
[ -f "$d/wget.body" ] || exit 1
cp "$d/wget.body" "$out"
EOF

# owut mock: with the file mock/owut.old it behaves like the owut of OpenWrt 25.12.0 to 25.12.5,
# whose usage text has no --repositories-mode and which rejects the option.
cat > "$bin/owut" <<'EOF'
#!/bin/sh
d=$MOCK_DIR
if [ "${1-}" = --help ]; then
	if [ -f "$d/owut.old" ]; then
		echo 'Usage: owut COMMAND [-V VERSION_TO] [-R REV_CODE] [-v] [-q] [-k] [--force]'
	else
		echo 'Usage: owut COMMAND [--repositories-mode MODE] [-V VERSION_TO] [-v]'
	fi
	exit 0
fi
printf '%s\n' "$*" >> "$d/owut.log"
# With the file owut.asu the mock sends the repositories it can see to an image server that, like
# ASU, refuses every non-official one (check and download only), unless --repositories-mode disable
# is given. What it sees is the bind-mounted source when a bind mount is active.
if [ -f "$d/owut.asu" ] && { [ "$1" = check ] || [ "$1" = download ]; }; then
	case " $* " in
		*' --repositories-mode disable '*) ;;
		*)
			dir=$OU_ROOT/etc/apk/repositories.d
			[ ! -f "$d/bind.active" ] || dir=$(cut -d' ' -f1 "$d/bind.active")
			echo "$1 saw: $(ls "$dir" | tr '\n' ' ')" >> "$d/owut.seen"
			for f in "$dir"/*.list; do
				[ "$(basename "$f")" != distfeeds.list ] || continue
				url=$(grep '^http' "$f" | head -n 1) || url=
				[ -n "$url" ] || continue
				echo "ERROR: build failed: 400 Repository not allowed: $url" >&2
				exit 1
			done
			;;
	esac
fi
if [ -f "$d/owut.term" ] && [ "$1" = check ]; then
	kill -TERM "$(cat "$OU_ROOT/var/run/openwrt-upgrade.lock/pid")"
	exit 1
fi
if [ -f "$d/owut.old" ]; then
	for arg in "$@"; do
		if [ "$arg" = --repositories-mode ]; then
			echo "ERROR: '--repositories-mode' is not a valid command or option" >&2
			exit 1
		fi
	done
fi
case $1 in
	download)
		if [ -f "$d/owut.download-err" ]; then
			# A failed build may leave a partial image behind; the tool must remove it.
			while [ $# -gt 0 ]; do
				if [ "$1" = --image ]; then printf 'partial\n' > "$2"; fi
				shift
			done
			cat "$d/owut.download-err"
			exit 1
		fi
		while [ $# -gt 0 ]; do
			if [ "$1" = --image ]; then
				if [ -f "$d/owut.image-size" ]; then
					dd if=/dev/null of="$2" bs=1 seek="$(cat "$d/owut.image-size")" 2> /dev/null
				else
					printf 'image\n' > "$2"
				fi
				# Like the real owut: side files next to the image.
				printf '{}\n' > "${2%.*}-manifest.json"
				printf 'sum\n' > "${2%.*}.sha256sums"
			fi
			shift
		done
		;;
	dump)
		cat "$d/owut.dump" 2> /dev/null
		cat "$d/owut.dump-err" >&2 2> /dev/null || :
		exit "$(cat "$d/owut.dump-rc" 2> /dev/null || echo 0)"
		;;
	install) exit "$(cat "$d/owut.install-rc" 2> /dev/null || echo 0)" ;;
esac
exit 0
EOF

cat > "$bin/docker" <<'EOF'
#!/bin/sh
d=$MOCK_DIR
case $1 in
	info) [ ! -f "$d/docker-down" ]; exit $? ;;
	ps) printf 'app1\n' ;;
	start) : > "$d/container-started" ;;
	network)
		case $2 in
			ls) if [ -f "$d/macvlan" ]; then echo lan-vlan; fi ;;
			connect) [ "$3" = --ip ] && [ "$4" = 192.0.2.7 ] && : > "$d/network-connected" ;;
		esac
		;;
	inspect)
		case $3 in
			*IPAMConfig*) echo 'testnet 192.0.2.7' ;;
			*NetworkSettings.Networks*) if [ -f "$d/network-connected" ]; then echo 'testnet 192.0.2.7'; fi ;;
			*) if [ -f "$d/container-started" ]; then echo 'running healthy'; else echo 'exited none'; fi ;;
		esac
		;;
esac
exit 0
EOF

cat > "$bin/block" <<'EOF'
#!/bin/sh
cat "$MOCK_DIR/block.info" 2> /dev/null
exit 0
EOF

# "mount -o bind <src> <dst>" is the feed-list hiding of the tool: the mock records it in
# bind.active (src and dst), in the mounts file of the test root and in mount.log; with the file
# bind.fail it fails. The disk mounts below copy MOCK_DISK.
cat > "$bin/mount" <<'EOF'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$MOCK_DIR/mount.log"
if [ "$1" = -o ] && [ "$2" = bind ]; then
	[ ! -f "$MOCK_DIR/bind.fail" ] || exit 1
	printf '%s %s\n' "$3" "$4" > "$MOCK_DIR/bind.active"
	printf '%s %s none rw,bind 0 0\n' "$3" "$4" >> "$OU_ROOT/proc/mounts"
	exit 0
fi
cp -R "$MOCK_DISK/." "$2/"
EOF

cat > "$bin/umount" <<'EOF'
#!/bin/sh
printf 'umount %s\n' "$*" >> "$MOCK_DIR/mount.log"
# A bind mount: it goes away unless the file bind.stuck says it is busy (even for -l).
if [ -f "$MOCK_DIR/bind.active" ]; then
	for a in "$@"; do last=$a; done
	if [ "$last" = "$(cut -d' ' -f2 "$MOCK_DIR/bind.active")" ]; then
		[ ! -f "$MOCK_DIR/bind.stuck" ] || exit 1
		rm -f "$MOCK_DIR/bind.active"
		grep -vF " $last none rw,bind" "$OU_ROOT/proc/mounts" > "$OU_ROOT/proc/mounts.new" || :
		mv "$OU_ROOT/proc/mounts.new" "$OU_ROOT/proc/mounts"
		exit 0
	fi
fi
rm -rf "$MOCK_DISK_OUT"
mkdir -p "$MOCK_DISK_OUT"
cp -R "$1/." "$MOCK_DISK_OUT/"
rm -rf "${1:?}"/* "${1:?}"/.[!.]*
exit 0
EOF

cat > "$bin/logger" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_DIR/logger.log"
exit 0
EOF

cat > "$bin/reboot" <<'EOF'
#!/bin/sh
: > "$MOCK_DIR/rebooted"
EOF

cat > "$sleepfail/sleep" <<'EOF'
#!/bin/sh
exit 1
EOF
chmod 755 "$bin"/* "$sleepfail"/*

PATH="$bin:$PATH"
OU_ROOT=$root
OU_IMAGE="$test_dir/firmware.bin"
export PATH OU_ROOT OU_IMAGE MOCK_DIR MOCK_DISK MOCK_DISK_OUT

# ---------- helpers ----------

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	if [ -n "${TEST_DEBUG-}" ]; then cat "$MOCK_DIR/apk.calls" "$root/etc/openwrt-upgrade/upgrade.log" "$err" >&2 2>/dev/null; find "$MOCK_DISK_OUT" "$MOCK_DISK" >&2 2>/dev/null; cat "$MOCK_DIR/mount.log" >&2 2>/dev/null; fi
	exit 1
}
pass() { printf 'ok - %s\n' "$*"; }
eq() { [ "$1" = "$2" ] || fail "$3: expected [$2], got [$1]"; }
has() { grep -qF -- "$2" "$1" 2> /dev/null || fail "$3: [$2] not found in $1"; }
hasnt() { if grep -qF -- "$2" "$1" 2> /dev/null; then fail "$3: [$2] found in $1"; fi; }
has_line() { grep -qxF -- "$2" "$1" 2> /dev/null || fail "$3: line [$2] not found in $1"; }
no_line() { if grep -qxF -- "$2" "$1" 2> /dev/null; then fail "$3: line [$2] found in $1"; fi; }
want_rc() { eq "$rc" "$1" "$2 (exit code)"; }

# ou <args>: runs the tool; sets rc, writes $out and $err.
ou() { rc=0; sh "$core" "$@" > "$out" 2> "$err" || rc=$?; [ -z "${TEST_DEBUG-}" ] || { cat "$out" "$err"; }; }

# core_run <function> [args]: calls a function of the tool in a subshell.
core_run() { ( OU_SOURCE_ONLY=1; . "$core"; "$@" ); }

cfg() { printf '%s\n' "$root/etc/openwrt-upgrade/$1"; }

uci_db() { printf '%s=%s\n' "$1" "$2" >> "$MOCK_DIR/uci.db"; }

new_root() {
	rm -rf "$root" "$MOCK_DIR" "$MOCK_DISK" "$MOCK_DISK_OUT" "$OU_IMAGE" "${OU_IMAGE%.*}-manifest.json" "${OU_IMAGE%.*}.sha256sums"
	mkdir -p "$root" "$MOCK_DIR"
	cp -R "$files/." "$root/"
	mkdir -p "$root/etc/apk/repositories.d" "$root/etc/apk/keys" "$root/overlay/upper" "$root/proc" "$root/var/run"
	: > "$root/proc/mounts"
	# A default manifest without extras: a result from the /rom fallback is not cached, and the
	# cache tests need a cacheable one. The tests of the fallback remove it.
	mkdir -p "$MOCK_DIR/wget.manifests"
	printf 'base-files - 1\nlibc - 1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
	printf 'MemTotal:         496716 kB\nMemAvailable:     292456 kB\n' > "$root/proc/meminfo"
	: > "$MOCK_DIR/uci.db"
	: > "$MOCK_DIR/apk.installed"
	printf 'base-files\n' > "$MOCK_DIR/apk.installed"
	printf "DISTRIB_RELEASE='25.12.5'\n" > "$root/etc/openwrt_release"
	cat > "$root/etc/apk/repositories.d/distfeeds.list" <<'LIST'
https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb
https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/packages/packages.adb
LIST
	printf 'block-mount\ndocker\nhtop\nkernel=6.12.74-r1\nlibc=1.2.5-r5\n' > "$root/etc/apk/world"
	printf 'phase\n' > /dev/null
}

# profile_ready: a profile and a world snapshot, as after the first run.
profile_ready() {
	printf 'docker\nhtop\n' > "$(cfg packages)"
	printf 'block-mount\ndocker\nhtop\nkernel\nlibc\n' | sed '/^kernel$/d;/^libc$/d' > "$(cfg world)"
	printf 'idle\n' > "$(cfg phase)"
}

# mkhook <dir> <file name> <script body>
mkhook() {
	mkdir -p "$1"
	printf '#!/bin/sh\n%s\n' "$3" > "$1/$2"
}

user_hooks="etc/openwrt-upgrade/hooks.d"
builtin_hooks="usr/share/openwrt-upgrade/hooks.d"

dead_pid() {
	sh -c 'exit 0' &
	_pid=$!
	wait "$_pid"
	printf '%s\n' "$_pid"
}

# ---------- install ----------

iroot="$test_dir/iroot"
rm -rf "$iroot"
mkdir -p "$iroot/etc/openwrt-upgrade" "$iroot/etc/apk"
printf 'block-mount\n' > "$iroot/etc/apk/world"
printf 'htop\n' > "$iroot/etc/openwrt-upgrade/packages"
OU_ROOT="$iroot" sh "$project/scripts/install-local.sh" > "$out" 2>&1 || fail "install-local.sh: $(cat "$out")"
for f in usr/sbin/openwrt-upgrade etc/init.d/openwrt-upgrade usr/libexec/openwrt-upgrade/detect usr/libexec/openwrt-upgrade/extroot-stage \
	usr/libexec/openwrt-upgrade/extroot-lib usr/libexec/openwrt-upgrade/firstboot usr/libexec/openwrt-upgrade/profile-key usr/libexec/openwrt-upgrade/rewrite-release usr/share/openwrt-upgrade/hooks.d/10-extroot usr/share/openwrt-upgrade/hooks.d/20-feeds \
	usr/share/openwrt-upgrade/hooks.d/50-docker lib/upgrade/keep.d/openwrt-upgrade etc/config/openwrt-upgrade; do
	[ -f "$iroot/$f" ] || fail "install: $f is missing"
done
eq "$(cat "$iroot/etc/openwrt-upgrade/packages")" htop 'profile survives the install'
for entry in /usr/sbin/openwrt-upgrade /usr/libexec/openwrt-upgrade/ /usr/share/openwrt-upgrade/ /etc/init.d/openwrt-upgrade \
	/etc/rc.d/S98openwrt-upgrade /etc/openwrt-upgrade/ /etc/config/openwrt-upgrade /lib/upgrade/keep.d/openwrt-upgrade \
	/etc/apk/repositories.d/openwrt-upgrade.list /etc/apk/keys/openwrt-upgrade.pem; do
	has_line "$iroot/lib/upgrade/keep.d/openwrt-upgrade" "$entry" 'keep.d'
done
printf "option autosave '0'\n" >> "$iroot/etc/config/openwrt-upgrade"
OU_ROOT="$iroot" sh "$project/scripts/install-local.sh" > "$out" 2>&1 || fail 'second install'
has "$iroot/etc/config/openwrt-upgrade" "option autosave '0'" 'edited config is kept'
pass 'install'

# ---------- feed installer ----------

# The checksum pinned in install.sh and in docs/install.md must be the one of the published public key.
key_sum=$(sha256sum "$project/keys/openwrt-upgrade.pem" 2> /dev/null || shasum -a 256 "$project/keys/openwrt-upgrade.pem")
key_sum=${key_sum%% *}
has "$project/install.sh" "KEY_SHA256=$key_sum" 'install.sh pins the checksum of keys/openwrt-upgrade.pem'
has "$project/docs/install.md" "KEY_SHA256=$key_sum" 'docs/install.md pins the checksum of keys/openwrt-upgrade.pem'
# The versions file feeds the build; both packages must carry its version.
. "$project/versions.env"
for mk in "$project"/packages/*/Makefile; do
	has "$mk" "PKG_VERSION:=$PACKAGE_VERSION" "Makefile version matches versions.env: ${mk##*/packages/}"
	has "$mk" "PKG_RELEASE:=$PACKAGE_RELEASE" "Makefile release matches versions.env: ${mk##*/packages/}"
done
case " $RELEASES " in *" $SDK_RELEASE "*) ;; *) fail 'SDK_RELEASE is not one of RELEASES' ;; esac
for release in $RELEASES; do
	case ${release#25.12.} in '' | *[!0-9]*) fail "RELEASES has a strange release: $release" ;; esac
	case $release in 25.12.*) ;; *) fail "RELEASES has a strange release: $release" ;; esac
done
# The docs do not list the releases (a bot adds them): docs/install.md points at versions.env.
has "$project/docs/install.md" 'RELEASES` of [`versions.env`](../versions.env)' 'docs/install.md points at versions.env for the supported releases'
has "$project/install.sh" 'REPO="$FEED/$DISTRIB_RELEASE/packages.adb"' 'install.sh uses the feed of the exact release'
pass 'feed installer and versions'

# ---------- profile: init, save, add, remove ----------

new_root
printf '#!/bin/sh\nprintf "docker\\nhtop\\n"\n' > "$root/usr/libexec/openwrt-upgrade/detect"
ou status
want_rc 0 status
has "$out" 'phase=idle' status
ou init
want_rc 0 init
eq "$(cat "$(cfg packages)")" "$(printf 'docker\nhtop')" 'init profile'
eq "$(cat "$(cfg world)")" "$(printf 'block-mount\ndocker\nhtop\nkernel\nlibc')" 'init world is stripped of versions'
ou save
want_rc 0 'save unchanged'
inode_packages=$(ls -i "$(cfg packages)")
inode_world=$(ls -i "$(cfg world)")
ou save
eq "$(ls -i "$(cfg packages)")" "$inode_packages" 'unchanged save does not rewrite the profile'
eq "$(ls -i "$(cfg world)")" "$inode_world" 'unchanged save does not rewrite the world snapshot'
printf 'block-mount\ndocker\nkernel=6.12.80-r1\nlibc=1.2.5-r6\nnew-package\n' > "$root/etc/apk/world"
ou save
want_rc 0 'save changed'
has_line "$(cfg packages)" new-package 'new package is added'
no_line "$(cfg packages)" htop 'removed package leaves the profile'
no_line "$(cfg packages)" kernel 'pins are not stored'
profile_before=$(cat "$(cfg packages)")
: > "$root/etc/apk/world"
ou save
want_rc 1 'empty world is refused'
eq "$(cat "$(cfg packages)")" "$profile_before" 'profile unchanged after the refusal'
printf 'block-mount\n' > "$root/etc/apk/world"
ou add 'bad name'
want_rc 2 'add with a bad name'
ou add '-rf'
want_rc 2 'add with a leading dash'
ou add htop
want_rc 0 add
has_line "$(cfg packages)" htop add
ou remove htop
want_rc 0 remove
no_line "$(cfg packages)" htop remove
ou remove 'x;y'
want_rc 2 'remove with a bad name'
printf 'prepared\n' > "$(cfg phase)"
ou save
want_rc 4 'save during an upgrade'
# stale lock is taken over, a live one blocks
printf 'idle\n' > "$(cfg phase)"
mkdir -p "$root/var/run/openwrt-upgrade.lock"
dead_pid > "$root/var/run/openwrt-upgrade.lock/pid"
ou save
want_rc 0 'stale lock is taken over'
mkdir -p "$root/var/run/openwrt-upgrade.lock"
printf '%s\n' "$$" > "$root/var/run/openwrt-upgrade.lock/pid"
ou save
want_rc 75 'live lock blocks'
rm -rf "$root/var/run/openwrt-upgrade.lock"
pass 'profile commands'

# ---------- image dispositions ----------

new_root
profile_ready
cat > "$MOCK_DIR/apk.policy.curl" <<'EOF'
curl policy:
  8.5.0-r1:
    lib/apk/db/installed
    https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb
EOF
cat > "$MOCK_DIR/apk.policy.privpkg" <<'EOF'
privpkg policy:
  1.0-r1:
    https://feeds.example.org/releases/25.12.6/packages.adb
EOF
ou image add curl
want_rc 0 'image add official'
has "$MOCK_DIR/uci.db" 'openwrt-upgrade.main.image_package=curl' 'image add stores the package'
ou image add curl
want_rc 0 'image add twice'
eq "$(grep -c add_list "$MOCK_DIR/uci.calls")" 1 'image add twice stores once'
ou image add privpkg
want_rc 2 'image add third-party'
has "$err" not_official 'third-party refusal reason'
ou image add unknownpkg
want_rc 2 'image add unknown package'
ou image add 'bad name'
want_rc 2 'image add with a bad name'
ou analyze
want_rc 0 analyze
has "$out" "$(printf 'P\tcurl\tbaked\tunknown\tno\tofficial\t0\tunknown')" 'analyze: a baked package outside the profile and its source'
has "$out" "$(printf 'P\thtop\trestore\tunknown\tyes\tthird-party\t0\tunknown')" 'analyze: a package no official feed offers'
has "$out" "$(printf 'P\tdocker\trestore')" 'analyze shows the restored package'
ou image remove curl
want_rc 0 'image remove'
ou analyze --refresh
hasnt "$out" curl 'removed image package is gone'
ou hooks
has "$out" "$(printf 'docker\tbuiltin\tenabled')" 'hooks list'
uci_db openwrt-upgrade.main.disabled_hook docker
ou hooks
has "$out" "$(printf 'docker\tbuiltin\tdisabled')" 'disabled hook is listed as disabled'
pass 'image dispositions'

# ---------- package graph ----------

# graph_setup: an installed database with dependencies, provides and a metapackage.
graph_setup() {
	new_root
	profile_ready
	printf 'docker\ndocker-compose\nhtop\nlibelf\nluci\n' > "$(cfg packages)"
	mkdir -p "$root/lib/apk/db"
	cat > "$root/lib/apk/db/installed" <<'EOF'
C:Q1aa
P:base-files
V:1-r1
S:100
I:300

C:Q1bb
P:libc
V:1.0-r1
S:2000
I:5000
p:musl-any=1.0

C:Q1cc
P:containerd
V:1.0-r1
S:15000
I:40000
D:libc

C:Q1dd
P:docker
V:1.0-r1
S:20000
I:60000
D:containerd libc >=1.0 !conflicting-pkg

C:Q1ee
P:docker-compose
V:1.0-r1
S:3000
I:7000
D:docker libc

C:Q1ff
P:luci-base
V:1.0-r1
S:300
I:900
D:libc

C:Q1gg
P:luci-app-firewall
V:1.0-r1
S:50
I:100
D:luci-base

C:Q1hh
P:luci
V:1.0-r1
S:5
I:10
D:luci-base luci-app-firewall

C:Q1ii
P:htop
V:1.0-r1
S:80
I:200
D:libc so:libncurses.so.6

C:Q1jj
P:libncurses6
V:1.0-r1
S:700
I:2000
D:libc
p:so:libncurses.so.6=6

C:Q1kk
P:libelf1
V:1.0-r1
S:100
I:300
D:libc
p:libelf=1.0

EOF
	for pkg in docker docker-compose libelf1 luci; do
		printf '%s policy:\n  1.0-r1:\n    https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb\n' "$pkg" > "$MOCK_DIR/apk.policy.$pkg"
	done
	printf '{"release":{"version":"25.12.5","target":"x86/64"},"board_name":"board,x"}\n' > "$MOCK_DIR/ubus.board"
	printf '{"default_packages":["base-files","libc","-dnsmasq"],"profiles":{"board_x":{"device_packages":["luci-base"]}}}\n' > "$MOCK_DIR/wget.body"
}

graph_setup
ou analyze
want_rc 0 'analyze with a package graph'
has_line "$out" 'cache=miss' 'first analyze is a miss'
has_line "$out" 'stock_source=defaults' 'the stock set comes from the firmware profile'
has "$MOCK_DIR/wget.log" 'releases/25.12.5/targets/x86/64/profiles.json' 'profiles.json of the release is fetched'
# docker is a dependency of docker-compose: only the metapackage is a row, with its closure
has_line "$out" "$(printf 'P\tdocker-compose\trestore\t107000\tyes\tofficial\t2\t38000')" 'metapackage row: package plus dependencies, stock left out'
no_line "$out" "$(printf 'P\tdocker\trestore\t60000\tyes\tofficial\t1\t20000')" 'a dependency is not a row of its own'
hasnt "$out" "$(printf 'P\tdocker\t')" 'docker is hidden under docker-compose'
has_line "$out" "$(printf 'D\tdocker-compose\t1\tdocker\t60000')" 'tree: direct dependency'
has_line "$out" "$(printf 'D\tdocker-compose\t2\tcontainerd\t40000')" 'tree: dependency of a dependency'
hasnt "$out" "$(printf 'D\tdocker-compose\t1\tlibc')" 'a package of the stock image is not listed'
# a dependency found only through provides (so:)
has_line "$out" "$(printf 'P\thtop\trestore\t2200\tyes\tthird-party\t1\t780')" 'dependency resolved through provides'
has_line "$out" "$(printf 'D\thtop\t1\tlibncurses6\t2000')" 'provides resolved to the real package'
# a name of the world file that is only a provides name
has_line "$out" "$(printf 'P\tlibelf\trestore\t300\tyes\tofficial\t0\t100')" 'a provides name is resolved: not third-party'
# luci-base is stock (device package), so luci pulls in only the firewall page
has_line "$out" "$(printf 'P\tluci\trestore\t110\tyes\tofficial\t1\t55')" 'metapackage whose dependency is in the stock image'
# every package counts once in the totals: 7000+60000+40000+200+2000+300+10+100
has_line "$out" 'total_size=109610' 'total counts every package once'
has_line "$out" 'restore_size=109610' 'restore size without baked packages'

# a baked metapackage: its dependencies are baked with it
uci_db openwrt-upgrade.main.image_package luci
ou analyze --refresh
has_line "$out" "$(printf 'P\tluci\tbaked\t110\tyes\tofficial\t1\t55')" 'a baked metapackage'
has_line "$out" 'restore_size=109500' 'baked packages leave the restore size'

# a package baked on purpose stays a row although another row pulls it in
uci_db openwrt-upgrade.main.image_package docker
ou analyze --refresh
has_line "$out" "$(printf 'P\tdocker\tbaked\t100000\tyes\tofficial\t1\t35000')" 'a baked dependency is its own row'
has "$out" "$(printf 'P\tdocker-compose\trestore')" 'the metapackage stays'

# no network: the stock set is built from the running image
graph_setup
rm -f "$MOCK_DIR/wget.body"
mkdir -p "$root/rom/lib/apk/db"
printf 'P:base-files\nS:100\n\nP:libc\nS:2000\n\nP:luci-base\nS:300\n\n' > "$root/rom/lib/apk/db/installed"
ou analyze
has_line "$out" 'stock_source=image' 'without the firmware profile the running image is the stock set'
has_line "$out" "$(printf 'P\tdocker-compose\trestore\t107000\tyes\tofficial\t2\t38000')" 'same rows with the fallback stock set'
has_line "$out" "$(printf 'P\tluci\trestore\t110\tyes\tofficial\t1\t55')" 'the fallback stock set hides luci-base too'
pass 'package graph'

# ---------- translations are no metapackages ----------

# i18n_setup: an app with a big dependency and a translation that depends on the app and on a library.
i18n_setup() {
	graph_setup
	cat >> "$root/lib/apk/db/installed" <<'DB'
C:Q1ll
P:bigdep
V:1.0-r1
S:300
I:1000

C:Q1mm
P:luci-app-app
V:1.0-r1
S:50
I:100
D:bigdep

C:Q1nn
P:xlib
V:1.0-r1
S:7
I:20

C:Q1oo
P:luci-i18n-app-xx
V:1.0-r1
S:5
I:10
D:luci-app-app xlib

DB
	printf 'luci-app-app\nluci-i18n-app-xx\n' > "$(cfg packages)"
}

i18n_setup
ou analyze
want_rc 0 'analyze with a translation package'
has_line "$out" "$(printf 'P\tluci-app-app\trestore\t1100\tyes\tthird-party\t1\t350')" 'the app is a row with its tree although a translation depends on it'
has_line "$out" "$(printf 'D\tluci-app-app\t1\tbigdep\t1000')" 'the tree of the app'
has_line "$out" "$(printf 'P\tluci-i18n-app-xx\trestore\t30\tyes\tthird-party\t1\t12')" 'the translation is a row of its own'
has_line "$out" "$(printf 'D\tluci-i18n-app-xx\t1\txlib\t20')" 'the tree of the translation lists a package that is no row'
hasnt "$out" "$(printf 'D\tluci-i18n-app-xx\t1\tluci-app-app')" 'the tree of the translation does not list the app'
hasnt "$out" "$(printf 'D\tluci-i18n-app-xx\t2\tbigdep')" 'the tree of the translation does not list the dependencies of the app'
# every package counts once: 1000+100+20+10
has_line "$out" 'total_size=1130' 'translation: sizes are counted once in the total'
pass 'translation packages in the package tree'

# ---------- required packages: image lists and hooks; unticking ----------

graph_setup
printf 'htop\nnot-installed-pkg\n' > "$root/usr/share/openwrt-upgrade/image-packages"
printf 'htop\nlibelf\n' >> "$MOCK_DIR/apk.installed"
ou status
hasnt "$out" image_count "status: no image_count on a cold cache"
hasnt "$out" reinstall_count "status: no reinstall_count on a cold cache"
ou analyze
want_rc 0 'analyze with an image list'
has_line "$out" "$(printf 'R\thtop\tlist')" 'a listed and installed package is required'
has_line "$out" "$(printf 'P\thtop\tbaked\t2200\tyes\tthird-party\t1\t780')" 'a required package is baked'
hasnt "$out" not-installed-pkg 'a listed package that is not installed is ignored'
ou status
has_line "$out" "image_count=1" "status: image_count from the warm cache"
has_line "$out" "reinstall_count=3" "status: reinstall_count from the warm cache"
# a comment and spaces in the list
printf '# a comment\n  libelf   # trailing comment\n\n' > "$root/etc/openwrt-upgrade/image-packages"
ou analyze
has_line "$out" 'cache=miss' 'a new user list changes the cache key'
has_line "$out" "$(printf 'R\tlibelf\tlist')" 'the user list is merged in'
has "$out" "$(printf 'P\tlibelf\tbaked')" 'a package of the user list is baked'
# a hook is a source too
mkhook "$root/$user_hooks" 70-extra 'case ${1-} in image-packages) echo libncurses6 ;; esac'
ou analyze
has_line "$out" "$(printf 'R\tlibncurses6\thook:extra')" 'a package of a hook is required by that hook'
# the first source wins
mkhook "$root/$user_hooks" 71-again 'case ${1-} in image-packages) echo htop ;; esac'
ou analyze
has_line "$out" "$(printf 'R\thtop\tlist')" 'a package of the list and of a hook is reported once, by the list'
hasnt "$out" "$(printf 'R\thtop\thook:again')" 'the second source is not reported'
rm -f "$root/$user_hooks/71-again" "$root/$user_hooks/70-extra"
# the chosen package: ticking and unticking
ou image add docker-compose
want_rc 0 'image add of a chosen package'
ou analyze --refresh
has "$out" "$(printf 'P\tdocker-compose\tbaked')" 'a chosen package is baked'
ou status
grep _count "$out" >&2
has_line "$out" "image_count=3" "status: a chosen package is counted in the image"
has_line "$out" "reinstall_count=1" "status: a chosen package is not reinstalled"
hasnt "$out" "$(printf 'R\tdocker-compose')" 'a chosen package is not required'
ou image remove docker-compose
want_rc 0 'image remove of a chosen package'
ou analyze --refresh
has "$out" "$(printf 'P\tdocker-compose\trestore')" 'unticking moves a chosen package to restore'
# unticking a required package changes nothing: it stays baked and required
uci_db openwrt-upgrade.main.image_package htop
ou image remove htop
want_rc 0 'image remove of a required package'
ou analyze --refresh
has "$out" "$(printf 'P\thtop\tbaked')" 'a required package stays baked after an untick'
has_line "$out" "$(printf 'R\thtop\tlist')" 'a required package stays required'
# the same set is what the build bakes in
core_run image_packages > "$out"
has_line "$out" htop 'image_packages: a listed package'
has_line "$out" libelf 'image_packages: the user list'
hasnt "$out" not-installed-pkg 'image_packages: a package that is not installed'
pass 'required packages and unticking'

# ---------- stock firmware packages go into the image: the /rom fallback ----------

# These tests have no image manifest (the mock has none), so the stock list comes from /rom, the
# fallback. The stock image installed luci, luci-app-firewall and htop on purpose, plus its profile packages
# (base-files, libc, luci-base) and a kernel pin. htop was removed by the user since.
stock_rom_setup() {
	graph_setup
	rm -f "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
	mkdir -p "$root/rom/etc/apk"
	printf '# stock\nbase-files\nlibc\nluci-base\nluci\nluci-app-firewall=1.0-r1\nkernel=6.1.1-r1\nhtop>=1.0\n!conflicting-pkg\nnot-valid name\n' > "$root/rom/etc/apk/world"
	printf 'luci\nluci-app-firewall\n' >> "$MOCK_DIR/apk.installed"
	printf 'luci-app-firewall policy:\n  1.0-r1:\n    https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb\n' > "$MOCK_DIR/apk.policy.luci-app-firewall"
}

stock_rom_setup
ou analyze
want_rc 0 'analyze with a stock image list'
has_line "$out" "$(printf 'R\tluci\tstock')" 'a stock package outside the profile closure is required (stock)'
has_line "$out" "$(printf 'R\tluci-app-firewall\tstock')" 'a stock package with a version pin is required without the pin'
has_line "$out" "$(printf 'P\tluci\tbaked\t110\tyes\tofficial\t1\t55')" 'a stock package is baked'
hasnt "$out" "$(printf 'R\thtop')" 'a stock package that the user removed is not added back'
hasnt "$out" "$(printf 'R\tkernel')" 'the kernel pin is skipped'
hasnt "$out" "$(printf 'R\tbase-files')" 'a package of the profile closure is not extra'
hasnt "$out" "$(printf 'R\tluci-base')" 'a device package of the profile is not extra'
hasnt "$out" 'conflicting-pkg' 'a conflict entry is skipped'
core_run image_packages > "$out"
has_line "$out" luci 'image_packages: a stock package is in the request'
has_line "$out" luci-app-firewall 'image_packages: a pinned stock package is in the request by name'
hasnt "$out" 'kernel' 'image_packages: no kernel'
hasnt "$out" 'htop' 'image_packages: a removed stock package'
# luci is no longer reinstalled: it is counted in the image (status reads the cache, and a result
# from the /rom fallback is not cached: a manifest of the same names makes it cacheable)
ou status
hasnt "$out" image_count 'status: nothing cached for the /rom fallback'
mkdir -p "$MOCK_DIR/wget.manifests"
printf 'base-files - 1\nlibc - 1\nluci-base - 1\nluci - 1\nluci-app-firewall - 1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
ou analyze --refresh
ou status
has_line "$out" 'image_count=1' 'status: the stock packages are counted in the image'
has_line "$out" 'reinstall_count=3' 'status: the stock package is not reinstalled'
# the first source wins: a package of an image list is reported by the list
printf 'luci\n' > "$root/usr/share/openwrt-upgrade/image-packages"
ou analyze
has_line "$out" "$(printf 'R\tluci\tlist')" 'a package of the list and of the stock image is reported by the list'
hasnt "$out" "$(printf 'R\tluci\tstock')" 'it is reported once'
rm -f "$root/usr/share/openwrt-upgrade/image-packages"
# the cache key includes the stock image list
ou analyze
ou analyze
has_line "$out" 'cache=hit' 'stock: second analyze is a hit'
printf 'luci-app-firewall\n' >> "$root/rom/etc/apk/world"
ou analyze
has_line "$out" 'cache=miss' 'the analysis cache key includes /rom/etc/apk/world'
# no /rom and no manifest: nothing is added
rm -rf "$root/rom"
rm -f "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest" "$root"/var/run/openwrt-upgrade/cache/manifest.*
ou analyze
hasnt "$out" "$(printf 'R\tluci\t')" 'no /rom: no stock packages'
has "$out" "$(printf 'P\tluci\trestore')" 'no /rom: a profile package is reinstalled as before'
# without the list the packages of the image database that no other package depends on are used
stock_rom_setup
rm -f "$root/rom/etc/apk/world"
mkdir -p "$root/rom/lib/apk/db"
printf 'P:base-files\nS:100\n\nP:luci-base\nS:300\nD:base-files\n\nP:luci\nS:5\nD:luci-base>=1.0 !conflicting-pkg\n\nP:luci-app-firewall\nS:50\nD:luci-base\n\n' > "$root/rom/lib/apk/db/installed"
core_run rom_names > "$out"
eq "$(cat "$out")" "$(printf 'luci\nluci-app-firewall')" 'rom db fallback: only the packages nobody depends on'
ou analyze
has_line "$out" "$(printf 'R\tluci\tstock')" 'rom db fallback: a stock package is required'
hasnt "$out" "$(printf 'R\tluci-base\t')" 'rom db fallback: a dependency is not listed on its own'
# the firmware profile is unavailable (no network): nothing is added
rm -f "$MOCK_DIR/wget.body"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
has_line "$out" 'stock_source=image' 'stock extras: offline the profile is unknown'
hasnt "$out" "$(printf 'R\tluci\tstock')" 'stock extras: nothing is added without the firmware profile'
pass 'stock firmware packages in the image (/rom fallback)'

# the packages chosen now (UCI image_package) are not stock
stock_rom_setup
printf 'libelf1\n' >> "$root/rom/etc/apk/world"
printf 'libelf1\n' >> "$MOCK_DIR/apk.installed"
core_run rom_names > "$out"
has_line "$out" libelf1 'rom world: a package nobody chose now counts as stock'
uci_db openwrt-upgrade.main.image_package libelf1
core_run rom_names > "$out"
hasnt "$out" libelf1 'a package chosen now is not stock'
has_line "$out" luci 'the factory part stays stock'

# a stock package that no official repository offers is not requested (the image build would fail)
stock_rom_setup
printf 'acme-private\n' >> "$root/rom/etc/apk/world"
printf 'acme-private\n' >> "$MOCK_DIR/apk.installed"
core_run image_packages > "$out"
has_line "$out" luci 'official stock package is requested'
hasnt "$out" acme-private 'a stock package that is not offered is not requested'
printf 'acme-private policy:\n  1.0-r1:\n    https://elsewhere.example.net/packages.adb\n' > "$MOCK_DIR/apk.policy.acme-private"
core_run image_packages > "$out"
hasnt "$out" acme-private 'a stock package from a third-party feed is not requested'

# rom db fallback: a package reached only through a provides name is no leaf
stock_rom_setup
rm -f "$root/rom/etc/apk/world"
mkdir -p "$root/rom/lib/apk/db"
printf 'P:virt-real\nS:1\np:virtname=1.0 so:libx.so.1=1\n\nP:needs-virt\nS:1\nD:virtname>=1.0\n\nP:needs-so\nS:1\nD:so:libx.so.1 !nothing\n\nP:top\nS:1\nD:needs-virt needs-so\n\n' > "$root/rom/lib/apk/db/installed"
core_run rom_names > "$out"
eq "$(cat "$out")" top 'rom db fallback: provides-only dependencies are no leaves'

# extroot: the package database of the running system differs from the one of /rom, the world file
# of /rom is still the list of the stock image
stock_rom_setup
mkdir -p "$root/rom/lib/apk/db"
printf 'P:only-in-rom\nS:1\n\n' > "$root/rom/lib/apk/db/installed"
core_run rom_names > "$out"
has_line "$out" luci 'extroot: the /rom world file is read'
hasnt "$out" only-in-rom 'extroot: the database of /rom is not used when the world file exists'
ou analyze --refresh
has_line "$out" "$(printf 'R\tluci\tstock')" 'extroot: the stock package is required'
pass 'stock extras: availability, provides, extroot'

# ---------- stock firmware packages from the official image manifest ----------

# stock_mf_setup: a router whose profile closure is base-files, libc, luci-base, with the installed
# luci, luci-app-firewall and grub2 (all official), the manifest of the release image of this target
# and a /rom that lacks luci: the image of a router that this tool flashed before.
stock_mf_setup() {
	graph_setup
	printf 'luci\nluci-app-firewall\ngrub2\nhtop\n' >> "$MOCK_DIR/apk.installed"
	for pkg in luci-app-firewall grub2; do
		printf '%s policy:\n  1.0-r1:\n    https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb\n' "$pkg" > "$MOCK_DIR/apk.policy.$pkg"
	done
	mkdir -p "$MOCK_DIR/wget.manifests" "$root/rom/etc/apk"
	printf 'base-files - 1-r1\nkernel - 6.1.1~abc-r1\nlibc - 1.0-r1\nluci-base - 1.0-r1\nluci - 1.0-r1\nluci-app-firewall - 1.0-r1\ngrub2 - 2.12-r1\nlibncurses6 - 1.0-r1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
	printf 'base-files\nlibc\nluci-base\n' > "$root/rom/etc/apk/world"
}

# A factory router (the /rom of the release image) and a router that this tool flashed (the /rom
# lacks luci) get the same stock packages: they come from the manifest of the release.
stock_mf_setup
ou analyze
want_rc 0 'analyze with an image manifest'
has_line "$out" "$(printf 'R\tluci\tstock')" 'manifest: a stock package that the /rom of the flashed router lacks is required'
has_line "$out" "$(printf 'R\tgrub2\tstock')" 'manifest: another stock package of the image'
hasnt "$out" "$(printf 'R\tluci-app-firewall')" 'manifest: a package that a stock package pulls in is not requested on its own'
hasnt "$out" "$(printf 'R\tbase-files')" 'manifest: a package of the profile closure is not extra'
hasnt "$out" "$(printf 'R\tluci-base')" 'manifest: a device package of the profile is not extra'
hasnt "$out" "$(printf 'R\tkernel')" 'manifest: no kernel'
hasnt "$out" "$(printf 'R\thtop')" 'manifest: an installed package that is not in the manifest is not stock'
hasnt "$out" "$(printf 'R\tlibncurses6')" 'manifest: a package that no official repository offers is not requested'
has "$MOCK_DIR/wget.log" 'releases/25.12.5/targets/x86/64/openwrt-25.12.5-x86-64.manifest' 'manifest: the manifest of the release is fetched'
has_line "$out" 'stock_source=defaults' 'manifest: the profile stays the stock set'
core_run image_packages > "$out"
has_line "$out" luci 'image_packages: luci is in the request although /rom lacks it'
# the manifest of the release is fetched once per boot
ou analyze --refresh
eq "$(grep -c 'x86-64.manifest$' "$MOCK_DIR/wget.log")" 1 'manifest: kept in RAM, fetched once'
# a factory router: the /rom has luci too, the result is the same
printf 'base-files\nlibc\nluci-base\nluci\nluci-app-firewall\ngrub2\n' > "$root/rom/etc/apk/world"
ou analyze --refresh
has_line "$out" "$(printf 'R\tluci\tstock')" 'manifest: the same packages on a factory router'
# a user removal is respected
printf 'htop\ngrub2\n' > "$MOCK_DIR/apk.installed"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
hasnt "$out" "$(printf 'R\tluci')" 'manifest: a package the user removed is not added back'
has_line "$out" "$(printf 'R\tgrub2\tstock')" 'manifest: the other stock packages stay'
pass 'stock packages from the manifest'

# the manifest of the target release is the source of an upgrade
stock_mf_setup
printf 'base-files - 1\nlibc - 1\nluci-base - 1\nluci - 1\nluci-app-firewall - 1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.6-x86-64.manifest"
ou upgrade 25.12.6
want_rc 0 'upgrade with the manifest of the target release'
has "$MOCK_DIR/wget.log" 'releases/25.12.6/targets/x86/64/openwrt-25.12.6-x86-64.manifest' 'upgrade: the manifest of the target release is fetched'
has "$MOCK_DIR/owut.log" 'luci' 'upgrade: a stock package of the target release is in the image'
hasnt "$MOCK_DIR/owut.log" 'grub2' 'upgrade: a package that the target release image lacks is not added'
hasnt "$err" 'manifest cannot be fetched' 'upgrade: no fallback note with a manifest'

# no manifest: /rom is the fallback, with a note on a build
stock_mf_setup
rm -f "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
printf 'base-files\nlibc\nluci-base\nluci\nluci-app-firewall\n' > "$root/rom/etc/apk/world"
ou analyze
has_line "$out" "$(printf 'R\tluci\tstock')" 'no manifest: the /rom list is used'
has_line "$out" "$(printf 'R\tluci-app-firewall\tstock')" 'no manifest: every name of the /rom list is used'
hasnt "$out" "$(printf 'R\tgrub2')" 'no manifest: grub2 is not in the /rom list'
# the degraded result is not cached: the manifest that appears later is used by the next call
ou analyze
has_line "$out" 'cache=miss' 'no manifest: the degraded analysis is not cached'
printf 'base-files - 1\nlibc - 1\nluci-base - 1\nluci - 1\nluci-app-firewall - 1\ngrub2 - 1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
ou analyze
has_line "$out" 'cache=miss' 'manifest back: the next analyze recomputes'
has_line "$out" "$(printf 'R\tgrub2\tstock')" 'manifest back: the manifest is used'
rm -f "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest" "$root"/var/run/openwrt-upgrade/cache/manifest.*
rm -rf "$root/rom"
ou analyze --refresh
hasnt "$out" "$(printf 'R\tluci\t')" 'no manifest and no /rom: nothing is added'
ou test-build 25.12.5
has "$err" 'stock firmware packages not added: the official image manifest cannot be fetched' 'no manifest and no /rom: said on a build'

# x86 generic: profile "generic", manifest of the target with grub2; the manifest of the target is the one
stock_mf_setup
printf '{"release":{"version":"25.12.5","target":"x86/64"},"board_name":"qemu-standard-pc-q35"}\n' > "$MOCK_DIR/ubus.board"
printf '{"default_packages":["base-files","libc"],"profiles":{"generic":{"device_packages":["luci-base"],"image_prefix":"openwrt-25.12.5-x86-64-generic","supported_devices":[]}}}\n' > "$MOCK_DIR/wget.body"
ou analyze
want_rc 0 'analyze on x86 with a manifest'
has_line "$out" "$(printf 'R\tgrub2\tstock')" 'x86: grub2 of the image manifest is required'
has_line "$out" "$(printf 'R\tluci\tstock')" 'x86: luci of the image manifest is required'
has "$MOCK_DIR/wget.log" 'releases/25.12.5/targets/x86/64/openwrt-25.12.5-x86-64.manifest' 'x86: the manifest of the target is fetched'
hasnt "$MOCK_DIR/wget.log" 'x86-64-generic.manifest' 'x86: no manifest of the profile is requested when the target one exists'
# no manifest of the target: the manifest of the profile is the fallback
mv "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest" "$MOCK_DIR/wget.manifests/target.save"
printf 'base-files - 1\nluci-base - 1\nluci - 1\nluci-app-firewall - 1\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64-generic.manifest"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
hasnt "$out" "$(printf 'R\tgrub2')" 'x86: the manifest of the profile is the fallback'
has_line "$out" "$(printf 'R\tluci\tstock')" 'x86: luci from the manifest of the profile'
# an error page is no manifest
printf '<html>404</html>\n' > "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64-generic.manifest"
mv "$MOCK_DIR/wget.manifests/target.save" "$MOCK_DIR/wget.manifests/openwrt-25.12.5-x86-64.manifest"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
has_line "$out" "$(printf 'R\tgrub2\tstock')" 'x86: an error page is no manifest'
pass 'stock packages: manifest of the target, profile and fallback'

# ---------- the profile follows the stock rule ----------

graph_setup
# the world as it was at the last save, the profile with stale, stock and hand-added entries
printf 'base-files\nlibc\nluci-base\ndocker\nhtop\nold-pkg\n' > "$(cfg world)"
printf 'docker\nhtop\nluci-base\nold-pkg\nhand-added\n' > "$(cfg packages)"
printf 'base-files\nlibc=1.2.5-r5\nluci-base\ndocker\ndocker-compose\nhtop\nkernel=6.12.74-r1\n' > "$root/etc/apk/world"
ou save
want_rc 0 'save with the stock rule'
eq "$(cat "$(cfg packages)")" "$(printf 'docker\ndocker-compose\nhand-added\nhtop')" 'the profile is the world minus the stock firmware, hand-added entries stay'
no_line "$(cfg packages)" old-pkg 'a removed package leaves the profile'
no_line "$(cfg packages)" luci-base 'a stock package is not in the profile'
no_line "$(cfg packages)" kernel 'a pin is not in the profile'
[ -f "$(cfg profile-rule)" ] || fail 'the stock rule is recorded'
# dependencies of other profile packages are packages of the profile too: docker is a dependency of docker-compose
has_line "$(cfg packages)" docker 'a package that another one depends on stays in the profile'
inode_packages=$(ls -i "$(cfg packages)")
ou save
eq "$(ls -i "$(cfg packages)")" "$inode_packages" 'an unchanged world does not rewrite the profile'
# a package installed later is added, one removed is dropped
printf 'base-files\nlibc=1.2.5-r5\nluci-base\ndocker-compose\nhtop\nnew-one\n' > "$root/etc/apk/world"
ou save
eq "$(cat "$(cfg packages)")" "$(printf 'docker-compose\nhand-added\nhtop\nnew-one')" 'autosave adds new and drops removed packages'
# a package removed from the profile while still installed does not come back on a later save
ou remove htop
printf 'base-files\nlibc=1.2.5-r5\nluci-base\ndocker-compose\nhtop\nnew-one\nother-new\n' > "$root/etc/apk/world"
ou save
no_line "$(cfg packages)" htop 'a package removed from the profile stays out after a later save'
has_line "$(cfg packages)" other-new 'a new package is still added'
has_line "$(cfg packages)" hand-added 'a hand-added entry is kept'
printf 'base-files\nlibc=1.2.5-r5\nluci-base\ndocker-compose\nhtop\nnew-one\n' > "$root/etc/apk/world"
ou save
# an older profile (no record of the rule) is recomputed even when the world did not change
rm -f "$(cfg profile-rule)"
printf 'htop\nluci-base\n' > "$(cfg packages)"
ou save
no_line "$(cfg packages)" luci-base 'an old profile without the record is recomputed'
has_line "$(cfg packages)" new-one 'the recomputed profile has every package on top of the stock firmware'
printf 'skipped an invalid package name in the profile\ncannot install beta\nskipped gamma: it would upgrade installed packages\n' > "$(cfg warnings)"
ou status
has_line "$out" 'failed_packages=2' 'an invalid-name warning is not a failed package'
rm -f "$(cfg warnings)"
pass 'profile by the stock rule'

# ---------- analysis cache ----------

graph_setup
ou analyze
has_line "$out" 'cache=miss' 'cache: first call'
body=$(grep -v '^cache=' "$out")
policy_calls=$(grep -c '^apk policy' "$MOCK_DIR/apk.calls")
[ -f "$root/var/run/openwrt-upgrade/cache/defaults.25.12.5" ] || fail 'the stock defaults of the release are kept in RAM'
ou analyze
has_line "$out" 'cache=hit' 'cache: second call'
eq "$(grep -v '^cache=' "$out")" "$body" 'a hit prints the same result'
eq "$(grep -c '^apk policy' "$MOCK_DIR/apk.calls")" "$policy_calls" 'a hit asks apk nothing'
ou analyze --refresh
has_line "$out" 'cache=miss' 'refresh recomputes'
ou analyze
has_line "$out" 'cache=hit' 'a refresh fills the cache again'
ou analyze now
want_rc 2 'analyze: unknown argument'
# every kind of change makes a miss
stamp=0
for file in lib/apk/db/installed etc/apk/world etc/openwrt-upgrade/packages etc/config/openwrt-upgrade etc/openwrt_release \
	etc/apk/repositories.d/distfeeds.list "$builtin_hooks/50-docker"; do
	stamp=$((stamp + 1))
	touch -t "2030010$stamp"0100 "$root/$file"
	ou analyze
	has_line "$out" 'cache=miss' "cache: a change of $file"
	ou analyze
	has_line "$out" 'cache=hit' "cache: no change after $file"
done
# a new or a removed hook
mkhook "$root/$user_hooks" 70-extra 'exit 0'
ou analyze
has_line "$out" 'cache=miss' 'cache: a new user hook'
rm -f "$root/$user_hooks/70-extra"
ou analyze
has_line "$out" 'cache=miss' 'cache: a removed user hook'
# commands that change the list
ou analyze
ou add extra-pkg
ou analyze
has_line "$out" 'cache=miss' 'cache: add'
ou remove extra-pkg
ou analyze
has_line "$out" 'cache=miss' 'cache: remove'
printf 'block-mount\ndocker\nhtop\nnew-package\n' > "$root/etc/apk/world"
ou save
ou analyze
has_line "$out" 'cache=miss' 'cache: autosave writes the profile'
# the time limit
OU_NOW=1000
export OU_NOW
ou analyze --refresh
OU_NOW=4599
ou analyze
has_line "$out" 'cache=hit' 'cache: just before the time limit'
OU_NOW=4600
ou analyze
has_line "$out" 'cache=miss' 'cache: after the time limit'
unset OU_NOW
pass 'analysis cache'

# ---------- hook management ----------

new_root
ou hooks
has "$out" "$(printf 'extroot\tbuiltin\tenabled')" 'hooks list: built-in'
ou hook show docker
want_rc 0 'hook show'
has_line "$out" 'file=50-docker' 'hook show: file name'
has_line "$out" 'source=builtin' 'hook show: source'
has_line "$out" '--' 'hook show: separator'
has "$out" 'Built-in hook: Docker' 'hook show: content'
ou hook show 50-docker
want_rc 0 'hook show by file name'
ou hook show nosuch
want_rc 2 'hook show unknown'
ou hook show '../x'
want_rc 2 'hook show with a bad name'
# create a hook from scratch
printf '#!/bin/sh\ncase ${1-} in\n\tpost-restore) echo mine ;;\nesac\nexit 0' > "$test_dir/newhook"
ou hook save 60-mine < "$test_dir/newhook"
want_rc 0 'hook save'
[ -x "$root/$user_hooks/60-mine" ] || fail 'saved hook is executable'
eq "$(tail -c 1 "$root/$user_hooks/60-mine" | wc -l | tr -d ' ')" 1 'saved hook ends with a newline'
ou hooks
has "$out" "$(printf 'mine\tuser\tenabled')" 'saved hook is listed as user'
ou hook show mine
has_line "$out" 'source=user' 'hook show: user hook'
has "$out" 'post-restore) echo mine' 'hook show: saved text'
for leftover in "$root/$user_hooks"/.hook.*; do
	[ ! -e "$leftover" ] || fail 'no temporary file is left'
done
# validation
for bad in mine 6-x 60-Mine 60- 60-a/b '60-a b' 60--x '60-.x' 600-x; do
	ou hook save "$bad" < "$test_dir/newhook"
	want_rc 2 "hook save with the bad name [$bad]"
done
ou hook save 61-mine < "$test_dir/newhook"
want_rc 2 'a second number for an existing name'
printf 'case x in\n' > "$test_dir/badhook"
ou hook save 61-bad < "$test_dir/badhook"
want_rc 2 'hook save: syntax error'
has "$err" 'syntax error' 'hook save: the syntax error is reported'
[ ! -e "$root/$user_hooks/61-bad" ] || fail 'a hook with a syntax error is not written'
: > "$test_dir/emptyhook"
ou hook save 61-empty < "$test_dir/emptyhook"
want_rc 2 'hook save: empty'
{ printf '#'; head -c 70000 /dev/zero | tr '\0' 'a'; printf '\n'; } > "$test_dir/bighook"
ou hook save 61-big < "$test_dir/bighook"
want_rc 2 'hook save: too big'
has "$err" '64 KiB' 'hook save: the limit is named'
[ ! -e "$root/$user_hooks/61-big" ] || fail 'an oversized hook is not written'
# edit a built-in hook: a user copy overrides it, restore removes the copy
printf '#!/bin/sh\necho changed\nexit 0\n' > "$test_dir/override"
ou hook save 50-docker < "$test_dir/override"
want_rc 0 'hook save over a built-in hook'
ou hooks
has "$out" "$(printf 'docker\toverride\tenabled')" 'an override is listed'
ou hook show docker
has_line "$out" 'source=override' 'hook show: override'
has "$out" 'echo changed' 'hook show: the override text'
ou hook restore docker
want_rc 0 'reset to the built-in text'
[ ! -e "$root/$user_hooks/50-docker" ] || fail 'the override is removed'
ou hook restore docker
want_rc 2 'restore of a hook that is neither deleted nor modified'
# disable and enable
ou hook disable docker
want_rc 0 'hook disable'
has "$MOCK_DIR/uci.db" 'openwrt-upgrade.main.disabled_hook=docker' 'disabled_hook holds the name'
ou hooks
has "$out" "$(printf 'docker\tbuiltin\tdisabled')" 'hook is disabled'
ou hook enable docker
ou hooks
has "$out" "$(printf 'docker\tbuiltin\tenabled')" 'hook is enabled again'
# delete a user hook: the file goes
ou hook delete mine
want_rc 0 'delete a user hook'
[ ! -e "$root/$user_hooks/60-mine" ] || fail 'the user hook file is removed'
hasnt "$MOCK_DIR/uci.calls" 'deleted_hook=mine' 'a user hook is not recorded as deleted'
# delete a built-in hook: hidden, never runs, can be restored
ou hook save 50-docker < "$test_dir/override"
ou hook delete docker
want_rc 0 'delete a built-in hook'
[ -f "$root/$builtin_hooks/50-docker" ] || fail 'the built-in file stays (it belongs to the package)'
[ ! -e "$root/$user_hooks/50-docker" ] || fail 'the override goes with the delete'
has "$MOCK_DIR/uci.db" 'openwrt-upgrade.main.deleted_hook=docker' 'deleted_hook holds the name'
ou hooks
has "$out" "$(printf 'docker\tbuiltin\tdeleted')" 'a deleted hook stays in the list'
core_run hook_names > "$out"
hasnt "$out" 50-docker 'a deleted hook does not run'
ou hook show docker
want_rc 0 'a deleted hook can still be shown'
has_line "$out" 'state=deleted' 'hook show: deleted'
ou hook restore docker
want_rc 0 'restore a deleted hook'
core_run hook_names > "$out"
has "$out" 50-docker 'a restored hook runs again'
# saving under the name of a deleted hook brings it back
ou hook delete docker
ou hook save 50-docker < "$test_dir/override"
ou hooks
has "$out" "$(printf 'docker\toverride\tenabled')" 'saving a deleted hook undeletes it'
# a hook cannot change during an upgrade
printf 'prepared\n' > "$(cfg phase)"
ou hook save 62-late < "$test_dir/newhook"
want_rc 4 'hook save during an upgrade'
ou hook delete extroot
want_rc 4 'hook delete during an upgrade'
printf 'idle\n' > "$(cfg phase)"
ou hook frobnicate x
want_rc 2 'hook: unknown action'
ou hook show
want_rc 2 'hook: missing name'
pass 'hook management'

# ---------- hook runner ----------

new_root
rm -f "$root/$builtin_hooks"/*
mkhook "$root/$builtin_hooks" 10-a 'echo "ran-a $OU_EVENT"'
mkhook "$root/$builtin_hooks" 20-b 'echo ran-b-builtin'
mkhook "$root/$user_hooks" 20-b 'echo ran-b-user'
mkhook "$root/$user_hooks" 15-c 'echo ran-c; echo "warning: disk is low"'
mkhook "$root/$user_hooks" 30-d 'echo ran-d'
echo 'not a hook' > "$root/$user_hooks/README"
uci_db openwrt-upgrade.main.disabled_hook d
core_run run_hooks pre-upgrade || fail 'run_hooks pre-upgrade'
eq "$(grep -o 'ran-[a-z-]*' "$(cfg upgrade.log)" | tr '\n' ' ')" 'ran-a ran-c ran-b-user ' 'order, override and disabled hooks'
has "$(cfg upgrade.log)" '[a] ran-a pre-upgrade' 'log prefix and event argument'
has "$(cfg warnings)" '[c] disk is low' 'warning lines are captured'
[ -d "$root/etc/openwrt-upgrade/state/a" ] || fail 'state directory is created'
ou hooks
has "$out" "$(printf 'b\toverride\tenabled')" 'a user copy of a built-in hook is an override'
has "$out" "$(printf 'c\tuser\tenabled')" 'a user hook'

rm -f "$root/$user_hooks"/* "$root/$builtin_hooks"/*
mkhook "$root/$builtin_hooks" 10-code '[ "$1" != "frobnicate" ] || exit 0; exit "$(cat "$OU_ROOT/hook-rc")"'
for case_line in 'firstboot 0 0' 'firstboot 3 3' 'firstboot 75 75' 'firstboot 1 1' 'firstboot 7 1' \
	'pre-upgrade 3 1' 'pre-upgrade 75 1' 'pre-upgrade 1 1' 'pre-upgrade 0 0' \
	'image-packages 75 1' 'pre-restore 75 75' 'pre-restore 3 1' 'post-restore 75 75' 'post-restore 1 1'; do
	set -- $case_line
	printf '%s\n' "$2" > "$root/hook-rc"
	got=0
	core_run run_hooks "$1" || got=$?
	eq "$got" "$3" "hook exit code $2 in event $1"
done
printf '1\n' > "$root/hook-rc"
got=0
core_run run_hooks pre-restore soft || got=$?
eq "$got" 0 'soft mode turns failure into a warning'
core_run run_hooks frobnicate || fail 'unknown event'
mkhook "$root/$user_hooks" 90-z 'echo ran-z'
printf '75\n' > "$root/hook-rc"
got=0
core_run run_hooks post-restore all || got=$?
eq "$got" 75 'all mode returns 75 at the end'
has "$(cfg upgrade.log)" ran-z 'all mode runs the later hooks'
got=0
core_run run_hooks pre-restore soft || got=$?
eq "$got" 75 'soft mode stops at 75'

rm -f "$root/$user_hooks"/* "$root/$builtin_hooks"/*
mkhook "$root/$builtin_hooks" 10-env 'env | grep "^OU_" | sort'
( OU_SOURCE_ONLY=1; . "$core"; FROM_RELEASE=25.12.5; TO_RELEASE=25.12.6; BACKUP_ID=25.12.6-7; run_hooks pre-upgrade )
has "$(cfg upgrade.log)" 'OU_EVENT=pre-upgrade' 'env event'
has "$(cfg upgrade.log)" "OU_STATE_DIR=$root/etc/openwrt-upgrade/state/env" 'env state dir'
has "$(cfg upgrade.log)" 'OU_FROM_RELEASE=25.12.5' 'env from release'
has "$(cfg upgrade.log)" 'OU_TO_RELEASE=25.12.6' 'env to release'
has "$(cfg upgrade.log)" 'OU_BACKUP_ID=25.12.6-7' 'env backup id'
has "$(cfg upgrade.log)" "OU_ROOT=$root" 'env root'

rm -f "$root/$builtin_hooks"/*
mkhook "$root/$builtin_hooks" 10-slow 'exec sleep 30'
uci_db openwrt-upgrade.main.hook_timeout 1
started=$(date +%s)
got=0
core_run run_hooks pre-upgrade || got=$?
elapsed=$(($(date +%s) - started))
eq "$got" 1 'timeout is a failure'
[ "$elapsed" -lt 15 ] || fail "timeout took $elapsed seconds"
has "$(cfg upgrade.log)" 'timed out after 1 seconds' 'timeout is logged'
pass 'hook runner'

# built-in hooks answer unknown events with 0
new_root
for hook in "$root/$builtin_hooks"/*; do
	env OU_STATE_DIR="$test_dir/state-unknown" sh "$hook" frobnicate || fail "$hook must exit 0 on an unknown event"
done
pass 'built-in hooks ignore unknown events'

# ---------- restore ----------

restore_setup() {
	new_root
	profile_ready
	printf 'alpha\nbeta\ngamma\n' > "$(cfg packages)"
	printf 'staged\n' > "$(cfg phase)"
}

restore_setup
printf 'beta\n' > "$MOCK_DIR/apk.fail-add"
ou restore
want_rc 0 'restore with one failing package'
has_line "$MOCK_DIR/apk.installed" alpha 'alpha installed'
has_line "$MOCK_DIR/apk.installed" gamma 'gamma installed after the failure'
no_line "$MOCK_DIR/apk.installed" beta 'beta failed'
has "$(cfg warnings)" 'cannot install beta' 'failure is a warning'
eq "$(cat "$(cfg phase)")" idle 'phase is idle'
eq "$(cat "$(cfg result)")" warnings 'result is warnings'
has_line "$(cfg packages)" beta 'failed package stays in the profile'
ou status
has_line "$out" 'failed_packages=1' 'status counts the packages that could not be installed'
: > "$MOCK_DIR/apk.fail-add"
ou retry
want_rc 0 retry
ou status
has_line "$out" 'failed_packages=0' 'status: nothing failed after a retry'
has_line "$MOCK_DIR/apk.installed" beta 'retry installs the failed package'
eq "$(cat "$(cfg result)")" ok 'retry result'

restore_setup
printf 'openwrt-upgrade\nalpha\nbeta\n' > "$(cfg packages)"
ou restore
want_rc 0 'restore order'
last_add=$(grep '^apk add [a-z-]*$' "$MOCK_DIR/apk.calls" | tail -n 1)
eq "$last_add" 'apk add openwrt-upgrade' 'own package is installed last'
eq "$(cat "$(cfg result)")" ok 'clean restore result'

# the tool of another release stays installed after an extroot flash: it is reinstalled
restore_setup
printf 'openwrt-upgrade\nluci-app-openwrt-upgrade\n' >> "$MOCK_DIR/apk.installed"
printf '25.12.5\n' > "$root/usr/share/openwrt-upgrade/release"
printf "DISTRIB_RELEASE='25.12.6'\n" > "$root/etc/openwrt_release"
ou restore
want_rc 0 'restore with a tool of another release'
has_line "$MOCK_DIR/apk.reinstalled" openwrt-upgrade 'the core of another release is reinstalled'
has_line "$MOCK_DIR/apk.reinstalled" luci-app-openwrt-upgrade 'the LuCI app of another release is reinstalled'
restore_setup
printf 'openwrt-upgrade\n' >> "$MOCK_DIR/apk.installed"
printf '25.12.5\n' > "$root/usr/share/openwrt-upgrade/release"
ou restore
[ ! -e "$MOCK_DIR/apk.reinstalled" ] || fail 'a tool of the same release is not reinstalled'
# runtime guard
new_root
printf '25.12.4\n' > "$root/usr/share/openwrt-upgrade/release"
ou check
want_rc 1 'check refuses on a release the package was not built for'
has "$err" 'built for OpenWrt 25.12.4, but this router runs OpenWrt 25.12.5' 'the guard names both releases'
ou status
want_rc 0 'status works on another release'

restore_setup
printf 'ERROR: https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb: UNTRUSTED signature\nOK: 100 distinct packages available\n' > "$MOCK_DIR/apk.update-out"
ou restore
want_rc 75 'official repository failure'
eq "$(cat "$(cfg phase)")" staged 'phase stays staged'
no_line "$MOCK_DIR/apk.installed" alpha 'nothing is installed while the official feed fails'
printf '' > "$MOCK_DIR/apk.update-out"
printf '1\n' > "$MOCK_DIR/apk.update-rc"
ou restore
want_rc 75 'apk update failure without details'
rm -f "$MOCK_DIR/apk.update-rc"

restore_setup
printf 'WARNING: https://feeds.example.org/releases/25.12.6/packages.adb: UNTRUSTED signature\nOK: 100 distinct packages available\n' > "$MOCK_DIR/apk.update-out"
ou restore
want_rc 0 'third-party repository failure'
has_line "$MOCK_DIR/apk.installed" alpha 'packages are still installed'
has "$(cfg warnings)" 'third-party repository problem' 'third-party failure is a warning'
eq "$(cat "$(cfg result)")" warnings 'result with a third-party problem'

restore_setup
printf 'beta\n' > "$MOCK_DIR/apk.upgrading"
ou restore
want_rc 0 'simulate guard'
no_line "$MOCK_DIR/apk.installed" beta 'package that would upgrade a base package is skipped'
has_line "$MOCK_DIR/apk.installed" alpha 'other packages are installed'
has "$(cfg warnings)" 'skipped beta' 'skip is a warning'

# explicit names of the previous world come back into the world file
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\nowut\nlibelf1\nkernel=6.12\nzed=1.2\ngone\nlocked~1.0\n' > "$(cfg world)"
printf 'owut\nlibelf1\nzed\nlocked\nkernel\n' >> "$MOCK_DIR/apk.installed"
printf 'alpha\nlocked=1.0\n' > "$root/etc/apk/world"
ou restore
want_rc 0 'restore records the explicit names'
grep '^apk add ' "$MOCK_DIR/apk.calls" > "$MOCK_DIR/adds" || :
has_line "$MOCK_DIR/adds" 'apk add libelf1 owut zed' 'explicit installed names are added to the world file in one call'
hasnt "$MOCK_DIR/adds" kernel 'kernel is not added'
hasnt "$MOCK_DIR/adds" gone 'a package that is not installed is not added'
hasnt "$MOCK_DIR/adds" '=' 'no version pin is added'
hasnt "$MOCK_DIR/adds" '~' 'no version pin is added'
has "$(cfg upgrade.log)" 'recorded in the world file again: libelf1 owut zed' 'the names are logged'

# nothing to add: no apk call for the world
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\n' > "$(cfg world)"
printf 'alpha\n' > "$root/etc/apk/world"
ou restore
want_rc 0 'restore with nothing to record'
hasnt "$MOCK_DIR/apk.calls" 'add --simulate libelf1' 'no world call without names'
grep -c '^apk add --simulate' "$MOCK_DIR/apk.calls" > "$MOCK_DIR/n" || :
eq "$(cat "$MOCK_DIR/n")" 1 'only the profile package is simulated, none for the world'
grep -c '^apk add [a-z-]*$' "$MOCK_DIR/apk.calls" > "$MOCK_DIR/n" || :
eq "$(cat "$MOCK_DIR/n")" 1 'only the profile package is added'

# a regex-special name does not match another world entry
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\nfoo.bar\n' > "$(cfg world)"
printf 'foo.bar\n' >> "$MOCK_DIR/apk.installed"
printf 'alpha\nfooxbar\n' > "$root/etc/apk/world"
ou restore
want_rc 0 'restore with a dotted name'
has "$(cfg upgrade.log)" 'recorded in the world file again: foo.bar' 'a dotted name is matched literally'

# a batch that would upgrade falls back to single names
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\nlibelf1\nowut\n' > "$(cfg world)"
printf 'libelf1\nowut\n' >> "$MOCK_DIR/apk.installed"
printf 'alpha\n' > "$root/etc/apk/world"
printf 'libelf1\n' > "$MOCK_DIR/apk.upgrading"
ou restore
want_rc 0 'restore with a name that would upgrade'
has "$(cfg warnings)" 'cannot record libelf1' 'the refused name is a warning'
has "$(cfg upgrade.log)" 'recorded in the world file again: owut' 'the other name is still recorded'
hasnt "$MOCK_DIR/apk.calls" 'apk add libelf1 owut' 'no batch add after a refused simulate'

# an add that fails is a warning only
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\nlibelf1\nowut\n' > "$(cfg world)"
printf 'libelf1\nowut\n' >> "$MOCK_DIR/apk.installed"
printf 'alpha\n' > "$root/etc/apk/world"
printf 'libelf1\n' > "$MOCK_DIR/apk.fail-add"
ou restore
want_rc 0 'restore with a failing world add'
has "$(cfg warnings)" 'cannot record libelf1' 'a failed world add is a warning'
has "$(cfg upgrade.log)" 'recorded in the world file again: owut' 'the other name is recorded after the failure'

# the world step runs before the tool is reinstalled
restore_setup
printf 'alpha\n' > "$(cfg packages)"
printf 'alpha\nlibelf1\n' > "$(cfg world)"
printf 'libelf1\nopenwrt-upgrade\n' >> "$MOCK_DIR/apk.installed"
printf 'alpha\n' > "$root/etc/apk/world"
printf '25.12.5\n' > "$root/usr/share/openwrt-upgrade/release"
printf "DISTRIB_RELEASE='25.12.6'\n" > "$root/etc/openwrt_release"
ou restore
want_rc 0 'restore with the world step and a reinstall'
eq "$(grep -E '^apk add (libelf1|--force-reinstall)' "$MOCK_DIR/apk.calls" | head -n 1)" 'apk add libelf1' 'the world add comes before the reinstall'

# a retry never touches the world
restore_setup
ou restore
printf 'libelf1\n' >> "$(cfg world)"
printf 'libelf1\n' >> "$MOCK_DIR/apk.installed"
: > "$MOCK_DIR/apk.calls"
ou retry
want_rc 0 'retry after a restore'
hasnt "$MOCK_DIR/apk.calls" 'libelf1' 'retry does not record names in the world'

restore_setup
ou retry
want_rc 4 'retry outside idle'
ou restore
want_rc 0 'restore ok'
ou restore
want_rc 4 'second restore has nothing to do'

# pre-restore 75 waits without a limit
restore_setup
mkhook "$root/$user_hooks" 90-wait '[ "$1" = pre-restore ] && exit 75; exit 0'
uci_db openwrt-upgrade.main.retry_limit 1
for _ in 1 2 3; do
	ou restore
	want_rc 75 'pre-restore waits'
done
eq "$(cat "$(cfg phase)")" staged 'still staged after many waits'

# post-restore 75 is retried up to retry_limit, then a warning
restore_setup
mkhook "$root/$user_hooks" 90-late '[ "$1" = post-restore ] && exit 75; exit 0'
uci_db openwrt-upgrade.main.retry_limit 2
ou restore
want_rc 75 'post-restore retry 1'
ou restore
want_rc 75 'post-restore retry 2'
ou restore
want_rc 0 'post-restore gives up after the limit'
has "$(cfg warnings)" 'did not finish' 'give-up warning'
eq "$(cat "$(cfg phase)")" idle 'phase after give-up'
pass 'restore'

# ---------- feeds hook ----------

new_root
hook_feeds="$root/$builtin_hooks/20-feeds"
state_feeds="$test_dir/state-feeds"
rm -rf "$state_feeds"
mkdir -p "$state_feeds"
printf 'KEY\n' > "$root/etc/apk/keys/owned.pem"
printf 'KEY\n' > "$root/etc/apk/keys/custom.pem"
printf 'owned.pem\n' > "$MOCK_DIR/apk.owned-keys"
cat > "$root/etc/apk/repositories.d/custom.list" <<'EOF'
https://feeds.example.org/releases/25.12.5/packages/aarch64_generic/packages.adb
https://feeds.example.org/25.12/stable/25.12.50/x/packages.adb
https://feeds.example.org/snapshots/25.12.5.1/packages.adb
EOF
env OU_STATE_DIR="$state_feeds" OU_FROM_RELEASE=25.12.5 sh "$hook_feeds" pre-upgrade || fail 'feeds pre-upgrade'
[ -f "$state_feeds/keys/custom.pem" ] || fail 'unowned key is saved'
[ ! -e "$state_feeds/keys/owned.pem" ] || fail 'owned key must not be saved'
[ -f "$state_feeds/repositories.d/custom.list" ] || fail 'custom list is saved'
[ ! -e "$state_feeds/repositories.d/distfeeds.list" ] || fail 'distfeeds.list must not be saved'
eq "$(cat "$state_feeds/release")" 25.12.5 'release is saved'
rm -f "$root/etc/apk/keys/custom.pem" "$root/etc/apk/repositories.d/custom.list"
distfeeds_before=$(cat "$root/etc/apk/repositories.d/distfeeds.list")
env OU_STATE_DIR="$state_feeds" OU_TO_RELEASE=26.1.0 sh "$hook_feeds" pre-restore || fail 'feeds pre-restore'
[ -f "$root/etc/apk/keys/custom.pem" ] || fail 'key is restored'
restored="$root/etc/apk/repositories.d/custom.list"
has_line "$restored" 'https://feeds.example.org/releases/26.1.0/packages/aarch64_generic/packages.adb' 'release segment is rewritten'
has_line "$restored" 'https://feeds.example.org/26.1/stable/25.12.50/x/packages.adb' 'series segment is rewritten, a longer segment is not'
has_line "$restored" 'https://feeds.example.org/snapshots/25.12.5.1/packages.adb' 'partial segment is untouched'
eq "$(cat "$root/etc/apk/repositories.d/distfeeds.list")" "$distfeeds_before" 'distfeeds.list is not touched'
env OU_STATE_DIR="$state_feeds" OU_TO_RELEASE=25.12.6 sh "$hook_feeds" pre-restore || fail 'feeds pre-restore same series'
has_line "$restored" 'https://feeds.example.org/releases/25.12.6/packages/aarch64_generic/packages.adb' 'patch release is rewritten'
has_line "$restored" 'https://feeds.example.org/25.12/stable/25.12.50/x/packages.adb' 'same series is left alone'
# the feed of this project: the URL has the full release as a segment
rm -rf "$state_feeds"
mkdir -p "$state_feeds/repositories.d"
printf 'https://pipzic.example.org/openwrt-upgrade/25.12.5/packages.adb\n' > "$state_feeds/repositories.d/openwrt-upgrade.list"
printf '25.12.5\n' > "$state_feeds/release"
env OU_STATE_DIR="$state_feeds" OU_TO_RELEASE=25.12.6 sh "$hook_feeds" pre-restore || fail 'feeds pre-restore of the own feed'
has_line "$root/etc/apk/repositories.d/openwrt-upgrade.list" 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb' 'the feed of this project moves to the target release'
pass 'feeds hook'

# ---------- extroot hook ----------

new_root
hook_extroot="$root/$builtin_hooks/10-extroot"
state_ext="$root/etc/openwrt-upgrade/state/extroot"
mkdir -p "$state_ext"
cat > "$MOCK_DIR/fstab.show" <<'EOF'
fstab.@mount[0]=mount
fstab.@mount[0].target='/mnt/data'
fstab.@mount[0].uuid='data-uuid'
fstab.@mount[0].enabled='1'
fstab.@mount[1]=mount
fstab.@mount[1].target='/overlay'
fstab.@mount[1].uuid='u-1'
fstab.@mount[1].enabled='1'
EOF
uci_db 'fstab.@mount[0].uuid' data-uuid
uci_db 'fstab.@mount[0].enabled' 1
uci_db 'fstab.@mount[1].uuid' u-1
uci_db 'fstab.@mount[1].enabled' 1
mkdir -p "$root/sys/devices/pci0/usb1/1-1/block/sda/sda1" "$root/sys/class/block"
ln -s ../../devices/pci0/usb1/1-1/block/sda/sda1 "$root/sys/class/block/sda1"
printf '/dev/sda1: UUID="u-1" TYPE="f2fs" MOUNT="/overlay"\n' > "$MOCK_DIR/block.info"
ext() { rc=0; env OU_STATE_DIR="$state_ext" OU_BACKUP_ID=25.12.6-1 "$@" sh "$hook_extroot" "$EXT_EVENT" > "$out" 2> "$err" || rc=$?; }
EXT_EVENT=image-packages ext
want_rc 0 'extroot image-packages'
eq "$(tr '\n' ' ' < "$out")" 'block-mount kmod-fs-f2fs kmod-usb-storage kmod-usb3 ' 'extroot image packages for a USB f2fs disk'
rm -f "$root/sys/class/block/sda1"
EXT_EVENT=image-packages ext
eq "$(tr '\n' ' ' < "$out")" 'block-mount kmod-fs-f2fs ' 'no USB packages for a non-USB disk'
printf '/dev/sda1: UUID="u-1" TYPE="f2fs"\n' > "$MOCK_DIR/block.info"
EXT_EVENT=image-packages ext
eq "$(cat "$out")" '' 'inactive when the disk is not the mounted overlay'
printf '/dev/sda1: UUID="u-1" TYPE="f2fs" MOUNT="/overlay"\n' > "$MOCK_DIR/block.info"
EXT_EVENT=pre-upgrade ext
want_rc 0 'extroot pre-upgrade'
eq "$(cat "$state_ext/uuid")" u-1 'uuid is recorded from the /overlay mount, not from @mount[0]'
mkdir -p "$root/overlay/.openwrt-upgrade-backup-25.12.6-1"
EXT_EVENT=pre-upgrade ext
want_rc 1 'existing backup is refused'
rmdir "$root/overlay/.openwrt-upgrade-backup-25.12.6-1"
EXT_EVENT=pre-upgrade ext OU_EXTROOT_MIN_FREE_KB=999999999999
want_rc 1 'low free space is refused'
printf '/dev/sda1: UUID="u-1" TYPE="f2fs"\n' > "$MOCK_DIR/block.info"
EXT_EVENT=pre-upgrade ext
want_rc 0 'extroot pre-upgrade when inactive'
[ ! -e "$state_ext/uuid" ] || fail 'stale uuid record is removed'

# first boot: stage the disk
printf 'u-1\n' > "$state_ext/uuid"
printf '25.12.6-1\n' > "$(cfg backup-id)"
mkdir -p "$MOCK_DISK/upper/opt/app" "$MOCK_DISK/upper/etc" "$MOCK_DISK/work" "$MOCK_DISK/docker"
printf 'data\n' > "$MOCK_DISK/upper/opt/app/data"
printf 'old system\n' > "$MOCK_DISK/upper/etc/old"
printf 'docker image\n' > "$MOCK_DISK/docker/image"
mkdir -p "$root/overlay/upper/etc/config"
printf 'new config\n' > "$root/overlay/upper/etc/new-file"
printf 'config fstab\n' > "$root/overlay/upper/etc/config/fstab"
EXT_EVENT=firstboot ext
want_rc 3 'extroot firstboot asks for a reboot'
eq "$(cat "$MOCK_DISK_OUT/upper/opt/app/data")" data '/opt moves into the new layer'
eq "$(cat "$MOCK_DISK_OUT/upper/etc/new-file")" 'new config' 'new system is copied'
eq "$(cat "$MOCK_DISK_OUT/.openwrt-upgrade-backup-25.12.6-1/upper/etc/old")" 'old system' 'old layer is backed up'
eq "$(cat "$MOCK_DISK_OUT/docker/image")" 'docker image' 'docker data stays in place'
[ -f "$MOCK_DISK_OUT/.openwrt-upgrade-backup-25.12.6-1/ready" ] || fail 'ready marker'
eq "$(cat "$MOCK_DISK_OUT/upper/etc/openwrt-upgrade/phase")" staged 'phase on the new disk layer'
has "$MOCK_DIR/uci.calls" 'uci set fstab.@mount[1].enabled=0' 'mount is disabled while staging'
has "$MOCK_DIR/uci.calls" "set fstab.@mount[1].enabled=1" 'mount is enabled again'
has "$MOCK_DIR/uci.calls" 'uci -c ' 'new overlay fstab is edited'
has "$MOCK_DIR/mount.log" 'mount /dev/sda1' 'disk is mounted'
EXT_EVENT=pre-restore ext
want_rc 75 'pre-restore waits until the disk is the overlay'
printf '/dev/sda1: UUID="u-1" TYPE="f2fs" MOUNT="/overlay"\n' > "$MOCK_DIR/block.info"
EXT_EVENT=pre-restore ext
want_rc 0 'pre-restore passes once the disk is mounted'
# already mounted
printf '/dev/sda1 /overlay f2fs rw 0 0\n' > "$root/proc/mounts"
EXT_EVENT=firstboot ext
want_rc 1 'an active external overlay is not replaced'
mkdir -p "$root/overlay/.openwrt-upgrade-backup-25.12.6-1"
: > "$root/overlay/.openwrt-upgrade-backup-25.12.6-1/ready"
EXT_EVENT=firstboot ext
want_rc 0 'already staged disk is fine'
: > "$root/proc/mounts"
: > "$MOCK_DIR/block.info"
EXT_EVENT=firstboot ext
want_rc 75 'disk not visible yet: try again later'
rm -f "$state_ext/uuid"
EXT_EVENT=firstboot ext
want_rc 0 'extroot firstboot is inactive without a recorded disk'

# The hook must know every disk that the check before a flash accepts: a mount by label, by device
# or by a UUID in other letters would otherwise pass the check and leave the disk unprepared.
ext_case() {
	new_root
	mkdir -p "$state_ext" "$root/overlay/upper/etc/config" "$MOCK_DISK/upper/etc" "$MOCK_DISK/work"
	printf 'old system\n' > "$MOCK_DISK/upper/etc/old"
	printf 'new config\n' > "$root/overlay/upper/etc/new-file"
	printf 'config fstab\n' > "$root/overlay/upper/etc/config/fstab"
	printf '25.12.6-1\n' > "$(cfg backup-id)"
	ext_info=${EXT_INFO:-'/dev/sda1: UUID="Ab-1" LABEL="data" VERSION="1.16" MOUNT="/overlay" TYPE="f2fs"'}
	printf '/dev/sda2: UUID="u-9" LABEL="other" TYPE="ext4"\n%s\n' "$ext_info" > "$MOCK_DIR/block.info"
	printf "fstab.@mount[0]=mount\nfstab.@mount[0].target='/mnt/data'\nfstab.@mount[1]=mount\nfstab.@mount[1].target='/overlay'\n" > "$MOCK_DIR/fstab.show"
	uci_db 'fstab.@mount[0].uuid' u-9
	for kv in "$@"; do uci_db "fstab.@mount[1].${kv%%=*}" "${kv#*=}"; done
}
for section in 'label=data' 'device=/dev/sda1 enabled=1' 'device=sda1' 'uuid=aB-1 enabled=yes' 'uuid=Ab-1' 'label=data uuid=gone'; do
	# shellcheck disable=SC2086  # several options
	ext_case $section
	EXT_EVENT=image-packages ext
	want_rc 0 "$section: image-packages"
	eq "$(tr '\n' ' ' < "$out")" 'block-mount kmod-fs-f2fs ' "$section: the drivers of the disk go into the image"
	EXT_EVENT=pre-upgrade ext
	want_rc 0 "$section: pre-upgrade"
	eq "$(cat "$state_ext/uuid")" Ab-1 "$section: the UUID of the disk is recorded, not the fstab value"
	printf '%s\n' "$ext_info" | sed 's/ MOUNT="[^"]*"//' > "$MOCK_DIR/block.info"
	EXT_EVENT=firstboot ext
	want_rc 3 "$section: the first boot prepares the disk"
	eq "$(cat "$MOCK_DISK_OUT/.openwrt-upgrade-backup-25.12.6-1/upper/etc/old")" 'old system' "$section: the old layer is moved away"
	[ ! -e "$MOCK_DISK_OUT/upper/etc/old" ] || fail "$section: the old layer must not lie over the new firmware"
	eq "$(cat "$MOCK_DISK_OUT/upper/etc/new-file")" 'new config' "$section: the new system is copied"
	has "$MOCK_DIR/uci.calls" "set fstab.@mount[1].enabled=1" "$section: its own section is switched on"
	EXT_EVENT=pre-restore ext
	want_rc 75 "$section: pre-restore waits for the disk"
	printf '%s\n' "$ext_info" > "$MOCK_DIR/block.info"
	EXT_EVENT=pre-restore ext
	want_rc 0 "$section: pre-restore passes with the disk"
done
# an interrupted first boot leaves the mount switched off: the next try goes on
ext_case label=data enabled=0
printf 'Ab-1\n' > "$state_ext/uuid"
printf '/dev/sda1: UUID="Ab-1" LABEL="data" TYPE="f2fs"\n' > "$MOCK_DIR/block.info"
EXT_EVENT=firstboot ext
want_rc 3 'a mount that an interrupted try left switched off is used'
# not active: switched off (any spelling) or another disk
for section in 'label=data enabled=off' 'uuid=Ab-1 enabled=no' 'label=other' 'device=/dev/sdb1' 'enabled=1'; do
	# shellcheck disable=SC2086  # several options
	ext_case $section
	EXT_EVENT=image-packages ext
	eq "$(cat "$out")" '' "$section: no packages"
	EXT_EVENT=pre-upgrade ext
	want_rc 0 "$section: pre-upgrade"
	[ ! -e "$state_ext/uuid" ] || fail "$section: nothing is recorded"
done
# the disk is not in fstab any more when the new system starts
ext_case label=other
printf 'Ab-1\n' > "$state_ext/uuid"
EXT_EVENT=firstboot ext
want_rc 1 'first boot without a mount for the disk'
has "$err" 'no fstab mount for the external disk' 'first boot without a mount: the reason'
# without a UUID the disk cannot be found after the flash
EXT_INFO='/dev/sda1: LABEL="data" MOUNT="/overlay" TYPE="f2fs"' ext_case label=data
EXT_EVENT=pre-upgrade ext
want_rc 1 'a disk without a UUID stops the upgrade'
has "$err" 'has no UUID' 'a disk without a UUID: the reason'
# internal storage gets a new UUID with the flash: a label or a device does not make it an external disk
for section in 'label=rootfs_data' 'device=/dev/loop0'; do
	EXT_INFO='/dev/loop0: UUID="Ab-1" LABEL="rootfs_data" MOUNT="/overlay" TYPE="f2fs"' ext_case "$section"
	EXT_EVENT=pre-upgrade ext
	want_rc 0 "$section: pre-upgrade on internal storage"
	[ ! -e "$state_ext/uuid" ] || fail "$section: internal storage is not recorded"
done
EXT_INFO='/dev/sda1: UUID="Ab-1" LABEL="rootfs_data" MOUNT="/overlay" TYPE="f2fs"' ext_case uuid=Ab-1
EXT_EVENT=pre-upgrade ext
eq "$(cat "$state_ext/uuid")" Ab-1 'an external disk with the label rootfs_data is known by its UUID'
pass 'extroot hook'

# ---------- docker hook ----------

new_root
hook_docker="$root/$builtin_hooks/50-docker"
state_dock="$root/etc/openwrt-upgrade/state/docker"
mkdir -p "$state_dock"
dock() { rc=0; env OU_STATE_DIR="$state_dock" sh "$hook_docker" "$1" > "$out" 2> "$err" || rc=$?; }
printf 'dockerd\n' >> "$MOCK_DIR/apk.installed"
dock image-packages
eq "$(cat "$out")" '' 'no macvlan network: no extra package'
: > "$MOCK_DIR/macvlan"
dock image-packages
eq "$(cat "$out")" kmod-macvlan 'macvlan network needs kmod-macvlan'
dock pre-upgrade
want_rc 0 'docker pre-upgrade'
eq "$(cat "$state_dock/containers")" app1 'containers are saved'
eq "$(cat "$state_dock/networks")" 'app1 testnet 192.0.2.7' 'networks with static IPs are saved'
printf '#!/bin/sh\nexit 0\n' > "$root/etc/init.d/dockerd"
chmod 755 "$root/etc/init.d/dockerd"
: > "$MOCK_DIR/docker-down"
dock post-restore
want_rc 75 'docker not available yet'
rm -f "$MOCK_DIR/docker-down"
dock post-restore
want_rc 0 'docker post-restore'
[ -f "$MOCK_DIR/container-started" ] || fail 'container is started'
[ -f "$MOCK_DIR/network-connected" ] || fail 'static address is reattached'
rm -f "$state_dock/containers" "$state_dock/networks"
printf 'base-files\n' > "$MOCK_DIR/apk.installed"
printf 'old\n' > "$state_dock/containers"
dock pre-upgrade
[ ! -e "$state_dock/containers" ] || fail 'state is cleared when docker is not installed'
dock post-restore
want_rc 0 'docker post-restore without state'
pass 'docker hook'

# ---------- upgrade ----------

upgrade_setup() {
	new_root
	profile_ready
	printf 'dockerd\n' >> "$MOCK_DIR/apk.installed"
	cat > "$MOCK_DIR/apk.policy.curl" <<'EOF'
curl policy:
  8.5.0-r1:
    https://downloads.example.org/releases/25.12.6/packages/aarch64_generic/base/packages.adb
EOF
	uci_db openwrt-upgrade.main.image_package curl
	: > "$MOCK_DIR/macvlan"
}

upgrade_setup
ou upgrade 25.12.6
want_rc 0 'upgrade'
eq "$(cat "$(cfg phase)")" prepared 'phase is prepared'
eq "$(cat "$(cfg target-version)")" 25.12.6 'target version'
eq "$(cat "$(cfg from-release)")" 25.12.5 'from release'
grep -q '^25\.12\.6-[0-9]*$' "$(cfg backup-id)" || fail 'backup id format'
has "$MOCK_DIR/owut.log" 'download --version-to 25.12.6' 'owut download'
has "$MOCK_DIR/owut.log" '--clean-slate' 'clean slate'
has "$MOCK_DIR/owut.log" '--add curl kmod-macvlan' 'image set: UCI list and hook output'
has "$MOCK_DIR/owut.log" '--init-script /usr/libexec/openwrt-upgrade/firstboot' 'generic init script'
hasnt "$MOCK_DIR/owut.log" '--force' 'no --force for another version'
has "$MOCK_DIR/owut.log" 'install --image' 'owut install'
eq "$(cat "$root/etc/openwrt-upgrade/state/docker/networks")" 'app1 testnet 192.0.2.7' 'docker state is saved by the hook'
ou upgrade 25.12.6
want_rc 4 'second upgrade while prepared'

upgrade_setup
printf '1\n' > "$MOCK_DIR/owut.install-rc"
ou upgrade 25.12.5
want_rc 1 'failing owut install'
has "$MOCK_DIR/owut.log" '--force' 'same version needs --force'
eq "$(cat "$(cfg phase)")" idle 'phase returns to idle'
[ -s "$(cfg backup-id)" ] || fail 'backup id is written'

upgrade_setup
mkhook "$root/$user_hooks" 90-block '[ "$1" = pre-upgrade ] && { echo "warning: blocked by a test"; exit 1; }; exit 0'
ou upgrade 25.12.6
want_rc 1 'pre-upgrade hook failure'
eq "$(cat "$(cfg phase)")" idle 'phase stays idle'
hasnt "$MOCK_DIR/owut.log" 'install --image' 'nothing is flashed'
[ ! -e "$(cfg target-version)" ] || fail 'target version must not be written'

upgrade_setup
ou upgrade 1.2x
want_rc 2 'invalid version'
ou upgrade
want_rc 2 'missing version'
rm -f "$(cfg packages)"
ou upgrade 25.12.6
want_rc 1 'upgrade without a profile'
profile_ready
mkdir -p "$root/var/run/openwrt-upgrade.lock"
printf '%s\n' "$$" > "$root/var/run/openwrt-upgrade.lock/pid"
ou upgrade 25.12.6
want_rc 75 'busy lock'
rm -rf "$root/var/run/openwrt-upgrade.lock"
ou test-build 25.12.6
want_rc 0 'test-build'
has "$MOCK_DIR/owut.log" 'check --clean-slate' 'owut check'
pass 'upgrade'

# ---------- image size ----------

# ubi_fixture: NAND with UBI (generic board example,router): numbers measured on a real device.
ubi_fixture() {
	mkdir -p "$root/proc" "$root/sys/class/ubi/ubi0" "$root/sys/class/ubi/ubi0_0" "$root/sys/class/ubi/ubi0_1" "$root/sys/class/ubi/ubi0_2"
	cat > "$root/proc/mtd" <<'EOF'
dev:    size   erasesize  name
mtd0: 00100000 00020000 "BL2"
mtd1: 00080000 00020000 "u-boot-env"
mtd2: 00200000 00020000 "Factory"
mtd3: 00040000 00020000 "bdinfo"
mtd4: 00200000 00020000 "FIP"
mtd5: 04000000 00020000 "ubi"
EOF
	printf '512\n' > "$root/sys/class/ubi/ubi0/total_eraseblocks"
	printf '19\n' > "$root/sys/class/ubi/ubi0/reserved_for_bad"
	printf '126976\n' > "$root/sys/class/ubi/ubi0/eraseblock_size"
	printf '0\n' > "$root/sys/class/ubi/ubi0/avail_eraseblocks"
	printf 'kernel\n' > "$root/sys/class/ubi/ubi0_0/name"
	printf '4444160\n' > "$root/sys/class/ubi/ubi0_0/data_bytes"
	printf 'rootfs\n' > "$root/sys/class/ubi/ubi0_1/name"
	printf '4825088\n' > "$root/sys/class/ubi/ubi0_1/data_bytes"
	printf 'rootfs_data\n' > "$root/sys/class/ubi/ubi0_2/name"
	printf '52568064\n' > "$root/sys/class/ubi/ubi0_2/data_bytes"
}

# nor_fixture: SPI NOR with a firmware partition and a rootfs_data partition.
nor_fixture() {
	cat > "$root/proc/mtd" <<'EOF'
dev:    size   erasesize  name
mtd0: 00030000 00010000 "boot"
mtd1: 00010000 00010000 "config"
mtd2: 00f00000 00010000 "firmware"
mtd3: 00300000 00010000 "rootfs_data"
EOF
}

# (512 - 19 - 4) * 126976 - 2048 * 1024
ubi_capacity=59994112
ubi_current=9269248

new_root
eq "$(core_run flash_capacity)" unknown 'no mtd table: capacity unknown'
eq "$(core_run current_image_size)" unknown 'no mtd table: current image unknown'
ubi_fixture
eq "$(core_run flash_capacity)" "$ubi_capacity" 'UBI capacity'
eq "$(core_run current_image_size)" "$ubi_current" 'UBI current image is kernel plus rootfs'
uci_db openwrt-upgrade.main.min_overlay_kb 4096
eq "$(core_run flash_capacity)" $((ubi_capacity - 2048 * 1024)) 'overlay reserve comes from min_overlay_kb'
new_root
nor_fixture
eq "$(core_run flash_capacity)" 13631488 'NOR capacity is firmware minus the overlay reserve'
eq "$(core_run current_image_size)" 12582912 'NOR current image is firmware minus rootfs_data'
new_root
printf 'dev:    size   erasesize  name\n' > "$root/proc/mtd"
eq "$(core_run flash_capacity)" unknown 'storage without ubi or firmware mtd: unknown'
eq "$(core_run current_image_size)" unknown 'storage without ubi or firmware mtd: current image unknown'
new_root
ubi_fixture
printf '4444160\n' > "$root/sys/class/ubi/ubi0_1/data_bytes"
printf 'other\n' > "$root/sys/class/ubi/ubi0_1/name"
eq "$(core_run current_image_size)" unknown 'a missing rootfs volume makes the current image unknown'
pass 'flash capacity and current image'

# estimate with a fake package database of the running image
est_setup() {
	new_root
	profile_ready
	ubi_fixture
	printf '40000000\n' > "$root/sys/class/ubi/ubi0_1/data_bytes"
	mkdir -p "$root/rom/lib/apk/db"
	cat > "$root/rom/lib/apk/db/installed" <<'EOF'
C:Q1aaaa
P:base-files
V:1.0-r1
S:100000
I:300000

C:Q1bbbb
P:bigpkg
V:2.0-r1
S:30000000
I:90000000

C:Q1cccc
P:smallpkg
V:3.0-r1
S:5000
I:12000

EOF
	printf 'bigpkg\nsmallpkg\nnewpkg\n' > "$(cfg packages)"
	printf 'File-Size: 1234\n' > "$MOCK_DIR/apk.query.newpkg"
}
est_cur=44444160

est_setup
eq "$(core_run current_image_size)" "$est_cur" 'estimate fixture current image'
eq "$(core_run size_estimate 'bigpkg')" $((est_cur - 5000)) 'baked big package stays in the estimate'
eq "$(core_run size_estimate '')" $((est_cur - 30000000 - 5000)) 'restored big package leaves the estimate'
eq "$(core_run size_estimate 'bigpkg
newpkg')" $((est_cur - 5000 + 1234)) 'a new baked package adds its file size'
core_run size_estimate 'bigpkg
nosize' > "$out" 2> "$err"
eq "$(cat "$out")" unknown 'a package of unknown size makes the estimate unknown'
has "$err" 'nosize' 'the package of unknown size is named'
rm -f "$root/rom/lib/apk/db/installed"
eq "$(core_run size_estimate '' 2> /dev/null)" unknown 'no package list of the current image: unknown'
est_setup
uci_db openwrt-upgrade.main.image_package bigpkg
ou analyze --refresh
want_rc 0 'analyze with sizes'
has_line "$out" "capacity=$ubi_capacity" 'analyze capacity'
has_line "$out" "current_image=$est_cur" 'analyze current image'
has_line "$out" "estimate=$((est_cur - 5000))" 'analyze estimate'
has_line "$out" 'fits=yes' 'analyze fits'
uci_db openwrt-upgrade.main.min_overlay_kb 58000
ou analyze --refresh
want_rc 0 'analyze warns, never refuses'
has_line "$out" 'fits=no' 'analyze: estimate above capacity'
has "$err" 'move baked packages to restore' 'analyze: warning names the remedy'
new_root
ou analyze
has_line "$out" 'capacity=unknown' 'analyze with unknown storage'
has_line "$out" 'fits=unknown' 'analyze fits unknown'
pass 'size estimate'

# the size estimate counts them: the stock package stays in the image and is not subtracted
stock_rom_setup
ubi_fixture
printf '40000000\n' > "$root/sys/class/ubi/ubi0_1/data_bytes"
mkdir -p "$root/rom/lib/apk/db"
printf 'P:luci\nS:5\n\nP:luci-app-firewall\nS:50\n\n' > "$root/rom/lib/apk/db/installed"
printf 'luci\nluci-app-firewall\n' > "$root/rom/etc/apk/world"
ou analyze --refresh
has_line "$out" 'estimate=44444160' 'size: stock packages stay in the image estimate'
printf 'base-files\n' > "$root/rom/etc/apk/world"
ou analyze --refresh
has_line "$out" 'estimate=44444105' 'size: without stock extras the profile package leaves the image'
pass 'stock firmware packages in the size estimate'

# exact check after the download
size_setup() {
	new_root
	profile_ready
	ubi_fixture
	mkhook "$root/$user_hooks" 90-mark '[ "$1" = pre-upgrade ] && : > "$OU_ROOT/pre-upgrade-ran"; exit 0'
}

size_setup
printf '61000000\n' > "$MOCK_DIR/owut.image-size"
ou upgrade 25.12.6
want_rc 3 'oversized image is refused'
has "$err" '61000000' 'refusal shows the image size'
has "$err" "$ubi_capacity" 'refusal shows the capacity'
has "$err" 'image remove' 'refusal hints at moving packages to restore'
[ ! -e "$root/pre-upgrade-ran" ] || fail 'pre-upgrade hooks must not run for an oversized image'
[ ! -e "$OU_IMAGE" ] && [ ! -e "${OU_IMAGE%.*}-manifest.json" ] && [ ! -e "${OU_IMAGE%.*}.sha256sums" ] \
	|| fail 'oversized image and owut side files must be removed'
eq "$(cat "$(cfg phase)")" idle 'phase stays idle after the size refusal'
[ ! -e "$(cfg target-version)" ] || fail 'target version must not be written'
hasnt "$MOCK_DIR/owut.log" 'install --image' 'nothing is flashed'
printf '1000000\n' > "$MOCK_DIR/owut.image-size"
ou upgrade 25.12.6
want_rc 0 'image that fits'
[ -e "$root/pre-upgrade-ran" ] || fail 'pre-upgrade hooks run for an image that fits'

size_setup
printf '61000000\n' > "$MOCK_DIR/owut.image-size"
uci_db openwrt-upgrade.main.size_check 0
ou upgrade 25.12.6
want_rc 0 'size_check=0 only warns'
has "$err" 'warning:' 'size_check=0 prints a warning'
eq "$(cat "$(cfg phase)")" prepared 'size_check=0 continues'

new_root
printf '61000000\n' > "$MOCK_DIR/owut.image-size"
profile_ready
ou upgrade 25.12.6
want_rc 0 'unknown capacity does not refuse'
has "$err" 'capacity is unknown' 'unknown capacity is a warning'

# RAM check before the download
size_setup
printf 'MemAvailable:      29000 kB\n' > "$root/proc/meminfo"
ou upgrade 25.12.6
want_rc 3 'not enough RAM for the current image'
has "$err" 'not enough free memory' 'RAM refusal message'
hasnt "$MOCK_DIR/owut.log" download 'no download without enough RAM'
eq "$(cat "$(cfg phase)")" idle 'phase stays idle after the RAM refusal'
printf 'MemAvailable:      31000 kB\n' > "$root/proc/meminfo"
ou upgrade 25.12.6
want_rc 0 'enough RAM'
new_root
profile_ready
printf 'MemAvailable:      30000 kB\n' > "$root/proc/meminfo"
ou upgrade 25.12.6
want_rc 3 'unknown sizes use a 32 MiB floor'
printf 'MemAvailable:      40000 kB\n' > "$root/proc/meminfo"
ou upgrade 25.12.6
want_rc 0 'unknown sizes: enough RAM above the floor'

# test-build: default version, size lines, repositories mode
size_setup
cat > "$MOCK_DIR/owut.dump" <<'JSON'
{
  "device": {"arch": "aarch64_generic", "target": "example/target", "board": "example,router", "fstype": "squashfs"},
  "server_limits": {"max_rootfs_size": 536870912},
  "release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}
}
JSON
ou test-build
want_rc 0 'test-build without a version'
has "$MOCK_DIR/owut.log" '--version-to 25.12.6' 'default version is the latest of the branch'
has_line "$out" 'target_version=25.12.6' 'test-build prints the target version'
has_line "$out" "capacity=$ubi_capacity" 'test-build prints the capacity'
has_line "$out" "current_image=$ubi_current" 'test-build prints the current image size'
has_line "$out" 'image_size=6' 'test-build prints the exact image size'
has_line "$out" 'fits=yes' 'test-build fits'
has_line "$out" 'ram=ok' 'test-build reports the memory check'
[ ! -e "$OU_IMAGE" ] && [ ! -e "${OU_IMAGE%.*}-manifest.json" ] && [ ! -e "${OU_IMAGE%.*}.sha256sums" ] \
	|| fail 'test-build removes the downloaded image and owut side files'
eq "$(cat "$(cfg phase)")" idle 'test-build leaves the phase alone'
hasnt "$MOCK_DIR/owut.log" 'install --image' 'test-build flashes nothing'
[ ! -e "$root/pre-upgrade-ran" ] || fail 'test-build must not run pre-upgrade hooks'
printf '61000000\n' > "$MOCK_DIR/owut.image-size"
ou test-build 25.12.6
want_rc 3 'test-build refuses an oversized image'
has_line "$out" 'fits=no' 'test-build fits=no'
[ ! -e "$OU_IMAGE" ] || fail 'test-build removes an oversized image'
printf 'ERROR: build failed: 529 server overload, queue contains too many build requests: 201\n' > "$MOCK_DIR/owut.download-err"
ou test-build 25.12.6
want_rc 1 'test-build when the image server is overloaded'
has "$err" 'the image server is overloaded' 'an overloaded image server is named'
has "$err" 'too many build requests' 'the owut output is still shown'
printf 'ERROR: the request is invalid\n' > "$MOCK_DIR/owut.download-err"
ou test-build 25.12.6
want_rc 1 'test-build when the download fails'
has "$err" 'firmware download failed' 'another download failure keeps the plain message'
rm -f "$MOCK_DIR/owut.download-err"
[ ! -e "$OU_IMAGE" ] || fail 'a failed download leaves no image'
ou test-build 1.2x
want_rc 2 'test-build rejects a bad version'
rm -rf "$root/var/run/openwrt-upgrade/cache"
printf '1\n' > "$MOCK_DIR/owut.dump-rc"
ou test-build
want_rc 1 'test-build without a version fails when owut dump fails'
rm -f "$MOCK_DIR/owut.dump-rc"
printf 'prepared\n' > "$(cfg phase)"
ou test-build 25.12.6
want_rc 4 'test-build during an upgrade'
printf 'idle\n' > "$(cfg phase)"
rm -rf "$root/var/run/openwrt-upgrade/cache"
core_run eval 'default_version; printf "%s\n" "$DEFAULT_VERSION"' > "$out"
eq "$(cat "$out")" 25.12.6 'default_version'
# every owut call disables the repositories
if grep -vF -- '--repositories-mode disable' "$MOCK_DIR/owut.log" > "$out"; then fail "owut call without --repositories-mode disable: $(cat "$out")"; fi
size_setup
ou upgrade 25.12.6
want_rc 0 'upgrade for the repositories mode check'
if grep -vF -- '--repositories-mode disable' "$MOCK_DIR/owut.log" > "$out"; then fail "owut call without --repositories-mode disable: $(cat "$out")"; fi
has "$MOCK_DIR/owut.log" 'check --clean-slate' 'upgrade runs the same owut check as test-build'
has "$MOCK_DIR/owut.log" 'download --version-to 25.12.6' 'download is called'
has "$MOCK_DIR/owut.log" 'install --image' 'install is called'
pass 'image size check'

# ---------- light check ----------

# versions_setup: running 25.12.2, releases of two branches known.
versions_setup() {
	new_root
	printf "DISTRIB_RELEASE='25.12.2'\n" > "$root/etc/openwrt_release"
	cat > "$MOCK_DIR/owut.dump" <<'JSON'
{
  "release": {"branch": "25.12", "branches": {
    "24.10": {"latest": "24.10.9", "versions": ["24.10.8", "24.10.9", "24.10.10-rc1"]},
    "25.12": {"latest": "25.12.6", "versions": ["25.12.1", "25.12.2", "25.12.3", "25.12.5", "25.12.6", "25.12.7-rc1"]},
    "26.06": {"latest": "26.06.1", "versions": ["26.06.0", "26.06.1", "26.06.2-rc2"]},
    "27.01": {"latest": "27.01.0", "versions": ["27.01.0"]},
    "SNAPSHOT": {"latest": "SNAPSHOT", "versions": ["SNAPSHOT"]}
  }}
}
JSON
	: > "$MOCK_DIR/owut.log"
}

versions_setup
ou check
want_rc 0 'check'
has_line "$out" 'current_version=25.12.2' 'check: current version'
has_line "$out" 'current_branch=25.12' 'check: current branch'
has_line "$out" 'latest_in_branch=25.12.6' 'check: latest in the branch'
has_line "$out" 'upgrade_available=yes' 'check: an upgrade exists'
eq "$(grep '^version=' "$out" | tr '\n' ' ')" 'version=25.12.3 version=25.12.5 version=25.12.6 version=26.06.1 ' 'check: newer versions of the branch, then the latest of the next branch only'
has_line "$out" 'cache=miss' 'check: first call is a miss'
hasnt "$out" 'rc' 'check lists no release candidate'
hasnt "$out" SNAPSHOT 'check lists no snapshot'
if grep -q -e download -e '^check ' "$MOCK_DIR/owut.log"; then fail 'the light check must not build or download anything'; fi
hasnt "$MOCK_DIR/owut.log" '--add' 'the light check collects no packages'
[ ! -e "$OU_IMAGE" ] || fail 'the light check builds no image'
# the cache is served without a new owut call, until it expires or --refresh
: > "$MOCK_DIR/owut.log"
ou check
want_rc 0 'cached check'
has_line "$out" 'cache=hit' 'check: second call is a hit'
has_line "$out" 'version=26.06.1' 'check: cached versions'
[ ! -s "$MOCK_DIR/owut.log" ] || fail 'a cache hit must not call owut'
( OU_NOW=$(( $(date +%s) + 600 )); export OU_NOW; ou check )
has_line "$out" 'cache=hit' 'check: the cache is still valid after 10 minutes'
( OU_NOW=$(( $(date +%s) + 1000 )); export OU_NOW; ou check )
has_line "$out" 'cache=miss' 'check: the cache expires after 15 minutes'
has "$MOCK_DIR/owut.log" 'dump' 'check: an expired cache reads the data again'
: > "$MOCK_DIR/owut.log"
ou check --refresh
has_line "$out" 'cache=miss' 'check --refresh recomputes'
has "$MOCK_DIR/owut.log" 'dump' 'check --refresh asks owut'
ou check 25.12.6
want_rc 2 'check takes no version'
ou check --refresh extra
want_rc 2 'check takes one option'
# a release candidate sees its final release and newer versions; a snapshot gets no list
versions_setup
printf "DISTRIB_RELEASE='25.12.5-rc1'\n" > "$root/etc/openwrt_release"
ou check
want_rc 0 'check on a release candidate'
has_line "$out" 'current_version=25.12.5-rc1' 'check rc: current version'
eq "$(grep '^version=' "$out" | tr '\n' ' ')" 'version=25.12.5 version=25.12.6 version=26.06.1 ' 'check rc: the final release and newer versions'
versions_setup
printf "DISTRIB_RELEASE='SNAPSHOT'\n" > "$root/etc/openwrt_release"
ou check
want_rc 0 'check on a snapshot'
has_line "$out" 'upgrade_available=no' 'check snapshot: no version list'
# nothing newer: the router has the latest release
versions_setup
printf "DISTRIB_RELEASE='25.12.6'\n" > "$root/etc/openwrt_release"
cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
ou check
want_rc 0 'check with the latest version'
has_line "$out" 'upgrade_available=no' 'check: nothing newer'
has_line "$out" 'latest_in_branch=25.12.6' 'check: latest equals the current version'
no_line "$out" 'version=25.12.6' 'check: the current version is not offered'
# a router on the newest branch still sees newer versions of its own branch only
versions_setup
printf "DISTRIB_RELEASE='27.01.0'\n" > "$root/etc/openwrt_release"
sed 's/"branch": "25.12"/"branch": "27.01"/' "$MOCK_DIR/owut.dump" > "$MOCK_DIR/owut.dump.new"
mv "$MOCK_DIR/owut.dump.new" "$MOCK_DIR/owut.dump"
ou check
has_line "$out" 'upgrade_available=no' 'check: no next branch'
# the release data cannot be read: exit 1, nothing cached
versions_setup
printf '1\n' > "$MOCK_DIR/owut.dump-rc"
ou check
want_rc 1 'check fails when owut dump fails'
has "$err" 'cannot read the release data' 'check explains the failure'
[ ! -e "$root/var/run/openwrt-upgrade/cache/versions.cache" ] || fail 'a failure is not cached'
rm -f "$MOCK_DIR/owut.dump-rc"
printf 'not json\n' > "$MOCK_DIR/owut.dump"
ou check
want_rc 1 'check fails on unreadable release data'
# the check works during an upgrade and takes no lock
versions_setup
printf 'prepared\n' > "$(cfg phase)"
ou check
want_rc 0 'check during an upgrade'
mkdir -p "$root/var/run/openwrt-upgrade.lock"
printf '%s\n' "$$" > "$root/var/run/openwrt-upgrade.lock/pid"
ou check --refresh
want_rc 0 'check while another operation holds the lock'
rm -rf "$root/var/run/openwrt-upgrade.lock"
# status board data and the option of the page
new_root
mkdir -p "$root/tmp/sysinfo"
printf 'example,router\n' > "$root/tmp/sysinfo/board_name"
printf "DISTRIB_DESCRIPTION='OpenWrt 25.12.5 r12345-abcdef'\n" >> "$root/etc/openwrt_release"
uci_db openwrt-upgrade.main.image_package 'curl kmod-macvlan'
ou status
has_line "$out" 'board=example,router' 'status: board'
has_line "$out" 'release_name=OpenWrt 25.12.5 r12345-abcdef' 'status: release name'
has_line "$out" 'baked=2' 'status: number of baked packages'
has_line "$out" 'check_on_open=1' 'status: check on open is on by default'
has_line "$out" 'size_check=1' 'status: size check is on by default'
has_line "$out" 'capacity=unknown' 'status: capacity'
uci_db openwrt-upgrade.main.check_on_open 0
ou status
has_line "$out" 'check_on_open=0' 'status: check on open can be switched off'
has "$files/etc/config/openwrt-upgrade" "option check_on_open '1'" 'the default config switches the check on'
rm -f "$root/tmp/sysinfo/board_name"
printf '{"board_name":"example,other"}\n' > "$MOCK_DIR/ubus.board"
ou status
has_line "$out" 'board=example,other' 'status: board from ubus'
has_line "$out" 'built_for=' 'status: no release file, no release'
printf '25.12.5\n' > "$root/usr/share/openwrt-upgrade/release"
ou status
has_line "$out" 'built_for=25.12.5' 'status: the release the package was built for'
pass 'light check'

# ---------- owut without --repositories-mode (OpenWrt 25.12.0 to 25.12.5) ----------

# The owut of those releases rejects the option; the tool passes it only when the usage text lists it.
size_setup
: > "$MOCK_DIR/owut.old"
cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
ou check
want_rc 0 'check with the old owut'
has_line "$out" 'latest_in_branch=25.12.6' 'old owut: the light check works'
ou upgrade 25.12.6
want_rc 0 'upgrade with the old owut'
hasnt "$MOCK_DIR/owut.log" '--repositories-mode' 'old owut: the option is not passed'
has "$MOCK_DIR/owut.log" 'check --clean-slate' 'old owut: check is run'
has "$MOCK_DIR/owut.log" 'download --version-to 25.12.6' 'old owut: download is run'
has "$MOCK_DIR/owut.log" 'install --image' 'old owut: install is run'
has "$out" 'The router now flashes and reboots (twice when extroot is used)' 'upgrade says what happens next'
size_setup
cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
ou check
want_rc 0 'check with the new owut'
has "$MOCK_DIR/owut.log" 'dump --repositories-mode disable' 'new owut: the option is passed'
# the reason owut gives is part of the error
size_setup
: > "$MOCK_DIR/owut.old"
printf '1\n' > "$MOCK_DIR/owut.dump-rc"
printf 'ERROR: ubus: Unable to connect to ubus socket\nsecond line\n' > "$MOCK_DIR/owut.dump-err"
ou check
want_rc 1 'owut dump fails'
has "$err" 'cannot read the release data: ERROR: ubus: Unable to connect to ubus socket; second line' 'check shows what owut said'
ou test-build
want_rc 1 'test-build without a version, owut dump fails'
has "$err" 'cannot find the latest release of the current branch: ERROR: ubus: Unable to connect' 'test-build shows what owut said'
pass 'owut options'

# ---------- third-party feeds and the image server (owut without --repositories-mode) ----------

# The stock owut of 25.12.6 sends every repository to the image server, which refuses a third-party one.
# The tool shows owut distfeeds.list only while check and download run (a bind mount), and undoes it.
asu_setup() {
	size_setup
	: > "$MOCK_DIR/owut.old"
	: > "$MOCK_DIR/owut.asu"
	printf 'https://pipzic.example.org/openwrt-upgrade/25.12.5/packages.adb\n' > "$root/etc/apk/repositories.d/openwrt-upgrade.list"
	printf 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
}
asu_setup
repo_src=$(cat "$root/etc/apk/repositories.d/distfeeds.list")
ou test-build 25.12.6
want_rc 0 'test-build with a third-party feed and an owut that sends repositories'
has "$MOCK_DIR/owut.seen" 'check saw: distfeeds.list' 'owut check sees the official list only'
has "$MOCK_DIR/owut.seen" 'download saw: distfeeds.list' 'owut download sees the official list only'
hasnt "$MOCK_DIR/owut.seen" 'openwrt-upgrade.list' 'the third-party list is hidden from owut'
eq "$(grep -c '^mount -o bind' "$MOCK_DIR/mount.log")" 2 'one bind mount per owut call'
eq "$(grep -c '^umount ' "$MOCK_DIR/mount.log")" 2 'one unmount per owut call'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after test-build'
if grep -q 'bind' "$root/proc/mounts"; then fail 'the mounts file shows a leftover mount'; fi
has_line "$root/etc/apk/repositories.d/openwrt-upgrade.list" 'https://pipzic.example.org/openwrt-upgrade/25.12.5/packages.adb' 'the list file is untouched'
eq "$(cat "$root/etc/apk/repositories.d/distfeeds.list")" "$repo_src" 'distfeeds.list is untouched'
ou upgrade 25.12.6
want_rc 0 'upgrade with a third-party feed and an owut that sends repositories'
has "$MOCK_DIR/owut.log" 'install --image' 'install is run'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after upgrade'
# owut install talks to no image server: the lists are not hidden for it
eq "$(grep -c '^mount -o bind' "$MOCK_DIR/mount.log")" 4 'upgrade hides the lists for check and download only'
# failure: the cause is in the error, the mount is undone
asu_setup
printf 'ERROR: build failed: 400 Repository not allowed: https://pipzic.example.org/openwrt-upgrade/25.12.7/packages.adb\n' > "$MOCK_DIR/owut.download-err"
ou test-build 25.12.6
want_rc 1 'download fails'
has "$err" 'firmware download failed: ERROR: build failed: 400 Repository not allowed: https://pipzic.example.org/openwrt-upgrade/25.12.7/packages.adb' 'the refused repository is in the error'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after a failed download'
# the mount fails
asu_setup
: > "$MOCK_DIR/bind.fail"
ou test-build 25.12.6
want_rc 1 'mount fails'
has "$err" 'cannot hide the third-party feed lists from owut' 'a failed mount is an error'
hasnt "$MOCK_DIR/owut.log" 'check' 'owut is not run when the lists could not be hidden'
rm -f "$MOCK_DIR/bind.fail"
# a mount already on the path is refused
asu_setup
printf 'tmpfs %s tmpfs rw 0 0\n' "$root/etc/apk/repositories.d" > "$root/proc/mounts"
ou test-build 25.12.6
want_rc 1 'a mount is already on the feed directory'
has "$err" 'already mounted on' 'the refusal says why'
hasnt "$MOCK_DIR/mount.log" 'bind' 'nothing is mounted over a foreign mount'
hasnt "$MOCK_DIR/owut.log" 'check' 'owut is not run'
# an unmount that fails: said clearly (lazy unmount is tried too)
asu_setup
: > "$MOCK_DIR/bind.stuck"
ou test-build 25.12.6
want_rc 1 'unmount fails'
has "$err" 'cannot unmount' 'the stuck mount is reported'
has "$MOCK_DIR/mount.log" 'umount -l' 'a lazy unmount is tried'
# a stuck unmount is reported once, although the EXIT trap tries again
eq "$(grep -c 'cannot unmount' "$err")" 1 'the stuck unmount is said once'
rm -f "$MOCK_DIR/bind.stuck"
# owut dump (the light check) with a third-party list: it works and nothing is mounted for it
asu_setup
cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
ou check
want_rc 0 'check with a third-party list and the old owut'
has_line "$out" 'latest_in_branch=25.12.6' 'the light check works with a third-party list'
[ ! -s "$MOCK_DIR/mount.log" ] || hasnt "$MOCK_DIR/mount.log" 'bind' 'dump hides nothing'
# a TERM that reaches the tool while owut runs: the exit trap unmounts. The mock owut sends it to the
# tool (its pid is in the lock) and then fails.
asu_setup
: > "$MOCK_DIR/owut.term"
ou test-build 25.12.6
want_rc 1 'test-build ends on TERM'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after a signal'
if grep -q 'bind' "$root/proc/mounts"; then fail 'the mounts file shows a leftover mount after a signal'; fi
rm -f "$MOCK_DIR/owut.term"
# any other exit path of the tool, here a failing download of upgrade
asu_setup
printf 'ERROR: boom\n' > "$MOCK_DIR/owut.download-err"
ou upgrade 25.12.6
want_rc 1 'upgrade with a failing download'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after a failed upgrade'
# a failing hide on upgrade stops it before owut runs
asu_setup
: > "$MOCK_DIR/bind.fail"
ou upgrade 25.12.6
want_rc 1 'upgrade when the lists cannot be hidden'
has "$err" 'cannot hide the third-party feed lists' 'upgrade says the hide failed'
hasnt "$MOCK_DIR/owut.log" 'install' 'nothing is installed'
[ ! -f "$MOCK_DIR/bind.active" ] || fail 'no bind mount is left after a failed hide'
rm -f "$MOCK_DIR/bind.fail"
# with --repositories-mode nothing is hidden
size_setup
: > "$MOCK_DIR/owut.asu"
printf 'https://pipzic.example.org/openwrt-upgrade/25.12.5/packages.adb\n' > "$root/etc/apk/repositories.d/openwrt-upgrade.list"
printf 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
ou test-build 25.12.6
want_rc 0 'test-build with --repositories-mode'
has "$MOCK_DIR/owut.log" 'check --clean-slate' 'check is run'
[ ! -s "$MOCK_DIR/mount.log" ] || hasnt "$MOCK_DIR/mount.log" 'bind' 'nothing is hidden when owut has the option'
# without a third-party list nothing is hidden either
asu_setup
rm -f "$root/etc/apk/repositories.d/openwrt-upgrade.list"
ou test-build 25.12.6
want_rc 0 'test-build without a third-party list'
[ ! -s "$MOCK_DIR/mount.log" ] || hasnt "$MOCK_DIR/mount.log" 'bind' 'nothing is hidden without a third-party list'
pass 'owut and third-party feeds'

# ---------- feeds of the target release ----------

feeds_setup() {
	size_setup
	cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
	printf 'https://pipzic.example.org/openwrt-upgrade/25.12.5/packages.adb\n' > "$root/etc/apk/repositories.d/openwrt-upgrade.list"
	printf '# other feed\n@tag https://feeds.example.org/25.12.5/packages.adb\n\n' > "$root/etc/apk/repositories.d/other.list"
	printf 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb\nhttps://feeds.example.org/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
}

feeds_setup
ou check
want_rc 0 'check with ready feeds'
has_line "$out" 'feeds_missing=' 'check: every feed has the new release'
has "$MOCK_DIR/wget.log" 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb' 'the own feed index of the target release is fetched'
has "$MOCK_DIR/wget.log" 'https://feeds.example.org/25.12.6/packages.adb' 'the @tag of a repository line is ignored'
feeds_setup
printf 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
ou check
has_line "$out" 'feeds_missing=25.12.6:other.list' 'check names the feed that has no index yet'
ou test-build 25.12.6
want_rc 0 'test-build with a feed missing'
has "$err" 'the feed in other.list has no packages for OpenWrt 25.12.6' 'test-build warns about another feed'
has_line "$out" 'feeds_missing=other.list' 'test-build reports the missing feed'
# a missing third-party feed refuses the upgrade by default, before anything is built
rm -f "$MOCK_DIR/owut.log"
ou upgrade 25.12.6
want_rc 1 'upgrade refused with another feed missing'
has "$err" 'feeds_missing: the feeds in other.list have no packages for OpenWrt 25.12.6' 'the refusal names the feed and the release'
has "$err" '--ignore-missing-feeds' 'the refusal names the option'
eq "$(cat "$(cfg phase)")" idle 'the refusal leaves the phase idle'
[ ! -e "$(cfg warnings)" ] || fail 'the refusal writes no warning'
[ ! -e "$MOCK_DIR/owut.log" ] || hasnt "$MOCK_DIR/owut.log" download 'nothing is downloaded when a feed is missing'
# every missing feed is named
printf 'https://feeds2.example.org/25.12.5/packages.adb\n' > "$root/etc/apk/repositories.d/third.list"
ou upgrade 25.12.6
want_rc 1 'upgrade refused with two feeds missing'
has "$err" 'the feeds in other.list, third.list have no packages' 'the refusal names every feed'
rm -f "$root/etc/apk/repositories.d/third.list"
# the option proceeds for the other feeds and keeps the warning
ou upgrade --ignore-missing-feeds 25.12.6
want_rc 0 'upgrade with another feed missing and the option'
has "$(cfg warnings)" 'the feed in other.list has no packages for OpenWrt 25.12.6' 'upgrade keeps a warning about another feed'
eq "$(cat "$(cfg phase)")" prepared 'the option flashes without the missing feed'
ou upgrade --ignore-missing-feeds
want_rc 2 'the option needs a version'
has "$err" 'usage: openwrt-upgrade upgrade [--ignore-missing-feeds] <version>' 'upgrade usage'
# the own feed missing: refused before anything is built
feeds_setup
printf 'https://feeds.example.org/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
ou upgrade 25.12.6
want_rc 1 'upgrade refused without the own feed'
has "$err" 'the openwrt-upgrade feed (openwrt-upgrade.list) has no packages for OpenWrt 25.12.6 yet' 'refusal names the feed and the release'
eq "$(cat "$(cfg phase)")" idle 'the refusal leaves the phase idle'
hasnt "$MOCK_DIR/owut.log" download 'nothing is downloaded when the own feed is missing'
# the option does not skip this project's own feed
ou upgrade --ignore-missing-feeds 25.12.6
want_rc 1 'the option does not skip the own feed'
has "$err" 'the openwrt-upgrade feed (openwrt-upgrade.list) has no packages for OpenWrt 25.12.6 yet' 'the own feed is still named'
hasnt "$err" 'feeds_missing:' 'the own feed refusal is not the other-feeds refusal'
printf '' > "$MOCK_DIR/wget.ok"
ou upgrade --ignore-missing-feeds 25.12.6
want_rc 1 'own and other feeds missing with the option'
has "$err" 'the openwrt-upgrade feed' 'the own feed wins'
eq "$(cat "$(cfg phase)")" idle 'still idle'
ou test-build 25.12.6
want_rc 0 'test-build only warns about the own feed'
has "$err" 'the openwrt-upgrade feed (openwrt-upgrade.list) has no packages' 'test-build warns about the own feed'
# the same version needs no look at the feeds
feeds_setup
: > "$MOCK_DIR/wget.ok"
ou upgrade 25.12.5
want_rc 0 'a reflash of the same version does not check the feeds'
# a URL without the release is not checked
feeds_setup
printf 'https://feeds.example.org/stable/packages.adb\n' > "$root/etc/apk/repositories.d/other.list"
: > "$MOCK_DIR/wget.ok"
printf 'https://pipzic.example.org/openwrt-upgrade/25.12.6/packages.adb\n' > "$MOCK_DIR/wget.ok"
ou upgrade 25.12.6
want_rc 0 'a feed URL without a release is not checked'
pass 'feeds of the target release'

# ---------- extroot in the saved settings ----------

# extroot_setup: a router that runs on /dev/sda1 (f2fs, uuid u-1) mounted on /overlay. The fstab has
# an unrelated data mount as @mount[0]; each test adds the /overlay section (or not) as @mount[1].
extroot_setup() {
	size_setup
	cat > "$MOCK_DIR/owut.dump" <<'JSON'
{"release": {"branch": "25.12", "branches": {"25.12": {"latest": "25.12.6", "versions": ["25.12.5", "25.12.6"]}}}}
JSON
	printf '/dev/sda1: UUID="U-1" LABEL="data" TYPE="f2fs" MOUNT="/overlay"\n/dev/sda2: UUID="u-9" TYPE="ext4"\n' > "$MOCK_DIR/block.info"
	printf "fstab.@mount[0]=mount\nfstab.@mount[0].target='/mnt/data'\nfstab.@mount[0].uuid='u-9'\n" > "$MOCK_DIR/fstab.show"
	uci_db 'fstab.@mount[0].uuid' u-9
}
# extroot_section <options...>: adds @mount[1] with target /overlay and the options (key=value).
extroot_section() {
	printf "fstab.@mount[1]=mount\nfstab.@mount[1].target='/overlay'\n" >> "$MOCK_DIR/fstab.show"
	for kv in "$@"; do uci_db "fstab.@mount[1].${kv%%=*}" "${kv#*=}"; done
}
# extroot_refused: the upgrade stops before anything is changed.
extroot_refused() {
	rm -f "$MOCK_DIR/owut.log"
	printf 'old log\n' > "$(cfg upgrade.log)"
	ou upgrade 25.12.6
	want_rc 1 "$1 (exit code)"
	has "$err" 'openwrt-upgrade: extroot_not_saved: the router runs from the external disk /dev/sda1' "$1: the message"
	has "$err" 'Nothing was flashed' "$1: nothing was flashed is said"
	eq "$(cat "$(cfg phase)")" idle "$1: the phase stays idle"
	eq "$(cat "$(cfg upgrade.log)")" 'old log' "$1: the log is untouched"
	[ ! -e "$(cfg target-version)" ] || fail "$1: the target version must not be written"
	[ ! -e "$MOCK_DIR/owut.log" ] || fail "$1: owut must not run"
	[ ! -e "$root/pre-upgrade-ran" ] || fail "$1: no hook runs"
}

# the home setup: an enabled /overlay mount with the uuid of the disk (any letter case); f2fs
extroot_setup
extroot_section uuid=u-1 enabled=1
ou upgrade 25.12.6
want_rc 0 'extroot with a matching enabled section'
eq "$(cat "$(cfg phase)")" prepared 'the upgrade goes on'
hasnt "$err" extroot_not_saved 'no refusal for a saved extroot'
ou status
has_line "$out" 'extroot_saved=yes' 'status: the extroot is saved'
hasnt "$out" 'extroot_device=' 'status: no device line when fine'
# no enabled option means enabled (the uci default)
extroot_setup
extroot_section uuid=u-1
ou upgrade 25.12.6
want_rc 0 'a section without the enabled option counts as enabled'
# the section is found by label or by device too, wherever it stands in the file
extroot_setup
extroot_section label=data
ou upgrade 25.12.6
want_rc 0 'the section names the disk by label'
extroot_setup
extroot_section device=/dev/sda1 enabled=1
ou upgrade 25.12.6
want_rc 0 'the section names the disk by device'

# section missing
extroot_setup
extroot_refused 'no /overlay section'
has "$err" '/etc/config/fstab has no /overlay mount for it' 'missing section: the reason'
has "$err" "uci set fstab.@mount[-1].uuid='U-1'" 'missing section: the fix names the uuid of the disk'
has "$err" "uci add fstab mount" 'missing section: the fix adds the mount'
has "$err" "target='/overlay'" 'missing section: the fix sets the target'
has "$err" 'uci commit fstab' 'missing section: the fix commits'
# section disabled
extroot_setup
extroot_section uuid=u-1 enabled=0
extroot_refused 'disabled section'
has "$err" 'switched off' 'disabled section: the reason'
has "$err" "uci set fstab.@mount[1].enabled='1'" 'disabled section: the fix enables that section'
# a second enabled section for the disk wins over a disabled one
extroot_setup
extroot_section uuid=u-1 enabled=0
printf "fstab.@mount[2]=mount\nfstab.@mount[2].target='/overlay'\n" >> "$MOCK_DIR/fstab.show"
uci_db 'fstab.@mount[2].uuid' u-1
ou upgrade 25.12.6
want_rc 0 'an enabled section is found after a disabled one'
# section for another disk
extroot_setup
extroot_section uuid=other-uuid enabled=1
extroot_refused 'other uuid'
has "$err" 'names a different disk' 'other uuid: the reason'
# only a switched-off section for another disk (like the placeholders OpenWrt ships): no enabled mount for it
extroot_setup
extroot_section uuid=other-uuid enabled=0
extroot_refused 'disabled placeholder for another disk'
has "$err" '/etc/config/fstab has no /overlay mount for it' 'disabled placeholder: the reason'
hasnt "$err" 'names a different disk' 'disabled placeholder: not called a different disk'
# a section without any identification of a disk
extroot_setup
extroot_section enabled=1
extroot_refused 'section without a disk'
# a data mount (not /overlay) that names the disk does not count
extroot_setup
printf "fstab.@mount[1]=mount\nfstab.@mount[1].target='/mnt/sda1'\n" >> "$MOCK_DIR/fstab.show"
uci_db 'fstab.@mount[1].uuid' u-1
extroot_refused 'a data mount of the disk'
# no uci data at all (no fstab)
extroot_setup
: > "$MOCK_DIR/fstab.show"
extroot_refused 'empty fstab'

# check and test-build only report
extroot_setup
ou check
want_rc 0 'check with an unsaved extroot'
has_line "$out" 'extroot_saved=no' 'check reports extroot_saved=no'
has_line "$out" 'extroot_device=/dev/sda1' 'check reports the device'
has_line "$out" 'extroot_uuid=U-1' 'check reports the uuid'
has "$err" 'warning: extroot_saved=no: the router runs from the external disk /dev/sda1' 'check warns'
ou test-build 25.12.6
want_rc 0 'test-build with an unsaved extroot'
has_line "$out" 'extroot_saved=no' 'test-build reports extroot_saved=no'
has "$err" 'warning: extroot_saved=no: the router runs from the external disk /dev/sda1' 'test-build warns'
has "$err" 'the upgrade would be refused' 'test-build says the upgrade is refused'
ou status
has_line "$out" 'extroot_saved=no' 'status reports extroot_saved=no'
has_line "$out" 'extroot_uuid=U-1' 'status reports the uuid'
extroot_section uuid=u-1 enabled=1
ou check
has_line "$out" 'extroot_saved=yes' 'check: the section is there'
hasnt "$err" extroot_saved 'check: no warning when fine'
ou test-build 25.12.6
has_line "$out" 'extroot_saved=yes' 'test-build: the section is there'

# no extroot in use: nothing to keep, whatever the fstab says
extroot_setup
: > "$MOCK_DIR/block.info"
ou upgrade 25.12.6
want_rc 0 'no block devices at all'
for info in '/dev/ubi0_2: UUID="x" TYPE="ubifs" MOUNT="/overlay"' \
	'/dev/mtdblock6: TYPE="jffs2" MOUNT="/overlay"' \
	'/dev/sda2: UUID="u-2" LABEL="rootfs_data" TYPE="f2fs" MOUNT="/overlay"' \
	'/dev/sda1: UUID="u-1" TYPE="f2fs" MOUNT="/mnt/sda1"' \
	'/dev/sda1: UUID="u-1" TYPE="f2fs"'; do
	extroot_setup
	printf '%s\n' "$info" > "$MOCK_DIR/block.info"
	ou upgrade 25.12.6
	want_rc 0 "no extroot in use: $info"
	ou status
	has_line "$out" 'extroot_saved=yes' "status: nothing to keep: $info"
done
extroot_setup
rm -f "$MOCK_DIR/block.info"
ou check
has_line "$out" 'extroot_saved=yes' 'check: nothing to keep without block info'
pass 'extroot in the saved settings'

# ---------- the firmware profile of the board ----------

# profile_json_setup: the profiles.json of an x86 target (one profile, no supported_devices) and a router target.
printf '{"default_packages":["base-files","libc"],"profiles":{"generic":{"device_packages":["kmod-e1000"],"image_prefix":"openwrt-25.12.5-x86-64-generic","supported_devices":[]}}}\n' > "$test_dir/profiles-x86.json"
printf '{"default_packages":["base-files"],"profiles":{"acme_one":{"device_packages":["a"],"image_prefix":"openwrt-25.12.5-ath79-generic-acme_one","supported_devices":["acme,one"]},"acme_two":{"device_packages":["b"],"image_prefix":"openwrt-25.12.5-ath79-generic-acme_two","supported_devices":["acme,two","acme,two-v2"]}}}\n' > "$test_dir/profiles-multi.json"
pk() { sh "$files/usr/libexec/openwrt-upgrade/profile-key" "$@"; }
eq "$(pk "$test_dir/profiles-multi.json" acme,one 25.12.5 ath79/generic)" acme_one 'profile key: the board name with , as _'
eq "$(pk "$test_dir/profiles-multi.json" acme,two-v2 25.12.5 ath79/generic)" acme_two 'profile key: found through supported_devices'
eq "$(pk "$test_dir/profiles-x86.json" qemu-standard-pc-q35 25.12.5 x86/64)" generic 'profile key: the single profile of a target (x86)'
eq "$(pk "$test_dir/profiles-x86.json" generic 25.12.5 x86/64)" generic 'profile key: the board named like the profile'
rc=0
pk "$test_dir/profiles-multi.json" unknown,board 25.12.5 ath79/generic > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'profile key: no match fails'
has "$err" 'no firmware profile of the release matches the board unknown,board' 'profile key: the failure says why'
rc=0
pk "$test_dir/profiles-multi.json" '' 25.12.5 ath79/generic > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'profile key: no board name fails'
has "$err" 'the board name of the router is unknown' 'profile key: an unknown board is said'
rc=0
pk "$test_dir/profiles-multi.json" 'a;b' 25.12.5 ath79/generic > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'profile key: unexpected characters are refused'

# The stock set of an x86 board comes from the profile "generic".
graph_setup
printf '{"release":{"version":"25.12.5","target":"x86/64"},"board_name":"qemu-standard-pc-q35"}\n' > "$MOCK_DIR/ubus.board"
cp "$test_dir/profiles-x86.json" "$MOCK_DIR/wget.body"
ou analyze
want_rc 0 'analyze on x86'
has_line "$out" 'stock_source=defaults' 'x86: the stock set comes from the profile generic'
ou status
has_line "$out" 'profile_error=' 'status: no profile problem'
# failures are said: status and the system log
rm -f "$MOCK_DIR/wget.body"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
has_line "$out" 'stock_source=image' 'no network: the running image is the stock set'
ou status
has "$out" 'profile_error=cannot download the firmware profile https://downloads.openwrt.org/releases/25.12.5/targets/x86/64/profiles.json' 'status: a download failure is said'
rm -f "$MOCK_DIR/ubus.board"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
ou status
has "$out" 'profile_error=cannot read the board data' 'status: a missing ubus answer is said'
printf '{"release":{"version":"25.12.5","target":"ath79/generic"},"board_name":"acme,none"}\n' > "$MOCK_DIR/ubus.board"
cp "$test_dir/profiles-multi.json" "$MOCK_DIR/wget.body"
rm -rf "$root/var/run/openwrt-upgrade"
ou analyze
ou status
has "$out" 'profile_error=no firmware profile of the release matches the board acme,none' 'status: an unknown board is said'

# detect: every failure prints a message
new_root
rc=0
sh "$files/usr/libexec/openwrt-upgrade/detect" > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'detect without ubus data fails'
has "$err" 'cannot read the board data' 'detect says why without ubus data'
printf '{"release":{"version":"25.12.5","target":"x86/64"},"board_name":"qemu-standard-pc-q35"}\n' > "$MOCK_DIR/ubus.board"
rc=0
sh "$files/usr/libexec/openwrt-upgrade/detect" > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'detect without network fails'
has "$err" 'cannot download the firmware profile' 'detect says why without network'
cp "$test_dir/profiles-multi.json" "$MOCK_DIR/wget.body"
rc=0
sh "$files/usr/libexec/openwrt-upgrade/detect" > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'detect with an unknown board fails'
has "$err" 'no firmware profile of the release matches the board' 'detect says why for an unknown board'
# a successful detect on x86: the stock closure is left out of the world file
printf '{"default_packages":["base-files","libc","-dnsmasq"],"profiles":{"generic":{"device_packages":["kmod-e1000"],"image_prefix":"openwrt-25.12.5-x86-64-generic","supported_devices":[]}}}\n' > "$MOCK_DIR/wget.body"
printf '[{"name":"base-files"},{"name":"libc"},{"name":"kmod-e1000"}]\n' > "$MOCK_DIR/apk.query.--recursive"
printf 'base-files\nkernel=6.12.1-r1\nlibc=1.2-r1\nluci\nhtop\n' > "$root/etc/apk/world"
sh "$files/usr/libexec/openwrt-upgrade/detect" > "$out" 2> "$err" || fail "detect on x86: $(cat "$err")"
eq "$(cat "$out")" "$(printf 'htop\nluci')" 'detect on x86 lists what is installed on top of the stock firmware'
cp "$test_dir/profiles-multi.json" "$MOCK_DIR/wget.body"
# init shows the reason and the daemon tells the system log
rc=0
sh "$core" init > "$out" 2> "$err" || rc=$?
eq "$rc" 1 'init fails when detect fails'
has "$err" 'firmware profile could not be detected: no firmware profile of the release matches the board' 'init shows the reason of detect'
pass 'firmware profile of the board'

# ---------- first boot ----------

# the stock extras are in the image of the upgrade
stock_rom_setup
profile_ready
ou upgrade 25.12.6
want_rc 0 'upgrade with stock packages'
has "$MOCK_DIR/owut.log" 'luci' 'upgrade: the stock package is in the image'
# no firmware profile: the run says that the stock packages are missing
stock_rom_setup
profile_ready
rm -f "$MOCK_DIR/wget.body"
ou test-build 25.12.6
has "$err" 'stock firmware packages not added' 'test-build: no profile is reported'
# a profile but no image manifest: the /rom list is used and the run says so
stock_rom_setup
profile_ready
ou test-build 25.12.6
want_rc 0 'test-build without a manifest'
has "$err" 'the official image manifest cannot be fetched; the stock packages are taken from the running image' 'test-build: the /rom fallback is reported'
has "$MOCK_DIR/owut.log" 'luci' 'test-build: the /rom list is in the image'

fb_setup() {
	new_root
	profile_ready
	printf 'prepared\n' > "$(cfg phase)"
	printf '25.12.6\n' > "$(cfg target-version)"
	printf '25.12.5\n' > "$(cfg from-release)"
	printf '25.12.6-1\n' > "$(cfg backup-id)"
	printf "DISTRIB_RELEASE='25.12.6'\n" > "$root/etc/openwrt_release"
	mkhook "$root/$user_hooks" 90-fb '[ "$1" = firstboot ] || exit 0; exit "$(cat "$OU_ROOT/hook-rc")"'
}

fb_setup
printf '0\n' > "$root/hook-rc"
ou firstboot
want_rc 0 'firstboot ok'
eq "$(cat "$(cfg phase)")" staged 'phase is staged'
fb_setup
printf '3\n' > "$root/hook-rc"
ou firstboot
eq "$(cat "$(cfg phase)")" await-reboot 'hook code 3 awaits the reboot'
fb_setup
printf '1\n' > "$root/hook-rc"
ou firstboot
eq "$(cat "$(cfg phase)")" failed 'hook code 1 fails the phase'
has "$(cfg warnings)" 'fb failed' 'failure warning'
ou restore
want_rc 4 'restore is blocked while failed'
printf '0\n' > "$root/hook-rc"
ou resume
want_rc 0 resume
eq "$(cat "$(cfg phase)")" staged 'resume stages again'
ou restore
want_rc 4 'restore waits for the pending first boot hooks'
ou firstboot
[ ! -e "$(cfg firstboot-pending)" ] || fail 'pending marker is cleared'
ou restore
want_rc 0 'restore after resume'
eq "$(cat "$(cfg phase)")" idle 'idle after restore'
ou resume
want_rc 4 'nothing to resume'

fb_setup
printf '75\n' > "$root/hook-rc"
uci_db openwrt-upgrade.main.retry_limit 2
ou firstboot
eq "$(cat "$(cfg phase)")" staged 'code 75: still staged'
eq "$(cat "$(cfg firstboot-pending)")" 1 'code 75: first retry recorded'
ou firstboot
eq "$(cat "$(cfg firstboot-pending)")" 2 'code 75: second retry recorded'
ou firstboot
eq "$(cat "$(cfg phase)")" failed 'code 75 beyond the limit fails the phase'
fb_setup
printf "DISTRIB_RELEASE='25.12.5'\n" > "$root/etc/openwrt_release"
ou firstboot
want_rc 1 'release mismatch'
eq "$(cat "$(cfg phase)")" prepared 'phase is unchanged on a mismatch'
pass 'first boot'

# ---------- daemon ----------

daemon() { rc=0; ( PATH="$sleepfail:$PATH"; sh "$core" daemon ) > "$out" 2> "$err" || rc=$?; }

fb_setup
printf 'await-reboot\n' > "$(cfg phase)"
: > "$root/sysupgrade.tgz"
daemon
[ ! -e "$MOCK_DIR/rebooted" ] || fail 'no reboot while sysupgrade.tgz exists'
eq "$(cat "$(cfg phase)")" await-reboot 'phase waits for the archive to go'
rm -f "$root/sysupgrade.tgz"
daemon
[ -e "$MOCK_DIR/rebooted" ] || fail 'reboot after the archive is gone'
eq "$(cat "$(cfg phase)")" waiting-disk 'phase after the reboot request'

fb_setup
printf "DISTRIB_RELEASE='25.12.5'\n" > "$root/etc/openwrt_release"
daemon
eq "$(cat "$(cfg phase)")" prepared 'a fresh prepared phase is kept'
touch -t 202001010000 "$(cfg phase)"
daemon
eq "$(cat "$(cfg phase)")" idle 'an old prepared phase with an unchanged release expires'
has "$(cfg warnings)" 'upgrade did not happen' 'expiry warning'

fb_setup
printf '0\n' > "$root/hook-rc"
daemon
eq "$(cat "$(cfg phase)")" staged 'daemon runs the first boot for a matching release'

fb_setup
printf 'staged\n' > "$(cfg phase)"
printf 'alpha\n' > "$(cfg packages)"
daemon
eq "$(cat "$(cfg phase)")" idle 'daemon restores a staged system'
has_line "$MOCK_DIR/apk.installed" alpha 'daemon installed the profile'

fb_setup
printf 'staged\n' > "$(cfg phase)"
mkdir -p "$root/var/run/openwrt-upgrade.lock"
printf '%s\n' "$$" > "$root/var/run/openwrt-upgrade.lock/pid"
daemon
eq "$(cat "$(cfg phase)")" staged 'daemon skips a busy lock'
rm -rf "$root/var/run/openwrt-upgrade.lock"

new_root
printf '#!/bin/sh\nprintf "docker\\nhtop\\n"\n' > "$root/usr/libexec/openwrt-upgrade/detect"
daemon
eq "$(cat "$(cfg packages)")" "$(printf 'docker\nhtop')" 'daemon initializes a missing profile'
printf 'block-mount\nnew-package\n' > "$root/etc/apk/world"
daemon
has_line "$(cfg packages)" new-package 'autosave picks up a new package'
uci_db openwrt-upgrade.main.autosave 0
printf 'block-mount\nother-package\n' > "$root/etc/apk/world"
daemon
no_line "$(cfg packages)" other-package 'autosave off writes nothing'
# a profile that cannot be detected is told to the system log, once per distinct reason
new_root
daemon
has "$MOCK_DIR/logger.log" 'init failed with exit code 1: firmware profile could not be detected: cannot read the board data' 'the daemon tells why init failed'
has "$MOCK_DIR/logger.log" 'firmware profile unavailable: cannot read the board data' 'the reason of the profile is logged'
: > "$MOCK_DIR/logger.log"
daemon
[ ! -s "$MOCK_DIR/logger.log" ] || fail "the same failure is logged again: $(cat "$MOCK_DIR/logger.log")"
ou status
has "$out" 'profile_error=cannot read the board data' 'status shows why init failed'
pass 'daemon'

# ---------- extroot-stage ----------

stage="$root/usr/libexec/openwrt-upgrade/extroot-stage"
new_root
disk="$test_dir/stage-disk"
overlay="$test_dir/stage-overlay"
config="$test_dir/stage-config"
rm -rf "$disk" "$overlay" "$config"
mkdir -p "$disk/upper/opt/app1" "$disk/docker" "$disk/work" "$disk/upper/srv/data" "$disk/.openwrt-upgrade-backup-25.12.6/upper" "$overlay/upper/etc" "$config"
printf 'previous backup\n' > "$disk/.openwrt-upgrade-backup-25.12.6/upper/old"
printf 'docker image\n' > "$disk/docker/image"
printf 'certificate\n' > "$disk/upper/opt/app1/cert"
printf 'served\n' > "$disk/upper/srv/data/file"
printf 'old system\n' > "$disk/upper/old-system"
printf 'new config\n' > "$overlay/upper/etc/config-file"
printf '25.12.6-123456\n' > "$config/backup-id"
ln -s cert "$disk/upper/opt/app1/link"
chmod 600 "$disk/upper/opt/app1/cert"
sh "$stage" "$disk" "$overlay" "$config" || fail 'stage'
eq "$(cat "$disk/upper/opt/app1/cert")" certificate '/opt is kept'
[ -L "$disk/upper/opt/app1/link" ] || fail 'symlink is kept'
[ -n "$(find "$disk/upper/opt/app1/cert" -perm 600 -print)" ] || fail 'mode is kept'
eq "$(cat "$disk/docker/image")" 'docker image' 'docker data stays'
eq "$(cat "$disk/upper/etc/config-file")" 'new config' 'new config is copied'
eq "$(cat "$disk/.openwrt-upgrade-backup-25.12.6-123456/upper/old-system")" 'old system' 'old layer is backed up'
eq "$(cat "$disk/.openwrt-upgrade-backup-25.12.6/upper/old")" 'previous backup' 'older backup is untouched'
eq "$(cat "$disk/upper/etc/openwrt-upgrade/phase")" staged 'staged phase is written'
[ ! -e "$disk/upper/srv" ] || fail '/srv is not kept by default'
sh "$stage" "$disk" "$overlay" "$config" || fail 'stage is repeatable'
eq "$(cat "$disk/upper/opt/app1/cert")" certificate 'repeat keeps /opt'

# a configured list of directories
uci_db openwrt-upgrade.extroot.keep '/opt /srv'
disk2="$test_dir/stage-disk2"
rm -rf "$disk2"
mkdir -p "$disk2/upper/opt" "$disk2/upper/srv/data" "$disk2/work"
printf 'served\n' > "$disk2/upper/srv/data/file"
printf '25.12.6-2\n' > "$config/backup-id"
sh "$stage" "$disk2" "$overlay" "$config" || fail 'stage with a keep list'
eq "$(cat "$disk2/upper/srv/data/file")" served '/srv is kept when configured'
# invalid list
uci_db openwrt-upgrade.extroot.keep '/opt ../etc'
disk3="$test_dir/stage-disk3"
rm -rf "$disk3"
mkdir -p "$disk3/upper" "$disk3/work"
if sh "$stage" "$disk3" "$overlay" "$config" 2> /dev/null; then fail 'a keep path with .. must be refused'; fi
uci_db openwrt-upgrade.extroot.keep '/opt'
# collision
collision="$test_dir/stage-collision"
rm -rf "$collision"
mkdir -p "$collision/upper/opt" "$collision/work" "$overlay/upper/opt"
printf 'old\n' > "$collision/upper/opt/file"
printf 'new\n' > "$overlay/upper/opt/file"
printf '25.12.6-3\n' > "$config/backup-id"
if sh "$stage" "$collision" "$overlay" "$config" 2> /dev/null; then fail 'a collision with /opt must be refused'; fi
eq "$(cat "$collision/.openwrt-upgrade-backup-25.12.6-3/upper/opt/file")" old 'the old /opt stays in the backup on a collision'
eq "$(cat "$collision/upper/opt/file")" new 'the new /opt is not overwritten'
pass 'extroot-stage'

printf 'All tests passed.\n'
