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
        --paginate) _pages=all ;;
        */workflows/self-test.yaml/runs*) _file="'"${API}"'/runs" ;;
        */actions/runs/*/jobs*)
          _id="${_arg#*/actions/runs/}"; _file="'"${API}"'/jobs-${_id%%/*}"
          [[ "${_arg}" != *filter=all* ]] || _attempts=all ;;
      esac
    done
    [[ -f "${_file:-}" ]] || exit 1
    if [[ -f "${_file}.cut" ]]; then
      cat "${_file}.cut"; rm "${_file}.cut"; exit 1
    fi
    cat "${_file}"
    [[ ! -f "${_file}.page2" || "${_pages:-}" != all ]] || cat "${_file}.page2"
    [[ ! -f "${_file}.attempt1" || "${_attempts:-}" != all ]] || cat "${_file}.attempt1"'
}

teardown() {
  cleanup_mock_dir
}

_run_json() {
  local _status=completed _conclusion="\"$4\""
  [[ -n "$4" ]] || { _status=in_progress; _conclusion=null; }
  printf '{"id":%s,"event":"%s","head_sha":"%s","status":"%s","conclusion":%s,"run_started_at":"2026-01-01T%s:00Z"}' \
    "$1" "$2" "$3" "${_status}" "${_conclusion}" "${5:-10:00}"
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

@test "release_verified.sh: a run that passed does not verify the commit once a newer one has not (base#2190)" {
  local _newer _old
  _old="$(_run_json 10 workflow_dispatch "${SHA}" success 10:00)"
  _jobs 10 ci-rollup=success release-checks=success
  _runs "${_old}"
  _verify
  assert_output 'verified=true'
  for _newer in failure cancelled ''; do
    _runs "$(_run_json 11 workflow_dispatch "${SHA}" "${_newer}" 11:00)" "${_old}"
    _jobs 11 ci-rollup=success release-checks="${_newer}"
    _verify
    _assert_full_run
    [[ "${stderr}" == *"run 11"* ]] || fail "the newer run is not named: ${stderr}"
  done
}

@test "release_verified.sh: the run that started last decides, whatever its number or place in the list (base#2190)" {
  local _first _second
  _jobs 10 ci-rollup=success release-checks=success
  _jobs 11 ci-rollup=success release-checks=success
  _first="$(_run_json 10 workflow_dispatch "${SHA}" failure 12:00)"
  _second="$(_run_json 11 workflow_dispatch "${SHA}" success 11:00)"
  _runs "${_second}" "${_first}"
  _verify
  _assert_full_run
  _runs "${_first}" "${_second}"
  _verify
  _assert_full_run
  _first="$(_run_json 10 workflow_dispatch "${SHA}" failure 10:00)"
  _runs "${_first}" "${_second}"
  _verify
  assert_output 'verified=true'
  _runs "${_second}" "${_first}"
  _verify
  assert_output 'verified=true'
}

@test "release_verified.sh: a run with no start time asks for the full run (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)" \
    "{\"id\":11,\"event\":\"workflow_dispatch\",\"head_sha\":\"${SHA}\",\"conclusion\":\"failure\"}"
  _jobs 10 ci-rollup=success release-checks=success
  _verify
  _assert_full_run
}

@test "release_verified.sh: runs and jobs past the first page count (base#2190)" {
  _runs "$(_run_json 11 workflow_dispatch "${SHA}" failure 11:00)"
  mv "${API}/runs" "${API}/runs.page2"
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success 10:00)"
  _jobs 10 ci-rollup=success release-checks=success
  _verify
  _assert_full_run
  rm "${API}/runs.page2"
  _jobs 10 release-checks=success
  mv "${API}/jobs-10" "${API}/jobs-10.page2"
  _jobs 10 ci-rollup=success
  _verify
  assert_output 'verified=true'
}

@test "release_verified.sh: one failed call is retried and its cut-off reply is dropped (base#2190)" {
  local _file
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  _jobs 10 ci-rollup=success release-checks=success
  for _file in runs jobs-10; do
    printf '{"message":"502' > "${API}/${_file}.cut"
    _verify
    assert_success
    assert_output 'verified=true'
    [[ ! -e "${API}/${_file}.cut" ]] || fail "${_file} was never asked for"
  done
}

@test "release_verified.sh: two jobs of one check must both pass, and an earlier attempt does not count (base#2190)" {
  _runs "$(_run_json 10 workflow_dispatch "${SHA}" success)"
  _jobs 10 ci-rollup=success ci-rollup=failure release-checks=success
  _verify
  _assert_full_run
  _jobs 10 ci-rollup=failure release-checks=failure
  mv "${API}/jobs-10" "${API}/jobs-10.attempt1"
  _jobs 10 ci-rollup=success release-checks=success
  _verify
  assert_output 'verified=true'
}
