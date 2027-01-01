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

@test "existing init reports each retired command on every run without editing docs" {
  printf '%s\n' 'FROM busybox AS devel' '# just run -t devel' > Dockerfile
  git add Dockerfile
  git commit -qm existing
  local attempt
  for attempt in 1 2; do
    run bash .base/dist/script/base/init.sh
    assert_success
    git diff --exit-code HEAD -- README.md Dockerfile
    assert_output --partial 'README.md:3: ./build.sh -> just docker build'
    assert_output --partial 'README.md:3: ./run.sh -> just docker run'
    assert_output --partial 'README.md:4: ./build.sh -> just docker build'
    assert_output --partial 'README.md:4: --no-env -> '
    assert_output --partial 'README.md:5: make build -> just docker build'
    assert_output --partial 'README.md:6: just build -> just docker build'
    assert_output --partial 'Dockerfile:2: just run -> just docker run'
  done
}
