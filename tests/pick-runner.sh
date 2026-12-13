#!/usr/bin/env bash
# Stubbed-curl tests for scripts/pick-runner.sh, one per unit-proofed scenario
# of the runner-picker spec.

set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 1
root=$PWD

dir=$(mktemp -d)
trap 'command rm -rf "$dir"' EXIT

# The script runs with nothing on PATH but these: the tools check01's picker
# instances are provisioned with (runner-picker spec, "The picker needs only
# tools check01 has"). The stubs use the full PATH themselves.
export STUB_PATH=$PATH
mkdir -p "$dir/bin"
: >"$dir/missing"
ln -s "$(command -v jq)" "$dir/bin/jq"
cat >"$dir/bin/curl" <<'STUB'
#!/bin/bash
# curl ... --config - <url>: the token comes on stdin as a config header line.
# Serves fixtures from $STUB; STUB_FAIL=runners|runs|jobs fails that call.
PATH=$STUB_PATH
echo "$*" >>"$STUB/argv"
token=$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p')
url=${!#}
path=${url#https://api.github.com/}
echo "$token $path" >>"$STUB/calls"
case $path in
  */actions/runners*) kind=runners; file=$STUB/runners.json ;;
  */actions/runs?status=queued*) kind=runs; file=$STUB/runs_queued.json ;;
  */actions/runs?status=in_progress*) kind=runs; file=$STUB/runs_in_progress.json ;;
  */actions/runs/*/jobs*) kind=jobs; id=${path#*/runs/}; file=$STUB/jobs_${id%%/*}.json ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
[ "${STUB_FAIL:-}" = "$kind" ] && { echo "curl: (22) The requested URL returned error: 500" >&2; exit 22; }
cat "$file"
STUB
cat >"$dir/bin/timeout" <<'STUB'
#!/bin/bash
# Records the duration and command; STUB_TIMEOUT=1 makes every call time out.
echo "$1 $2" >>"$STUB/timeouts"
[ "${STUB_TIMEOUT:-}" = 1 ] && exit 124
shift
exec "$@"
STUB
chmod +x "$dir/bin/curl" "$dir/bin/timeout"

fail=0
check() {
  if [ "$2" = "$3" ]; then
    echo "ok   $1"
  else
    echo "FAIL $1"
    printf '  want: %s\n  got:  %s\n' "$2" "$3"
    fail=1
  fi
}

fixture() {
  export STUB=$dir/stub
  command rm -rf "$STUB"
  mkdir -p "$STUB"
  printf '%s' '{"runners":[{"name":"check01-x","status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"homelab-check"}]},{"name":"check01-x-picker","status":"online","busy":true,"labels":[{"name":"self-hosted"},{"name":"homelab-picker"}]}]}' >"$STUB/runners.json"
  printf '%s' '{"workflow_runs":[]}' >"$STUB/runs_queued.json"
  printf '%s' '{"workflow_runs":[]}' >"$STUB/runs_in_progress.json"
  unset STUB_FAIL STUB_TIMEOUT
}

run() {
  : >"$STUB/calls"
  : >"$STUB/argv"
  : >"$STUB/timeouts"
  : >"$dir/out"
  : >"$dir/summary"
  PATH=$dir/bin TOKEN_STATUS=${TOKEN_STATUS-} APP_TOKEN=${APP_TOKEN-app-tok} GH_TOKEN=gh-tok GITHUB_REPOSITORY=Rue-Asha/x \
    GITHUB_OUTPUT=$dir/out GITHUB_STEP_SUMMARY=$dir/summary "$BASH" scripts/pick-runner.sh >"$dir/stdout" 2>&1
  rc=$?
  grep 'command not found' "$dir/stdout" >>"$dir/missing"
  runner=$(sed -n 's/^runner=//p' "$dir/out")
  reason=$(sed -n 's/^reason=//p' "$dir/out")
  summary=$(<"$dir/summary")
}

hosted='"ubuntu-24.04"'
homelab='["self-hosted","homelab-check"]'

fixture
run
check "Scenario: An idle homelab runner is picked (output)" "$homelab" "$runner"
check "Scenario: An idle homelab runner is picked (summary)" "runner: $homelab — homelab runner idle" "$summary"
check "Scenario: An idle homelab runner is picked (exit 0)" 0 "$rc"
check "Scenario: An idle homelab runner is picked (runner read with the App token)" "app-tok" "$(grep 'actions/runners' "$STUB/calls" | cut -d' ' -f1 | head -1)"
check "Scenario: An idle homelab runner is picked (runs read with GITHUB_TOKEN)" "gh-tok" "$(grep 'actions/runs' "$STUB/calls" | cut -d' ' -f1 | head -1)"
check "Scenario: An API error or timeout sends the job to hosted (every call is bounded by 10 s)" \
  "3 calls, 3 under '10 curl'" "$(wc -l <"$STUB/calls" | tr -d ' ') calls, $(grep -cx '10 curl' "$STUB/timeouts") under '10 curl'"
check "pick-runner keeps tokens off the command line" "0" "$(grep -c 'app-tok\|gh-tok' "$STUB/argv")"

fixture
sed -i 's/"name":"check01-x","status":"online","busy":false/"name":"check01-x","status":"online","busy":true/' "$STUB/runners.json"
run
check "Scenario: A busy runner sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: A busy runner sends the job to hosted (reason names the runner)" "homelab runner check01-x is busy" "$reason"
check "Scenario: A busy runner sends the job to hosted (exit 0)" 0 "$rc"

fixture
printf '%s' '{"workflow_runs":[{"id":7}]}' >"$STUB/runs_in_progress.json"
printf '%s' '{"jobs":[{"name":"build-and-test","status":"in_progress","labels":["self-hosted","homelab-check"]},{"name":"checks","status":"queued","labels":["ubuntu-24.04"]},{"name":"nightly-e2e","status":"queued","labels":["self-hosted","homelab-check"]}]}' >"$STUB/jobs_7.json"
run
check "Scenario: A queued job for the label sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: A queued job for the label sends the job to hosted (reason names the job)" "job nightly-e2e of run 7 is queued for homelab-check" "$reason"
check "Scenario: A queued job for the label sends the job to hosted (summary)" "runner: $hosted — job nightly-e2e of run 7 is queued for homelab-check" "$summary"

fixture
printf '%s' '{"workflow_runs":[{"id":9}]}' >"$STUB/runs_queued.json"
printf '%s' '{"jobs":[{"name":"other","status":"queued","labels":["ubuntu-24.04"]},{"name":"done","status":"completed","labels":["self-hosted","homelab-check"]}]}' >"$STUB/jobs_9.json"
run
check "Scenario: A queued job for the label sends the job to hosted (other labels and states are ignored)" "$homelab" "$runner"

fixture
sed -i 's/"status":"online","busy":false/"status":"offline","busy":false/' "$STUB/runners.json"
run
check "Scenario: An offline runner sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: An offline runner sends the job to hosted (reason)" "homelab runner is offline" "$reason"

fixture
printf '%s' '{"runners":[]}' >"$STUB/runners.json"
run
check "Scenario: An offline runner sends the job to hosted (no runner at all)" "$hosted" "$runner"

fixture
APP_TOKEN= run
check "Scenario: No App credentials send the job to hosted (output)" "$hosted" "$runner"
check "Scenario: No App credentials send the job to hosted (reason)" "no picker credentials" "$reason"
check "Scenario: No App credentials send the job to hosted (no API call)" "0" "$(wc -l <"$STUB/calls" | tr -d ' ')"
check "Scenario: No App credentials send the job to hosted (exit 0)" 0 "$rc"

fixture
STUB_FAIL=runners run
check "Scenario: An API error or timeout sends the job to hosted (runner call fails)" "$hosted" "$runner"
check "Scenario: An API error or timeout sends the job to hosted (names the runner call)" "runner API call failed" "$reason"
check "Scenario: An API error or timeout sends the job to hosted (exit 0)" 0 "$rc"

fixture
STUB_FAIL=runs run
check "Scenario: An API error or timeout sends the job to hosted (runs call fails)" "$hosted|workflow runs API call failed" "$runner|$reason"

fixture
printf '%s' '{"workflow_runs":[{"id":7}]}' >"$STUB/runs_queued.json"
STUB_FAIL=jobs run
check "Scenario: An API error or timeout sends the job to hosted (jobs call fails)" "$hosted|jobs API call for run 7 failed" "$runner|$reason"

fixture
STUB_TIMEOUT=1 run
check "Scenario: An API error or timeout sends the job to hosted (timeout)" "$hosted|runner API call failed" "$runner|$reason"
check "Scenario: An API error or timeout sends the job to hosted (timeout exit 0)" 0 "$rc"

fixture
TOKEN_STATUS=failure APP_TOKEN= run
check "Scenario: An API error or timeout sends the job to hosted (token mint fails)" "$hosted|App token mint failed" "$runner|$reason"
check "Scenario: An API error or timeout sends the job to hosted (no API call after a failed mint)" "0" "$(wc -l <"$STUB/calls" | tr -d ' ')"

check "Scenario: The picker needs only tools check01 has (bash, timeout, curl, jq; no gh)" "" "$(sort -u "$dir/missing")"

exit "$fail"
