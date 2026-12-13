#!/usr/bin/env bash
# Chooses the runner for a caller's check jobs. Writes runner=<json> and
# reason=<text> to $GITHUB_OUTPUT and "runner: <json> — <reason>" to the job
# summary. Never fails: every error falls back to GitHub-hosted.
#
# env: APP_TOKEN (may be empty), TOKEN_STATUS (outcome of the mint step, may be
# empty), GH_TOKEN, GITHUB_REPOSITORY, GITHUB_OUTPUT,
# GITHUB_STEP_SUMMARY, GITHUB_API_URL (optional)
#
# Needs only bash, timeout, curl and jq: check01's picker instances have no gh.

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

runners=$(api "$APP_TOKEN" "repos/$GITHUB_REPOSITORY/actions/runners?per_page=100") ||
  decide "$hosted" "runner API call failed"

online=$(jq -c --arg l "$label" '[.runners[] | select(.status == "online" and any(.labels[]; .name == $l))]' <<<"$runners") ||
  decide "$hosted" "runner API call failed"

[ "$(jq length <<<"$online")" -gt 0 ] || decide "$hosted" "homelab runner is offline"

idle=$(jq -r '[.[] | select(.busy | not)] | length' <<<"$online")
if [ "$idle" -eq 0 ]; then
  decide "$hosted" "homelab runner $(jq -r '.[0].name' <<<"$online") is busy"
fi

for status in queued in_progress; do
  ids=$(api "$GH_TOKEN" "repos/$GITHUB_REPOSITORY/actions/runs?status=$status&per_page=100" | jq -r '.workflow_runs[].id') ||
    decide "$hosted" "workflow runs API call failed"
  for id in $ids; do
    jobs=$(api "$GH_TOKEN" "repos/$GITHUB_REPOSITORY/actions/runs/$id/jobs?filter=latest&per_page=100") ||
      decide "$hosted" "jobs API call for run $id failed"
    name=$(jq -r --arg l "$label" '[.jobs[] | select(.status == "queued" and any(.labels[]; . == $l)) | .name][0] // empty' <<<"$jobs") ||
      decide "$hosted" "jobs API call for run $id failed"
    [ -z "$name" ] || decide "$hosted" "job $name of run $id is queued for $label"
  done
done

decide "$homelab" "homelab runner idle"
