# The official x86/64 rootfs of one OpenWrt release, checked by its signed sha256sums, with jq for the unit tests.
ARG RELEASE
FROM docker.io/library/debian:12-slim AS fetch
ARG RELEASE
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl gawk signify-openbsd
COPY versions.env /src/versions.env
COPY keys /src/keys
COPY scripts/common.sh /src/scripts/common.sh
RUN bash -c 'set -euo pipefail; source /src/scripts/common.sh; \
    file=$(verified_fetch "$RELEASE" x86/64 "openwrt-[0-9.]+-x86-64-rootfs\\.tar\\.gz" /tmp/rootfs); \
    mkdir /rootfs; tar -xzf "$file" -C /rootfs'

FROM scratch
COPY --from=fetch /rootfs/ /
# downloads.openwrt.org sometimes drops a transfer.
RUN mkdir -p /var/lock /var/run; \
    for n in 1 2 3 4 5; do apk update && apk add jq && exit 0; sleep 5; done; exit 1
