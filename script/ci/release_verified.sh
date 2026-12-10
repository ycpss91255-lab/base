#!/usr/bin/env bash
set -euo pipefail

: "${REPO:?REPO is not set}"
: "${HEAD_SHA:?HEAD_SHA is not set}"
: "${RUN_ID:?RUN_ID is not set}"

retry="$(dirname "${BASH_SOURCE[0]:-$0}")/retry.sh"

full_run() {
  printf '::notice::release_verified: %s; running the whole CI\n' "$1" >&2
  printf 'verified=false\n'
  exit 0
}

read_pages() {
  # shellcheck disable=SC2016
  "${retry}" 3 5 -- bash -c 'out="$(gh api --paginate "$1")" || exit; printf "%s\n" "${out}"' _ "$1"
}

runs="$(read_pages "repos/${REPO}/actions/workflows/self-test.yaml/runs?event=workflow_dispatch&head_sha=${HEAD_SHA}&per_page=30")" \
  || full_run "the workflow runs of ${HEAD_SHA} could not be read"

latest="$(jq -rs --arg sha "${HEAD_SHA}" --arg self "${RUN_ID}" '
  [.[].workflow_runs[]
    | select(.event == "workflow_dispatch" and .head_sha == $sha and (.id | tostring) != $self)
    | if .run_started_at then . else error("run \(.id) has no start time") end]
  | max_by([.run_started_at, .id]) // empty
  | "\(.id) \(.conclusion // .status)"' <<< "${runs}")" \
  || full_run "the workflow runs of ${HEAD_SHA} could not be parsed"

[[ -n "${latest}" ]] || full_run "no one dispatched a run of ${HEAD_SHA}"
id="${latest%% *}"
[[ "${latest#* }" == "success" ]] \
  || full_run "run ${id}, the latest dispatched on ${HEAD_SHA}, is ${latest#* }"

jobs="$(read_pages "repos/${REPO}/actions/runs/${id}/jobs?filter=latest&per_page=30")" \
  || full_run "the jobs of run ${id} could not be read"

passed="$(jq -rs '
  [.[].jobs[]] as $jobs
  | ["ci-rollup", "release-checks"]
  | all(. as $name | [$jobs[] | select(.name == $name) | .conclusion]
      | length > 0 and all(. == "success"))' <<< "${jobs}")" \
  || full_run "the jobs of run ${id} could not be parsed"

[[ "${passed}" == "true" ]] \
  || full_run "run ${id} on ${HEAD_SHA} did not pass both ci-rollup and release-checks"

printf '::notice::release_verified: run %s passed ci-rollup and release-checks on %s\n' \
  "${id}" "${HEAD_SHA}" >&2
printf 'verified=true\n'
