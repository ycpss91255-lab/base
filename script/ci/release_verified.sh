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

runs="$("${retry}" 3 5 -- gh api \
  "repos/${REPO}/actions/workflows/self-test.yaml/runs?event=workflow_dispatch&head_sha=${HEAD_SHA}&per_page=100")" \
  || full_run "the workflow runs of ${HEAD_SHA} could not be read"

ids="$(jq -r --arg sha "${HEAD_SHA}" --arg self "${RUN_ID}" '
  .workflow_runs[]
  | select(.event == "workflow_dispatch" and .head_sha == $sha
      and .conclusion == "success" and (.id | tostring) != $self)
  | .id' <<< "${runs}")" \
  || full_run "the workflow runs of ${HEAD_SHA} could not be parsed"

while IFS= read -r id; do
  [[ -n "${id}" ]] || continue
  jobs="$("${retry}" 3 5 -- gh api --paginate \
    "repos/${REPO}/actions/runs/${id}/jobs?filter=latest&per_page=100")" \
    || full_run "the jobs of run ${id} could not be read"
  passed="$(jq -rs '
    [.[].jobs[]] as $jobs
    | ["ci-rollup", "release-checks"]
    | all(. as $name | [$jobs[] | select(.name == $name) | .conclusion] == ["success"])
    ' <<< "${jobs}")" \
    || full_run "the jobs of run ${id} could not be parsed"
  if [[ "${passed}" == "true" ]]; then
    printf '::notice::release_verified: run %s passed ci-rollup and release-checks on %s\n' \
      "${id}" "${HEAD_SHA}" >&2
    printf 'verified=true\n'
    exit 0
  fi
done <<< "${ids}"

full_run "no dispatched run of ${HEAD_SHA} passed ci-rollup and release-checks"
