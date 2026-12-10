#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

SHA=1111111111111111111111111111111111111111
OTHER_SHA=2222222222222222222222222222222222222222
THIS_RUN=900

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir
  VERIFIED=/source/script/ci/release_verified.sh
  assert_spec_subject "${VERIFIED}" "the script that looks for the release checks of a tagged commit"
  API="${BATS_TEST_TMPDIR}/api"
  CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${API}"
  mock_cmd sleep 'exit 0'
  mock_cmd gh '
    printf "%s\n" "$*" >> "'"${CALLS}"'"
    for _arg in "$@"; do
      case "${_arg}" in
        */workflows/self-test.yaml/runs*) _file="'"${API}"'/runs" ;;
        */actions/runs/*/jobs*) _id="${_arg#*/actions/runs/}"; _file="'"${API}"'/jobs-${_id%%/*}" ;;
      esac
    done
    [[ -f "${_file:-}" ]] || exit 1
    cat "${_file}"'
}

teardown() {
  cleanup_mock_dir
}

_run_json() {
  printf '{"id":%s,"event":"%s","head_sha":"%s","status":"completed","conclusion":"%s"}' "$1" "$2" "$3" "$4"
}

_runs() {
  local IFS=,
  printf '{"total_count":%s,"workflow_runs":[%s]}\n' "$#" "$*" > "${API}/runs"
}

_jobs() {
  local _id="$1" _pair _out=""
  shift
  for _pair in "$@"; do
    _out+="${_out:+,}{\"name\":\"${_pair%%=*}\",\"status\":\"completed\",\"conclusion\":\"${_pair#*=}\"}"
  done
  printf '{"total_count":%s,"jobs":[%s]}\n' "$#" "${_out}" > "${API}/jobs-${_id}"
}

_verify() {
  run --separate-stderr env REPO=o/r HEAD_SHA="${SHA}" RUN_ID="${THIS_RUN}" bash "${VERIFIED}"
}

_assert_full_run() {
  assert_success
  assert_output 'verified=false'
  [[ "${stderr}" == *"::notice::release_verified: "* ]] || fail "no reason on stderr: ${stderr}"
}

@test "release_verified.sh: a dispatched run of the same commit with both checks green verifies it (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  _jobs 10 shellcheck=success ci-rollup=success release-checks=success release=skipped
  _verify
  assert_success
  assert_output 'verified=true'
  [[ "${stderr}" == *"run 10"* ]] || fail "the run is not named: ${stderr}"
}

@test "release_verified.sh: only one of the two checks does not verify the commit (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  _jobs 10 ci-rollup=success
  _verify
  _assert_full_run
  _jobs 10 release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: the two checks from two different runs do not verify the commit (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)" "$(_run_json 11 workflow_dispatch "${SHA}" success)"
  _jobs 10 ci-rollup=success
  _jobs 11 release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: a check that failed, was skipped or has not ended does not verify the commit (base#2190)" {
  local _bad
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  for _bad in failure skipped cancelled ''; do
    _jobs 10 ci-rollup=success release-checks="${_bad}"
    _verify
    _assert_full_run
    _jobs 10 ci-rollup="${_bad}" release-checks=success
    _verify
    _assert_full_run
  done
}

@test "release_verified.sh: a run that did not succeed does not verify the commit (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" failure)"
  _jobs 10 ci-rollup=success release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: a run of another commit does not verify this one (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${OTHER_SHA}" success)"
  _jobs 10 ci-rollup=success release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: a run no one dispatched does not verify the commit (base#2190)" {
  local _event
  for _event in push merge_group pull_request; do
    _runs "$(_run_json 10 "${_event}" "${SHA}" success)"
    _jobs 10 ci-rollup=success release-checks=success
    _verify
    _assert_full_run
  done
}

@test "release_verified.sh: this run's own checks do not verify the commit (base#2190)" {
  _runs "$(_run_json "${THIS_RUN}" workflow_dispatch "${SHA}" success)"
  _jobs "${THIS_RUN}" ci-rollup=success release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: no run, a failed API call and an unreadable reply ask for the full run (base#2190)" {
  _runs
  _verify
  _assert_full_run
  rm "${API}/runs"
  _verify
  _assert_full_run
  printf 'not json\n' > "${API}/runs"
  _verify
  _assert_full_run
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  _verify
  _assert_full_run
  printf 'not json\n' > "${API}/jobs-10"
  _verify
  _assert_full_run
}

@test "release_verified.sh: a later run that qualifies verifies the commit after one that does not (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)" "$(_run_json 11 workflow_dispatch "${SHA}" success)"
  _jobs 10 ci-rollup=success release-checks=failure
  _jobs 11 ci-rollup=success release-checks=success
  _verify
  assert_success
  assert_output 'verified=true'
}
