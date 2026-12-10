#!/usr/bin/env bats
#
# why: the clone of somebody who only pulled an upgrade (base#2843). No
# one ran `init.sh` there, so the first build or run is what meets the
# hand-written `.env`.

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
  bash .base/dist/script/base/init.sh
  rm -f .env .env.local .env.generated compose.yaml
  printf 'MY_TOKEN=secret-value\n' > .env
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

@test "the setup build runs by itself keeps a hand-written .env (base#2843)" {
  run bash script/build.sh --dry-run
  assert_success
  assert_output --partial "First run"
  assert_equal "$(cat .env.local)" "MY_TOKEN=secret-value"
}

@test "the setup run runs by itself keeps a hand-written .env (base#2843)" {
  run bash script/run.sh --dry-run
  assert_success
  assert_output --partial "First run"
  assert_equal "$(cat .env.local)" "MY_TOKEN=secret-value"
}

@test "the setup build runs on drift keeps a hand-written .env (base#2843)" {
  bash script/setup.sh apply
  rm -f .env.local
  printf 'MY_TOKEN=secret-value\n' > .env
  sed -i 's/^SETUP_CONF_HASH=.*/SETUP_CONF_HASH=old/' .env.generated
  run bash script/build.sh --dry-run
  assert_success
  assert_output --partial "setup.toml drifted"
  assert_equal "$(cat .env.local)" "MY_TOKEN=secret-value"
}

@test "init with both files ends with the hand-written .env in .env.bak (base#2843)" {
  printf 'LOG_LEVEL=debug\n' > .env.local
  run bash .base/dist/script/base/init.sh
  assert_success
  assert_equal "$(cat .env.bak)" "MY_TOKEN=secret-value"
  assert_equal "$(cat .env.local)" "LOG_LEVEL=debug"
}
