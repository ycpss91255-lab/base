#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/../unit/upgrade_rollback_helper"

setup() {
  _rollback_setup
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

_old_conf() {
  git rm -q --cached setup.toml
  rm -f setup.toml
  git commit -q -m "no setup.toml"
  printf '[network]\nipc = private\n' > .setup.conf
  chmod 600 .setup.conf
}

@test "a rolled back upgrade leaves .setup.conf and its backup as they were (base#2732)" {
  _old_conf
  echo OLD > .setup.conf.bak
  _upgrade_then_rollback .setup.conf .setup.conf.bak
  assert [ ! -e .setup.conf.bak.1 ]
  assert [ ! -e setup.toml ]
}

@test "a rolled back upgrade leaves .setup.conf as it was without an older backup (base#2732)" {
  _old_conf
  _upgrade_then_rollback .setup.conf
  assert [ ! -e .setup.conf.bak ]
}

@test "a rolled back upgrade leaves .setup.conf.local and its backup as they were (base#2732)" {
  printf '[resources]\nshm_size = 777m\n' > .setup.conf.local
  echo OLD > .setup.conf.local.bak
  _upgrade_then_rollback .setup.conf.local .setup.conf.local.bak
  assert [ ! -e .setup.conf.local.bak.1 ]
}

@test "a rolled back upgrade leaves an old .env cache and its backup as they were (base#2732)" {
  rm -f .env.generated
  printf 'USER_NAME=me\nSETUP_CONF_HASH=x\nMINE=1\n' > .env
  echo OLD > .env.bak
  _upgrade_then_rollback .env .env.bak
  assert [ ! -e .env.bak.1 ]
}

@test "a tracked .setup.conf is still converted and removed by the upgrade (base#2732)" {
  _old_conf
  git add -f .setup.conf
  git commit -q -m "tracked conf"
  _rollback_before
  _upgrade_init
  assert [ ! -e .setup.conf ]
  assert [ -f setup.toml ]
  _rc9_rollback
  assert_equal "$(cat .setup.conf)" $'[network]\nipc = private'
}

@test "the first setup apply after the upgrade retires .setup.conf (base#2732)" {
  _old_conf
  echo OLD > .setup.conf.bak
  cp .setup.conf "${TMP_ROOT}/mine"
  _upgrade_init
  assert_output --partial "setup.toml"
  assert_output --partial ".setup.conf is not touched during the upgrade"
  run bash script/setup.sh apply
  assert_success
  assert_output --partial ".setup.conf.bak.1"
  assert [ ! -e .setup.conf ]
  run cmp "${TMP_ROOT}/mine" .setup.conf.bak.1
  assert_success
  assert_equal "$(cat .setup.conf.bak)" "OLD"
  assert_equal "$(stat -c %a .setup.conf.bak.1)" "600"
  run git check-ignore .setup.conf.bak.1
  assert_success
  run grep -x '.setup.conf.bak.\[0-9\]\*' .dockerignore
  assert_success
  run grep -F 'ipc = "private"' setup.toml
  assert_success
}

@test "the first build after the upgrade finishes it without another command (base#2732)" {
  _old_conf
  _upgrade_init
  run bash script/build.sh --dry-run
  assert_success
  assert [ ! -e .setup.conf ]
  assert [ -f .setup.conf.bak ]
  run bash script/setup.sh check-drift
  assert_success
}

@test "a .setup.conf changed after the upgrade is kept and reported (base#2732)" {
  _old_conf
  _upgrade_init
  printf 'mode = host\n' >> .setup.conf
  cp .setup.conf "${TMP_ROOT}/mine"
  run bash script/setup.sh apply
  assert_success
  assert_output --partial "is not read and differs"
  run cmp "${TMP_ROOT}/mine" .setup.conf
  assert_success
  run bash script/build.sh --dry-run
  assert_success
  assert_output --partial "is not read and differs"
  rm .setup.conf
  run bash script/build.sh --dry-run
  assert_success
  refute_output --partial "is not read"
}

@test "an old .env cache is moved by the first build after the upgrade (base#2732)" {
  rm -f .env.generated
  printf 'USER_NAME=me\nSETUP_CONF_HASH=x\nMINE=1\n' > .env
  cp .env "${TMP_ROOT}/mine"
  _upgrade_init
  run cmp "${TMP_ROOT}/mine" .env
  assert_success
  assert [ ! -e .env.generated ]
  run bash script/build.sh --dry-run
  assert_success
  run cmp "${TMP_ROOT}/mine" .env.bak
  assert_success
  assert [ -f .env.generated ]
}

@test "init keeps the files when only one sign of an upgrade is there (base#2732)" {
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  run env _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  run cmp "${TMP_ROOT}/mine" .setup.conf
  assert_success
  rm setup.toml
  _upgrade_merge
  run bash .base/dist/script/base/init.sh
  assert_success
  run cmp "${TMP_ROOT}/mine" .setup.conf
  assert_success
}

@test "the converted file is recognised without the record in the git directory (base#2732)" {
  _old_conf
  _upgrade_init
  rm "$(git rev-parse --git-path base-converted.setup.conf)"
  run bash script/build.sh --dry-run
  assert_success
  assert [ ! -e .setup.conf ]
  assert [ -f .setup.conf.bak ]
}

@test "a record left by a rolled back upgrade does not hide a later change (base#2732)" {
  _old_conf
  _rollback_before
  _upgrade_init
  _rc9_rollback
  printf 'mode = host\n' >> .setup.conf
  cp .setup.conf "${TMP_ROOT}/mine"
  _upgrade_init
  run grep -F 'mode = "host"' setup.toml
  assert_success
  run bash script/build.sh --dry-run
  assert_success
  run cmp "${TMP_ROOT}/mine" .setup.conf.bak
  assert_success
}

@test "settings changed in both files keep setup.toml and the old file (base#2732)" {
  _old_conf
  _upgrade_init
  bash script/setup.sh set network.ipc host
  printf 'mode = host\n' >> .setup.conf
  cp .setup.conf "${TMP_ROOT}/mine"
  run bash script/setup.sh apply
  assert_success
  assert_output --partial "is not read"
  run grep -F 'ipc = "host"' setup.toml
  assert_success
  run cmp "${TMP_ROOT}/mine" .setup.conf
  assert_success
}

@test "a build that fails after the upgrade can be repeated without a second backup (base#2732)" {
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  _upgrade_init
  mkdir compose.yaml.hold
  mv compose.yaml compose.yaml.hold/
  mkdir compose.yaml
  run bash script/setup.sh apply
  assert_failure
  _kept .setup.conf
  assert [ ! -e .setup.conf.bak ]
  rmdir compose.yaml
  run bash script/build.sh --dry-run
  assert_success
  _kept .setup.conf.bak
  assert [ ! -e .setup.conf.bak.1 ]
}

@test "two commands that finish the upgrade at the same time make one backup (base#2732)" {
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  _upgrade_init
  bash script/setup.sh apply > /dev/null 2>&1 &
  local _pid=$!
  bash script/setup.sh apply > /dev/null 2>&1 || true
  wait "${_pid}" || true
  _kept .setup.conf.bak
  assert [ ! -e .setup.conf ]
  assert [ ! -e .setup.conf.bak.1 ]
}

@test "a backup that cannot be made keeps the old file and the build (base#2732)" {
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  _upgrade_init
  mkdir .setup.conf.bak
  run bash script/build.sh --dry-run
  assert_success
  assert_output --partial "could not back up"
  assert_output --partial "This command goes on with the settings in setup.toml"
  _kept .setup.conf
  run grep -F 'ipc = "private"' setup.toml
  assert_success
}

@test "an upgrade without files to move still updates the generated files (base#2732)" {
  rm -f compose.yaml
  _upgrade_init
  refute_output --partial "does not run during an upgrade"
  assert [ -f compose.yaml ]
}

@test "init says whether it recognised the upgrade (base#2732)" {
  _old_conf
  export LOG_FORMAT=json
  _upgrade_init
  assert_output --partial '"upgrade_state":"upgrade"'
  rm setup.toml
  git commit -q --allow-empty -m later
  run env _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert_output --partial '"upgrade_state":"unknown"'
}

@test "stop, exec and prune act on the same containers before the first build (base#2732)" {
  local _verb
  _old_conf
  for _verb in stop exec prune; do
    bash "script/${_verb}.sh" --dry-run > "${TMP_ROOT}/${_verb}.before" 2> /dev/null || true
  done
  assert [ -s "${TMP_ROOT}/stop.before" ]
  _upgrade_init
  for _verb in stop exec prune; do
    bash "script/${_verb}.sh" --dry-run > "${TMP_ROOT}/${_verb}.after" 2> /dev/null || true
    run diff "${TMP_ROOT}/${_verb}.before" "${TMP_ROOT}/${_verb}.after"
    assert_success
  done
}

@test "just base init on top of the upgrade merge says what is left and what to run (base#2732)" {
  _old_conf
  _upgrade_init
  run bash .base/dist/script/base/init.sh
  assert_success
  assert [ -f .setup.conf ]
  assert_output --partial ".setup.conf is not touched during the upgrade"
  assert_output --partial "just docker build"
}

@test "each first command finishes the upgrade while the merge is still HEAD (base#2732)" {
  local _command _merge
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  for _command in "setup.sh apply" "build.sh --dry-run" "run.sh --dry-run"; do
    cp "${TMP_ROOT}/mine" .setup.conf
    rm -f .setup.conf.bak setup.toml
    _upgrade_init
    _merge="$(git rev-parse HEAD)"
    git cat-file -e 'HEAD^2'
    # shellcheck disable=SC2086
    run bash script/${_command}
    assert_success
    assert_equal "$(git rev-parse HEAD)" "${_merge}"
    assert [ ! -e .setup.conf ]
    run cmp "${TMP_ROOT}/mine" .setup.conf.bak
    assert_success
  done
}

@test "init --gen-conf --force waits for the repo lock before it replaces setup.toml (base#2732)" {
  local _pid
  printf '[network]\nipc = "private"\n' > setup.toml
  cp setup.toml "${TMP_ROOT}/mine"
  (
    exec {_fd}< .
    flock "${_fd}"
    : > "${TMP_ROOT}/held"
    while [[ ! -e "${TMP_ROOT}/release" ]]; do
      sleep 0.05
    done
  ) &
  until [[ -e "${TMP_ROOT}/held" ]]; do
    sleep 0.05
  done
  bash .base/dist/script/base/init.sh --gen-conf --force > /dev/null 2>&1 &
  _pid=$!
  sleep 2
  _kept setup.toml
  : > "${TMP_ROOT}/release"
  wait "${_pid}"
  _kept setup.toml.bak
}

@test "init outside an upgrade still moves .setup.conf to its backup (base#2732)" {
  _old_conf
  cp .setup.conf "${TMP_ROOT}/mine"
  run bash .base/dist/script/base/init.sh
  assert_success
  assert [ ! -e .setup.conf ]
  run cmp "${TMP_ROOT}/mine" .setup.conf.bak
  assert_success
}

@test "an upgrade in a linked worktree keeps its state apart from the main one (base#2732)" {
  _old_conf
  git worktree add -q "${TMP_ROOT}/linked"
  cp .setup.conf "${TMP_ROOT}/linked/.setup.conf"
  cd "${TMP_ROOT}/linked"
  _upgrade_init
  assert [ -f .setup.conf ]
  run bash script/build.sh --dry-run
  assert_success
  assert [ ! -e .setup.conf ]
  assert [ -f "${REPO_DIR}/.setup.conf" ]
}
