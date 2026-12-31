# Tools of scripts/check.sh, the same as in the lint job of .github/workflows/build.yml.
FROM docker.io/library/ubuntu:26.04
RUN apt-get update \
    && apt-get install -y --no-install-recommends bash ca-certificates curl dash gettext git jq nodejs shellcheck \
    && rm -rf /var/lib/apt/lists/*
