#!/bin/sh
# Tests of the rpcd plugin of luci-app-openwrt-upgrade. POSIX sh; run with sh or dash.
# The plugin runs against a fake command (OU_CLI) and a jsonfilter shim built on jq; jsonfilter
# exists on OpenWrt only. Needs jq.

# shellcheck disable=SC2016  # the fake scripts are written in single quotes
set -eu

project=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
plugin="$project/packages/luci-app-openwrt-upgrade/root/usr/libexec/rpcd/openwrt-upgrade"
test_dir=$(mktemp -d)
# Release held fake jobs and give them a moment to write their exit files, so the removal does
# not race with a job still writing ("Directory not empty").
trap 'touch "$test_dir/mock/release" 2> /dev/null || :; sleep 1; rm -rf "$test_dir" 2> /dev/null || rm -rf "$test_dir"' EXIT HUP INT TERM

bin="$test_dir/bin"
mock="$test_dir/mock"
mkdir -p "$bin" "$mock"

if ! command -v jq > /dev/null 2>&1; then
	printf 'jq not found: rpcd tests skipped\n' >&2
	exit 0
fi

# jsonfilter shim: the expressions of the plugin are valid jq filters once the leading @ is dropped;
# like jsonfilter, it prints nothing for a missing field.
cat > "$bin/jsonfilter" <<'EOF'
#!/bin/sh
[ "$1" = -e ] || exit 2
f=${2#@}
jq -r "if ($f) == null then empty else ($f) end"
EOF

# Fake command. A file mock/rc.<command> sets its exit code, mock/err.<command> its message;
# mock/hold makes analyze, check, test-build, upgrade and retry wait until mock/release exists.
cat > "$mock/cli" <<'EOF'
#!/bin/sh
d=$OU_MOCK
cmd=$1
printf '%s\n' "$*" >> "$d/calls"
if [ -f "$d/hold" ]; then
	case $cmd in
		# The loop also ends when the test directory is gone, so an aborted run leaves no process behind.
		analyze | check | test-build | upgrade | retry) while [ ! -f "$d/release" ] && [ -d "$d" ]; do sleep 1; done ;;
	esac
fi
if [ -f "$d/err.$cmd" ]; then
	printf 'warning: a note\n' >&2
	printf 'openwrt-upgrade: %s\n' "$(cat "$d/err.$cmd")" >&2
fi
case $cmd in
	status)
		printf 'phase=idle\nrelease=25.12.5\nrelease_name=OpenWrt 25.12.5 r1\nboard=example,router\nbaked=2\ncapacity=1000\ncheck_on_open=1\npackages=3\nautosave=1\ntarget_version=\nfrom_release=\nbackup_id=\nresult=ok\nwarnings=2\nfailed_packages=1\nimage_count=3\nreinstall_count=2\nextroot_saved=no\nextroot_device=/dev/sda1\nextroot_uuid=aaaa-1111\nsize_check=0\n'
		;;
	packages) printf 'curl\nhtop\n' ;;
	hooks) printf 'docker\tbuiltin\tenabled\nextroot\tbuiltin\tdisabled\nmine\tuser\tenabled\nfeeds\tbuiltin\tdeleted\ntweak\toverride\tenabled\n' ;;
	hook)
		case $2 in
			show)
				printf 'file=60-%s\nname=%s\nsource=user\nstate=enabled\n--\n' "$3" "$3"
				printf '%s\n' '#!/bin/sh' 'echo "say \"hi\""' 'exit 0'
				;;
			save) cat > "$d/saved.$3" ;;
		esac
		;;
	log)
		printf '2026-12-14 10:00:00 [docker] saved "state"\n2026-12-14 10:00:01 [docker] done\n'
		printf '2026-12-14 10:00:02 [mine] ran\\ok\n2026-12-14 10:00:03 warning: low disk\n'
		;;
	analyze)
		printf 'R\tcurl\tlist\nR\tkmod-x\thook:extroot\n'
		printf 'P\tcurl\tbaked\t900\tyes\tofficial\t2\t400\nD\tcurl\t1\tlibcurl4\t500\nD\tcurl\t2\tzlib\t100\n'
		printf 'P\thtop\trestore\tunknown\tyes\tthird-party\t0\tunknown\n'
		printf 'total_size=1000\nrestore_size=0\nstock_source=defaults\n'
		printf 'capacity=1000\ncurrent_image=800\nestimate=900\nfits=yes\ncache=miss\n'
		;;
	check)
		printf 'current_version=25.12.2\ncurrent_branch=25.12\nlatest_in_branch=25.12.6\nupgrade_available=yes\n'
		printf 'version=25.12.5\nversion=25.12.6\nversion=26.06.1\nextroot_saved=no\nextroot_device=/dev/sda1\nextroot_uuid=aaaa-1111\ncache=miss\n'
		;;
	test-build)
		printf 'some owut output\ncapacity=1000\ncurrent_image=800\nestimate=900\n'
		printf 'target_version=25.12.6\nimage_size=950\nfits=yes\nram=ok\n'
		;;
esac
exit "$(cat "$d/rc.$cmd" 2> /dev/null || echo 0)"
EOF
chmod +x "$bin/jsonfilter" "$mock/cli"

PATH="$bin:$PATH"
OU_CLI="$mock/cli"
OU_MOCK="$mock"
OU_RPCD_RUN="$test_dir/run"
export PATH OU_CLI OU_MOCK OU_RPCD_RUN

out="$test_dir/out"

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	[ ! -f "$out" ] || cat "$out" >&2
	exit 1
}
pass() { printf 'ok - %s\n' "$*"; }

# call <method> [json]: runs the plugin; the answer goes to $out.
call() {
	call_args=${2-}
	[ -n "$call_args" ] || call_args='{}'
	printf '%s' "$call_args" | "${TEST_SH:-sh}" "$plugin" call "$1" > "$out"
}
# is <jq filter> <expected> <what>
is() {
	got=$(jq -r "$1" "$out" 2> /dev/null) || fail "$3: not valid JSON"
	[ "$got" = "$2" ] || fail "$3: expected [$2], got [$got]"
}
reset() { rm -rf "$mock/hold" "$mock/release" "$mock"/rc.* "$mock"/err.* "$mock/calls" "${test_dir:?}/run"; }

# list
"${TEST_SH:-sh}" "$plugin" list > "$out"
for m in status packages hooks hook_get log job_status analyze check test_build package_add package_remove image_set packages_apply hook_save hook_delete hook_restore hook_enable upgrade retry resume; do
	is "has(\"$m\")" true "list has $m"
done
pass 'list'

# read methods
reset
call status
is .phase idle 'status phase'
is .release 25.12.5 'status release'
is .packages 3 'status packages is a number'
is .autosave true 'status autosave is a boolean'
is .check_on_open true 'status check_on_open is a boolean'
is .baked 2 'status baked is a number'
is .board 'example,router' 'status board'
is .release_name 'OpenWrt 25.12.5 r1' 'status release name'
is .capacity 1000 'status capacity'
is .warnings 2 'status warnings'
is .failed_packages 1 'status failed_packages is a number'
is '.image_count | type' number 'status image_count is a number'
is '.reinstall_count | type' number 'status reinstall_count is a number'
is '.size_check | type' boolean 'status size_check is a boolean'
is .extroot_saved no 'status extroot_saved'
is .extroot_device /dev/sda1 'status extroot_device'
is .extroot_uuid aaaa-1111 'status extroot_uuid'
call packages
is '.packages | join(",")' curl,htop 'packages'
call hooks
is '.hooks | length' 5 'hooks count'
is '.hooks[0] | "\(.name) \(.source) \(.enabled) \(.deleted)"' 'docker builtin true false' 'hooks first'
is '.hooks[1].enabled' false 'hooks disabled'
is '.hooks[3] | "\(.name) \(.enabled) \(.deleted)"' 'feeds false true' 'a deleted hook'
is '.hooks[4].source' override 'an override'
is '.hooks[0].last' 'done' 'hooks last result'
is '.hooks[2].last' 'ran\ok' 'hooks last result keeps a backslash'
call hook_get '{"name":"mine"}'
is .name mine 'hook_get name'
is .file 60-mine 'hook_get file'
is .source user 'hook_get source'
is .state enabled 'hook_get state'
is '.content | endswith("\n")' true 'hook_get content ends with a newline'
is '.content | split("\n") | .[1]' 'echo "say \"hi\""' 'hook_get keeps quotes and backslashes'
is '.content | split("\n") | length' 4 'hook_get lines'
grep -q '^hook show mine$' "$mock/calls" || fail 'hook_get asks for the hook'
for bad in '' 'a b' 'a;b' '../x' '..' '.' '-x'; do
	jq -n --arg n "$bad" '{name: $n}' > "$test_dir/args"
	call hook_get "$(cat "$test_dir/args")"
	is .error.code invalid "hook_get rejects [$bad]"
done
call log '{"lines":4}'
is '.lines | length' 4 'log lines'
is '.lines[0]' '2026-12-14 10:00:00 [docker] saved "state"' 'log escapes quotes'
grep -q '^log 4$' "$mock/calls" || fail 'log passes the line count'
call log '{"lines":0}'
is .error.code invalid 'log lines 0'
call log '{"lines":5001}'
is .error.code invalid 'log lines 5001'
call log '{"lines":"x"}'
is .error.code invalid 'log lines not a number'
pass 'read methods'

# validation
reset
for bad in '' '-x' 'a b' 'a;b' 'a/b'; do
	jq -n --arg n "$bad" '{name: $n}' > "$test_dir/args"
	call package_add "$(cat "$test_dir/args")"
	is .error.code invalid "package_add rejects [$bad]"
done
long=$(printf 'a%.0s' $(seq 1 65))
call package_add "{\"name\":\"$long\"}"
is .error.code invalid 'package name over 64 characters'
[ ! -f "$mock/calls" ] || fail 'an invalid name must not reach the command'
call package_add '{"name":"curl"}'
is .ok true 'package_add'
call package_remove '{"name":"curl"}'
is .ok true 'package_remove'
call image_set '{"name":"curl","image":true}'
is .ok true 'image_set true'
call image_set '{"name":"curl","image":false}'
is .ok true 'image_set false'
call image_set '{"name":"curl"}'
is .error.code invalid 'image_set needs image'
grep -q '^add curl$' "$mock/calls" || fail 'add call'
grep -q '^remove curl$' "$mock/calls" || fail 'remove call'
grep -q '^image add curl$' "$mock/calls" || fail 'image add call'
grep -q '^image remove curl$' "$mock/calls" || fail 'image remove call'
# the Packages page saves all its changes in one call
reset
call packages_apply '{"remove":["old"],"add":["new1","new2"],"image_remove":["curl"],"image_add":["htop"]}'
is .ok true 'packages_apply'
is .applied 5 'packages_apply counts the changes'
eq_calls=$(tr '\n' ',' < "$mock/calls")
[ "$eq_calls" = 'remove old,add new1,add new2,image remove curl,image add htop,' ] || fail "packages_apply runs the changes in order: $eq_calls"
reset
call packages_apply '{}'
is .ok true 'packages_apply with nothing to do'
is .applied 0 'packages_apply applies nothing'
[ ! -f "$mock/calls" ] || fail 'packages_apply with nothing calls nothing'
reset
call packages_apply '{"add":["fine","bad name"],"image_add":["x"]}'
is .error.code invalid 'packages_apply rejects a bad name'
[ ! -f "$mock/calls" ] || fail 'packages_apply checks every name before it runs anything'
call packages_apply '{"image_remove":["-rf"]}'
is .error.code invalid 'packages_apply rejects a leading dash'
printf '2\n' > "$mock/rc.image"
printf 'not_official: x is not available from an official repository\n' > "$mock/err.image"
call packages_apply '{"add":["a"],"image_add":["x"],"remove":["z"]}'
is .error.code invalid 'packages_apply reports the failing command'
is .error.message 'not_official: x is not available from an official repository' 'packages_apply passes the message on'
eq_calls=$(tr '\n' ',' < "$mock/calls")
[ "$eq_calls" = 'remove z,add a,image add x,' ] || fail "packages_apply stops at the first failure: $eq_calls"
reset
call upgrade '{"version":"25.12.6;x"}'
is .error.code invalid 'upgrade rejects a bad version'
call upgrade '{"version":"123456789.123456789"}'
is .error.code invalid 'upgrade rejects a long version'
call test_build '{"version":"x"}'
is .error.code invalid 'test_build rejects a bad version'
call check '{"refresh":"x"}'
is .error.code invalid 'check rejects a bad refresh'
call resume
is .ok true 'resume'
pass 'validation and write methods'

# hook write methods
reset
printf '#!/bin/sh\ncase ${1-} in\n\tpre-upgrade) echo "a \\"b\\"" ;;\nesac\nexit 0\n' > "$test_dir/hook.sh"
jq -n --arg c "$(cat "$test_dir/hook.sh")" '{name: "60-mine", content: $c}' > "$test_dir/args"
call hook_save "$(cat "$test_dir/args")"
is .ok true 'hook_save'
grep -q '^hook save 60-mine$' "$mock/calls" || fail 'hook_save calls the command'
eq_text=$(cat "$mock/saved.60-mine")
[ "$eq_text" = "$(cat "$test_dir/hook.sh")" ] || fail 'hook_save passes the text on stdin unchanged'
for bad in '' 'mine' '6-x' '60-a b' '60-A' '60-a;b' '../60-x'; do
	jq -n --arg n "$bad" '{name: $n, content: "exit 0"}' > "$test_dir/args"
	call hook_save "$(cat "$test_dir/args")"
	is .error.code invalid "hook_save rejects the name [$bad]"
done
call hook_save '{"name":"60-mine","content":""}'
is .error.code invalid 'hook_save rejects an empty text'
call hook_save '{"name":"60-mine"}'
is .error.code invalid 'hook_save needs a text'
printf '2\n' > "$mock/rc.hook"
printf 'syntax error: hook: 3: Syntax error\n' > "$mock/err.hook"
call hook_save '{"name":"60-mine","content":"case x in"}'
is .error.code invalid 'hook_save: a syntax error is an invalid input'
is .error.message 'syntax error: hook: 3: Syntax error' 'hook_save: the message of the command is passed on'
reset
call hook_delete '{"name":"docker"}'
is .ok true 'hook_delete'
call hook_restore '{"name":"docker"}'
is .ok true 'hook_restore'
call hook_enable '{"name":"docker","enabled":false}'
is .ok true 'hook_enable false'
call hook_enable '{"name":"docker","enabled":true}'
is .ok true 'hook_enable true'
grep -q '^hook delete docker$' "$mock/calls" || fail 'hook_delete call'
grep -q '^hook restore docker$' "$mock/calls" || fail 'hook_restore call'
grep -q '^hook disable docker$' "$mock/calls" || fail 'hook disable call'
grep -q '^hook enable docker$' "$mock/calls" || fail 'hook enable call'
call hook_enable '{"name":"docker"}'
is .error.code invalid 'hook_enable needs enabled'
call hook_delete '{"name":"a b"}'
is .error.code invalid 'hook_delete validates the name'
call hook_restore '{"name":""}'
is .error.code invalid 'hook_restore validates the name'
printf '4\n' > "$mock/rc.hook"
printf 'cannot change hooks during an upgrade\n' > "$mock/err.hook"
call hook_delete '{"name":"docker"}'
is .error.code phase 'hook_delete during an upgrade'
pass 'hook methods'

# exit codes become error codes
reset
for pair in '2 invalid' '75 busy' '3 too_big' '4 phase' '1 failed' '9 failed'; do
	code=${pair% *}
	want=${pair#* }
	printf '%s\n' "$code" > "$mock/rc.add"
	printf 'the reason\n' > "$mock/err.add"
	call package_add '{"name":"curl"}'
	is .error.code "$want" "exit $code maps to $want"
	is .error.message 'the reason' "message of exit $code"
done
reset
printf '1\n' > "$mock/rc.status"
call status
is .error.code failed 'status failure'
reset
printf '2\n' > "$mock/rc.image"
printf 'not_official: x is not available from an official repository\n' > "$mock/err.image"
call image_set '{"name":"x","image":true}'
is .error.code invalid 'image add of a third-party package'
pass 'error mapping'

# jobs
reset
touch "$mock/hold"
call analyze
job1=$(jq -r .job "$out")
case $job1 in '' | null) fail 'analyze returns a job id' ;; esac
call job_status "{\"job\":\"$job1\"}"
is .state running 'job is running'
is 'has("result")' false 'a running job has no result'
call test_build
is .error.code busy 'a second job while one runs is busy'
call retry
is .error.code busy 'retry while a job runs is busy'
# a second analysis (no refresh) joins the running one; a refresh stays busy
call analyze
is .job "$job1" 'a second analysis joins the running one'
call analyze '{"refresh":true}'
is .error.code busy 'an analysis with refresh while one runs is busy'
# the light check is read-only: it has its own lock and runs next to the analysis
call check
jobc=$(jq -r .job "$out")
case $jobc in '' | null) fail 'the light check starts while an analysis runs' ;; esac
call check
is .job "$jobc" 'a second light check joins the running one'
call check '{"refresh":true}'
is .job "$jobc" 'a light check with refresh joins the running one too'
call job_status "{\"job\":\"$jobc\"}"
is .state running 'the light check runs next to the analysis'
call job_status "{\"job\":\"$job1\"}"
is .state running 'the analysis keeps running while a check starts'
touch "$mock/release"
tries=0
while :; do
	call job_status "{\"job\":\"$jobc\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the light check next to the analysis did not finish'
	sleep 1
done
is '.result.versions | length' 3 'the parallel light check has its result'
tries=0
while :; do
	call job_status "{\"job\":\"$job1\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the job did not finish'
	sleep 1
done
is .exit 0 'job exit code'
is '.result.packages | length' 2 'analyze rows'
is '.result.packages[0] | "\(.name) \(.mode) \(.profile) \(.source)"' 'curl baked true official' 'analyze row one'
is '.result.packages[1].source' third-party 'analyze row two'
is '.result.packages[0] | "\(.size) \(.ndeps) \(.file_size)"' '900 2 400' 'analyze row sizes and the number of dependencies'
is '.result.packages[0].deps | length' 2 'analyze tree rows belong to their package'
is '.result.packages[0].deps[1] | "\(.name) \(.depth) \(.size)"' 'zlib 2 100' 'analyze tree row'
is '.result.packages[1].deps | length' 0 'a package without dependencies has an empty tree'
is .result.total_size 1000 'analyze total size'
is .result.stock_source defaults 'analyze stock source'
is '.result.required | length' 2 'analyze lists the required packages'
is '.result.required.curl' list 'a package required by an image list'
is '.result.required["kmod-x"]' hook:extroot 'a package required by a hook'
is .result.cache miss 'analyze cache state'
is .result.fits yes 'analyze fits'
is .result.estimate 900 'analyze estimate'
is 'has("error")' false 'a good job has no error'
# the lock is released: a new job starts
rm -f "$mock/hold" "$mock/release"
call test_build '{"version":"25.12.6"}'
job2=$(jq -r .job "$out")
case $job2 in '' | null) fail 'test_build starts after the first job ended' ;; esac
tries=0
while :; do
	call job_status "{\"job\":\"$job2\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the test build job did not finish'
	sleep 1
done
is .result.target_version 25.12.6 'test_build target version'
is .result.image_size 950 'test_build image size'
is .result.ram ok 'test_build memory check'
is '.result.versions | length' 0 'a job without versions has an empty list'
grep -q '^test-build 25.12.6$' "$mock/calls" || fail 'test_build passes the version'
call test_build
job6=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job6\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the default test build job did not finish'
	sleep 1
done
grep -q '^test-build$' "$mock/calls" || fail 'test_build without a version'
# the light check: versions become a list
call check
job7=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job7\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the check job did not finish'
	sleep 1
done
is .result.current_version 25.12.2 'check current version'
is .result.latest_in_branch 25.12.6 'check latest in the branch'
is .result.upgrade_available yes 'check upgrade available'
is '.result.versions | join(",")' 25.12.5,25.12.6,26.06.1 'check versions list'
is .result.extroot_saved no 'check reports extroot_saved'
is .result.extroot_uuid aaaa-1111 'check reports the extroot uuid'
is 'has("error")' false 'a good check has no error'
grep -q '^check$' "$mock/calls" || fail 'check without refresh'
call check '{"refresh":true}'
job8=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job8\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the refreshing check job did not finish'
	sleep 1
done
grep -q '^check --refresh$' "$mock/calls" || fail 'check passes refresh'
call analyze '{"refresh":true}'
job5=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job5\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the refresh job did not finish'
	sleep 1
done
grep -q '^analyze --refresh$' "$mock/calls" || fail 'analyze passes refresh'
call analyze '{"refresh":"x"}'
is .error.code invalid 'analyze rejects a bad refresh'
call job_status "{\"job\":\"$job1\"}"
is .error.code invalid 'an old job is forgotten'
pass 'jobs'

# an analysis cannot take the lock of a check that still runs, and a check does not wait for it
reset
touch "$mock/hold"
call check
jobd=$(jq -r .job "$out")
call analyze
joba=$(jq -r .job "$out")
case $joba in '' | null) fail 'an analysis starts while a light check runs' ;; esac
call analyze
is .job "$joba" 'a second analysis joins the running one next to a check'
touch "$mock/release"
tries=0
while :; do
	call job_status "{\"job\":\"$joba\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the analysis next to the check did not finish'
	sleep 1
done
call job_status "{\"job\":\"$jobd\"}"
is .state 'done' 'the light check ended too'
pass 'light check lock'

# a failing job
reset
printf '3\n' > "$mock/rc.upgrade"
printf 'the image is too big\n' > "$mock/err.upgrade"
call upgrade '{"version":"25.12.6"}'
job3=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job3\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the upgrade job did not finish'
	sleep 1
done
is .exit 3 'failed job exit code'
is .error.code too_big 'failed job error code'
is .error.message 'the image is too big' 'failed job message'
call job_status '{"job":"x;y"}'
is .error.code invalid 'job id is validated'
pass 'failing job'

# the refusal because of a missing third-party feed: the flag is passed on, the code is its own
reset
call upgrade '{"version":"25.12.6"}'
tries=0
job5=$(jq -r .job "$out")
while :; do
	call job_status "{\"job\":\"$job5\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the default upgrade job did not finish'
	sleep 1
done
grep -qx 'upgrade 25.12.6' "$mock/calls" || fail 'upgrade does not ignore missing feeds by default'
reset
call upgrade '{"version":"25.12.6","ignore_missing_feeds":false}'
job5=$(jq -r .job "$out")
sleep 1
grep -qx 'upgrade 25.12.6' "$mock/calls" || fail 'ignore_missing_feeds=false is the default'
reset
call upgrade '{"version":"25.12.6","ignore_missing_feeds":true}'
job5=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job5\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the upgrade job with the option did not finish'
	sleep 1
done
grep -qx 'upgrade --ignore-missing-feeds 25.12.6' "$mock/calls" || fail 'ignore_missing_feeds=true is passed to the command'
call upgrade '{"version":"25.12.6","ignore_missing_feeds":"maybe"}'
is .error.code invalid 'upgrade rejects a bad ignore_missing_feeds'
reset
printf '1\n' > "$mock/rc.upgrade"
printf 'feeds_missing: the feeds in custom.list have no packages for OpenWrt 25.12.6 yet\n' > "$mock/err.upgrade"
call upgrade '{"version":"25.12.6"}'
job5=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job5\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the refused upgrade job did not finish'
	sleep 1
done
is .error.code feeds_missing 'a missing third-party feed has its own error code'
is .exit 1 'the refusal keeps the exit code 1'
printf 'the openwrt-upgrade feed has no packages\n' > "$mock/err.upgrade"
call upgrade '{"version":"25.12.6"}'
job5=$(jq -r .job "$out")
tries=0
while :; do
	call job_status "{\"job\":\"$job5\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the own feed refusal job did not finish'
	sleep 1
done
is .error.code failed 'a missing own feed stays a plain failure'
pass 'feeds_missing refusal'

# the refusal because the extroot would not survive the flash has its own code, with or without the option
reset
printf '1\n' > "$mock/rc.upgrade"
printf "extroot_not_saved: the router runs from the external disk /dev/sda1, but /etc/config/fstab has no /overlay mount for it. Nothing was flashed\n" > "$mock/err.upgrade"
for args in '{"version":"25.12.6"}' '{"version":"25.12.6","ignore_missing_feeds":true}'; do
	call upgrade "$args"
	job5=$(jq -r .job "$out")
	tries=0
	while :; do
		call job_status "{\"job\":\"$job5\"}"
		[ "$(jq -r .state "$out")" = "done" ] && break
		tries=$((tries + 1))
		[ "$tries" -lt 30 ] || fail 'the extroot refusal job did not finish'
		sleep 1
	done
	is .error.code extroot_not_saved 'a lost extroot has its own error code'
	is .exit 1 'the extroot refusal keeps the exit code 1'
	is '.error.message | startswith("extroot_not_saved: ")' true 'the extroot refusal message is passed on'
done
pass 'extroot_not_saved refusal'

# a dead job process without an exit code
reset
mkdir -p "$test_dir/run/lock" "$test_dir/run/1-2"
printf '999999\n' > "$test_dir/run/lock/pid"
call job_status '{"job":"1-2"}'
is .state 'done' 'vanished job is finished'
is .error.code failed 'vanished job is a failure'
call retry
job4=$(jq -r .job "$out")
case $job4 in '' | null) fail 'a stale lock is taken over' ;; esac
pass 'stale lock'

printf 'All rpcd tests passed.\n'
