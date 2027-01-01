#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  WF=/source/.github/workflows/self-test.yaml
  STEP="Check the PR's changelog section"
  assert_spec_subject "${WF}" "the self-test workflow"
}

_step() {
  STEP="${STEP}" yq -r ".jobs.single-issue-pr.steps[] | select(.name == strenv(STEP)) | ${1}" "${WF}"
}

@test "self-test.yaml: single-issue-pr checks the changelog section on a pull request only (base#2206)" {
  run _step .if
  assert_output "github.event_name == 'pull_request'"
  run _step .continue-on-error
  assert_output null
}
