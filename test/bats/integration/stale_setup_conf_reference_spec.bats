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

@test "init warns only for an existing repo and after setup has run" {
  local i setup_at=-1 warn_at=-1
  git rm -q Dockerfile config/docker/setup.conf
  printf 'cat config/docker/setup.conf\n' > read.sh
  git add read.sh
  git commit -qm "new repo"
  run ./.base/dist/script/base/init.sh
  assert_success
  assert_output --partial "Creating new repo"
  refute_output --partial "read.sh:1"

  run ./.base/dist/script/base/init.sh
  assert_success
  refute_output --partial "Creating new repo"
  for i in "${!lines[@]}"; do
    [[ "${lines[i]}" != *"Running setup.sh"* ]] || setup_at=$i
    [[ "${lines[i]}" != *"[init] WARN "*"read.sh:1"* ]] || warn_at=$i
  done
  assert [ "$setup_at" -ge 0 ]
  assert [ "$warn_at" -gt "$setup_at" ]
}
