#!/usr/bin/env bash
# Chooses the runner for a caller's check jobs. Writes runner=<json> and
# reason=<text> to $GITHUB_OUTPUT and "runner: <json> — <reason>" to the job
# summary. Never fails: every error falls back to GitHub-hosted.
#
# Counts the busy online homelab-check runners plus the jobs queued for that
# label over every repo in PICK_REPOS. At or above the limit the pick is hosted;
# otherwise the calling repo's own rules decide, and a second count after a
# positive decision has to stay below the limit too. This narrows the cross-repo
# race but does not close it: a pick's check job only gets the label after its
# pick job ended, so picks still counting never see each other. The cap is not
# a hard limit.
#
# env: APP_TOKEN (may be empty), TOKEN_STATUS (outcome of the mint step, may be
# empty), PICK_REPOS (comma-separated repo names under the owner of
# GITHUB_REPOSITORY, which must be one of them), MAX_HOMELAB (limit, default 2),
# GITHUB_REPOSITORY, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY, GITHUB_API_URL
# (optional), PICK_JITTER_MAX (seconds, default 15), PICK_BUDGET (seconds,
# default 90)
#
# Needs only bash, timeout, curl and jq: check01's picker instances have no gh
# and no sleep.

set -uo pipefail

label=homelab-check
hosted='"ubuntu-24.04"'
homelab='["self-hosted","homelab-check"]'

decide() {
  printf 'runner=%s\nreason=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  printf 'runner: %s — %s\n' "$1" "$2" >>"$GITHUB_STEP_SUMMARY"
  echo "pick-runner: $1 — $2"
  exit 0
}

# api <token> <path>. The token goes in on stdin, so other users on check01
# cannot read it from the process list.
api() {
  printf 'header = "Authorization: Bearer %s"\n' "$1" |
    timeout 10 curl -fsS --config - \
      -H 'Accept: application/vnd.github+json' -H 'X-GitHub-Api-Version: 2022-11-28' \
      "${GITHUB_API_URL:-https://api.github.com}/$2"
}

[ "${TOKEN_STATUS:-}" != failure ] || decide "$hosted" "App token mint failed"
[ -n "${APP_TOKEN:-}" ] || decide "$hosted" "no picker credentials"

max=2
if [ -n "${MAX_HOMELAB:-}" ]; then
  if [[ $MAX_HOMELAB =~ ^[1-9][0-9]{0,2}$ ]]; then
    max=$MAX_HOMELAB
  else
    printf 'max_homelab "%s" is not a whole number of at least 1; using 2\n' "$MAX_HOMELAB" >>"$GITHUB_STEP_SUMMARY"
  fi
fi

owner=${GITHUB_REPOSITORY%%/*}
self=${GITHUB_REPOSITORY#*/}
IFS=, read -ra repos <<<"${PICK_REPOS:-}"
budget=${PICK_BUDGET:-90}
calls=0

# Waits without sleep: read blocks on a pipe that never delivers data.
wait_s=$((RANDOM % (${PICK_JITTER_MAX:-15} + 1)))
[ "$wait_s" -eq 0 ] || read -rt "$wait_s" <> <(:)

# call <reason if it fails> <path>: the answer lands in $resp. Each call can
# take 10 s, so none starts that could end after the budget.
call() {
  [ $((SECONDS + 10)) -le "$budget" ] || decide "$hosted" "picker time budget exceeded after $calls API calls"
  calls=$((calls + 1))
  resp=$(api "$APP_TOKEN" "$2") || decide "$hosted" "$1"
}

# count: sets n (busy runners plus queued jobs over all repos), own_online
# (the calling repo's online runners) and own_queued (the reason for the first
# job of the calling repo that waits for the label).
count() {
  local repo status ids id out c name
  n=0 own_online='[]' own_queued=
  for repo in "${repos[@]}"; do
    call "runner API call for $repo failed" "repos/$owner/$repo/actions/runners?per_page=100"
    out=$(jq -c --arg l "$label" '[.runners[] | select(.status == "online" and any(.labels[]; .name == $l))]' <<<"$resp")
    [ -n "$out" ] || decide "$hosted" "runner API call for $repo failed"
    c=$(jq '[.[] | select(.busy)] | length' <<<"$out") || decide "$hosted" "runner API call for $repo failed"
    n=$((n + c))
    [ "$repo" != "$self" ] || own_online=$out
    for status in queued in_progress; do
      call "workflow runs API call for $repo failed" "repos/$owner/$repo/actions/runs?status=$status&per_page=100"
      ids=$(jq -r '"ok " + ([.workflow_runs[].id | tostring] | join(" "))' <<<"$resp")
      [ -n "$ids" ] || decide "$hosted" "workflow runs API call for $repo failed"
      ids=${ids#ok}
      for id in $ids; do
        call "jobs API call for $repo run $id failed" "repos/$owner/$repo/actions/runs/$id/jobs?filter=latest&per_page=100"
        out=$(jq -r --arg l "$label" '[.jobs[] | select(.status == "queued" and any(.labels[]; . == $l)) | .name] | "\(length) \(.[0] // "")"' <<<"$resp")
        [ -n "$out" ] || decide "$hosted" "jobs API call for $repo run $id failed"
        c=${out%% *}
        name=${out#* }
        n=$((n + c))
        if [ "$repo" = "$self" ] && [ "$c" -gt 0 ] && [ -z "$own_queued" ]; then
          own_queued="job $name of run $id is queued for $label"
        fi
      done
    done
  done
}

count
[ "$n" -lt "$max" ] || decide "$hosted" "homelab cap reached: $n/$max busy"

[ "$(jq length <<<"$own_online")" -gt 0 ] || decide "$hosted" "homelab runner is offline"
[ "$(jq '[.[] | select(.busy | not)] | length' <<<"$own_online")" -gt 0 ] ||
  decide "$hosted" "homelab runner $(jq -r '.[0].name' <<<"$own_online") is busy"
[ -z "$own_queued" ] || decide "$hosted" "$own_queued"

first=$n
count
[ "$n" -lt "$max" ] || decide "$hosted" "homelab cap reached on re-check: $n/$max busy (first count $first/$max)"

decide "$homelab" "homelab runner idle"
