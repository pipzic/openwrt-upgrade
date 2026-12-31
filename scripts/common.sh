# shellcheck shell=bash
# Shared helpers for the build and signing scripts. Source, do not execute.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DOWNLOADS="https://downloads.openwrt.org/releases"

# shellcheck source=/dev/null
source "$ROOT/versions.env"

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

# downloads.openwrt.org often drops a transfer in the middle or lets it hang, and an SDK is
# 250 MB. So a download goes on from where it stopped, a stalled one is cut after a minute,
# and the file gets its name only when it is complete. An answer that is an error (404) ends
# it at once. What was put together from pieces is checked by its sha256 like any other file.
fetch() {
  local part="$2.part" tries=0 rc
  rm -f "$part"
  until curl --fail --silent --show-error --location --http1.1 --connect-timeout 30 \
    --speed-limit 10240 --speed-time 60 --retry 5 --retry-delay 5 \
    --continue-at - --output "$part" "$1"; do
    rc=$?
    tries=$((tries + 1))
    if [[ "$rc" == 22 || "$tries" -ge 40 ]]; then
      rm -f "$part"
      return 1
    fi
    # 33: the server cannot continue a transfer.
    [[ "$rc" != 33 ]] || rm -f "$part"
    sleep "${FETCH_DELAY:-5}"
  done
  mv "$part" "$2"
}

# Download one file listed in a release's signed sha256sums and verify it.
# Prints the path of the verified file.
#   verified_fetch <release> <target> <filename-regex> <destination-dir>
verified_fetch() {
  local release="$1" target="$2" pattern="$3" dest="$4"
  local base="$DOWNLOADS/$release/targets/$target"
  local sums matches sum name actual
  sums="$(mktemp -d)"

  fetch "$base/sha256sums" "$sums/sha256sums" || die "download failed: $base/sha256sums"
  fetch "$base/sha256sums.sig" "$sums/sha256sums.sig" || die "download failed: $base/sha256sums.sig"
  signify-openbsd -V -q -p "$ROOT/keys/openwrt-usign.pub" \
    -x "$sums/sha256sums.sig" -m "$sums/sha256sums" >&2 \
    || die "bad signature on $base/sha256sums"

  # Lines look like "<sha256> *<filename>".
  matches="$(sed -n 's/^\([0-9a-f]\{64\}\) \*\(.*\)$/\1 \2/p' "$sums/sha256sums" \
    | PATTERN="^${pattern}\$" awk '$2 ~ ENVIRON["PATTERN"]')"
  [[ "$(printf '%s' "$matches" | grep -c '^')" == 1 ]] \
    || die "expected one match for $pattern in $base/sha256sums, got: ${matches:-none}"
  read -r sum name <<< "$matches"
  [[ "$name" =~ ^[A-Za-z0-9._-]+$ ]] || die "unsafe file name: $name"

  mkdir -p "$dest"
  [[ -f "$dest/$name" ]] || fetch "$base/$name" "$dest/$name" || die "download failed: $base/$name"
  actual="$(sha256sum "$dest/$name" | awk '{print $1}')"
  # A bad file must not stay: the next run would take it from the cache.
  [[ "$actual" == "$sum" ]] || { rm -f "$dest/$name"; die "sha256 mismatch for $name"; }
  rm -rf "$sums"
  printf '%s\n' "$dest/$name"
}

# Unpack a verified SDK archive and print its directory.
#   unpack_sdk <archive> <destination-dir>
unpack_sdk() {
  tar --use-compress-program=unzstd -xf "$1" -C "$2"
  local sdk
  sdk="$(find "$2" -mindepth 1 -maxdepth 1 -type d -name 'openwrt-sdk-*' -print -quit)"
  [[ -n "$sdk" && -x "$sdk/scripts/feeds" ]] || die "unexpected SDK layout in $1"
  printf '%s\n' "$sdk"
}
