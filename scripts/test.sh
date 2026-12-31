#!/usr/bin/env bash
# Test the package of one release against the signed feed in a fresh x86/64 OpenWrt rootfs container
# of that release. Compact on purpose: every release gets the install and the smoke checks (the
# package is built for this release, the command runs, the release's stock owut is detected right);
# the newest release of versions.env also gets the wrong-key and tampered-package cases, the
# refusal of a package of another release, and the unit suites (tests/*.sh) under its BusyBox.
# Both packages are architecture independent, so the x86/64 rootfs is enough on a
# plain amd64 runner. Needs the openwrt-upgrade-builder image.
#   test.sh <release> <feed-dir>
set -euo pipefail

release="${1:?usage: test.sh <release> <feed-dir>}"
feed="$(cd "${2:?usage: test.sh <release> <feed-dir>}" && pwd)"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/versions.env"
newest=${RELEASES##* }
oldest=${RELEASES%% *}
IMAGE="openwrt-upgrade-test:$release"

# Official rootfs archive, verified through its signed sha256sums. OpenWrt's
# Docker Hub images carry a non-standard platform label that docker run rejects.
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
docker run --rm --user "$(id -u):$(id -g)" --env HOME=/tmp --volume "$work:/out" \
  --entrypoint /bin/bash openwrt-upgrade-builder -c \
  'source /opt/openwrt-upgrade/scripts/common.sh; verified_fetch "$1" x86/64 "openwrt-[0-9.]+-x86-64-rootfs\\.tar\\.gz" /out' \
  _ "$release"
docker import --platform linux/amd64 "$work"/openwrt-*-rootfs.tar.gz "$IMAGE" >/dev/null

run_case() {
  printf '=== %s: %s\n' "$release" "$*"
  docker run --rm --platform linux/amd64 \
    --volume "$feed:/feed:ro" --volume "$ROOT/scripts:/test:ro" \
    "$IMAGE" /bin/sh /test/test-in-rootfs.sh "$1" "$release" "${@:2}"
}

run_case install
if [[ "$release" == "$newest" ]]; then
  run_case wrong-key
  run_case tampered
  # The package of the oldest release must not install on the newest one (and the other way round
  # would be the same guard).
  [[ "$oldest" != "$newest" ]] && run_case refuse "$oldest"

  # The unit suites again, under the BusyBox ash and awk of the release: check.sh runs them with the
  # host's sh and dash, which accept things BusyBox does not. The tests write next to themselves, so
  # they run on a copy of the tree; jq comes from the release's official repositories.
  printf '=== %s: unit tests under BusyBox\n' "$release"
  docker run --rm --platform linux/amd64 --volume "$ROOT:/src:ro" "$IMAGE" /bin/sh -c '
    set -e
    mkdir -p /var/lock /var/run /tmp/repo
    cp -a /src/. /tmp/repo/
    n=0
    until apk update >/dev/null && apk add jq >/dev/null; do n=$((n + 1)); [ "$n" -lt 5 ]; sleep 5; done
    cd /tmp/repo
    echo "sh is $(readlink /bin/sh)"
    sh tests/run.sh
    sh tests/rpcd.sh
    sh tests/postinst.sh'
fi
docker rmi "$IMAGE" >/dev/null
printf 'all tests passed for %s\n' "$release"
