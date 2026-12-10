#!/usr/bin/env bats
#
# why: `just base completions` in a consumer repo, with the real `just`
# (base#2956). The unit spec stubs `just` with a constant, so only this one
# shows that the real output is the same on every call.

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
  bash .base/dist/script/base/init.sh
  export HOME="${TMP_ROOT}/home"
  export XDG_DATA_HOME="${HOME}/.local/share" XDG_CONFIG_HOME="${HOME}/.config"
  FILES=(
    "${XDG_DATA_HOME}/bash-completion/completions/just"
    "${XDG_DATA_HOME}/zsh/site-functions/_just"
    "${XDG_CONFIG_HOME}/fish/completions/just.fish"
  )
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

@test "real just: install twice makes no backup, uninstall removes all three (base#2956)" {
  just base completions install --shell all
  run just base completions install --shell all
  assert_success
  local _file
  for _file in "${FILES[@]}"; do assert [ -s "${_file}" ]; done
  run just base completions uninstall --shell all
  assert_success
  run find "${HOME}" -type f
  assert_output ""
}

@test "real just: a user's own files survive install and uninstall (base#2956)" {
  local _file
  for _file in "${FILES[@]}"; do
    mkdir -p "$(dirname "${_file}")"
    printf 'mine\n' > "${_file}"
  done
  run just base completions uninstall --shell all
  assert_success
  for _file in "${FILES[@]}"; do assert_equal "$(cat "${_file}" 2>/dev/null)" "mine"; done
  run just base completions install --shell all
  assert_success
  for _file in "${FILES[@]}"; do
    assert_equal "$(cat "${_file}.bak")" "mine"
    assert_output --partial "${_file}.bak"
  done
}
