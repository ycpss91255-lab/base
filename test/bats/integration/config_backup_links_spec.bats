#!/usr/bin/env bats
#
# why: a `.bak` that is a link to the file being replaced has the same
# content but is not a copy; reporting it as the backup loses the file
# (base#2732). Every entry point runs for real against a vendored `.base`.

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  TMP_ROOT="$(mktemp -d)"
  mkdir -p "${TMP_ROOT}/myapp_test/.base"
  cp -a /source/. "${TMP_ROOT}/myapp_test/.base/"
  rm -rf "${TMP_ROOT}/myapp_test/.base/.git"
  cd "${TMP_ROOT}/myapp_test"
  bash .base/dist/script/base/init.sh
}

teardown() {
  cleanup_mock_dir
  rm -rf "${TMP_ROOT}"
}

_link_backup() {
  local _file="$1" _kind="$2" _suffix="$3"
  rm -f "${_file}".bak*
  [[ "${_suffix}" == .bak ]] || echo '# older' > "${_file}.bak"
  case "${_kind}" in
    symlink) ln -s "${_file}" "${_file}${_suffix}" ;;
    hardlink) ln "${_file}" "${_file}${_suffix}" ;;
    reverse) mv "${_file}" "${_file}${_suffix}"; ln -s "${_file}${_suffix}" "${_file}" ;;
  esac
}

_assert_saved() {
  local _file="$1" _copy
  for _copy in "${_file}".bak*; do
    [[ ! -L "${_copy}" ]] || continue
    cmp -s "${_copy}" "${TMP_ROOT}/mine" && return 0
  done
  fail "no copy of the user's ${_file} is left after: ${CASE}"
}

_each_link() {
  local _file="$1" _kind _suffix
  shift
  for _suffix in .bak .bak.1; do
    for _kind in symlink hardlink reverse; do
      CASE="$* with ${_file}${_suffix} as ${_kind}"
      _mine
      _link_backup "${_file}" "${_kind}" "${_suffix}"
      run "$@"
      _assert_replaced "${_file}"
      _assert_saved "${_file}"
    done
  done
}

_mine() {
  rm -f setup.toml
  { cat .base/dist/setup.toml; echo '# mine'; } | tee "${TMP_ROOT}/mine" > setup.toml
}

_assert_replaced() {
  ! cmp -s "$1" "${TMP_ROOT}/mine" || fail "the file was not replaced: ${CASE} ${output}"
}

@test "init.sh --gen-conf --force does not take a link for a backup (base#2732)" {
  _each_link setup.toml bash .base/dist/script/base/init.sh --gen-conf --force
}

@test "setup.sh reset --yes does not take a link for a backup (base#2732)" {
  _each_link setup.toml bash script/setup.sh reset --yes
}

@test "build.sh --reset-conf -y does not take a link for a backup (base#2732)" {
  _each_link setup.toml bash script/build.sh --reset-conf -y test
}

@test "the INI migration does not take a link for a backup (base#2732)" {
  _mine() {
    rm -f setup.toml .setup.conf
    printf '[resources]\nshm_size = 256m\n' | tee "${TMP_ROOT}/mine" > .setup.conf
  }
  _each_link .setup.conf bash .base/dist/script/base/init.sh
}

@test "a backup name that is a link elsewhere is left alone (base#2732)" {
  _mine
  cp setup.toml other
  ln -s other setup.toml.bak
  ln other setup.toml.bak.1
  run bash script/setup.sh reset --yes
  assert_success
  assert_equal "$(readlink setup.toml.bak)" "other"
  run cmp other "${TMP_ROOT}/mine"
  assert_success
  run cmp setup.toml.bak.2 "${TMP_ROOT}/mine"
  assert_success
}

@test "a dangling link as backup name is skipped, not followed (base#2732)" {
  _mine
  ln -s nowhere setup.toml.bak
  run bash script/setup.sh reset --yes
  assert_success
  assert [ ! -e nowhere ]
  run cmp setup.toml.bak.1 "${TMP_ROOT}/mine"
  assert_success
}
