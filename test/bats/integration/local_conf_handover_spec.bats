#!/usr/bin/env bats
#
# why: the first build or run after a pull is what meets an old
# `.setup.conf.local`, because nobody runs init.sh there (base#2853).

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
  bash script/setup.sh set network.ipc private
  printf '[resources]\nshm_size = 777m\n' > .setup.conf.local
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

@test "the first build uses the settings of .setup.conf.local (base#2853)" {
  rm -f .env.generated compose.yaml
  run bash script/build.sh --dry-run
  assert_success
  run grep -F 777m compose.yaml
  assert_success
}

@test "the first run uses the settings of .setup.conf.local (base#2853)" {
  rm -f .env.generated compose.yaml
  run bash script/run.sh --dry-run
  assert_success
  run grep -F 777m compose.yaml
  assert_success
}

@test "a build in a clone that was already set up converts it too (base#2853)" {
  mv .setup.conf.local keep
  bash script/setup.sh apply
  mv keep .setup.conf.local
  run bash script/build.sh --dry-run
  assert_success
  run grep -F 777m compose.yaml
  assert_success
}
