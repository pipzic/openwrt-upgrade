#!/usr/bin/env bash
# shellcheck disable=SC2153  # TARGET comes from versions.env, sourced through common.sh
# Check the built packages and sign the index of every release directory.
# Only this repository's scripts and a verified SDK run here. Nothing from the
# build artifacts is executed.
#   APK_SIGNING_KEY=<pem> sign-feed.sh <feed-dir>
set -euo pipefail

feed="${1:?usage: sign-feed.sh <feed-dir>}"
[[ -n "${APK_SIGNING_KEY:-}" ]] || { echo 'APK_SIGNING_KEY is not set' >&2; exit 2; }
# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PACKAGES='luci-app-openwrt-upgrade openwrt-upgrade'
PUBLIC_KEY="${PUBLIC_KEY:-$ROOT/keys/openwrt-upgrade.pem}"
[[ -f "$PUBLIC_KEY" ]] || die "public key not found: $PUBLIC_KEY"

WORK_DIR="$(mktemp -d /tmp/openwrt-upgrade-sign.XXXXXX)"
chmod 0700 "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT
KEY_FILE="$WORK_DIR/signing-key.pem"
(umask 077; printf '%s\n' "$APK_SIGNING_KEY" > "$KEY_FILE")
openssl ec -in "$KEY_FILE" -pubout 2>/dev/null | cmp -s - "$PUBLIC_KEY" \
  || die "APK_SIGNING_KEY does not match $PUBLIC_KEY"

# The apk wrapper in the SDK needs its loader and libraries, so unpack it whole.
SDK_ARCHIVE="$(verified_fetch "$SDK_RELEASE" "$TARGET" 'openwrt-sdk-[^ ]*\.Linux-x86_64\.tar\.zst' "$WORK_DIR/download")"
SDK_DIR="$(unpack_sdk "$SDK_ARCHIVE" "$WORK_DIR")"
APK="$SDK_DIR/staging_dir/host/bin/apk"

# Exactly one directory per release of versions.env may exist, and nothing else.
expected_dirs="$(for release in $RELEASES; do printf '%s\n' "$feed/$release"; done | sort)"
actual_dirs="$(find "$feed" -mindepth 1 -maxdepth 1 | sort)"
[[ "$actual_dirs" == "$expected_dirs" ]] || die "unexpected feed layout: $(printf '%s ' "$actual_dirs")"

# --keys-dir is relative to --root. An empty directory proves nothing is trusted here.
mkdir -p "$WORK_DIR/empty/keys"
for release in $RELEASES; do
  dir="$feed/$release"
  [[ "$(find "$dir" -mindepth 1 ! -name '*.apk' | wc -l)" == 0 ]] || die "non-package files in $dir"
  [[ "$(find "$dir" -mindepth 1 -name '*.apk' | wc -l)" == 2 ]] || die "expected 2 packages in $dir"
  (
    cd "$dir"
    "$APK" mkndx --root "$WORK_DIR/empty" --keys-dir keys --allow-untrusted \
      --sign-key "$KEY_FILE" --output packages.adb ./*.apk
  )

  # The package must carry the release of its directory: a mislabelled feed would serve a package
  # that refuses to install.
  mkdir -p "$WORK_DIR/unpacked-$release"
  "$APK" extract --allow-untrusted --destination "$WORK_DIR/unpacked-$release" "$dir"/openwrt-upgrade-[0-9]*.apk
  [[ "$(cat "$WORK_DIR/unpacked-$release/usr/share/openwrt-upgrade/release")" == "$release" ]] \
    || die "the package in $dir is built for another release"

  index="$("$APK" adbdump --format json "$dir/packages.adb")"
  names="$(jq -r '.packages[].name' <<< "$index" | sort | xargs)"
  [[ "$names" == "$PACKAGES" ]] || die "unexpected packages in $dir: $names"
  arch_list="$(jq -r '.packages[].arch' <<< "$index" | sort -u | xargs)"
  [[ "$arch_list" == "noarch" ]] || die "unexpected architectures in $dir: $arch_list"
done

rm -f "$KEY_FILE"
cp "$PUBLIC_KEY" "$feed/openwrt-upgrade.pem"
printf 'signed %s\n' "$feed"
