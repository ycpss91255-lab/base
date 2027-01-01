#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  load "${BATS_TEST_DIRNAME}/downstream_image_helper"
  _downstream_setup
}

teardown() {
  chmod -R u+rwX "${TEMP_DIR}"
  rm -rf "${TEMP_DIR}"
}

@test "_compose_project hands compose the physical path of its own checkout, whatever the caller exported (base#1598)" {
  _checkout "${WS}/real" isaac-real
  ln -s "${WS}/real" "${WS}/link"
  BASE_CHECKOUT_PATH=/somewhere/else _build "${WS}/link"
  run cat "${DOCKER_DB}/compose"
  assert_output --partial "checkout=${WS}/real args="
}

@test "_compose_project keeps one record per checkout and writes none on a dry run (base#1598)" {
  _checkout "${WS}/rec" isaac-rec
  export FAKE_MOUNT=/mnt/record-disk FAKE_FSID=c0ffee01
  DRY_RUN=true _build "${WS}/rec"
  run find "${XDG_STATE_HOME}" -type f
  refute_output --partial "${XDG_STATE_HOME}/"
  _build "${WS}/rec"
  run grep -rlF -- "${WS}/rec" "${XDG_STATE_HOME}"
  assert_success
  assert_equal "${#lines[@]}" 1
  local _record="${lines[0]}" _want
  for _want in /mnt/record-disk c0ffee01 alice/isaac-rec; do
    run grep -F -- "${_want}" "${_record}"
    assert_success
  done
  _build "${WS}/rec"
  run find "${XDG_STATE_HOME}" -type f
  assert_output "${_record}"
}

@test "_compose_project keeps the record under HOME when XDG_STATE_HOME is unset (base#1598)" {
  _checkout "${WS}/rec" isaac-rec
  unset XDG_STATE_HOME
  _build "${WS}/rec"
  run grep -rlF -- "${WS}/rec" "${HOME}/.local/state"
  assert_success
}
