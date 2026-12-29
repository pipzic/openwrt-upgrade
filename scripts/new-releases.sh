#!/usr/bin/env bash
# Print the new stable OpenWrt releases that the build and the tests can use now: one line, the
# release numbers separated by spaces and in ascending order, empty when there is nothing new.
#   new-releases.sh [versions.env]
#
# A release is new when it is a stable release of the series (25.12.N, no -rc), is newer than every
# release of RELEASES in versions.env, and is ready: every file that the build and the tests read
# is published (see ready_urls). An unfinished upload is not an error, the release is just not
# listed yet, and so is every release after it, because the newest release of RELEASES must stay
# the newest of the series. A network error or an unexpected listing is an error (exit 1): "cannot
# look" must never look like "nothing new".
#   OU_DOWNLOADS  base URL (default https://downloads.openwrt.org), for the tests
#   OU_SERIES     release series (default 25.12)
set -euo pipefail

BASE="${OU_DOWNLOADS:-https://downloads.openwrt.org}"
SERIES="${OU_SERIES:-25.12}"
VERSIONS="${1:-$(dirname "${BASH_SOURCE[0]}")/../versions.env}"
# Same target and architecture as build.sh and test.sh (x86/64, x86_64).
TARGET="${OU_TARGET:-x86/64}"
ARCH="${OU_ARCH:-x86_64}"

die() {
  printf 'new-releases: %s\n' "$*" >&2
  exit 1
}

# curl as the other scripts use it: HTTP/1.1 and retries, because downloads.openwrt.org drops
# HTTP/2 streams.
CURL=(curl --silent --show-error --location --http1.1 --retry 5 --retry-all-errors --retry-delay 5)

# http_code <url>: the HTTP status of a HEAD request; a failed request ends the script.
http_code() {
  local code
  code="$("${CURL[@]}" --head --output /dev/null --write-out '%{http_code}' "$1")" \
    || die "cannot reach $1"
  printf '%s\n' "$code"
}

# present <url>: true for 200, false for 404, an error for anything else.
present() {
  local code
  code="$(http_code "$1")" || exit 1
  case $code in
    200) return 0 ;;
    404) return 1 ;;
    *) die "unexpected HTTP status $code for $1" ;;
  esac
}

# kmods_dir <release>: prints the one kernel directory of targets/<target>/kmods/ (apk update of the
# test rootfs and check_dependencies of build.sh read the index inside it). Returns 3, with the reason
# on stderr, when the listing is missing or does not have exactly one directory yet; any other
# failure is an error (the caller must end the script).
kmods_dir() {
  local url="$BASE/releases/$1/targets/$TARGET/kmods/" page code dirs
  page="$(mktemp)"
  code="$("${CURL[@]}" --output "$page" --write-out '%{http_code}' "$url")" \
    || { rm -f "$page"; die "cannot reach $url"; }
  case $code in
    200) ;;
    404) rm -f "$page"; printf 'new-releases: %s is not ready: %s is missing\n' "$1" "$url" >&2; return 3 ;;
    *) rm -f "$page"; die "unexpected HTTP status $code for $url" ;;
  esac
  dirs="$(grep -oE 'href="[0-9][^"/]+/"' "$page" | sed -E 's/^href="([^"]+)\/"$/\1/' || true)"
  rm -f "$page"
  if [[ -z "$dirs" || "$(printf '%s\n' "$dirs" | grep -c '^')" != 1 ]]; then
    printf 'new-releases: %s is not ready: expected one kmods directory, got: %s\n' "$1" "${dirs:-none}" >&2
    return 3
  fi
  printf '%s\n' "$dirs"
}

# ready_urls <release> <kmods dir>: the files the build and the tests need. check_dependencies of
# build.sh reads the indexes of the target, base, luci and packages; the rootfs container of test.sh
# runs apk update against every feed of that release's distfeeds.list (target packages, the kmods of
# the kernel, base, luci, packages, routing, telephony and video) and installs the verified rootfs
# from sha256sums.
ready_urls() {
  local base="$BASE/releases/$1" feed
  printf '%s\n' "$base/targets/$TARGET/sha256sums" "$base/targets/$TARGET/sha256sums.sig" \
    "$base/targets/$TARGET/packages/packages.adb" "$base/targets/$TARGET/kmods/$2/packages.adb"
  for feed in base luci packages routing telephony video; do
    printf '%s\n' "$base/packages/$ARCH/$feed/packages.adb"
  done
}

# is_ready <release>: true when every file is published and sha256sums lists the rootfs archive.
is_ready() {
  local release="$1" url sums rootfs kmods
  kmods="$(kmods_dir "$release")" || { sums=$?; (( sums == 3 )) && return 1; exit "$sums"; }
  while IFS= read -r url; do
    present "$url" || { printf 'new-releases: %s is not ready: %s is missing\n' "$release" "$url" >&2; return 1; }
  done < <(ready_urls "$release" "$kmods")
  sums="$(mktemp)"
  "${CURL[@]}" --fail --output "$sums" "$BASE/releases/$release/targets/$TARGET/sha256sums" \
    || { rm -f "$sums"; die "cannot download sha256sums of $release"; }
  rootfs="openwrt-$release-${TARGET//\//-}-rootfs.tar.gz"
  if ! grep -Eq "^[0-9a-f]{64} \\*${rootfs//./\\.}\$" "$sums"; then
    rm -f "$sums"
    printf 'new-releases: %s is not ready: sha256sums does not list %s\n' "$release" "$rootfs" >&2
    return 1
  fi
  rm -f "$sums"
  if ! present "$BASE/releases/$release/targets/$TARGET/$rootfs"; then
    printf 'new-releases: %s is not ready: %s is missing\n' "$release" "$rootfs" >&2
    return 1
  fi
}

[[ -r "$VERSIONS" ]] || die "cannot read $VERSIONS"
# shellcheck source=/dev/null disable=SC2153  # RELEASES comes from versions.env
known="$(. "$VERSIONS" && printf '%s' "$RELEASES")"
[[ -n "$known" ]] || die "RELEASES is empty in $VERSIONS"

series_re="${SERIES//./\\.}"
# The newest known patch number of the series.
newest=-1
for release in $known; do
  [[ "$release" =~ ^${series_re}\.([0-9]+)$ ]] || continue
  (( BASH_REMATCH[1] > newest )) && newest="${BASH_REMATCH[1]}"
done
(( newest >= 0 )) || die "RELEASES has no release of the series $SERIES"

listing="$(mktemp)"
trap 'rm -f "$listing"' EXIT
"${CURL[@]}" --fail --output "$listing" "$BASE/releases/" || die "cannot download the release listing $BASE/releases/"
# Only directories that are exactly <series>.<N>/ : release candidates (25.12.8-rc1), snapshots and
# other series do not match.
numbers="$(grep -oE "href=\"${series_re}\\.[0-9]+/\"" "$listing" | sed -E 's/^.*\.([0-9]+)\/"$/\1/' | sort -n -u || true)"
[[ -n "$numbers" ]] || die "the release listing has no release of the series $SERIES (page format changed?)"

out=""
for number in $numbers; do
  (( number > newest )) || continue
  release="$SERIES.$number"
  # Stop at the first release that is not ready: the ones after it wait too.
  is_ready "$release" || break
  out="${out:+$out }$release"
done
printf '%s\n' "$out"
