#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  cd "$BATS_TEST_TMPDIR"
  git init -q -b main
  mkdir -p .base config/docker
  cp -a /source/dist .base/dist
  echo v0.0.0-test > .base/.version
  printf '[image]\nrule_1 = prefix:docker_\n' > config/docker/setup.conf
  printf 'FROM alpine AS sys\nCOPY config/docker/setup.conf /tmp/setup.conf\n' > Dockerfile
  git add -A
  git config user.name t
  git config user.email t@example.invalid
  git commit -qm init
}

@test "existing repo init warns after migration and on rerun without changing Dockerfile" {
  local pass
  for pass in first repeat; do
    run ./.base/dist/script/base/init.sh
    assert_success
    assert [ ! -e config/docker/setup.conf ]
    assert [ -f setup.toml ]
    git diff --exit-code HEAD -- Dockerfile
    assert_line --regexp '\[init\] WARN .*Dockerfile:2'
  done
}
