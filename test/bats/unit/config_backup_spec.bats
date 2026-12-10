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
  run compgen -G "${TEMP_DIR}/conf*"
  assert_output "${TEMP_DIR}/conf"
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

_hold_lock() {
  (
    exec {_fd}< "${TEMP_DIR}"
    flock "${_fd}"
    : > "${BATS_TEST_TMPDIR}/held"
    while [[ ! -e "${BATS_TEST_TMPDIR}/release" ]]; do
      sleep 0.05
    done
  ) &
  while [[ ! -e "${BATS_TEST_TMPDIR}/held" ]]; do
    sleep 0.05
  done
}

@test "apply writes nothing while another command holds the repo lock (base#2732)" {
  local _pid _i=0
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _hold_lock
  main apply --base-path "${TEMP_DIR}" > "${BATS_TEST_TMPDIR}/out" 2>&1 &
  _pid=$!
  until compgen -G "${TEMP_DIR}/.setup-apply.*/compose.yaml" > /dev/null; do
    _i=$(( _i + 1 ))
    assert [ "${_i}" -lt 600 ]
    sleep 0.1
  done
  sleep 2
  assert [ ! -e "${TEMP_DIR}/compose.yaml" ]
  assert [ ! -e "${TEMP_DIR}/.env.generated" ]
  : > "${BATS_TEST_TMPDIR}/release"
  wait "${_pid}"
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
  run compgen -G "${TEMP_DIR}/.setup-apply.*"
  assert_failure
}

@test "reset takes its backups while it holds the repo lock (base#2732)" {
  local _pid
  printf '[network]\nipc = "private"\n' > "${TEMP_DIR}/setup.toml"
  _hold_lock
  main reset --yes --base-path "${TEMP_DIR}" > "${BATS_TEST_TMPDIR}/out" 2>&1 &
  _pid=$!
  sleep 2
  assert [ ! -e "${TEMP_DIR}/setup.toml.bak" ]
  : > "${BATS_TEST_TMPDIR}/release"
  wait "${_pid}"
  assert [ -f "${TEMP_DIR}/setup.toml.bak" ]
}

@test "applies at the same time keep one backup of an old .env cache (base#2732)" {
  local _i _pid
  local -a _pids=()
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  printf 'USER_NAME=me\nSETUP_CONF_HASH=x\nMINE=1\n' > "${TEMP_DIR}/.env"
  cp "${TEMP_DIR}/.env" "${BATS_TEST_TMPDIR}/mine"
  _hold_lock
  for _i in 1 2 3; do
    main apply --base-path "${TEMP_DIR}" > "${BATS_TEST_TMPDIR}/out.${_i}" 2>&1 &
    _pids+=("$!")
  done
  _i=0
  until [[ "$(compgen -G "${TEMP_DIR}/.setup-apply.*/compose.yaml" | wc -l)" == 3 ]]; do
    _i=$(( _i + 1 ))
    assert [ "${_i}" -lt 600 ]
    sleep 0.1
  done
  : > "${BATS_TEST_TMPDIR}/release"
  for _pid in "${_pids[@]}"; do
    wait "${_pid}"
  done
  run cmp "${BATS_TEST_TMPDIR}/mine" "${TEMP_DIR}/.env.bak"
  assert_success
  assert [ ! -e "${TEMP_DIR}/.env.bak.1" ]
}

_slow_broken_cp() {
  cp() {
    local _i
    printf 'half' > "${@: -1}"
    : > "${BATS_TEST_TMPDIR}/copying"
    for _i in {1..400}; do
      [[ ! -e "${BATS_TEST_TMPDIR}/other-done" ]] || break
      sleep 0.05
    done
    return 1
  }
}

@test "a failed copy does not remove the backup another command just made (base#2732)" {
  local _pid _rc=0
  printf 'A=1\n' > "${TEMP_DIR}/conf"
  (
    _slow_broken_cp
    _config_backup setup "${TEMP_DIR}/conf" 1
  ) > /dev/null 2>&1 &
  _pid=$!
  until [[ -e "${BATS_TEST_TMPDIR}/copying" ]]; do
    sleep 0.05
  done
  run _config_backup setup "${TEMP_DIR}/conf" 1
  assert_success
  : > "${BATS_TEST_TMPDIR}/other-done"
  wait "${_pid}" || _rc=$?
  assert_equal "${_rc}" 1
  assert_equal "$(cat "${TEMP_DIR}/conf.bak")" "A=1"
}

@test "a backup works on a filesystem without hard links (base#2732)" {
  ln() {
    return 1
  }
  printf 'A=1\n' > "${TEMP_DIR}/conf"
  chmod 640 "${TEMP_DIR}/conf"
  echo OLD > "${TEMP_DIR}/conf.bak"
  run _config_backup setup "${TEMP_DIR}/conf" 1
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/conf.bak")" "OLD"
  assert_equal "$(cat "${TEMP_DIR}/conf.bak.1")" "A=1"
  assert_equal "$(stat -c %a "${TEMP_DIR}/conf.bak.1")" "640"
  run compgen -G "${TEMP_DIR}/conf*"
  assert_output "${TEMP_DIR}/conf
${TEMP_DIR}/conf.bak
${TEMP_DIR}/conf.bak.1"
}

@test "a copy that differs from the file is not taken as a backup (base#2732)" {
  cp() {
    printf 'half' > "${@: -1}"
  }
  printf 'A=1\n' > "${TEMP_DIR}/conf"
  run _config_backup setup "${TEMP_DIR}/conf"
  assert_failure
  assert [ ! -e "${TEMP_DIR}/conf.bak" ]
  assert_equal "$(cat "${TEMP_DIR}/conf")" "A=1"
}

@test "a command that cannot get the repo lock stops and changes nothing (base#2732)" {
  printf '[network]\nipc = "private"\n' > "${TEMP_DIR}/setup.toml"
  _hold_lock
  _SETUP_LOCK_WAIT=1 run main reset --yes --base-path "${TEMP_DIR}"
  : > "${BATS_TEST_TMPDIR}/release"
  assert_failure
  assert_output --partial "nothing was written"
  assert_equal "$(cat "${TEMP_DIR}/setup.toml")" $'[network]\nipc = "private"'
  assert [ ! -e "${TEMP_DIR}/setup.toml.bak" ]
  run find "${TEMP_DIR}" -iname '*lock*'
  assert_output ""
}

@test "a filesystem without locks is reported and the command goes on (base#2732)" {
  flock() {
    return 71
  }
  printf '[network]\nipc = "private"\n' > "${TEMP_DIR}/setup.toml"
  run main reset --yes --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "cannot be locked"
  assert [ -f "${TEMP_DIR}/setup.toml.bak" ]
}

@test "reset fails and keeps setup.toml when only .env cannot be backed up (base#2732)" {
  printf '[network]\nipc = "private"\n' > "${TEMP_DIR}/setup.toml"
  printf 'A=1\n' > "${TEMP_DIR}/.env"
  mkdir "${TEMP_DIR}/.env.bak"
  run main reset --yes --base-path "${TEMP_DIR}"
  assert_failure
  assert_equal "$(cat "${TEMP_DIR}/setup.toml")" $'[network]\nipc = "private"'
}

@test "reset and apply again and again add no backup when only the time differs (base#2732)" {
  local _round
  for _round in 1 2 3; do
    run main apply --base-path "${TEMP_DIR}"
    assert_success
    sed -i -E "s/^(# Auto-generated by setup\.sh on ).*/\12001-01-0${_round} 00:00:00/; s/^(SETUP_TIMESTAMP=).*/\12001-01-0${_round}T00:00:00+00:00/" \
      "${TEMP_DIR}/.env" "${TEMP_DIR}/.env.generated"
    run main reset --yes --base-path "${TEMP_DIR}"
    assert_success
  done
  assert [ -f "${TEMP_DIR}/.env.bak" ]
  assert [ -f "${TEMP_DIR}/.env.generated.bak" ]
  run compgen -G "${TEMP_DIR}/.env*.bak.*"
  assert_output ""
}

@test "a file that differs in more than the time is backed up again (base#2732)" {
  printf '# Auto-generated by setup.sh on 2001-01-01 00:00:00\nA=1\n' > "${TEMP_DIR}/.env.bak"
  printf '# Auto-generated by setup.sh on 2002-02-02 00:00:00\nA=2\n' > "${TEMP_DIR}/.env"
  run _config_backup setup "${TEMP_DIR}/.env"
  assert_success
  run cmp "${TEMP_DIR}/.env" "${TEMP_DIR}/.env.bak.1"
  assert_success
}

@test "the time is only ignored in the files setup generates (base#2732)" {
  printf 'SETUP_TIMESTAMP=1\n' > "${TEMP_DIR}/setup.toml.bak"
  printf 'SETUP_TIMESTAMP=2\n' > "${TEMP_DIR}/setup.toml"
  run _config_backup setup "${TEMP_DIR}/setup.toml"
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/setup.toml.bak.1")" "SETUP_TIMESTAMP=2"
}

@test "the README command removes every backup and nothing else (base#2732)" {
  local _readme _file
  local -a _backups=(
    setup.toml.bak setup.toml.bak.1 setup.toml.bak.12
    .env.bak .env.bak.1 .env.generated.bak .env.generated.bak.2
    .env.local.bak .env.local.bak.1
    .setup.conf.bak .setup.conf.bak.1 .setup.conf.local.bak .setup.conf.local.bak.3
  )
  local -a _mine=(setup.toml setup.toml.bak.md setup.toml.bak.1.md .env .env.local .env.bakery .env.mine.bak sub/setup.toml.bak)
  for _readme in /source/README.md /source/doc/readme/README.{zh-TW,zh-CN,ja}.md; do
    rm -rf "${BATS_TEST_TMPDIR}/repo"
    mkdir -p "${BATS_TEST_TMPDIR}/repo/sub"
    cd "${BATS_TEST_TMPDIR}/repo"
    touch "${_backups[@]}" "${_mine[@]}"
    grep -E '^(rm|find|ls) .*setup.*bak' "${_readme}" > "${BATS_TEST_TMPDIR}/clean.sh"
    run bash "${BATS_TEST_TMPDIR}/clean.sh"
    assert_success
    run bash -c 'find . -type f | sed "s|^\./||"'
    for _file in "${_backups[@]}"; do
      refute_line "${_file}"
    done
    for _file in "${_mine[@]}"; do
      assert_line "${_file}"
    done
  done
}

@test "the reset texts say that a taken .bak name gets a number, in four languages (base#2732)" {
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    _LANG="${_lang}"
    run _setup_msg reset confirm
    assert_output --partial ".bak.1"
    run _setup_msg reset "done"
    assert_output --partial ".bak.1"
  done
}

@test "the failed backup and INI messages follow the language (base#2732)" {
  local _lang _failed _moved
  while IFS=$'\t' read -r _lang _failed _moved; do
    rm -rf "${TEMP_DIR}/ini"
    mkdir "${TEMP_DIR}/ini"
    _LANG="${_lang}"
    run _config_backup_failed setup a a.bak
    assert_output --partial "${_failed}"
    printf '[network]\nipc = private\n' > "${TEMP_DIR}/ini/.setup.conf"
    run _migrate_ini_to_toml "${TEMP_DIR}/ini"
    assert_success
    assert_output --partial "${_moved}"
    assert_output --partial ".setup.conf.bak"
  done <<'L'
en	could not back up	Your settings were converted
zh-TW	無法把	設定已轉換
zh-CN	无法把	设置已转换
ja	バックアップできませんでした	設定は変換済み
L
}
