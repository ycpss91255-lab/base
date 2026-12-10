#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_broken_cp() {
  cp() {
    printf 'half' > "${@: -1}"
    return 1
  }
}

@test "_config_backup fails when the copy fails and leaves the file alone (base#2732)" {
  printf 'A=1\n' > "${TEMP_DIR}/conf"
  _broken_cp
  run _config_backup setup "${TEMP_DIR}/conf"
  assert_failure
  assert_output --partial "could not back up ${TEMP_DIR}/conf"
  refute_output --partial "to restore it"
  assert_equal "$(cat "${TEMP_DIR}/conf")" "A=1"
}

@test "_config_backup removes a half-written copy (base#2732)" {
  printf 'A=1\n' > "${TEMP_DIR}/conf"
  _broken_cp
  run _config_backup setup "${TEMP_DIR}/conf"
  assert_failure
  assert [ ! -e "${TEMP_DIR}/conf.bak" ]
}

@test "reset deletes nothing and fails when the backup fails (base#2732)" {
  printf '[network]\nipc = "private"\n' > "${TEMP_DIR}/setup.toml"
  printf 'A=1\n' > "${TEMP_DIR}/.env"
  _broken_cp
  run main reset --yes --base-path "${TEMP_DIR}"
  assert_failure
  assert_equal "$(cat "${TEMP_DIR}/setup.toml")" $'[network]\nipc = "private"'
  assert_equal "$(cat "${TEMP_DIR}/.env")" "A=1"
}

@test "apply takes no second backup of the same old .env cache (base#2732)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  printf 'USER_NAME=me\nSETUP_CONF_HASH=x\n' > "${TEMP_DIR}/.env"
  cp "${TEMP_DIR}/.env" "${TEMP_DIR}/.env.bak"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert [ ! -e "${TEMP_DIR}/.env.bak.1" ]
  assert_equal "$(cat "${TEMP_DIR}/.env.bak")" $'USER_NAME=me\nSETUP_CONF_HASH=x'
}

@test "the restore command works for a path with spaces (base#2732)" {
  local _dir="${TEMP_DIR}/my repo" _restore
  mkdir "${_dir}"
  printf 'A=1\n' > "${_dir}/conf"
  run _config_backup setup "${_dir}/conf"
  assert_success
  _restore="$(sed -n 's/.*to restore it: //p' <<< "${output}" | head -n 1)"
  rm "${_dir}/conf"
  run bash -c "${_restore}"
  assert_success
  assert_equal "$(cat "${_dir}/conf")" "A=1"
}

@test "backups made at the same time keep every content (base#2732)" {
  local _round _n _pids
  cd "${TEMP_DIR}"
  for _round in {1..15}; do
    rm -f conf-* conf.bak*
    _pids=()
    for _n in 1 2 3 4; do
      printf 'content %s\n' "${_n}" > "conf-${_n}"
      (
        _config_backup_path() {
          local _dst="conf.bak" _i=0
          while [[ -e "${_dst}" ]] && ! cmp -s "$1" "${_dst}"; do
            _i=$(( _i + 1 ))
            _dst="conf.bak.${_i}"
          done
          sleep 0.02
          printf '%s\n' "${_dst}"
        }
        _config_backup setup "conf-${_n}" 1
      ) > /dev/null 2>&1 &
      _pids+=("$!")
    done
    for _n in "${_pids[@]}"; do
      wait "${_n}"
    done
    run bash -c 'sort conf.bak*'
    assert_output $'content 1\ncontent 2\ncontent 3\ncontent 4'
  done
}

@test "a backup has the mode of the file and leaves no other file behind (base#2732)" {
  local _mode
  cd "${TEMP_DIR}"
  for _mode in 600 640 644 400; do
    rm -f conf conf.bak*
    printf 'A=1\n' > conf
    chmod "${_mode}" conf
    run _config_backup setup conf 1
    assert_success
    assert_equal "$(stat -c %a conf.bak)" "${_mode}"
    run compgen -G 'conf*'
    assert_output $'conf\nconf.bak'
  done
}
