#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  REDPATH="/source/script/test/config_gen_redpath.sh"
  CASE="${BATS_TEST_TMPDIR}/case"
}

_record() {
  printf '{"timestamp":"t","severity_text":"ERROR","severity_number":17,"body":"%s","attributes":{"service.name":"config-gen",%s}}\n' \
    "$1" "$2" >> "${CASE}.err"
}

_ok_lines() {
  printf 'gate=%s ok\n' "$@" > "${CASE}.out"
}

_verdict() {
  run bash -c 'source "$1"; shift; "$@"' _ "${REDPATH}" "$@"
  assert_success
}

@test "config_gen_redpath.sh: the after-admit verdict reads both streams from the case root (base#2626)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath"
  _ok_lines admission fmt vet lint race coverage
  _record config_gen_gate_ignored_failed '"gate":"ignored"'
  _record config_gen_mutation_ignored_input '"file":"a.go"'

  _verdict _rp_after_admit_verdict 1 "${CASE}" ignored config_gen_mutation_ignored_input a.go
  assert_output ""
  _verdict _rp_after_admit_verdict 1 "${CASE}" fmt config_gen_mutation_ignored_input a.go
  assert_output wrong_id
  _verdict _rp_after_admit_verdict 1 "${CASE}" ignored config_gen_mutation_unmapped a.go
  assert_output event_record_missing
  _verdict _rp_after_admit_verdict 1 "${CASE}" ignored config_gen_mutation_ignored_input b.go
  assert_output after_admit_detail_mismatch
  _ok_lines admission
  _verdict _rp_after_admit_verdict 1 "${CASE}" ignored config_gen_mutation_ignored_input a.go
  assert_output stdout_mismatch
}

@test "config_gen_redpath.sh: the coverage verdict reads both streams from the case root (base#2626)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath"
  _ok_lines admission fmt vet lint race
  _record config_gen_gate_coverage_failed '"gate":"coverage"'
  _record config_gen_coverage_floor_duplicate '"pkg":"internal/x","file":"s1.txt"'

  _verdict _rp_coverage_verdict 1 "${CASE}" config_gen_coverage_floor_duplicate internal/x s1.txt
  assert_output ""
  _verdict _rp_coverage_verdict 1 "${CASE}" config_gen_coverage_floor_below internal/x s1.txt
  assert_output event_record_missing
  _verdict _rp_coverage_verdict 1 "${CASE}" config_gen_coverage_floor_duplicate internal/y s1.txt
  assert_output event_detail_mismatch
  _verdict _rp_coverage_verdict 1 "${CASE}" config_gen_coverage_floor_duplicate internal/x s2.txt
  assert_output event_detail_mismatch
  _ok_lines admission
  _verdict _rp_coverage_verdict 1 "${CASE}" config_gen_coverage_floor_duplicate internal/x s1.txt
  assert_output stdout_mismatch
}
