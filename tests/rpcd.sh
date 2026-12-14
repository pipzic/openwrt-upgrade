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
# mock/hold makes analyze, check, upgrade and retry wait until mock/release exists.
cat > "$mock/cli" <<'EOF'
#!/bin/sh
d=$OU_MOCK
cmd=$1
printf '%s\n' "$*" >> "$d/calls"
if [ -f "$d/hold" ]; then
	case $cmd in
		# The loop also ends when the test directory is gone, so an aborted run leaves no process behind.
		analyze | check | upgrade | retry) while [ ! -f "$d/release" ] && [ -d "$d" ]; do sleep 1; done ;;
	esac
fi
if [ -f "$d/err.$cmd" ]; then
	printf 'warning: a note\n' >&2
	printf 'openwrt-upgrade: %s\n' "$(cat "$d/err.$cmd")" >&2
fi
case $cmd in
	status)
		printf 'phase=idle\nrelease=25.12.5\npackages=3\nautosave=1\ntarget_version=\nfrom_release=\nbackup_id=\nresult=ok\nwarnings=2\n'
		;;
	packages) printf 'curl\nhtop\n' ;;
	hooks) printf 'docker\tbuiltin\tenabled\nextroot\tbuiltin\tdisabled\nmine\tuser\tenabled\n' ;;
	log)
		printf '2026-12-14 10:00:00 [docker] saved "state"\n2026-12-14 10:00:01 [docker] done\n'
		printf '2026-12-14 10:00:02 [mine] ran\\ok\n2026-12-14 10:00:03 warning: low disk\n'
		;;
	analyze)
		printf 'curl\tbaked\tunknown\tyes\tofficial\nhtop\trestore\tunknown\tyes\tthird-party\n'
		printf 'capacity=1000\ncurrent_image=800\nestimate=900\nfits=yes\n'
		;;
	check)
		printf 'some owut output\ncapacity=1000\ncurrent_image=800\nestimate=900\n'
		printf 'target_version=25.12.6\nimage_size=950\nfits=yes\n'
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
for m in status packages hooks log job_status analyze check package_add package_remove image_set upgrade retry resume; do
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
is .warnings 2 'status warnings'
call packages
is '.packages | join(",")' curl,htop 'packages'
call hooks
is '.hooks | length' 3 'hooks count'
is '.hooks[0] | "\(.name) \(.source) \(.enabled)"' 'docker builtin true' 'hooks first'
is '.hooks[1].enabled' false 'hooks disabled'
is '.hooks[0].last' 'done' 'hooks last result'
is '.hooks[2].last' 'ran\ok' 'hooks last result keeps a backslash'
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
call upgrade '{"version":"25.12.6;x"}'
is .error.code invalid 'upgrade rejects a bad version'
call upgrade '{"version":"123456789.123456789"}'
is .error.code invalid 'upgrade rejects a long version'
call check '{"version":"x"}'
is .error.code invalid 'check rejects a bad version'
call resume
is .ok true 'resume'
pass 'validation and write methods'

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
call check
is .error.code busy 'a second job while one runs is busy'
call retry
is .error.code busy 'retry while a job runs is busy'
touch "$mock/release"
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
is .result.fits yes 'analyze fits'
is .result.estimate 900 'analyze estimate'
is 'has("error")' false 'a good job has no error'
# the lock is released: a new job starts
rm -f "$mock/hold" "$mock/release"
call check '{"version":"25.12.6"}'
job2=$(jq -r .job "$out")
case $job2 in '' | null) fail 'check starts after the first job ended' ;; esac
tries=0
while :; do
	call job_status "{\"job\":\"$job2\"}"
	[ "$(jq -r .state "$out")" = "done" ] && break
	tries=$((tries + 1))
	[ "$tries" -lt 30 ] || fail 'the check job did not finish'
	sleep 1
done
is .result.target_version 25.12.6 'check target version'
is .result.image_size 950 'check image size'
grep -q '^check 25.12.6$' "$mock/calls" || fail 'check passes the version'
call job_status "{\"job\":\"$job1\"}"
is .error.code invalid 'an old job is forgotten'
pass 'jobs'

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
