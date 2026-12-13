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
# Serves fixtures keyed by repo from $STUB/<repo>/{runners,runs_queued,
# runs_in_progress,jobs_<id>}.json and, in the second count, $STUB/r2/<repo>/...
# when present. Repos without a fixture get an online, idle, labelled runner
# (plus a busy online homelab-picker runner, which must never count) and empty
# run lists. STUB_FAIL=<repo|*>:<runners|runs|jobs>[:<queued|in_progress>]
# fails that call (runs: both lists unless a status is given)
# (STUB_STATUS is the HTTP status it reports); STUB_FAIL_ROUND limits it to one
# count.
PATH=$STUB_PATH
echo "$*" >>"$STUB/argv"
token=$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p')
url=${!#}
case $url in
  https://api.github.com/*) ;;
  *) echo "unexpected url: $url" >&2; exit 2 ;;
esac
path=${url#https://api.github.com/}
echo "$token $path" >>"$STUB/calls"
repo=${path#repos/Rue-Asha/}
repo=${repo%%/*}
case $path in
  */actions/runners*) kind=runners; file=runners.json ;;
  */actions/runs?status=queued*) kind=runs; rstat=queued; file=runs_queued.json ;;
  */actions/runs?status=in_progress*) kind=runs; rstat=in_progress; file=runs_in_progress.json ;;
  */actions/runs/*/jobs*) kind=jobs; id=${path#*/runs/}; file=jobs_${id%%/*}.json ;;
  *) echo "unexpected: $*" >&2; exit 2 ;;
esac
if [ "$kind" = runners ] && [ "$repo" = "${PICK_REPOS%%,*}" ]; then
  echo $(($(cat "$STUB/round" 2>/dev/null || echo 0) + 1)) >"$STUB/round"
fi
round=$(cat "$STUB/round" 2>/dev/null || echo 1)
fspec=${STUB_FAIL#*:}
if [ -n "${STUB_FAIL:-}" ] && [ "${fspec%%:*}" = "$kind" ] &&
  { [ "$fspec" = "$kind" ] || [ "${fspec#*:}" = "${rstat:-}" ]; } &&
  { [ "${STUB_FAIL%%:*}" = "$repo" ] || [ "${STUB_FAIL%%:*}" = '*' ]; } &&
  { [ -z "${STUB_FAIL_ROUND:-}" ] || [ "$STUB_FAIL_ROUND" = "$round" ]; }; then
  echo "curl: (22) The requested URL returned error: ${STUB_STATUS:-500}" >&2
  exit 22
fi
f=$STUB/$repo/$file
[ "$round" = 2 ] && [ -f "$STUB/r2/$repo/$file" ] && f=$STUB/r2/$repo/$file
if [ -f "$f" ]; then
  cat "$f"
else
  case $kind in
    runners) printf '{"runners":[{"name":"check01-%s","status":"online","busy":false,"labels":[{"name":"self-hosted"},{"name":"homelab-check"}]},{"name":"check01-%s-picker","status":"online","busy":true,"labels":[{"name":"self-hosted"},{"name":"homelab-picker"}]}]}' "$repo" "$repo" ;;
    runs) printf '{"workflow_runs":[]}' ;;
    jobs) printf '{"jobs":[]}' ;;
  esac
fi
STUB
cat >"$dir/bin/timeout" <<'STUB'
#!/bin/bash
# Records the duration and command, and the full argv; STUB_TIMEOUT=1 makes
# every call time out, STUB_TIMEOUT_ON=<text> only calls whose argv has the text.
echo "$1 $2" >>"$STUB/timeouts"
echo "$*" >>"$STUB/timeout_argv"
[ "${STUB_TIMEOUT:-}" = 1 ] && exit 124
[ -n "${STUB_TIMEOUT_ON:-}" ] && [[ "$*" == *"$STUB_TIMEOUT_ON"* ]] && exit 124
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

six=Creative-Archive,Life-Manager,Notes-Archive,Rues-Arcade,Rues-Cooking-Hub,Homelab-Managment
self=Rues-Cooking-Hub

unset GH_TOKEN MAX_HOMELAB PICK_JITTER_MAX PICK_BUDGET GITHUB_API_URL STUB_FAIL STUB_FAIL_ROUND STUB_STATUS STUB_TIMEOUT STUB_TIMEOUT_ON

fixture() {
  export STUB=$dir/stub
  command rm -rf "$STUB"
  mkdir -p "$STUB"
  unset STUB_FAIL STUB_FAIL_ROUND STUB_STATUS STUB_TIMEOUT STUB_TIMEOUT_ON
}

# put <path under $STUB> <content>
put() {
  mkdir -p "$(dirname "$STUB/$1")"
  printf '%s' "$2" >"$STUB/$1"
}

# rj <name> <status> <busy> <label>...: one runner object.
rj() {
  local name=$1 st=$2 busy=$3 labels
  shift 3
  labels=$(printf '{"name":"%s"},' "$@")
  printf '{"name":"%s","status":"%s","busy":%s,"labels":[%s]}' "$name" "$st" "$busy" "${labels%,}"
}

# runners <path> <runner json>...
runners() {
  local p=$1
  shift
  put "$p" "$(IFS=,; printf '{"runners":[%s]}' "$*")"
}

# busy_runner <repo> [r2/]: an online busy homelab-check runner in the repo.
busy_runner() {
  runners "${2-}$1/runners.json" "$(rj "check01-$1" online true self-hosted homelab-check)"
}

# queued_job <repo> <run id> <queued|in_progress> [r2/]: a run of the repo with
# one job queued for homelab-check.
queued_job() {
  put "${4-}$1/runs_$3.json" "{\"workflow_runs\":[{\"id\":$2}]}"
  put "${4-}$1/jobs_$2.json" '{"jobs":[{"name":"build-and-test","status":"queued","labels":["self-hosted","homelab-check"]}]}'
}

# run: BARE=1 leaves PICK_JITTER_MAX unset. TRAP=<cmd> runs before every
# command of the script (DEBUG trap) and SEED=<n> seeds $RANDOM, so a test can
# pin the clock and the jitter independent of bash's SECONDS granularity; with
# either, the script is sourced by a wrapper shell instead of run as
# `bash scripts/pick-runner.sh`, as picker.yml does.
run() {
  : >"$STUB/calls"
  : >"$STUB/argv"
  : >"$STUB/timeouts"
  : >"$STUB/timeout_argv"
  : >"$dir/out"
  : >"$dir/summary"
  (
    export PATH=$dir/bin
    export TOKEN_STATUS=${TOKEN_STATUS-} APP_TOKEN=${APP_TOKEN-app-tok} GITHUB_REPOSITORY=Rue-Asha/${SELF:-$self}
    export PICK_REPOS=$six GITHUB_OUTPUT=$dir/out GITHUB_STEP_SUMMARY=$dir/summary
    [ -n "${BARE:-}" ] || export PICK_JITTER_MAX=0
    if [ -n "${TRAP-}${SEED-}" ]; then
      exec "$BASH" -c 'set -T; [ -z "$1" ] || trap "$1" DEBUG; [ -z "$2" ] || RANDOM=$2; . scripts/pick-runner.sh' x "${TRAP-}" "${SEED-}" >"$dir/stdout" 2>&1
    fi
    exec "$BASH" scripts/pick-runner.sh >"$dir/stdout" 2>&1
  )
  rc=$?
  grep 'command not found' "$dir/stdout" >>"$dir/missing"
  runner=$(sed -n 's/^runner=//p' "$dir/out")
  reason=$(sed -n 's/^reason=//p' "$dir/out")
  summary=$(<"$dir/summary")
}

ncalls() { grep -c "$1" "$STUB/calls"; }

hosted='"ubuntu-24.04"'
homelab='["self-hosted","homelab-check"]'

fixture
run
check "Scenario: An idle homelab runner is picked (output)" "$homelab" "$runner"
check "Scenario: An idle homelab runner is picked (summary)" "runner: $homelab — homelab runner idle" "$summary"
check "Scenario: An idle homelab runner is picked (exit 0)" 0 "$rc"
check "Scenario: An API error or timeout sends the job to hosted (every call is bounded by 10 s)" \
  "36 calls, 36 under '10 curl'" "$(wc -l <"$STUB/calls" | tr -d ' ') calls, $(grep -cx '10 curl' "$STUB/timeouts") under '10 curl'"

fixture
runners "$self/runners.json" "$(rj check01-x online true self-hosted homelab-check)" "$(rj check01-x-picker online true self-hosted homelab-picker)"
MAX_HOMELAB=2 run
check "Scenario: A busy runner sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: A busy runner sends the job to hosted (reason names the runner)" "homelab runner check01-x is busy" "$reason"
check "Scenario: A busy runner sends the job to hosted (exit 0)" 0 "$rc"

fixture
put "$self/runs_in_progress.json" '{"workflow_runs":[{"id":7}]}'
put "$self/jobs_7.json" '{"jobs":[{"name":"build-and-test","status":"in_progress","labels":["self-hosted","homelab-check"]},{"name":"checks","status":"queued","labels":["ubuntu-24.04"]},{"name":"nightly-e2e","status":"queued","labels":["self-hosted","homelab-check"]}]}'
MAX_HOMELAB=2 run
check "Scenario: A queued job for the label sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: A queued job for the label sends the job to hosted (reason names the job)" "job nightly-e2e of run 7 is queued for homelab-check" "$reason"
check "Scenario: A queued job for the label sends the job to hosted (summary)" "runner: $hosted — job nightly-e2e of run 7 is queued for homelab-check" "$summary"

fixture
put "$self/runs_queued.json" '{"workflow_runs":[{"id":9}]}'
put "$self/jobs_9.json" '{"jobs":[{"name":"other","status":"queued","labels":["ubuntu-24.04"]},{"name":"done","status":"completed","labels":["self-hosted","homelab-check"]}]}'
run
check "Scenario: A queued job for the label sends the job to hosted (other labels and states are ignored)" "$homelab" "$runner"

fixture
runners "$self/runners.json" "$(rj check01-x offline false self-hosted homelab-check)" "$(rj check01-x-picker online true self-hosted homelab-picker)"
run
check "Scenario: An offline runner sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: An offline runner sends the job to hosted (reason)" "homelab runner is offline" "$reason"

fixture
runners "$self/runners.json" "$(rj check01-x-picker online true self-hosted homelab-picker)"
run
check "Scenario: An offline runner sends the job to hosted (no runner at all)" "$hosted" "$runner"

fixture
APP_TOKEN= run
check "Scenario: No App credentials send the job to hosted (output)" "$hosted" "$runner"
check "Scenario: No App credentials send the job to hosted (reason)" "no picker credentials" "$reason"
check "Scenario: No App credentials send the job to hosted (no API call)" "0" "$(wc -l <"$STUB/calls" | tr -d ' ')"
check "Scenario: No App credentials send the job to hosted (exit 0)" 0 "$rc"

fixture
STUB_FAIL=$self:runners run
check "Scenario: An API error or timeout sends the job to hosted (runner call fails)" "$hosted" "$runner"
check "Scenario: An API error or timeout sends the job to hosted (names the runner call and repo)" "runner API call for $self failed" "$reason"
check "Scenario: An API error or timeout sends the job to hosted (exit 0)" 0 "$rc"

fixture
STUB_FAIL=$self:runs run
check "Scenario: An API error or timeout sends the job to hosted (runs call fails)" "$hosted|workflow runs API call for $self failed" "$runner|$reason"

fixture
queued_job $self 7 queued
STUB_FAIL=$self:jobs run
check "Scenario: An API error or timeout sends the job to hosted (jobs call fails)" "$hosted|jobs API call for $self run 7 failed" "$runner|$reason"

fixture
STUB_TIMEOUT=1 run
check "Scenario: An API error or timeout sends the job to hosted (timeout)" "$hosted|runner API call for Creative-Archive failed" "$runner|$reason"
check "Scenario: An API error or timeout sends the job to hosted (timeout exit 0)" 0 "$rc"

fixture
TOKEN_STATUS=failure APP_TOKEN= run
check "Scenario: An API error or timeout sends the job to hosted (token mint fails)" "$hosted|App token mint failed" "$runner|$reason"
check "Scenario: An API error or timeout sends the job to hosted (no API call after a failed mint)" "0" "$(wc -l <"$STUB/calls" | tr -d ' ')"

fixture
busy_runner Life-Manager
queued_job Notes-Archive 11 queued
MAX_HOMELAB=2 run
check "Scenario: The cap is reached (output)" "$hosted" "$runner"
check "Scenario: The cap is reached (reason)" "homelab cap reached: 2/2 busy" "$reason"
check "Scenario: The cap is reached (summary)" "runner: $hosted — homelab cap reached: 2/2 busy" "$summary"
check "Scenario: The cap is reached (exit 0)" 0 "$rc"

fixture
busy_runner Life-Manager
MAX_HOMELAB=2 run
check "Scenario: One below the cap the own rules decide (idle)" "$homelab|homelab runner idle" "$runner|$reason"
fixture
busy_runner $self
MAX_HOMELAB=2 run
check "Scenario: One below the cap the own rules decide (own runner busy)" "$hosted|homelab runner check01-$self is busy" "$runner|$reason"

fixture
busy_runner Life-Manager
busy_runner Notes-Archive
busy_runner Rues-Arcade
run
check "Scenario: An earlier over-pick shows the real count" "$hosted|homelab cap reached: 3/1 busy" "$runner|$reason"

fixture
busy_runner Life-Manager
queued_job Notes-Archive 21 in_progress
queued_job Rues-Arcade 22 queued
MAX_HOMELAB=4 run
check "Scenario: Busy runners and queued jobs in other repos count (decided by the own rules)" "$homelab|homelab runner idle" "$runner|$reason"
check "Scenario: Busy runners and queued jobs in other repos count (every repo, runners and both run lists)" \
  "18" "$(grep -E 'actions/(runners|runs\?status)' "$STUB/calls" | sed -E 's#^[^ ]* repos/Rue-Asha/([^/]+)/actions/(runners|runs\?status=[a-z_]+).*#\1 \2#' | sort -u | wc -l | tr -d ' ')"
MAX_HOMELAB=3 run
check "Scenario: Busy runners and queued jobs in other repos count (n is 3)" "$hosted|homelab cap reached: 3/3 busy" "$runner|$reason"

fixture
runners Life-Manager/runners.json \
  "$(rj a offline true self-hosted homelab-check)" \
  "$(rj b online true self-hosted homelab-picker)" \
  "$(rj c online false self-hosted homelab-check)"
put Life-Manager/runs_queued.json '{"workflow_runs":[{"id":31}]}'
put Life-Manager/jobs_31.json '{"jobs":[{"name":"build-and-test","status":"queued","labels":["ubuntu-24.04"]},{"name":"old","status":"completed","labels":["self-hosted","homelab-check"]}]}'
MAX_HOMELAB=1 run
check "Scenario: Offline runners and other labels are not counted" "$homelab" "$runner"

fixture
busy_runner Life-Manager
put Life-Manager/runs_in_progress.json '{"workflow_runs":[{"id":41}]}'
put Life-Manager/jobs_41.json '{"jobs":[{"name":"build-and-test","status":"in_progress","labels":["self-hosted","homelab-check"]}]}'
MAX_HOMELAB=2 run
check "Scenario: A running job is not counted twice (limit 2, own rules decide)" "$homelab|homelab runner idle" "$runner|$reason"
MAX_HOMELAB=1 run
check "Scenario: A running job is not counted twice (n is 1)" "$hosted|homelab cap reached: 1/1 busy" "$runner|$reason"

fixture
queued_job Life-Manager 51 queued
queued_job Notes-Archive 52 in_progress
run
check "Scenario: Each list call reads one page of 100 (every list call has per_page=100)" \
  "0" "$(grep -E 'actions/(runners|runs)' "$STUB/calls" | grep -vc 'per_page=100')"
check "Scenario: Each list call reads one page of 100 (jobs lists too, and no second page)" \
  "0 true" "$(grep -E '/jobs' "$STUB/calls" | grep -vc 'per_page=100') $([ "$(ncalls '/jobs')" -gt 0 ] && echo true)"
check "Scenario: Each list call reads one page of 100 (no page parameter)" "0" "$(ncalls '[?&]page=')"

fixture
busy_runner Life-Manager
run
check "Scenario: Callers without a limit get 1" "$hosted|homelab cap reached: 1/1 busy" "$runner|$reason"

for bad in 0 abc 1000 99999999999999999999; do
  fixture
  busy_runner Life-Manager
  MAX_HOMELAB=$bad run
  check "Scenario: A bad limit falls back to 1 with a note ($bad, output)" "$hosted|homelab cap reached: 1/1 busy" "$runner|$reason"
  check "Scenario: A bad limit falls back to 1 with a note ($bad, summary note)" \
    "1" "$(grep -cxF "max_homelab \"$bad\" is not a whole number of at least 1; using 1" "$dir/summary")"
  check "Scenario: A bad limit falls back to 1 with a note ($bad, exit 0)" 0 "$rc"
done

fixture
busy_runner Life-Manager
MAX_HOMELAB=2 run
check "Scenario: A caller's limit replaces the default (output)" "$homelab" "$runner"
check "Scenario: A caller's limit replaces the default (no note)" "0" "$(grep -c max_homelab "$dir/summary")"
busy_runner Notes-Archive
MAX_HOMELAB=2 run
check "Scenario: A caller's limit replaces the default (two busy elsewhere)" "$hosted|homelab cap reached: 2/2 busy" "$runner|$reason"

fixture
busy_runner $self
run
check "Scenario: At the default the own busy runner or queued job reaches the cap (own runner busy)" "$hosted|homelab cap reached: 1/1 busy|0" "$runner|$reason|$rc"
fixture
queued_job $self 71 in_progress
run
check "Scenario: At the default the own busy runner or queued job reaches the cap (own queued job)" "$hosted|homelab cap reached: 1/1 busy|0" "$runner|$reason|$rc"

fixture
busy_runner Life-Manager
MAX_HOMELAB=2 run
check "Scenario: Every call uses the App token (all calls)" "app-tok" "$(cut -d' ' -f1 "$STUB/calls" | sort -u)"
check "Scenario: Every call uses the App token (all six repos)" "6" "$(sed -E 's#^[^ ]* repos/Rue-Asha/([^/]+)/.*#\1#' "$STUB/calls" | sort -u | wc -l | tr -d ' ')"
check "Scenario: Every call uses the App token (homelab decision)" "$homelab" "$runner"

fixture
STUB_FAIL=Notes-Archive:runners STUB_STATUS=500 run
check "Scenario: A failed call in another repo sends the job to hosted (runner call)" "$hosted|runner API call for Notes-Archive failed|0" "$runner|$reason|$rc"
fixture
STUB_FAIL=Rues-Arcade:runs run
check "Scenario: A failed call in another repo sends the job to hosted (runs call)" "$hosted|workflow runs API call for Rues-Arcade failed|0" "$runner|$reason|$rc"
fixture
STUB_FAIL=Rues-Arcade:runs:in_progress run
check "Scenario: A failed call in another repo sends the job to hosted (in-progress runs call)" "$hosted|workflow runs API call for Rues-Arcade failed|0|1" "$runner|$reason|$rc|$(grep -c 'Rues-Arcade/actions/runs?status=in_progress' "$STUB/calls")"
fixture
queued_job Life-Manager 7 queued
STUB_TIMEOUT_ON=Life-Manager/actions/runs/7/jobs run
check "Scenario: A failed call in another repo sends the job to hosted (jobs call times out)" "$hosted|jobs API call for Life-Manager run 7 failed|0" "$runner|$reason|$rc"

fixture
STUB_FAIL='*:runs' STUB_STATUS=403 run
check "Scenario: A failed call sends the job to hosted (403 on a run list)" "$hosted|workflow runs API call for Creative-Archive failed|0" "$runner|$reason|$rc"

fixture
TOKEN_STATUS=failure APP_TOKEN= run
check "Scenario: The App lacks Actions read (mint refused)" "$hosted|App token mint failed|0|0" "$runner|$reason|$rc|$(wc -l <"$STUB/calls" | tr -d ' ')"

fixture
put Notes-Archive/runners.json '  '
run
check "Scenario: An unparsable answer sends the job to hosted (empty runners body)" "$hosted|runner API call for Notes-Archive failed|0" "$runner|$reason|$rc"
fixture
put Rues-Arcade/runs_in_progress.json ''
run
check "Scenario: An unparsable answer sends the job to hosted (empty runs body)" "$hosted|workflow runs API call for Rues-Arcade failed|0" "$runner|$reason|$rc"
fixture
queued_job Life-Manager 7 queued
put Life-Manager/jobs_7.json ''
run
check "Scenario: An unparsable answer sends the job to hosted (empty jobs body)" "$hosted|jobs API call for Life-Manager run 7 failed|0" "$runner|$reason|$rc"
fixture
put Notes-Archive/runners.json 'not json'
run
check "Scenario: An unparsable answer sends the job to hosted (garbage runners body)" "$hosted|runner API call for Notes-Archive failed|0" "$runner|$reason|$rc"

fixture
busy_runner Life-Manager
queued_job Notes-Archive 61 queued
MAX_HOMELAB=3 run
check "Scenario: The token stays off every command line (full two-count pick)" "$homelab" "$runner"
check "Scenario: The token stays off every command line (curl)" "0" "$(grep -c 'app-tok' "$STUB/argv")"
check "Scenario: The token stays off every command line (timeout)" "0" "$(grep -c 'app-tok' "$STUB/timeout_argv")"

fixture
busy_runner Life-Manager
busy_runner Notes-Archive r2/
MAX_HOMELAB=2 run
check "Scenario: A re-check that reaches the cap sends the job to hosted (output)" "$hosted" "$runner"
check "Scenario: A re-check that reaches the cap sends the job to hosted (summary)" \
  "runner: $hosted — homelab cap reached on re-check: 2/2 busy (first count 1/2)" "$summary"

fixture
busy_runner Life-Manager
MAX_HOMELAB=2 run
check "Scenario: A re-check below the cap keeps the homelab pick (output)" "$homelab" "$runner"
check "Scenario: A re-check below the cap keeps the homelab pick (summary has no count)" "runner: $homelab — homelab runner idle" "$summary"
check "Scenario: A re-check below the cap keeps the homelab pick (every runner list read twice)" \
  "2 2 2 2 2 2" "$(for r in ${six//,/ }; do ncalls "repos/Rue-Asha/$r/actions/runners"; done | tr '\n' ' ' | sed 's/ $//')"

fixture
STUB_FAIL=Notes-Archive:runners STUB_FAIL_ROUND=2 run
check "Scenario: A failed re-check sends the job to hosted" "$hosted|runner API call for Notes-Archive failed|0" "$runner|$reason|$rc"

fixture
t0=${EPOCHREALTIME/./}
BARE=1 run
elapsed=$((${EPOCHREALTIME/./} - t0))
check "Scenario: The documented default invocation picks with the defaults (output)" "$homelab" "$runner"
check "Scenario: The documented default invocation picks with the defaults (exit 0)" 0 "$rc"
check "Scenario: The documented default invocation picks with the defaults (within the 15 s jitter plus 5 s)" "true" "$([ "$elapsed" -le 20000000 ] && echo true || echo "false ($elapsed us)")"
check "Scenario: The documented default invocation picks with the defaults (calls api.github.com)" "36" "$(wc -l <"$STUB/calls" | tr -d ' ')"

fixture
PICK_BUDGET=0 run
check "Scenario: The pick stays inside its time budget (budget 0)" "$hosted|picker time budget exceeded after 0 API calls|0|0" \
  "$runner|$reason|$rc|$(wc -l <"$STUB/calls" | tr -d ' ')"
fixture
TRAP='SECONDS=0' PICK_BUDGET=10 run
check "Scenario: The pick stays inside its time budget (budget 10 allows a call ending at the budget)" "$homelab|36" \
  "$runner|$(wc -l <"$STUB/calls" | tr -d ' ')"
fixture
TRAP='SECONDS=0' PICK_BUDGET=9 run
check "Scenario: The pick stays inside its time budget (budget 9 allows no call)" "$hosted|picker time budget exceeded after 0 API calls|0" "$runner|$reason|$rc"
fixture
TRAP='[ "${calls:-0}" -lt 3 ] || SECONDS=1000' run
check "Scenario: The pick stays inside its time budget (budget exceeded after 3 API calls)" "$hosted|picker time budget exceeded after 3 API calls|0|3" \
  "$runner|$reason|$rc|$(wc -l <"$STUB/calls" | tr -d ' ')"

fixture
seed=1
while RANDOM=$seed; [ $((RANDOM % 2)) -eq 0 ]; do seed=$((seed + 1)); done
t0=${EPOCHREALTIME/./}
SEED=$seed PICK_JITTER_MAX=1 BARE=1 run
elapsed=$((${EPOCHREALTIME/./} - t0))
check "Scenario: The picker needs only tools check01 has (a run that waits the jitter picks)" "$homelab" "$runner"
check "Scenario: The picker needs only tools check01 has (the jitter wait of 1 s happened)" "true" "$([ "$elapsed" -ge 900000 ] && echo true || echo "false ($elapsed us)")"

check "Scenario: The picker needs only tools check01 has (bash, timeout, curl, jq; no gh, no sleep)" "" "$(sort -u "$dir/missing")"

exit "$fail"
