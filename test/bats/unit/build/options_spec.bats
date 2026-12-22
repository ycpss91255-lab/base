#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../test_helper"
  load "${BATS_TEST_DIRNAME}/../wrapper_options_helper"
  seed_wrapper_sandbox build
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

@test "build.sh --no-cache reaches compose build (base#2649)" {
  run bash "${SANDBOX}/build.sh" --no-cache
  assert_success
  assert_docker_call '^docker compose .* build --no-cache .*devel$'
}

@test "build.sh --no-cache reaches compose build for a verification target (base#2649)" {
  run bash "${SANDBOX}/build.sh" --no-cache test
  assert_success
  assert_docker_call '^docker compose .* build --no-cache .*test$'
}

@test "build.sh --no-cache reaches the test-tools build (base#2649)" {
  run bash "${SANDBOX}/build.sh" --no-cache
  assert_success
  assert_docker_call '^docker build --no-cache .*-t test-tools:v9\.9\.9-test '
}

@test "build.sh without --no-cache builds both images with the cache (base#2649)" {
  run bash "${SANDBOX}/build.sh"
  assert_success
  assert_docker_call '^docker build .*-t test-tools:v9\.9\.9-test '
  assert_docker_call '^docker compose .* build .*devel$'
  refute_docker_call '--no-cache'
}

@test "build.sh --clean-tools removes the test-tools image after the build (base#2649)" {
  run bash "${SANDBOX}/build.sh" --clean-tools
  assert_success
  assert_docker_call '^docker compose .* build .*devel$'
  run tail -n 1 "${DOCKER_LOG}"
  assert_output "docker rmi test-tools:v9.9.9-test"
}

@test "build.sh --dry-run --clean-tools previews removal without removing the image (base#2684)" {
  run bash "${SANDBOX}/build.sh" --dry-run --clean-tools
  assert_success
  assert_line "[dry-run] docker rmi test-tools:v9.9.9-test"
  run grep -E '^docker (rmi|image rm)' "${DOCKER_LOG}"
  assert_failure 1
}

@test "build.sh --dry-run --clean-tools never asks docker to remove an image (base#2684)" {
  run bash "${SANDBOX}/build.sh" --dry-run --clean-tools
  assert_success
  run grep -E '^docker (rmi|image rm)' "${DOCKER_LOG}"
  assert_failure 1
  assert_output ""
}

@test "build.sh without --clean-tools keeps the test-tools image (base#2649)" {
  run bash "${SANDBOX}/build.sh"
  assert_success
  assert_docker_call '^docker compose .* build .*devel$'
  refute_docker_call '^docker (rmi|image rm)'
}
