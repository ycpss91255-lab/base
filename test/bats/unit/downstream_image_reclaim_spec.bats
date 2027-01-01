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
