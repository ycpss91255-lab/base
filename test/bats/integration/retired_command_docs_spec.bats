#!/usr/bin/env bats

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  mkdir -p "${BATS_TEST_TMPDIR}/consumer/.base"
  cd "${BATS_TEST_TMPDIR}/consumer"
  cp -a /source/dist .base/
  echo v0.0.0-test > .base/.version
  git init -q -b main
  git config user.email t@t
  git config user.name t
  printf '%s\n' 'Usage' '' './build.sh && ./run.sh' './build.sh --no-env test' \
    'make build' 'just build' > README.md
  git add -A
  git commit -qm seed
}

teardown() {
  cleanup_mock_dir
}

@test "fresh init skips tracked retired commands" {
  run bash .base/dist/script/base/init.sh
  assert_success
  refute_output --partial 'README.md:'
  refute_output --partial 'just build ->'
}
