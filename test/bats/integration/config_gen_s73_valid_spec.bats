#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "${CONFIG_GEN_BIN}" ]]; then
    fail "ci_config_gen_unprovisioned: CONFIG_GEN_BIN must be executable"
  fi
  out="${BATS_TEST_TMPDIR}/stdout"
  err="${BATS_TEST_TMPDIR}/stderr"
}

@test "s73: version valid silently matches all 19 S72 exit codes" {
  local data=/source/dockerfile/config-gen/testdata
  local value row rest rc count=0
  local -a golden
  mapfile -t golden <"${data}/golden/s72/s72_vm_versions.golden"
  [[ "${#golden[@]}" -eq 19 ]]
  while IFS= read -r value; do
    row="${golden[count]}"
    [[ "${row%%$'\t'*}" == "${value}" ]]
    rest="${row#*$'\t'}"
    rc=0
    "${CONFIG_GEN_BIN}" version valid "${value}" >"${out}" 2>"${err}" || rc=$?
    [[ "${rc}" == "${rest%%$'\t'*}" ]]
    [[ ! -s "${out}" ]]
    [[ ! -s "${err}" ]]
    count=$((count + 1))
  done <"${data}/corpus/s72/s72_vm_versions.txt"
  [[ "${count}" -eq 19 ]]
}

_check_usage() {
  local rc=0
  "${CONFIG_GEN_BIN}" version valid "$@" >"${out}" 2>"${err}" || rc=$?
  [[ "${rc}" -eq 2 ]]
  [[ ! -s "${out}" ]]
  grep -Fq config_gen_usage_invalid "${err}"
}

@test "s73: version valid reports missing input" {
  _check_usage
}

@test "s73: version valid reports extra input" {
  _check_usage v1.2.3 v2.3.4
}
