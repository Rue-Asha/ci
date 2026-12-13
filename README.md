# ci

Shared GitHub Actions workflows for Rue-Asha repos.

## security-baseline

`.github/workflows/security-baseline.yml` is a reusable workflow with three
jobs:

| Job | What it checks |
|---|---|
| `workflow-lint` | actionlint and zizmor over `.github/workflows/`; every `uses:` must be pinned to a commit SHA |
| `secret-scan` | gitleaks over the full git history |
| `dependency-review` | on pull requests only: fails on a new dependency with a high or critical advisory |

Call it pinned to a full commit SHA, with the release in a comment so
Dependabot keeps both current:

```yaml
permissions:
  contents: read

jobs:
  security-baseline:
    uses: Rue-Asha/ci/.github/workflows/security-baseline.yml@<sha> # v1.4.0
```

A ruleset requires the jobs as `security-baseline / workflow-lint`,
`security-baseline / secret-scan` and `security-baseline / dependency-review`.
Job names are part of the interface; renaming one is a major version.

A private repo without GitHub Advanced Security cannot run dependency review.
It turns the job off with `with: { dependency-review: false }`; the job then
reports as skipped, which still satisfies the required check.

The scanner binaries are pinned by version and SHA-256 inside the workflow.
Dependabot does not bump those; update version and checksum together.

## bump-pin

`.github/workflows/bump-pin.yml` is a reusable workflow that sets a pinned
version variable in a target repo (default `Rue-Asha/Homelab-Managment`) to a
release tag, pushes `bump/<variable>-<tag>`, opens a PR titled
`chore(<app>): bump to <tag>`, enables squash auto-merge on it and closes older
open `bump/<variable>-*` PRs whose tag is older (newer ones and branches with an
unparseable tag are left alone). The edit is made by `scripts/bump-pin.sh`, tested
by `tests/bump-pin.sh`; the branch, PR and auto-merge steps are in
`scripts/ensure-bump-pr.sh`, tested by `tests/ensure-bump-pr.sh`. The pin only moves
upward: a tag older than the pinned version prints `skipped: <tag> is older than
the pinned <pin>`, and a tag or pin that is not `vMAJOR.MINOR.PATCH` fails the
job. Jobs for the same variable run one at a time (`concurrency` group
`bump-<variable>`, queued, never cancelled). A pre-release
tag (`v1.2.3-rc1`), an older tag, a value that already equals the tag, and a PR for the tag
that is merged or already set to auto-merge end green without changes. A run
that stopped half-way is completed by a re-run (missing PR or auto-merge is
added; a merged PR with an older one still open is cleaned up even when the pin is already on `main`); a missing file, a missing or repeated variable line fails the job.

| Input | |
|---|---|
| `app` | name for the PR title, e.g. `life-manager` |
| `host_vars_path` | file to edit, relative to the target repo root |
| `variable` | variable to set, e.g. `life_manager_version` |
| `tag` | release tag, e.g. `v0.3.0` |
| `target_repo` | optional, default `Rue-Asha/Homelab-Managment` |

Secrets `app_id` and `app_private_key` are those of a GitHub App installed on
the target repo (Contents and Pull requests read/write). The PR is opened with
its token so the target's CI runs on it; there is no fallback to
`GITHUB_TOKEN`. Pass them explicitly, not with `secrets: inherit`.

```yaml
bump:
  needs: publish
  permissions:
    contents: read
  uses: Rue-Asha/ci/.github/workflows/bump-pin.yml@<sha> # v1.4.0
  with:
    app: life-manager
    host_vars_path: ansible/inventory/host_vars/life-manager01/vars.yml
    variable: life_manager_version
    tag: ${{ github.ref_name }}
  secrets:
    app_id: ${{ secrets.HOMELAB_BUMP_APP_ID }}
    app_private_key: ${{ secrets.HOMELAB_BUMP_APP_KEY }}
```

The job name `bump` is part of the interface; renaming it is a major version.

## picker

`.github/workflows/picker.yml` is a reusable workflow that chooses the runner
for a caller's check jobs. Its job `pick` (check name `pick / pick`) runs on
`[self-hosted, homelab-picker]`, checks out only this repo's script and never
the caller's code, and writes `runner: <value> — <reason>` to the job summary.
The decision lives in `scripts/pick-runner.sh`, tested by `tests/pick-runner.sh`.
It calls the REST API with `curl` and `jq` under `timeout`, because the picker
runners on check01 have no `gh`.

The output `runner` is a JSON string:

- `["self-hosted","homelab-check"]` when fewer than the limit of
  `homelab-check` jobs are busy or queued across the six runner repos, the
  calling repo's `homelab-check` runner is online and not busy, no job in a
  queued or in-progress run of the repo is queued for that label, and a second
  count right after that decision is still below the limit;
- `"ubuntu-24.04"` otherwise: cap reached, runner offline or busy, a queued job
  for the label, no credentials (Dependabot and fork PRs get no secrets), a
  failed token mint, an API call that errors or takes longer than 10 seconds,
  or the time budget used up.

The job ends green whatever it decides. Two picks in one repo run one after
the other on the single picker runner, so the second sees the first one's
queued check job.

### The cap

The picker counts, over Creative-Archive, Life-Manager, Notes-Archive,
Rues-Arcade, Rues-Cooking-Hub and Homelab-Managment, the busy online
`homelab-check` runners plus the jobs with status `queued` and label
`homelab-check` in queued and in-progress runs (first page of 100 per list; job
names never matter, and a running job is not counted twice because its runner
is the busy one). At or above the limit it picks hosted with the reason
`homelab cap reached: <n>/<max> busy`. Only below the limit do the calling
repo's own rules apply, with their own reasons.

The limit is the optional string input `max_homelab` (default `'1'`), passed to
the script as `MAX_HOMELAB`. Callers need no `with:`. A value that is not a
whole number of 1 to 999 counts as 1, and the job summary gets the line
`max_homelab "<value>" is not a whole number of at least 1; using 1`.

The default is 1 because two full e2e suites at once timed out on check01's 4
cores while each passed alone. A caller can raise it with
`with: max_homelab: '2'`. At the default, the calling repo's own busy runner or
queued job already reaches the cap, so the reason reads
`homelab cap reached: 1/1 busy`.

Picks in different repos run on different picker runners, so they can race. A
pick's check job only gets the `homelab-check` label after its pick job has
finished, so picks that are still counting cannot see each other. Two things
narrow that window, neither closes it: a random wait of 0 to 15 seconds before
counting (`PICK_JITTER_MAX`, drawn from `$RANDOM` and waited with `read -t`, since
check01 has no `sleep`), which spreads picks that start together, and a second
count after a positive decision, which catches a pick that finished and queued
its job between the first count and the second. If the second count reaches the
limit the pick goes hosted with
`homelab cap reached on re-check: <n2>/<max> busy (first count <n1>/<max>)`.
Picks that start within the same jitter window can still exceed the limit. The
cap narrows the window; it is not a hard limit.

Any failed or timed-out call, in any of the six repos, sends the pick hosted
with a reason that names the call and the repo (`runner API call for <repo>
failed`, `workflow runs API call for <repo> failed`, `jobs API call for <repo>
run <id> failed`); a partial count is never used.

### Call budget

Per count the script makes 6 runner calls, 12 run-list calls (queued and
in-progress, per repo) and one jobs call per listed run. A pick makes one count
when it is rejected and two when it goes homelab, each call bounded at 10
seconds. The job itself times out after 2 minutes, so before every call the
script checks bash `$SECONDS`: when a call could end after `PICK_BUDGET`
seconds (default 90) it stops and picks hosted with
`picker time budget exceeded after <k> API calls`.

### Token and permissions

Secrets `app_id` and `app_private_key` are optional and belong to the picker
GitHub App: repository permissions Administration: read and Actions: read and
nothing else, installed on the six runner repos, stored there as
`RUNNER_PICKER_APP_ID` and `RUNNER_PICKER_APP_KEY`. Pass them explicitly, not
with `secrets: inherit`. `picker.yml` mints one installation token for owner
`Rue-Asha` and the six repos, and every runner, run and job call uses it;
`GITHUB_TOKEN` reads nothing. Until the App holds Actions: read GitHub refuses
to mint the token (the workflow asks for that permission), so the summary reads
`App token mint failed` and every pick goes hosted.

The six repos are fixed in `picker.yml` (`PICK_REPOS`). Adding a runner repo
needs a change to that list and a new tag, then a repin in the callers.

Call the picker from a job named `pick` that grants `contents: read` and
`actions: read`: a called job only gets what its caller job grants, and without
`actions: read` GitHub refuses the whole run at startup. Let every heavy check
job wait for it with `if: ${{ !cancelled() }}` and the `|| '"ubuntu-24.04"'`
fallback, so a pick that fails or is lost still runs the checks on
GitHub-hosted:

```yaml
on:
  pull_request:
    branches: [main]

concurrency:
  group: ci-${{ github.event.pull_request.number }}
  cancel-in-progress: true

jobs:
  pick:
    uses: Rue-Asha/ci/.github/workflows/picker.yml@<sha> # v1.4.1
    permissions:
      contents: read
      actions: read
    secrets:
      app_id: ${{ secrets.RUNNER_PICKER_APP_ID }}
      app_private_key: ${{ secrets.RUNNER_PICKER_APP_KEY }}
  checks:
    needs: pick
    if: ${{ !cancelled() }}
    uses: ./.github/workflows/gate.yml
    with:
      runner: ${{ needs.pick.outputs.runner || '"ubuntu-24.04"' }}
  security-baseline:
    uses: Rue-Asha/ci/.github/workflows/security-baseline.yml@<sha> # v1.4.1
```

`security-baseline` does not wait for the pick and has no `runner` input: it
always runs on GitHub-hosted. Release workflows never use the pick. The job
name `pick` and the output name `runner` are part of the interface.

## Tests

`bin/proof` runs every `tests/*.sh` and then `actionlint`.
