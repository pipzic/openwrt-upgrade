#!/usr/bin/env bash
# Append releases to RELEASES in a versions.env. Used by the release workflow, on the working copy
# of every job that must build the new releases and, once they are tested, on the default branch.
#   add-releases.sh <versions.env> <release>...
# Every release must be 25.12.N (the series of the file) and newer than the newest listed one, so
# the newest release of RELEASES stays the newest of the series; one that is listed already is
# skipped. Nothing else in the file changes.
set -euo pipefail

die() {
  printf 'add-releases: %s\n' "$*" >&2
  exit 1
}

[[ $# -ge 2 ]] || die 'usage: add-releases.sh <versions.env> <release>...'
file="$1"
shift
[[ -w "$file" ]] || die "cannot write $file"
[[ "$(grep -c '^RELEASES="[0-9. ]*"$' "$file")" == 1 ]] || die "$file needs exactly one line RELEASES=\"...\""

# shellcheck source=/dev/null disable=SC2153  # RELEASES comes from versions.env
releases="$(. "$file" && printf '%s' "$RELEASES")"
newest="${releases##* }"
[[ "$newest" =~ ^([0-9]+\.[0-9]+)\.([0-9]+)$ ]] || die "cannot read the newest release: $newest"
series="${BASH_REMATCH[1]}"
last="${BASH_REMATCH[2]}"

for release in "$@"; do
  # Already listed (a second run for the same releases): nothing to add.
  case " $releases " in *" $release "*) printf 'add-releases: %s is already listed\n' "$release" >&2; continue ;; esac
  [[ "$release" =~ ^${series//./\\.}\.([0-9]+)$ ]] || die "not a release of the series $series: $release"
  (( BASH_REMATCH[1] > last )) || die "$release is not newer than $newest"
  last="${BASH_REMATCH[1]}"
  releases="$releases $release"
done

tmp="$(mktemp "$file.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
awk -v new="$releases" '/^RELEASES="/ { print "RELEASES=\"" new "\""; next } { print }' "$file" > "$tmp"
chmod --reference="$file" "$tmp" 2> /dev/null || chmod 644 "$tmp"
mv "$tmp" "$file"
trap - EXIT
