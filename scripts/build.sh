#!/usr/bin/env bash
# shellcheck disable=SC2153  # TARGET comes from versions.env, sourced through common.sh
# Build both packages with the OpenWrt SDK into $OUT_DIR/<release>/, one pair for every release of
# versions.env. The packages are architecture independent and the SDK only supplies the packaging
# rules, so one SDK serves all releases: only the release the package is built for (OU_RELEASE in
# the Makefile of openwrt-upgrade) differs between the pairs.
#   build.sh
set -euo pipefail

# shellcheck source=scripts/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

OUT_DIR="${OUT_DIR:-/out}"
CACHE_DIR="${CACHE_DIR:-/tmp/openwrt-upgrade-cache}"
BUILD_JOBS="${BUILD_JOBS:-$(nproc)}"
# The SDK's prerequisite check refuses restrictive umasks.
umask 022

# The SDK turns every setting of the release build into an unconditional Kconfig
# default in Config-build.in. PACKAGE_* defaults therefore win again for hidden
# symbols even when .config says "not set", and the build would compile the whole
# release package set. Remove only that package selection. Target, toolchain and
# libc defaults remain untouched.
strip_sdk_release_package_snapshot() {
  local input="Config-build.in" output="Config-build.in.minimal" remaining
  grep -q '^config PACKAGE_' "$input" || die "SDK Config-build.in has no PACKAGE_* entries"

  awk '
    FNR == NR {
      if ($1 == "config" && $2 ~ /^PACKAGE_/) {
        package[substr($2, 9)] = 1
      }
      if ($1 == "config" && $2 ~ /^MODULE_DEFAULT_/) {
        module_default[substr($2, 16)] = 1
      }
      next
    }

    /^config / {
      symbol = $2
      skip = (symbol ~ /^PACKAGE_/) ||
             (symbol ~ /^TARGET_DEVICE_/) ||
             (symbol == "BUILDBOT") ||
             (symbol == "TARGET_MULTI_PROFILE") ||
             (symbol == "TARGET_ALL_PROFILES") ||
             (symbol == "TARGET_PER_DEVICE_ROOTFS") ||
             (symbol ~ /^DEFAULT_/ &&
               ((substr(symbol, 9) in package) ||
                (substr(symbol, 9) in module_default))) ||
             (symbol ~ /^MODULE_DEFAULT_/)
    }

    skip {
      if (/^[[:space:]]*$/) {
        skip = 0
      }
      next
    }

    { print }
  ' "$input" "$input" > "$output"

  remaining="$(sed -nE 's/^config (PACKAGE_[^[:space:]]+)$/\1/p' "$output")"
  if [[ -n "$remaining" ]] || grep -Eq '^config (TARGET_DEVICE_|MODULE_DEFAULT_)' "$output"; then
    die "failed to remove the SDK release package snapshot"
  fi
  mv "$output" "$input"
}

# Print the single file matching a package name, or fail.
find_package() {
  local matches
  matches="$(find "$SDK_DIR/bin/packages" -type f -name "$1" -print)"
  [[ "$(printf '%s' "$matches" | grep -c '^')" == 1 ]] \
    || die "expected one package matching $1, got: ${matches:-none}"
  printf '%s\n' "$matches"
}

# check_dependencies <release> <dir>: prove that the official OpenWrt repositories of the release
# satisfy the packages in the directory.
# apk 3 turns a simulated write into a read-only operation, so it cannot create
# the database itself: give it an empty world and an empty installed database.
check_dependencies() {
  local release="$1" dir="$2"
  local apk="$SDK_DIR/staging_dir/host/bin/apk"
  local base="$DOWNLOADS/$release"
  local apk_root="$WORK_DIR/apk-root"
  rm -rf "$apk_root"
  mkdir -p "$apk_root/etc/apk/cache" "$apk_root/lib/apk/db" "$apk_root/tmp" "$apk_root/var/log"
  : > "$apk_root/etc/apk/world"
  : > "$apk_root/lib/apk/db/installed"
  ln -s /dev/null "$apk_root/var/log/apk.log"

  timeout 300 "$apk" \
    --root "$apk_root" --arch "$SDK_ARCH" --allow-untrusted --no-cache --no-progress --timeout 30 \
    --repository "$base/targets/$TARGET/packages/packages.adb" \
    --repository "$base/packages/$SDK_ARCH/base/packages.adb" \
    --repository "$base/packages/$SDK_ARCH/luci/packages.adb" \
    --repository "$base/packages/$SDK_ARCH/packages/packages.adb" \
    add --simulate --no-scripts "$dir"/*.apk
}

WORK_DIR="$(mktemp -d /tmp/openwrt-upgrade-build.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

SDK_ARCHIVE="$(verified_fetch "$SDK_RELEASE" "$TARGET" 'openwrt-sdk-[^ ]*\.Linux-x86_64\.tar\.zst' "$CACHE_DIR")"
SDK_DIR="$(unpack_sdk "$SDK_ARCHIVE" "$WORK_DIR")"

# Exact versions: a stale value must fail here, not ship silently.
set_makefile_value() {
  local makefile="$1" variable="$2" value="$3"
  sed -i "s/^${variable}:=.*/${variable}:=${value}/" "$makefile"
  grep -qx "${variable}:=${value}" "$makefile" || die "could not set $variable in $makefile"
}

FEED_DIR="$WORK_DIR/packages"
cp -R "$ROOT/packages" "$FEED_DIR"
for package in openwrt-upgrade luci-app-openwrt-upgrade; do
  set_makefile_value "$FEED_DIR/$package/Makefile" PKG_VERSION "$PACKAGE_VERSION"
  set_makefile_value "$FEED_DIR/$package/Makefile" PKG_RELEASE "$PACKAGE_RELEASE"
  cp "$ROOT/LICENSE" "$FEED_DIR/$package/LICENSE"
done

# Feed names accept only [A-Za-z0-9_].
printf '\nsrc-link openwrt_upgrade %s\n' "$FEED_DIR" >> "$SDK_DIR/feeds.conf.default"

(
  cd "$SDK_DIR"
  # feeds.conf.default of the verified SDK pins the base and packages revisions.
  ./scripts/feeds update base packages luci openwrt_upgrade
  # Only the translation compiler is needed from LuCI, not its packages.
  make -C feeds/luci/modules/luci-base/src po2lmo
  ./scripts/feeds install openwrt-upgrade luci-app-openwrt-upgrade

  strip_sdk_release_package_snapshot

  board="${TARGET%%/*}"
  target_kconfig="${TARGET//\//_}"
  printf '%s\n' \
    "CONFIG_TARGET_${board}=y" \
    "CONFIG_TARGET_${target_kconfig}=y" \
    '# CONFIG_ALL is not set' \
    '# CONFIG_ALL_KMODS is not set' \
    '# CONFIG_ALL_NONSHARED is not set' \
    'CONFIG_PACKAGE_openwrt-upgrade=m' \
    'CONFIG_PACKAGE_luci-app-openwrt-upgrade=m' \
    > .config
  make defconfig

  for package in openwrt-upgrade luci-app-openwrt-upgrade; do
    grep -Eq "^CONFIG_PACKAGE_${package}=[my]$" .config || die "$package is not selected"
  done

  for release in $RELEASES; do
    # The Makefile of the feed is a symlink target of the SDK feed, so the new value is seen at once;
    # the clean makes the SDK package the files again for the new release.
    set_makefile_value "$FEED_DIR/openwrt-upgrade/Makefile" OU_RELEASE "$release"
    set_makefile_value "$FEED_DIR/luci-app-openwrt-upgrade/Makefile" OU_RELEASE "$release"
    make -j"$BUILD_JOBS" \
      package/feeds/openwrt_upgrade/openwrt-upgrade/clean \
      package/feeds/openwrt_upgrade/luci-app-openwrt-upgrade/clean
    make -j"$BUILD_JOBS" \
      package/feeds/openwrt_upgrade/openwrt-upgrade/compile \
      package/feeds/openwrt_upgrade/luci-app-openwrt-upgrade/compile \
      PO2LMO="$PWD/feeds/luci/modules/luci-base/src/po2lmo" \
      V=s

    release_dir="$OUT_DIR/$release"
    rm -rf "$release_dir"
    mkdir -p "$release_dir"
    for pattern in \
      "openwrt-upgrade-${PACKAGE_VERSION}-r${PACKAGE_RELEASE}.apk" \
      "luci-app-openwrt-upgrade-${PACKAGE_VERSION}-r${PACKAGE_RELEASE}.apk"; do
      cp "$(find_package "$pattern")" "$release_dir/"
    done
    chmod 0644 "$release_dir"/*.apk
    # The next release must not find these files again.
    find "$SDK_DIR/bin/packages" -type f -name '*openwrt-upgrade*.apk' -delete
  done
)

for release in $RELEASES; do
  check_dependencies "$release" "$OUT_DIR/$release"
  printf 'built %s\n' "$OUT_DIR/$release"
done
