#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/wrapper_env_clash_helper"

@test "build.sh exports NO_CACHE with spaces intact to Compose (#3140)" {
  seed_env 'NO_CACHE=release\ candidate'
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  refute_docker_ran '.* --no-cache'
  run grep -xF 'NO_CACHE=release candidate' "${COMPOSE_ENV_LOG}"
  assert_success
}

@test "build.sh expands later assignments using the empty NO_CACHE setting (#3140)" {
  seed_env 'NO_CACHE=' 'CLASH_DEFAULT=${NO_CACHE:-fallback}' 'CLASH_ALT=${NO_CACHE:+yes}'
  run_wrapper build
  assert_success
  run grep -E '^CLASH_(DEFAULT|ALT)=' "${COMPOSE_ENV_LOG}"
  assert_success
  assert_line 'CLASH_DEFAULT=fallback'
  assert_line 'CLASH_ALT='
}
