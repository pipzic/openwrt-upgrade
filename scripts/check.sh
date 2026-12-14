#!/bin/sh
# Runs the tests (under sh and, when present, dash) and shellcheck over every shell file.
# Exit code 0 only when everything passes.

set -eu

project=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
status=0
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM

printf '== tests under sh\n'
sh "$project/tests/run.sh" || status=1
if command -v dash > /dev/null 2>&1; then
	printf '== tests under dash\n'
	TEST_SH=dash dash "$project/tests/run.sh" || status=1
else
	printf 'dash not found: tests under dash skipped\n' >&2
fi

printf '== shellcheck\n'
if command -v shellcheck > /dev/null 2>&1; then
	{ find "$project/packages" "$project/scripts" "$project/tests" -type f; printf '%s\n' "$project/install.sh"; } > "$work/all"
	: > "$work/shell"
	while IFS= read -r file; do
		if head -n 1 "$file" | grep -q '^#!.*sh'; then printf '%s\n' "$file" >> "$work/shell"; fi
	done < "$work/all"
	xargs shellcheck -s sh < "$work/shell" || status=1
	printf 'checked %s files\n' "$(wc -l < "$work/shell" | tr -d ' ')"
else
	printf 'shellcheck not found\n' >&2
	status=1
fi

if [ "$status" = 0 ]; then printf 'check: all passed\n'; else printf 'check: FAILED\n' >&2; fi
exit "$status"
