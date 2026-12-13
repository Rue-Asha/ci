#!/usr/bin/env bash
# Workflow-text tests: the shape of this repo's own workflows and config.

set -uo pipefail

cd "$(git rev-parse --show-toplevel)" || exit 1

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

# py <file> <expr>: evaluates a Python expression over the parsed YAML as `d`.
py() {
  python3 -c 'import sys, yaml; d = yaml.safe_load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2" 2>&1
}

picker=.github/workflows/picker.yml

check "Scenario: The picker never checks out PR code (runs-on)" \
  "['self-hosted', 'homelab-picker']" "$(py $picker "d['jobs']['pick']['runs-on']")"
check "Scenario: The picker never checks out PR code (only Rue-Asha/ci is checked out, at the workflow SHA)" \
  "True" "$(py $picker "all(s['with']['repository'] == 'Rue-Asha/ci' and s['with']['ref'] == '\${{ github.job_workflow_sha }}' and s['with']['persist-credentials'] is False for s in d['jobs']['pick']['steps'] if 'actions/checkout' in s.get('uses', ''))")"
check "Scenario: The picker never checks out PR code (every uses: is a full SHA)" \
  "0" "$(grep -E '^\s*(- )?uses:' $picker | grep -vcE 'uses: [^@]+@[0-9a-f]{40}( |$)')"
check "Scenario: The picker never checks out PR code (the caller's ref is never named)" \
  "0" "$(grep -cE 'github\.(head_ref|sha|ref)\b|pull_request' $picker)"

step() { py $picker "[s for s in d['jobs']['pick']['steps'] if s.get('id') == '$1'][0]$2"; }

# creds <app_id> <app_key>: runs the picker's credentials step, prints what it outputs.
creds() {
  local out
  out=$(mktemp)
  APP_ID=$1 APP_KEY=$2 GITHUB_OUTPUT=$out bash -c "$(step creds "['run']")"
  cat "$out"
  command rm -f "$out"
}

check "Scenario: No App credentials send the job to hosted (the mint step runs only when creds says so)" \
  "\${{ steps.creds.outputs.have == 'true' }}" "$(step token "['if']")"
check "Scenario: No App credentials send the job to hosted (no secrets, no mint)" "" "$(creds '' '')"
check "Scenario: No App credentials send the job to hosted (one secret, no mint)" "" "$(creds 1 '')$(creds '' key)"
check "Scenario: No App credentials send the job to hosted (both secrets, mint)" "have=true" "$(creds 1 key)"
check "Scenario: No App credentials send the job to hosted (the script gets the minted token and its outcome)" \
  "\${{ steps.token.outputs.token }} \${{ steps.token.outcome }}" "$(step pick "['env']['APP_TOKEN'] + ' ' + d['jobs']['pick']['steps'][-1]['env']['TOKEN_STATUS']")"

six="Creative-Archive,Life-Manager,Notes-Archive,Rues-Arcade,Rues-Cooking-Hub,Homelab-Managment"
jobenv="d['jobs']['pick'].get('env', {})"
# res <value expr>: resolves a lone `${{ env.PICK_REPOS }}` reference against the job env.
res() { echo "(lambda v: $jobenv.get('PICK_REPOS') if v == '\${{ env.PICK_REPOS }}' else v)($1)"; }
sorted_six=$(python3 -c 'import sys; print(sorted(sys.argv[1].split(",")))' "$six")

check "Scenario: The token covers exactly the six repos (owner)" "Rue-Asha" "$(step token "['with']['owner']")"
check "Scenario: The token covers exactly the six repos (repositories)" \
  "$sorted_six" "$(py $picker "sorted($(res "[s for s in d['jobs']['pick']['steps'] if s.get('id') == 'token'][0]['with']['repositories']").split(','))")"
check "Scenario: The token covers exactly the six repos (only the two read permissions)" \
  "[('permission-actions', 'read'), ('permission-administration', 'read')]" \
  "$(step token "['with']" | python3 -c 'import ast,sys; w=ast.literal_eval(sys.stdin.read()); print(sorted((k, v) for k, v in w.items() if k.startswith("permission-")))')"
check "Scenario: The token covers exactly the six repos (the pick step reads the same six)" \
  "$sorted_six" "$(py $picker "sorted($(res "[s for s in d['jobs']['pick']['steps'] if s.get('id') == 'pick'][0]['env'].get('PICK_REPOS', $jobenv.get('PICK_REPOS'))").split(','))")"
check "Scenario: The token covers exactly the six repos (no GH_TOKEN in the pick step)" \
  "False False" "$(py $picker "str('GH_TOKEN' in [s for s in d['jobs']['pick']['steps'] if s.get('id') == 'pick'][0]['env']) + ' ' + str('GH_TOKEN' in $jobenv)")"
check "Scenario: The token covers exactly the six repos (pick job permissions)" \
  "{'contents': 'read', 'actions': 'read'}" "$(py $picker "d['jobs']['pick']['permissions']")"

check "Scenario: Callers without a limit get 1 (input)" \
  "string False '1'" "$(py $picker "' '.join(repr(d[True]['workflow_call']['inputs']['max_homelab'][k]) if k == 'default' else str(d[True]['workflow_call']['inputs']['max_homelab'][k]) for k in ('type', 'required', 'default'))")"
check "Scenario: Callers without a limit get 1 (passed to the script)" \
  "\${{ inputs.max_homelab }}" "$(step pick "['env']['MAX_HOMELAB']")"

self=.github/workflows/self-check.yml

check "Scenario: Self-check runs on pull requests only (triggers)" \
  "['pull_request']" "$(py $self "list(d[True])")"
check "Scenario: Self-check runs on pull requests only (branches)" \
  "['main']" "$(py $self "d[True]['pull_request']['branches']")"
check "Scenario: Self-check runs on pull requests only (supersede group)" \
  "ci-\${{ github.event.pull_request.number }} True" \
  "$(py $self "d['concurrency']['group'] + ' ' + str(d['concurrency']['cancel-in-progress'])")"

dep=.github/dependabot.yml

check "Scenario: One grouped monthly actions entry (one entry, github-actions at /)" \
  "[('github-actions', '/')]" "$(py $dep "[(u['package-ecosystem'], u['directory']) for u in d['updates']]")"
check "Scenario: One grouped monthly actions entry (monthly)" \
  "monthly" "$(py $dep "d['updates'][0]['schedule']['interval']")"
check "Scenario: One grouped monthly actions entry (one group matching everything)" \
  "[['*']]" "$(py $dep "[g['patterns'] for g in d['updates'][0]['groups'].values()]")"
check "Scenario: One grouped monthly actions entry (no npm entry)" \
  "0" "$(grep -c 'npm' $dep)"

exit "$fail"
