#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  TMP_ROOT="$(mktemp -d)"
  REPO_DIR="${TMP_ROOT}/myapp_test"
  mkdir -p "${REPO_DIR}/.base"
  cp -a /source/. "${REPO_DIR}/.base/"
  rm -rf "${REPO_DIR}/.base/.git"
  cd "${REPO_DIR}"
  git init -q -b main
  git config user.email t@t
  git config user.name t
  run bash .base/dist/script/base/init.sh
  assert_success
  run bash script/setup.sh set network.ipc private
  assert_success
  git add -A
  git commit -q -m pulled
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

_never_set_up() {
  rm -f .env .env.local .env.generated compose.yaml
}

_set_up() {
  run bash script/setup.sh apply
  assert_success
}

_old() {
  printf '%s\n' '[resources]' 'shm_size = 777m' "$@" \
    | tee "${TMP_ROOT}/old" > .setup.conf.local
}

_both() {
  _old '[environment]' 'env_1 = MY_TOKEN=secret-value'
  printf '[resources]\nshm_size = "555m"\n' \
    | tee "${TMP_ROOT}/new" > setup.local.toml
}

_old_unconvertible() {
  _old '[environment]' 'env_1 = MY_TOKEN=secret-value' '[logging]' 'max size = 10m'
}

_wrapper_ok() {
  run bash "script/$1.sh" --dry-run "${@:2}"
  assert_success
}

_assert_converted() {
  run grep -F 777m compose.yaml
  assert_success
  run cmp "${TMP_ROOT}/old" .setup.conf.local.bak
  assert_success
  assert [ ! -e .setup.conf.local ]
}

_assert_old_kept() {
  run cmp "${TMP_ROOT}/old" .setup.conf.local
  assert_success
  assert [ ! -e .setup.conf.local.bak ]
}

_assert_both_named() {
  refute_output --partial "secret-value"
  run grep -F .setup.conf.local <<< "${output}"
  assert_success
  assert_equal "${#lines[@]}" 1
  assert_output --partial setup.local.toml
  assert_output --partial "in effect"
  assert_output --partial environment.env_1
  _assert_old_kept
  run cmp "${TMP_ROOT}/new" setup.local.toml
  assert_success
  run grep -F 555m compose.yaml
  assert_success
}

_assert_not_converted_named() {
  refute_output --partial "secret-value"
  assert_output --partial resources.shm_size
  assert_output --partial environment.env_1
  _assert_old_kept
  assert [ ! -e setup.local.toml ]
  assert [ -f compose.yaml ]
}

_assert_settings_named_once() {
  run grep -F resources.shm_size <<< "${output}"
  assert_success
  assert_equal "${#lines[@]}" 1
  assert_output --partial environment.env_1
  _assert_old_kept
}

@test "the first build uses the settings of .setup.conf.local (base#2853)" {
  _never_set_up
  _old
  _wrapper_ok build
  _assert_converted
}

@test "the first run uses the settings of .setup.conf.local (base#2853)" {
  _never_set_up
  _old
  _wrapper_ok run
  _assert_converted
}

@test "a build in a clone that was already set up uses the settings of .setup.conf.local (base#2853)" {
  _set_up
  _old
  _wrapper_ok build
  _assert_converted
}

@test "the first build with both local files names the one in effect (base#2853)" {
  _never_set_up
  _both
  _wrapper_ok build
  _assert_both_named
}

@test "a build in a clone that was already set up names the one in effect (base#2853)" {
  _both
  _set_up
  _wrapper_ok build
  _assert_both_named
}

@test "a run in a clone that was already set up names the one in effect (base#2853)" {
  _both
  _set_up
  _wrapper_ok run
  _assert_both_named
}

@test "build goes on and names the settings of a .setup.conf.local it cannot convert (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok build
  _assert_not_converted_named
}

@test "run goes on and names the settings of a .setup.conf.local it cannot convert (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok run
  _assert_not_converted_named
}

@test "build names the settings of a .setup.conf.local it cannot convert once (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok build
  _assert_settings_named_once
}

@test "run names the settings of a .setup.conf.local it cannot convert once (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok run
  _assert_settings_named_once
}

@test "build names the effective local file once when setup.toml changes (base#2853)" {
  _both
  _set_up
  grep -Fx 'IPC_MODE=private' .env.generated
  printf '[network]\nipc = "shareable"\n' > setup.toml
  _wrapper_ok build
  grep -Fx 'IPC_MODE=shareable' .env.generated
  _assert_both_named
}

@test "build retries rejected local settings only after inputs change (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok build
  _assert_settings_named_once
  echo '# manual' >> compose.yaml
  run bash script/setup.sh check-drift
  assert_success
  _assert_settings_named_once
  _wrapper_ok build
  _assert_settings_named_once
  grep -Fx '# manual' compose.yaml
  printf '[network]\nipc = "shareable"\n' > setup.toml
  _wrapper_ok build
  _assert_settings_named_once
  grep -Fx 'IPC_MODE=shareable' .env.generated
  _old
  _wrapper_ok build
  _assert_converted
}

@test "run retries rejected local settings only after inputs change (base#2853)" {
  _set_up
  _old_unconvertible
  _wrapper_ok run
  _assert_settings_named_once
  echo '# manual' >> compose.yaml
  run bash script/setup.sh check-drift
  assert_success
  _assert_settings_named_once
  _wrapper_ok run
  _assert_settings_named_once
  grep -Fx '# manual' compose.yaml
  printf '[network]\nipc = "shareable"\n' > setup.toml
  _wrapper_ok run
  _assert_settings_named_once
  grep -Fx 'IPC_MODE=shareable' .env.generated
  _old
  _wrapper_ok run
  _assert_converted
}

@test "a build that finishes a deferred setup uses the settings of .setup.conf.local (base#2853)" {
  _set_up
  echo '# setup-env-deferred' >> .env.generated
  _old
  _wrapper_ok build
  _assert_converted
}

@test "a run that finishes a deferred setup uses the settings of .setup.conf.local (base#2853)" {
  _set_up
  echo '# setup-env-deferred' >> .env.generated
  _old
  _wrapper_ok run
  _assert_converted
}

@test "build --gui off uses the settings of .setup.conf.local (base#2853)" {
  _set_up
  _old
  _wrapper_ok build --gui off
  _assert_converted
}

@test "run --no-x11-cookie uses the settings of .setup.conf.local (base#2853)" {
  _set_up
  _old
  _wrapper_ok run --no-x11-cookie
  _assert_converted
}

@test "the first build without setup.toml uses the settings of .setup.conf.local (base#2853)" {
  _never_set_up
  rm setup.toml
  _old '[network]' 'ipc = private'
  _wrapper_ok build
  _assert_converted
}

@test "build skips an enormous legacy list index promptly (base#2853)" {
  _set_up
  _old '[build]' 'arg_100000000 = HUGE=secret-value'
  run timeout -k 2s 8s bash script/build.sh --dry-run
  assert_success
  assert_output --partial 'build.arg_100000000'
  refute_output --partial 'secret-value'
  assert [ ! -e setup.local.toml ]
  _assert_old_kept
}

@test "run skips an enormous legacy list index promptly (base#2853)" {
  _set_up
  _old '[build]' 'arg_100000000 = HUGE=secret-value'
  run timeout -k 2s 8s bash script/run.sh --dry-run
  assert_success
  assert_output --partial 'build.arg_100000000'
  refute_output --partial 'secret-value'
  assert [ ! -e setup.local.toml ]
  _assert_old_kept
}
