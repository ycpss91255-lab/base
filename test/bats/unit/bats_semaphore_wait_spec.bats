#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SEMAPHORE_LIB="${BATS_ROOT}/${BATS_LIBDIR:-lib}/bats-core/semaphore.bash"
  assert_spec_subject "${SEMAPHORE_LIB}" "the job semaphore of the bats this image ships"
}

_acquire_once_the_only_slot_frees() {
  # shellcheck disable=SC1090
  source "${SEMAPHORE_LIB}"
  BATS_RUN_TMPDIR="${BATS_TEST_TMPDIR}"
  export BATS_SEMAPHORE_NUMBER_OF_SLOTS=1
  bats_semaphore_setup
  mkdir -p "${BATS_SEMAPHORE_DIR}"
  touch "${BATS_SEMAPHORE_DIR}/slot-0"
  sleep() {
    printf '%s\n' "$1" >> "${BATS_TEST_TMPDIR}/waits"
    rm -f "${BATS_SEMAPHORE_DIR}/slot-0"
  }
  bats_semaphore_acquire_slot
}

@test "bats semaphore: a test waiting for a job slot looks again within half a second (base#2647)" {
  run _acquire_once_the_only_slot_frees
  assert_success
  assert_output "0"
  run cat "${BATS_TEST_TMPDIR}/waits"
  assert_success
  assert_equal "${#lines[@]}" 1
  awk -v wait="${output}" 'BEGIN { exit !(wait + 0 > 0 && wait + 0 <= 0.5) }' \
    || fail "bats sleeps ${output}s between two looks at a full job semaphore; expected more than 0 and at most 0.5 (base#2647)."
}
