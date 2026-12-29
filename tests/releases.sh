#!/usr/bin/env bash
# Tests of scripts/new-releases.sh (which releases are new and ready) and scripts/add-releases.sh
# (adding them to versions.env). A fake curl serves a fixture copy of downloads.openwrt.org from a
# directory, so nothing touches the network.
set -euo pipefail

project="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT HUP INT TERM
site="$work/site"
bin="$work/bin"
mkdir -p "$site/releases" "$bin"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
pass() { printf 'ok - %s\n' "$*"; }
eq() { [[ "$1" == "$2" ]] || fail "$3: got [$1], want [$2]"; }

# Fake curl: the last argument is the URL; the path after the host is a file of $site. A URL that
# ends in a slash serves index.html of that directory. A file "<path>.code" holds an HTTP status
# to answer instead. The file $work/offline makes every request fail like a DNS error.
cat > "$bin/curl" << 'EOF'
#!/bin/sh
head=0
output=
write=
while [ $# -gt 1 ]; do
	case $1 in
		--head) head=1 ;;
		--output) output=$2; shift ;;
		--write-out) write=$2; shift ;;
	esac
	shift
done
url=$1
[ ! -e "$FAKE_WORK/offline" ] || { echo "curl: (6) Could not resolve host" >&2; exit 6; }
path=${url#https://downloads.example.org/}
case $path in */) path=${path}index.html ;; esac
file=$FAKE_WORK/site/$path
code=404
[ ! -f "$file" ] || code=200
[ ! -f "$file.code" ] || code=$(cat "$file.code")
if [ "$head" = 1 ]; then
	[ "$write" = '%{http_code}' ] && printf '%s' "$code"
	exit 0
fi
# A GET with --write-out has no --fail: the status is printed and the exit code is 0.
if [ "$write" = '%{http_code}' ]; then
	printf '%s' "$code"
	[ "$code" != 200 ] || cp "$file" "${output:-/dev/stdout}"
	exit 0
fi
if [ "$code" != 200 ]; then
	echo "curl: (22) The requested URL returned error: $code" >&2
	exit 22
fi
cp "$file" "${output:-/dev/stdout}"
EOF
chmod +x "$bin/curl"
export FAKE_WORK="$work"
export PATH="$bin:$PATH"
export OU_DOWNLOADS=https://downloads.example.org

# listing <release dir>...: the listing page, shaped like the real one.
listing() {
  {
    printf '<html><body><table>\n<tr><td class="n"><a href="24.10.5/">24.10.5</a>/</td></tr>\n'
    printf '<tr><td class="n"><a href="25.13.0/">25.13.0</a>/</td></tr>\n'
    printf '<tr><td class="n"><a href="faillogs-25.12/">faillogs-25.12</a>/</td></tr>\n'
    printf '<tr><td class="n"><a href="packages-25.12/">packages-25.12</a>/</td></tr>\n'
    local dir
    for dir in "$@"; do
      printf '<tr><td class="n"><a href="%s/">%s</a>/</td><td class="s">-</td></tr>\n' "$dir" "$dir"
    done
    printf '</table></body></html>\n'
  } > "$site/releases/index.html"
}

# publish <release>: every file the build and the tests read.
publish() {
  local rel="$1" base="$site/releases/$1" feed
  mkdir -p "$base/targets/x86/64/packages"
  : > "$base/targets/x86/64/packages/packages.adb"
  printf '%064d *openwrt-%s-x86-64-rootfs.tar.gz\n%064d *openwrt-%s-x86-64-generic-ext4-combined.img.gz\n' 1 "$rel" 2 "$rel" > "$base/targets/x86/64/sha256sums"
  : > "$base/targets/x86/64/sha256sums.sig"
  : > "$base/targets/x86/64/openwrt-$rel-x86-64-rootfs.tar.gz"
  for feed in base luci packages routing telephony video; do
    mkdir -p "$base/packages/x86_64/$feed"
    : > "$base/packages/x86_64/$feed/packages.adb"
  done
  mkdir -p "$base/targets/x86/64/kmods/6.12.74-1-abcdef"
  : > "$base/targets/x86/64/kmods/6.12.74-1-abcdef/packages.adb"
  printf '<html><a href="6.12.74-1-abcdef/">6.12.74-1-abcdef</a>/\n</html>\n' > "$base/targets/x86/64/kmods/index.html"
}

versions="$work/versions.env"
cat > "$versions" << 'EOF'
RELEASES="25.12.0 25.12.1 25.12.6 25.12.7"
SDK_RELEASE=25.12.6
EOF

# run: new-releases.sh on the fixture; sets got (stdout), rc and errors (stderr).
run() {
  rc=0
  got="$(bash "$project/scripts/new-releases.sh" "$versions" 2> "$work/err")" || rc=$?
  errors="$(cat "$work/err")"
}

# nothing new: the known releases only, and an older release that is not in RELEASES stays out
listing 25.12.0 25.12.1 25.12.2 25.12.6 25.12.7 25.12.7-rc1
run
eq "$rc" 0 'nothing new: exit code'
eq "$got" '' 'nothing new: no release, an older release that is not listed is ignored'

# a new complete release
publish 25.12.8
listing 25.12.0 25.12.6 25.12.7 25.12.8
run
eq "$rc" 0 'new release: exit code'
eq "$got" 25.12.8 'a new complete release is found'

# release candidates and snapshots are ignored
listing 25.12.7 25.12.8-rc1 25.12.8-rc2 25.12.9-SNAPSHOT
run
eq "$rc" 0 'rc: exit code'
eq "$got" '' 'a release candidate is ignored'

# other series are ignored (24.10.5 and 25.13.0 are in every listing)
listing 25.12.7
publish 25.13.0
run
eq "$got" '' 'another series is ignored'

# a release listed but not fully uploaded is not ready; each missing file is checked
listing 25.12.7 25.12.8
for missing in \
  targets/x86/64/sha256sums targets/x86/64/sha256sums.sig targets/x86/64/packages/packages.adb \
  targets/x86/64/openwrt-25.12.8-x86-64-rootfs.tar.gz \
  packages/x86_64/base/packages.adb packages/x86_64/luci/packages.adb packages/x86_64/packages/packages.adb \
  packages/x86_64/routing/packages.adb packages/x86_64/telephony/packages.adb packages/x86_64/video/packages.adb \
  targets/x86/64/kmods/6.12.74-1-abcdef/packages.adb targets/x86/64/kmods/index.html; do
  publish 25.12.8
  rm -f "$site/releases/25.12.8/$missing"
  run
  eq "$rc" 0 "partial upload ($missing): exit code"
  eq "$got" '' "a release without $missing is not ready"
  [[ "$errors" == *"25.12.8 is not ready"* ]] || fail "partial upload ($missing): no explanation in [$errors]"
done
# the kmods listing must name exactly one kernel directory
publish 25.12.8
printf '<html><a href="6.12.74-1-abcdef/">a</a>/ <a href="6.12.75-1-fedcba/">b</a>/</html>\n' > "$site/releases/25.12.8/targets/x86/64/kmods/index.html"
run
eq "$got" '' 'two kmods directories: the release is not ready'
[[ "$errors" == *'expected one kmods directory'* ]] || fail "two kmods directories: no explanation in [$errors]"
printf '<html>empty</html>\n' > "$site/releases/25.12.8/targets/x86/64/kmods/index.html"
run
eq "$got" '' 'no kmods directory: the release is not ready'
publish 25.12.8
printf '500' > "$site/releases/25.12.8/targets/x86/64/kmods/index.html.code"
run
[[ "$rc" != 0 ]] || fail 'an HTTP 500 on the kmods listing must fail'
rm -f "$site/releases/25.12.8/targets/x86/64/kmods/index.html.code"
# sha256sums that does not list the rootfs archive
publish 25.12.8
printf '%064d *openwrt-25.12.8-x86-64-generic-ext4-combined.img.gz\n' 2 > "$site/releases/25.12.8/targets/x86/64/sha256sums"
run
eq "$got" '' 'a release whose sha256sums lacks the rootfs is not ready'
[[ "$errors" == *'does not list openwrt-25.12.8-x86-64-rootfs.tar.gz'* ]] || fail "sha256sums without the rootfs: no explanation in [$errors]"
# a rootfs line of another release does not count
publish 25.12.8
printf '%064d *openwrt-25.12.7-x86-64-rootfs.tar.gz\n' 1 > "$site/releases/25.12.8/targets/x86/64/sha256sums"
run
eq "$got" '' 'a rootfs line of another release does not make the release ready'

# several new releases at once, in ascending order whatever the page order is
publish 25.12.8
publish 25.12.9
publish 25.12.10
listing 25.12.10 25.12.9 25.12.8 25.12.7
run
eq "$got" '25.12.8 25.12.9 25.12.10' 'several new releases are found in numeric order'

# a release after an unfinished one waits for it
rm -f "$site/releases/25.12.9/packages/x86_64/luci/packages.adb"
run
eq "$got" 25.12.8 'the releases after an unfinished one wait'
publish 25.12.8
rm -f "$site/releases/25.12.8/packages/x86_64/luci/packages.adb"
run
eq "$got" '' 'nothing is listed when the first new release is unfinished'

# errors are errors, never "nothing new"
publish 25.12.8
listing 25.12.7 25.12.8
touch "$work/offline"
run
[[ "$rc" != 0 ]] || fail 'a network error must fail'
eq "$got" '' 'a network error prints no release'
[[ "$errors" == *'cannot download the release listing'* ]] || fail "network error: no explanation in [$errors]"
rm -f "$work/offline"
printf '500' > "$site/releases/25.12.8/packages/x86_64/base/packages.adb.code"
run
[[ "$rc" != 0 ]] || fail 'an HTTP 500 on a required file must fail'
eq "$got" '' 'an HTTP 500 prints no release'
[[ "$errors" == *'unexpected HTTP status 500'* ]] || fail "HTTP 500: no explanation in [$errors]"
rm -f "$site/releases/25.12.8/packages/x86_64/base/packages.adb.code"
printf '503' > "$site/releases/index.html.code"
run
[[ "$rc" != 0 ]] || fail 'an HTTP 503 on the listing must fail'
rm -f "$site/releases/index.html.code"
# a listing without any release of the series: the page changed or the answer is wrong
printf '<html>maintenance</html>\n' > "$site/releases/index.html"
run
[[ "$rc" != 0 ]] || fail 'a listing without releases must fail'
[[ "$errors" == *'no release of the series'* ]] || fail "empty listing: no explanation in [$errors]"
rm -f "$site/releases/index.html"
run
[[ "$rc" != 0 ]] || fail 'a missing listing must fail'
# an unreadable versions.env
listing 25.12.7
versions_bak="$versions"
versions="$work/missing.env"
run
[[ "$rc" != 0 ]] || fail 'a missing versions.env must fail'
versions="$versions_bak"
pass 'new-releases.sh'

# ---------- add-releases.sh ----------

add() { rc=0; bash "$project/scripts/add-releases.sh" "$@" > /dev/null 2> "$work/err" || rc=$?; errors="$(cat "$work/err")"; }

cp "$versions" "$work/v1.env"
add "$work/v1.env" 25.12.8
eq "$rc" 0 'add: exit code'
eq "$(cat "$work/v1.env")" 'RELEASES="25.12.0 25.12.1 25.12.6 25.12.7 25.12.8"
SDK_RELEASE=25.12.6' 'add: one release is appended and the other lines are kept'
add "$work/v1.env" 25.12.9 25.12.10
eq "$(sed -n 1p "$work/v1.env")" 'RELEASES="25.12.0 25.12.1 25.12.6 25.12.7 25.12.8 25.12.9 25.12.10"' 'add: two releases, numeric order'
cp "$work/v1.env" "$work/v2.env"
add "$work/v2.env" 25.12.10
eq "$rc" 0 'add: a release that is listed is skipped'
add "$work/v2.env" 25.12.3
[[ "$rc" != 0 ]] || fail 'add: an older release must be refused'
add "$work/v2.env" 25.12.12 25.12.11
[[ "$rc" != 0 ]] || fail 'add: descending order must be refused'
add "$work/v2.env" 25.12.11-rc1
[[ "$rc" != 0 ]] || fail 'add: a release candidate must be refused'
add "$work/v2.env" 25.13.0
[[ "$rc" != 0 ]] || fail 'add: another series must be refused'
add "$work/v2.env" '25.12.11; rm -rf /'
[[ "$rc" != 0 ]] || fail 'add: junk must be refused'
add "$work/v2.env"
[[ "$rc" != 0 ]] || fail 'add: no release must be refused'
cmp -s "$work/v1.env" "$work/v2.env" || fail 'add: a refused call must not change the file'
printf 'SDK_RELEASE=25.12.6\n' > "$work/v3.env"
add "$work/v3.env" 25.12.8
[[ "$rc" != 0 ]] || fail 'add: a file without RELEASES must be refused'
# the real versions.env of the project can take a new release and still be valid
cp "$project/versions.env" "$work/v4.env"
add "$work/v4.env" 25.12.99
eq "$rc" 0 'add: the project versions.env takes a new release'
# shellcheck source=/dev/null
eq "$(. "$work/v4.env" && printf '%s' "${RELEASES##* }")" 25.12.99 'add: the new release is the newest'
# shellcheck source=/dev/null
[[ "$(. "$work/v4.env" && printf '%s' "$SDK_RELEASE")" == "$(. "$project/versions.env" && printf '%s' "$SDK_RELEASE")" ]] || fail 'add: SDK_RELEASE changed'
pass 'add-releases.sh'
