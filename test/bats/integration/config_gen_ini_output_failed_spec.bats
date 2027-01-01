#!/usr/bin/env bats

setup() {
  [[ -x "${CONFIG_GEN_BIN:?missing CONFIG_GEN_BIN}" ]]
  printf '[a]\nx = 1\n' > "${BATS_TEST_TMPDIR}/input.conf"
  printf '%s\0' D error config_gen_output_failed '' '' '' '' 'write /dev/stdout: no space left on device' > "${BATS_TEST_TMPDIR}/expected"
}

_check_output_failure() {
  local rc=0
  "${CONFIG_GEN_BIN}" ini "$@" > /dev/full 2> "${BATS_TEST_TMPDIR}/stderr" || rc=$?
  echo "exit code: ${rc}"
  [[ "${rc}" == 4 ]]
  cmp "${BATS_TEST_TMPDIR}/expected" "${BATS_TEST_TMPDIR}/stderr"
}

@test "config-gen ini tokens exits 4 with one output failure frame on /dev/full" {
  _check_output_failure tokens "${BATS_TEST_TMPDIR}/input.conf"
}

@test "config-gen ini dump-section exits 4 with one output failure frame on /dev/full" {
  _check_output_failure dump-section "${BATS_TEST_TMPDIR}/input.conf" a
}

@test "config-gen ini merge exits 4 with one output failure frame on /dev/full" {
  _check_output_failure merge "${BATS_TEST_TMPDIR}/input.conf"
}
