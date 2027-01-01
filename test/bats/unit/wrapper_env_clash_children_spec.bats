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

@test "build.sh test passes TARGET=devel to the pre hook and builds test (#3140)" {
  seed_env 'TARGET=devel'
  write_script "${SANDBOX}/script/hooks/pre/build.sh" \
    'echo "pre TARGET=${TARGET-unset}" >> "${HOOK_LOG}"'
  printf '%s\n' 'if [[ "$1" == compose ]]; then echo "#1 DONE 0.1s"; fi' >> "${MOCK_DIR}/docker"
  run_wrapper build test
  assert_success
  assert_docker_ran 'compose .* build .*test'
  assert_equal "$(< "${HOOK_LOG}")" 'pre TARGET=devel'$'\n''post build'
}

@test "build.sh -v keeps BUILDKIT_PROGRESS=plain exported to Compose (#3140)" {
  seed_env 'BUILDKIT_PROGRESS=plain'
  run_wrapper build -v
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep -xF 'BUILDKIT_PROGRESS=plain' "${COMPOSE_ENV_LOG}"
  assert_success
}
