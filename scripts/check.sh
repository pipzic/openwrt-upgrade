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

printf '== rpcd plugin tests\n'
sh "$project/tests/rpcd.sh" || status=1
if command -v dash > /dev/null 2>&1; then
	TEST_SH=dash dash "$project/tests/rpcd.sh" || status=1
fi

printf '== release detection scripts\n'
bash "$project/tests/releases.sh" || status=1

printf '== postinst\n'
sh "$project/tests/postinst.sh" || status=1

printf '== LuCI app\n'
luci="$project/packages/luci-app-openwrt-upgrade"
if command -v jq > /dev/null 2>&1; then
	for file in "$luci"/root/usr/share/luci/menu.d/*.json "$luci"/root/usr/share/rpcd/acl.d/*.json; do
		jq empty "$file" || status=1
	done
else
	printf 'jq not found: JSON files not checked\n' >&2
	status=1
fi
if command -v node > /dev/null 2>&1; then
	for file in "$luci"/htdocs/luci-static/resources/openwrt-upgrade/*.js "$luci"/htdocs/luci-static/resources/view/openwrt-upgrade/*.js; do
		node --check "$file" || status=1
	done
	# The hook template of the Hooks page must be a valid script that exits 0 on every event.
	node -e '
		const s = require("fs").readFileSync(process.argv[1], "utf8");
		const m = s.match(/TEMPLATE-BEGIN\n([\s\S]*?)\/\/ TEMPLATE-END/);
		process.stdout.write(new Function(m[1] + "return TEMPLATE;")());
	' "$luci/htdocs/luci-static/resources/view/openwrt-upgrade/hooks.js" > "$work/template.sh" || status=1
	[ -s "$work/template.sh" ] || { printf 'hook template: not found in hooks.js\n' >&2; status=1; }
	sh -n "$work/template.sh" || status=1
	for event in image-packages pre-upgrade firstboot pre-restore post-restore frobnicate; do
		sh "$work/template.sh" "$event" > /dev/null || { printf 'hook template: event %s failed\n' "$event" >&2; status=1; }
	done
	if command -v shellcheck > /dev/null 2>&1; then shellcheck -s sh "$work/template.sh" || status=1; fi
else
	printf 'node not found: views not syntax checked (node is a dev tool, not needed on routers)\n'
fi
if command -v msgfmt > /dev/null 2>&1; then
	msgfmt -c -o /dev/null "$luci/po/ru/openwrt-upgrade.po" 2> /dev/null || { msgfmt -c -o /dev/null "$luci/po/ru/openwrt-upgrade.po"; status=1; }
else
	printf 'msgfmt not found: translation not checked\n'
fi

printf '== workflows\n'
if command -v actionlint > /dev/null 2>&1; then
	actionlint "$project"/.github/workflows/*.yml || status=1
else
	printf 'actionlint not found: workflows not checked\n' >&2
fi

printf '== shellcheck\n'
if command -v shellcheck > /dev/null 2>&1; then
	{ find "$project/packages" "$project/scripts" "$project/tests" -type f; printf '%s\n' "$project/install.sh"; } > "$work/all"
	: > "$work/shell"
	: > "$work/bash"
	while IFS= read -r file; do
		case $(head -n 1 "$file") in
			'#!'*bash*) printf '%s\n' "$file" >> "$work/bash" ;;
			'#!'*sh*) printf '%s\n' "$file" >> "$work/shell" ;;
		esac
	done < "$work/all"
	# common.sh is sourced and has no shebang; its directive makes it bash.
	printf '%s\n' "$project/scripts/common.sh" >> "$work/bash"
	xargs shellcheck -s sh < "$work/shell" || status=1
	# Build-host scripts are bash (they run in the builder image, never on a router).
	xargs shellcheck -s bash -x < "$work/bash" || status=1
	printf 'checked %s sh and %s bash files\n' "$(wc -l < "$work/shell" | tr -d ' ')" "$(wc -l < "$work/bash" | tr -d ' ')"
else
	printf 'shellcheck not found\n' >&2
	status=1
fi

if [ "$status" = 0 ]; then printf 'check: all passed\n'; else printf 'check: FAILED\n' >&2; fi
exit "$status"
