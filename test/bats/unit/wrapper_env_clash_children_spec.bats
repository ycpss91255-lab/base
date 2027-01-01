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
