#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_OLD=".setup.conf.local"
_NEW="setup.local.toml"

_team() {
  mkdir -p "${1:-${TEMP_DIR}}"
  printf '[network]\nipc = "private"\n' > "${1:-${TEMP_DIR}}/setup.toml"
}

_old() {
  printf '%s\n' "$@" | tee "${BATS_TEST_TMPDIR}/old" > "${TEMP_DIR}/${_OLD}"
}

_old_shm() {
  _team
  _old '[resources]' 'shm_size = 777m'
}

_old_unconvertible() {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = MY_TOKEN=secret-value' \
    '[logging]' 'max size = 10m'
}

_both() {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = MY_TOKEN=secret-value'
  printf '[resources]\nshm_size = "555m"\n' \
    | tee "${BATS_TEST_TMPDIR}/new" > "${TEMP_DIR}/${_NEW}"
}

_ok() {
  run main "$@" --base-path "${TEMP_DIR}"
  assert_success
}

_assert_kept() {
  run cmp "${BATS_TEST_TMPDIR}/old" "${TEMP_DIR}/$1"
  assert_success
}

_assert_untouched() {
  _assert_kept "${_OLD}"
  run bash -c 'compgen -G "$1.bak*"' _ "${TEMP_DIR}/${_OLD}"
  assert_failure
}

_assert_retired_to() {
  _assert_kept "$1"
  assert [ ! -e "${TEMP_DIR}/${_OLD}" ]
}

_assert_in() {
  run grep -F -- "$1" "${TEMP_DIR}/$2"
  assert_success
}

_assert_one_notice() {
  local _marker="$1" _part
  shift
  run grep -F -- "${_marker}" <<< "${output}"
  assert_success
  assert_equal "${#lines[@]}" 1
  for _part in "$@"; do
    assert_output --partial "${_part}"
  done
}

_assert_no_values() {
  refute_output --partial "secret-value"
  refute_output --partial "777m"
}

@test "apply --local-conf neither changes nor mentions .setup.conf.local (base#2853)" {
  _old_shm
  printf '[resources]\nshm_size = "555m"\n' > "${BATS_TEST_TMPDIR}/mine.toml"
  _ok apply --local-conf "${BATS_TEST_TMPDIR}/mine.toml"
  refute_output --partial "${_OLD}"
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _assert_in 555m compose.yaml
}

@test "apply without a .setup.conf.local mentions none and creates no local file (base#2853)" {
  _team
  _ok apply
  refute_output --partial "${_OLD}"
  refute_output --partial "${_NEW}"
  run bash -c 'compgen -G "$1/.setup.conf*" || compgen -G "$1/setup.local*"' _ "${TEMP_DIR}"
  assert_failure
}

@test "the apply an upgrade triggers neither moves nor backs up .setup.conf.local (base#2853)" {
  _old_shm
  export _BASE_INIT_APPLY=1
  _ok apply
  _assert_untouched
}

@test "apply leaves the team's .setup.conf alone next to a .setup.conf.local (base#2853)" {
  _old_shm
  rm "${TEMP_DIR}/setup.toml"
  printf '[network]\nipc = private\n' \
    | tee "${BATS_TEST_TMPDIR}/team" > "${TEMP_DIR}/.setup.conf"
  _ok apply
  run cmp "${BATS_TEST_TMPDIR}/team" "${TEMP_DIR}/.setup.conf"
  assert_success
  assert [ ! -e "${TEMP_DIR}/.setup.conf.bak" ]
}

@test "set --local still works when .setup.conf.local cannot be converted (base#2853)" {
  _old_unconvertible
  _ok set --local resources.shm_size 888m
  _assert_untouched
  _ok apply
  _assert_in 888m compose.yaml
}

@test "apply converts .setup.conf.local, uses its settings and keeps the original as a backup (base#2853)" {
  _old_shm
  _ok apply
  _assert_in 777m compose.yaml
  _assert_in 'shm_size = "777m"' "${_NEW}"
  _assert_retired_to "${_OLD}.bak"
}

@test "apply --quiet still says where the settings and the original went (base#2853)" {
  _old_shm
  _ok apply --quiet
  assert_output --partial "${_NEW}"
  assert_output --partial "${_OLD}.bak"
}

@test "apply does not overwrite an earlier .setup.conf.local.bak (base#2853)" {
  _old_shm
  echo older > "${TEMP_DIR}/${_OLD}.bak"
  _ok apply
  _assert_retired_to "${_OLD}.bak.1"
  run cat "${TEMP_DIR}/${_OLD}.bak"
  assert_output older
}

@test "a failed write keeps .setup.conf.local in place and the next apply uses it (base#2853)" {
  _old_shm
  mkdir "${TEMP_DIR}/compose.yaml"
  run main apply --base-path "${TEMP_DIR}"
  assert_failure
  _assert_untouched
  rmdir "${TEMP_DIR}/compose.yaml"
  _ok apply
  _assert_in 777m compose.yaml
  _assert_retired_to "${_OLD}.bak"
}

@test "apply goes on and names the settings of a .setup.conf.local it cannot convert (base#2853)" {
  _old_unconvertible
  _ok apply --quiet
  _assert_no_values
  _assert_one_notice resources.shm_size environment.env_1 "logging.max size" "${_OLD}" "${_NEW}"
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "apply with both local files changes neither and names the one in effect (base#2853)" {
  _both
  _ok apply
  _assert_no_values
  _assert_one_notice "${_OLD}" "${_NEW}" "in effect" environment.env_1
  refute_output --partial resources.shm_size
  _assert_untouched
  run cmp "${BATS_TEST_TMPDIR}/new" "${TEMP_DIR}/${_NEW}"
  assert_success
  _assert_in 555m compose.yaml
}

@test "apply --output changes no local file and says how to put the settings into effect (base#2853)" {
  _old_shm
  _ok apply --output "${BATS_TEST_TMPDIR}/out"
  _assert_no_values
  _assert_one_notice resources.shm_size "${_OLD}" "setup apply"
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${BATS_TEST_TMPDIR}/out/compose.yaml" ]
}

@test "set --local keeps the settings of .setup.conf.local in effect (base#2853)" {
  _old_shm
  printf '[network]\nipc = "host"\n' > "${TEMP_DIR}/setup.toml"
  _ok set --local network.ipc private
  _ok apply
  _assert_in 777m compose.yaml
  _assert_retired_to "${_OLD}.bak"
}

@test "add --local keeps the settings of .setup.conf.local in effect (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok add --local environment.env NEW_TWO=two
  _ok apply
  _assert_in 777m compose.yaml
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
  _assert_retired_to "${_OLD}.bak"
}

@test "remove --local removes a key of .setup.conf.local and keeps the others in effect (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok remove --local resources.shm_size
  _ok apply
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
  _assert_in "OLD_ONE='one'" .env
  _assert_retired_to "${_OLD}.bak"
}

@test "check-drift returns 1 until .setup.conf.local is converted (base#2853)" {
  _team
  _ok apply
  _ok check-drift
  _old '[resources]' 'shm_size = 777m'
  run main check-drift --base-path "${TEMP_DIR}"
  assert_failure 1
  assert_output --partial "${_OLD}"
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _ok apply
  _ok check-drift
}

@test "check-drift with both local files only names the one in effect (base#2853)" {
  _both
  _ok apply
  _ok check-drift
  _assert_no_values
  _assert_one_notice "${_OLD}" "${_NEW}" "in effect" environment.env_1
  _assert_untouched
}

_assert_four_languages() {
  local _case="$1" _marker="$2" _lang _text _root="${TEMP_DIR}"
  local -A _seen=()
  shift 2
  for _lang in en zh-TW zh-CN ja; do
    TEMP_DIR="${_root}/${_lang}"
    mkdir "${TEMP_DIR}"
    "${_case}"
    _ok apply --quiet --lang "${_lang}" "$@"
    run grep -F -- "${_marker}" <<< "${output}"
    assert_success
    assert_output --partial "${_OLD}"
    _text="${lines[0]#*: }"
    _text="${_text//"${TEMP_DIR}"/<repo>}"
    [[ -z "${_seen[${_text}]:-}" ]] \
      || fail "${_lang} repeats ${_seen[${_text}]}: ${_text}"
    _seen["${_text}"]="${_lang}"
  done
  TEMP_DIR="${_root}"
}

@test "the conversion notice is written in four languages (base#2853)" {
  _assert_four_languages _old_shm "${_OLD}.bak"
}

@test "the notice for a file that cannot be converted is written in four languages (base#2853)" {
  _assert_four_languages _old_unconvertible resources.shm_size
}

@test "the notice for both local files is written in four languages (base#2853)" {
  _assert_four_languages _both environment.env_1
}

@test "the --output notice is written in four languages (base#2853)" {
  _assert_four_languages _old_shm resources.shm_size --output "${BATS_TEST_TMPDIR}/out"
}

@test "apply keeps mode 0600 when converting private environment settings (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=secret-value'
  chmod 0600 "${TEMP_DIR}/${_OLD}"
  umask 022
  _ok apply
  _assert_in secret-value "${_NEW}"
  run stat -c %a "${TEMP_DIR}/${_NEW}"
  assert_success
  assert_output 600
}

@test "set --local keeps mode 0600 when converting private environment settings (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=secret-value'
  chmod 0600 "${TEMP_DIR}/${_OLD}"
  umask 022
  _ok set --local resources.shm_size 888m
  _assert_in secret-value "${_NEW}"
  run stat -c %a "${TEMP_DIR}/${_NEW}"
  assert_success
  assert_output 600
}

@test "apply uses a tracked .setup.conf.local without deleting it (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=secret-value'
  git -C "${TEMP_DIR}" init -q
  git -C "${TEMP_DIR}" add -f "${_OLD}"
  _ok apply
  _assert_in secret-value "${_NEW}"
  run git -C "${TEMP_DIR}" status --porcelain -- "${_OLD}"
  assert_success
  assert_output "A  ${_OLD}"
  _assert_kept "${_OLD}"
  _assert_in "OLD_ONE='secret-value'" .env
}

@test "set --local uses a tracked .setup.conf.local without deleting it (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=secret-value'
  git -C "${TEMP_DIR}" init -q
  git -C "${TEMP_DIR}" add -f "${_OLD}"
  _ok set --local resources.shm_size 888m
  _assert_in secret-value "${_NEW}"
  run git -C "${TEMP_DIR}" status --porcelain -- "${_OLD}"
  assert_success
  assert_output "A  ${_OLD}"
  _assert_kept "${_OLD}"
  _ok apply
  _assert_in "OLD_ONE='secret-value'" .env
}

_assert_invalid_local() {
  _assert_no_values
  refute_output --partial "oops"
  _assert_one_notice "${_OLD}" "Could not convert ${_OLD}" "${_NEW}" resources.shm_size environment.env_1 "$@"
  _assert_untouched
}

@test "apply continues after an empty key in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '=oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok apply
  _assert_invalid_local
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "set --local continues after an empty key in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '=oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok set --local resources.shm_size 888m
  _assert_invalid_local
  _ok apply
  _assert_in 888m compose.yaml
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "apply continues after an unknown option in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' 'legacy_option =oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok apply
  _assert_invalid_local resources.legacy_option
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "set --local continues after an unknown option in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' 'legacy_option =oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok set --local resources.shm_size 888m
  _assert_invalid_local resources.legacy_option
  _ok apply
  _assert_in 888m compose.yaml
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "apply continues after an unknown table in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[legacy]' 'option = oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok apply
  _assert_invalid_local legacy.option
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "set --local continues after an unknown table in .setup.conf.local (base#2853)" {
  _team
  _old '[resources]' 'shm_size = 777m' '[legacy]' 'option = oops' \
    '[environment]' 'env_1 = OLD_ONE=secret-value'
  _ok set --local resources.shm_size 888m
  _assert_invalid_local legacy.option
  _ok apply
  _assert_in 888m compose.yaml
}

@test "later runs name the file in effect once after keeping a tracked .setup.conf.local (base#2853)" {
  local _command
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=secret-value'
  git -C "${TEMP_DIR}" init -q
  git -C "${TEMP_DIR}" add -f "${_OLD}"
  _ok apply
  cp "${TEMP_DIR}/${_NEW}" "${BATS_TEST_TMPDIR}/new"
  for _command in apply check-drift; do
    _ok "${_command}"
    _assert_no_values
    _assert_one_notice "in effect" "${_NEW}"
    _assert_kept "${_OLD}"
    run cmp "${BATS_TEST_TMPDIR}/new" "${TEMP_DIR}/${_NEW}"
    assert_success
  done
}

_unknown_tracking() {
  _old_shm
  git -C "${TEMP_DIR}" init -q
  git() {
    if [[ " $* " == *" ls-files "* ]]; then
      return 128
    fi
    command git "$@"
  }
  _ok "$@"
  local _notice="${output}"
  _assert_kept "${_OLD}"
  [[ "${_notice}" =~ [Gg]it|[Tt]rack|ls-files ]]
}

@test "apply keeps the original and explains a failed Git lookup (base#2853)" {
  _unknown_tracking apply
}

@test "set --local keeps the original and explains a failed Git lookup (base#2853)" {
  _unknown_tracking set --local network.ipc host
}

_invalid_arg() {
  _team
  _old '[build]' 'arg_1 = TZ=Asia/Taipei"'
  _ok "$@"
  refute_output --partial "Asia/Taipei"
  _assert_one_notice "${_OLD}" "Could not convert" build.arg_1 "${_NEW}"
  _assert_untouched
}

@test "apply skips a convertible but unusable build argument (base#2853)" {
  _invalid_arg apply
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "set --local skips an unusable build argument so apply still works (base#2853)" {
  _invalid_arg set --local resources.shm_size 888m
  _ok apply
  _assert_in 888m compose.yaml
}

_other_writer() {
  printf '[resources]\nshm_size = "555m"\n' | tee "${BATS_TEST_TMPDIR}/other" > "${TEMP_DIR}/${_NEW}"
}

_assert_conflict() {
  assert_failure
  assert_output --partial "${_NEW}"
  [[ "${output}" =~ [Ee]xist|[Aa]ppear|[Cc]reat|[Cc]onflict|[Oo]verwrite ]]
  _assert_kept "${_OLD}"
  run cmp "${BATS_TEST_TMPDIR}/other" "${TEMP_DIR}/${_NEW}"
  assert_success
}

@test "apply restores outputs when another writer creates setup.local.toml after the check (base#2853)" {
  local _file
  _team
  _ok apply
  for _file in compose.yaml .env .env.generated; do
    cp "${TEMP_DIR}/${_file}" "${BATS_TEST_TMPDIR}/${_file}"
  done
  _old '[resources]' 'shm_size = 777m'
  mv() {
    if [[ "${!#}" == "${TEMP_DIR}/.env.generated" && ! -e "${BATS_TEST_TMPDIR}/other" ]]; then
      _other_writer
    fi
    command mv "$@"
  }
  run main apply --base-path "${TEMP_DIR}"
  assert [ -f "${BATS_TEST_TMPDIR}/other" ]
  _assert_conflict
  for _file in compose.yaml .env .env.generated; do
    run cmp "${BATS_TEST_TMPDIR}/${_file}" "${TEMP_DIR}/${_file}"
    assert_success
  done
}

@test "apply explains a setup.local.toml conflict discovered under the lock (base#2853)" {
  _old_shm
  flock() {
    command flock "$@" || return 1
    _other_writer
  }
  run main apply --base-path "${TEMP_DIR}"
  assert [ -f "${BATS_TEST_TMPDIR}/other" ]
  _assert_conflict
}

@test "apply preserves edits during conversion and explains which file is active (base#2853)" {
  _old_shm
  mv() {
    command mv "$@" || return 1
    if [[ "${!#}" == "${TEMP_DIR}/.env.generated" ]]; then
      _old '[resources]' 'shm_size = 999m'
    fi
  }
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "${_OLD}"
  assert_output --partial "${_NEW}"
  assert_output --partial "in effect"
  [[ "${output}" =~ [Cc]hang|[Mm]odif|[Ee]dit ]]
  _assert_kept "${_OLD}"
  _assert_in 999m "${_OLD}"
  _assert_in 777m "${_NEW}"
  _assert_in 777m compose.yaml
}

@test "set --local converts privately without hard links and respects an existing file (base#2853)" {
  _old_shm
  chmod 600 "${TEMP_DIR}/${_OLD}"
  umask 022
  ln() {
    return 1
  }
  _ok set --local network.ipc private
  _assert_in 777m "${_NEW}"
  run stat -c %a "${TEMP_DIR}/${_NEW}"
  assert_success
  assert_output 600
  _ok apply
  _assert_in 777m compose.yaml
  TEMP_DIR="${TEMP_DIR}/both"
  _both
  _ok set --local network.ipc private
  _assert_in 555m "${_NEW}"
  _assert_untouched
  _ok apply
  _assert_in 555m compose.yaml
}

_assert_edit_kept() {
  assert_success
  assert_output --partial "${_OLD}"
  assert_output --partial "${_NEW}"
  assert_output --partial "in effect"
  [[ "${output}" =~ [Cc]hang|[Mm]odif|[Ee]dit ]]
  _assert_kept "${_OLD}"
  _assert_in 999m "${_OLD}"
  _assert_in 777m "${_NEW}"
  _ok apply
  _assert_in 777m compose.yaml
}

@test "set --local preserves edits during conversion and explains which file is active (base#2853)" {
  _old_shm
  ln() {
    command ln "$@" || return 1
    if [[ "${!#}" == "${TEMP_DIR}/${_NEW}" ]]; then
      _old '[resources]' 'shm_size = 999m'
    fi
  }
  run main set --local network.ipc private --base-path "${TEMP_DIR}"
  _assert_edit_kept
}

@test "apply preserves edits made while the original is backed up (base#2853)" {
  _old_shm
  cp() {
    command cp "$@" || return 1
    if [[ "${!#}" == "${TEMP_DIR}/${_OLD}.bak" ]]; then
      _old '[resources]' 'shm_size = 999m'
    fi
  }
  run main apply --base-path "${TEMP_DIR}"
  _assert_edit_kept
}

_team_error() {
  _old_shm
  printf '\n[[build.args]]\nkey = "TZ"\nvalue = "Asia/Taipei\\""\n' >> "${TEMP_DIR}/setup.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_failure
  refute_output --partial "Could not convert"
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
}

_assert_old_used_after_repair() {
  _team
  _ok apply
  _assert_in 777m compose.yaml
  run bash -c 'compgen -G "$1/setup.local.toml?*"' _ "${TEMP_DIR}"
  assert_failure
}

@test "apply does not blame .setup.conf.local for an invalid setup.toml (base#2853)" {
  _team_error
  _assert_old_used_after_repair
}

@test "set --local keeps the old settings when setup.toml is invalid (base#2853)" {
  _team_error
  run main set --local network.ipc private --base-path "${TEMP_DIR}"
  refute_output --partial "Could not convert"
  _assert_old_used_after_repair
}

@test "set --local without hard links keeps a setup.local.toml created after the check (base#2853)" {
  _old_shm
  ln() {
    if [[ "${!#}" == "${TEMP_DIR}/${_NEW}" ]]; then
      _other_writer
    fi
    return 1
  }
  run main set --local network.ipc private --base-path "${TEMP_DIR}"
  assert [ -f "${BATS_TEST_TMPDIR}/other" ]
  _assert_untouched
  _assert_in 555m "${_NEW}"
  run grep -F 777m "${TEMP_DIR}/${_NEW}"
  assert_failure
}

@test "apply honors legacy settings without setup.toml (base#2853)" {
  _old '[network]' 'ipc = private' '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in 777m compose.yaml
}

@test "set --local honors legacy settings without setup.toml (base#2853)" {
  _old '[network]' 'ipc = private' '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok set --local network.ipc shareable
  _ok apply
  _assert_in 777m compose.yaml
  _assert_in "OLD_ONE='one'" .env
  _assert_in IPC_MODE=shareable .env.generated
}

@test "add --local honors legacy settings without setup.toml (base#2853)" {
  _old '[network]' 'ipc = private' '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok add --local environment.env NEW_TWO=two
  _ok apply
  _assert_in 777m compose.yaml
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
}

_missing_workspace() {
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${TEMP_DIR}/missing" >> "${TEMP_DIR}/setup.toml"
  cp "${TEMP_DIR}/setup.toml" "${BATS_TEST_TMPDIR}/team"
  _ok "$@"
  refute_output --partial "Could not convert"
  if [[ "$1" != apply ]]; then
    run cmp "${TEMP_DIR}/setup.toml" "${BATS_TEST_TMPDIR}/team"
    assert_success
    _ok apply
  fi
  _assert_one_notice "Replaced it in" setup.toml
  _assert_in '${WS_PATH}' setup.toml
}

@test "apply handles a missing team workspace during local conversion (base#2853)" {
  _missing_workspace apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in 777m compose.yaml
}

@test "set --local handles a missing team workspace during local conversion (base#2853)" {
  _missing_workspace set --local network.ipc shareable
  _assert_in "OLD_ONE='one'" .env
  _assert_in IPC_MODE=shareable .env.generated
}

@test "add --local handles a missing team workspace during local conversion (base#2853)" {
  _missing_workspace add --local environment.env NEW_TWO=two
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
}

@test "remove --local handles a missing team workspace during local conversion (base#2853)" {
  _missing_workspace remove --local resources.shm_size
  _assert_in "OLD_ONE='one'" .env
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

_fail_retirement() {
  local _failure="$1"
  shift
  _team
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  cp() {
    if [[ "${_failure:-}" == backup && "${!#}" == "${TEMP_DIR}/${_OLD}.bak" ]]; then
      touch "${BATS_TEST_TMPDIR}/denied"
      return 1
    fi
    command cp "$@"
  }
  rm() {
    if [[ "${_failure:-}" == removal && "${!#}" == "${TEMP_DIR}/${_OLD}" ]]; then
      touch "${BATS_TEST_TMPDIR}/denied"
      return 1
    fi
    command rm "$@"
  }
  _ok "$@"
  assert [ -f "${BATS_TEST_TMPDIR}/denied" ]
  assert_output --partial "${_OLD}"
  if [[ "${_failure:-}" == backup ]]; then
    [[ "${output}" =~ [Bb]ack ]]
  else
    [[ "${output}" =~ [Rr]emov|[Mm]ove|[Dd]elet ]]
  fi
  _assert_kept "${_OLD}"
  assert [ -f "${TEMP_DIR}/${_NEW}" ]
  if [[ "$1" != apply ]]; then _ok apply; fi
}

@test "apply completes despite failed legacy backup (base#2853)" {
  _fail_retirement backup apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in 777m compose.yaml
}

@test "apply completes despite failed legacy removal (base#2853)" {
  _fail_retirement removal apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in 777m compose.yaml
}

@test "set --local completes despite failed legacy backup (base#2853)" {
  _fail_retirement backup set --local network.ipc shareable
  _assert_in "OLD_ONE='one'" .env
  _assert_in IPC_MODE=shareable .env.generated
}

@test "set --local completes despite failed legacy removal (base#2853)" {
  _fail_retirement removal set --local network.ipc shareable
  _assert_in "OLD_ONE='one'" .env
  _assert_in IPC_MODE=shareable .env.generated
}

@test "add --local completes despite failed legacy backup (base#2853)" {
  _fail_retirement backup add --local environment.env NEW_TWO=two
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
}

@test "add --local completes despite failed legacy removal (base#2853)" {
  _fail_retirement removal add --local environment.env NEW_TWO=two
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
}

@test "remove --local completes despite failed legacy backup (base#2853)" {
  _fail_retirement backup remove --local resources.shm_size
  _assert_in "OLD_ONE='one'" .env
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "remove --local completes despite failed legacy removal (base#2853)" {
  _fail_retirement removal remove --local resources.shm_size
  _assert_in "OLD_ONE='one'" .env
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "set --local completes the edit despite invalid team settings (base#2853)" {
  _team_error
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok set --local network.ipc shareable
  refute_output --partial "Could not convert"
  _team
  _ok apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in IPC_MODE=shareable .env.generated
}

@test "add --local completes the edit despite invalid team settings (base#2853)" {
  _team_error
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok add --local environment.env NEW_TWO=two
  refute_output --partial "Could not convert"
  _team
  _ok apply
  _assert_in "OLD_ONE='one'" .env
  _assert_in "NEW_TWO='two'" .env
}

@test "remove --local completes the edit despite invalid team settings (base#2853)" {
  _team_error
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok remove --local resources.shm_size
  refute_output --partial "Could not convert"
  _team
  _ok apply
  _assert_in "OLD_ONE='one'" .env
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

_cookie_count() {
  local _expected="$1"
  shift
  _old_shm
  export DISPLAY=localhost:10.0 SSH_CONNECTION=forwarded SETUP_GUI=force
  xauth() {
    if [[ " $* " == *" nlist "* ]]; then
      echo read >> "${BATS_TEST_TMPDIR}/cookies"
      echo 000001
    else
      cat
    fi
  }
  : > "${BATS_TEST_TMPDIR}/cookies"
  _ok apply "$@"
  _assert_in 777m compose.yaml
  assert_equal "$(wc -l < "${BATS_TEST_TMPDIR}/cookies")" "${_expected}"
}

@test "apply respects --gui off during conversion without extra X11 writes (base#2853)" {
  _cookie_count 0 --gui off
}

@test "apply respects --gui force --no-x11-cookie during conversion without extra X11 writes (base#2853)" {
  _cookie_count 0 --gui force --no-x11-cookie
}

@test "apply respects SETUP_GUI during conversion without extra X11 writes (base#2853)" {
  _cookie_count 1
}

_interrupt_conversion() {
  export TEMP_DIR BATS_TEST_TMPDIR
  local _signal="$1"
  export _signal
  shift
  (( $# )) || set -- apply
  _old_shm
  cp "${TEMP_DIR}/setup.toml" "${BATS_TEST_TMPDIR}/team"
  mv() {
    if [[ "${!#}" == */setup.local.toml && "${!#}" != "${TEMP_DIR}/setup.local.toml" ]]; then
      dirname "${!#}" > "${BATS_TEST_TMPDIR}/stage"
      kill -s "${_signal}" "${BASHPID}"
    fi
    command mv "$@"
  }
  export -f mv
  run env --default-signal=INT bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    toml_bridge_parse() {
      local _file="$1"
      shift
      /usr/local/bin/toml-bridge "$@" < "${_file}"
    }
    main "$@"
  ' _ "$@" --base-path "${TEMP_DIR}"
  assert [ -s "${BATS_TEST_TMPDIR}/stage" ]
  assert_failure
  assert [ ! -e "$(cat "${BATS_TEST_TMPDIR}/stage")" ]
  assert [ ! -e "${TEMP_DIR}/compose.yaml" ]
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _assert_untouched
  run cmp "${TEMP_DIR}/setup.toml" "${BATS_TEST_TMPDIR}/team"
  assert_success
}

@test "apply stops cleanly on HUP during conversion (base#2853)" {
  _interrupt_conversion HUP
}

@test "apply stops cleanly on INT during conversion (base#2853)" {
  _interrupt_conversion INT
}

@test "apply stops cleanly on TERM during conversion (base#2853)" {
  _interrupt_conversion TERM
}

@test "apply preserves mode 0644 and stages privately (base#2853)" {
  _old_shm
  chmod 644 "${TEMP_DIR}/${_OLD}"
  mv() {
    if [[ "${!#}" == */setup.local.toml && "${!#}" != "${TEMP_DIR}/${_NEW}" ]]; then
      stat -c %a "$(dirname "${!#}")" > "${BATS_TEST_TMPDIR}/mode"
    fi
    command mv "$@"
  }
  _ok apply
  assert_equal "$(cat "${BATS_TEST_TMPDIR}/mode")" 700
  assert_equal "$(stat -c %a "${TEMP_DIR}/${_NEW}")" 644
}

@test "set preserves mode 0644 and stages privately (base#2853)" {
  _old_shm
  chmod 644 "${TEMP_DIR}/${_OLD}"
  mv() {
    if [[ "${!#}" == */setup.local.toml && "${!#}" != "${TEMP_DIR}/${_NEW}" ]]; then
      stat -c %a "$(dirname "${!#}")" > "${BATS_TEST_TMPDIR}/mode"
    fi
    command mv "$@"
  }
  _ok set --local network.ipc shareable
  assert_equal "$(cat "${BATS_TEST_TMPDIR}/mode")" 700
  assert_equal "$(stat -c %a "${TEMP_DIR}/${_NEW}")" 644
}

@test "apply retains recorded files and explains failed Git tracking lookup (base#2853)" {
  _both
  git -C "${TEMP_DIR}" init -q
  local _record="${TEMP_DIR}/.git/base-converted${_OLD}"
  sha256sum "${TEMP_DIR}/${_OLD}" > "${_record}"
  git() {
    if [[ " $* " == *" ls-files "* ]]; then
      return 128
    fi
    command git "$@"
  }
  _ok apply
  [[ "${output}" =~ [Gg]it|[Tt]rack|ls-files ]]
  _assert_untouched
  run cmp "${BATS_TEST_TMPDIR}/new" "${TEMP_DIR}/${_NEW}"
  assert_success
  assert [ -s "${_record}" ]
  _assert_in 555m compose.yaml
}

@test "apply converts empty and comment-only files without losing the original (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in empty comment; do
    TEMP_DIR="${_root}/${_kind}"
    _team
    if [[ "${_kind}" == empty ]]; then
      : > "${TEMP_DIR}/${_OLD}"
      : > "${BATS_TEST_TMPDIR}/old"
    else
      _old '# comment'
    fi
    _ok apply
    assert [ -f "${TEMP_DIR}/${_NEW}" ]
    _assert_retired_to "${_OLD}.bak"
  done
  TEMP_DIR="${_root}"
}

@test "apply keeps CRLF values, special characters, stage overrides and the last scalar (base#2853)" {
  _team
  printf '%s\r\n' '[resources]' 'shm_size = 555m' 'shm_size = 777m' \
    '[environment]' 'env_1 = MY_TOKEN=secret-value "a" \b #c=d' \
    '[stage:headless]' 'deploy.gpu_runtime = runc' \
    | tee "${BATS_TEST_TMPDIR}/old" > "${TEMP_DIR}/${_OLD}"
  _ok apply
  _assert_no_values
  refute_output --regexp 'setup[.]local[.]toml[.][[:alnum:]]{8}'
  _assert_in 777m compose.yaml
  _assert_in 'stage:headless' "${_NEW}"
  _assert_in 'secret-value "a" \b #c=d' .env
  _assert_retired_to "${_OLD}.bak"
  run grep -F 'setup.local.toml.' "${TEMP_DIR}/compose.yaml" "${TEMP_DIR}/.env.generated"
  assert_failure 1
}

@test "apply preserves both entries of a sparse numbered list (base#2853)" {
  _team
  _old '[build]' 'arg_1 = ONE=one' 'arg_3 = THREE=secret-value'
  _ok apply
  refute_output --partial secret-value
  _assert_in ONE "${_NEW}"
  _assert_in THREE "${_NEW}"
  _assert_in secret-value "${_NEW}"
  _assert_retired_to "${_OLD}.bak"
}

@test "apply handles a line outside any section as in init (base#2853)" {
  _team
  _old 'ignored = secret-value' '[resources]' 'shm_size = 777m'
  _ok apply
  _assert_no_values
  _assert_in 777m compose.yaml
  _assert_retired_to "${_OLD}.bak"
}

@test "apply rejects duplicate environment indices without dropping either entry (base#2853)" {
  _team
  _old '[environment]' 'env_1 = ONE=one' 'env_1 = TWO=secret-value'
  _ok apply
  assert_output --partial environment.env_1
  refute_output --partial secret-value
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _assert_untouched
}

@test "apply leaves legacy links, directories and unreadable files alone (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in link dangling directory unreadable; do
    TEMP_DIR="${_root}/${_kind}"
    _team
    local _path="${TEMP_DIR}/${_OLD}"
    case "${_kind}" in
      link|dangling)
        if [[ "${_kind}" == link ]]; then
          printf '[resources]\nshm_size = 777m\n' > "${TEMP_DIR}/target"
        fi
        ln -s target "${_path}" ;;
      directory) mkdir "${_path}" ;;
      unreadable)
        _old_shm
        chmod 000 "${_path}"
        sha256sum() {
          if [[ /proc/self/fd/0 -ef "${_path}" ]]; then return 1; fi
          command sha256sum "$@"
        } ;;
    esac
    _ok apply
    assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
    case "${_kind}" in
      link|dangling) assert_equal "$(readlink "${_path}")" target ;;
      directory) assert [ -d "${_path}" ] ;;
      unreadable)
        chmod 600 "${_path}"
        _assert_untouched ;;
    esac
  done
  TEMP_DIR="${_root}"
}

@test "apply leaves a directory or dangling link at the new path unchanged (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in directory dangling; do
    TEMP_DIR="${_root}/${_kind}"
    _team
    local _path="${TEMP_DIR}/${_NEW}"
    if [[ "${_kind}" == directory ]]; then
      mkdir "${_path}"
    else
      ln -s absent "${_path}"
    fi
    run main apply --base-path "${TEMP_DIR}"
    local _expected="${status}"
    _old_shm
    run main apply --base-path "${TEMP_DIR}"
    assert_equal "${status}" "${_expected}"
    _assert_untouched
    if [[ "${_kind}" == directory ]]; then
      assert [ -d "${_path}" ]
    else
      assert_equal "$(readlink "${_path}")" absent
      assert [ ! -e "${TEMP_DIR}/absent" ]
    fi
  done
  TEMP_DIR="${_root}"
}

@test "apply recognizes tracked settings under a linked worktree with spaces (base#2853)" {
  local _root="${TEMP_DIR}"
  git -C "${_root}" init -q
  git -C "${_root}" config user.name t
  git -C "${_root}" config user.email t@t
  git -C "${_root}" commit -qm start --allow-empty
  git -C "${_root}" worktree add -q --detach "${_root}/linked tree"
  TEMP_DIR="${_root}/linked tree/sub dir"
  _old_shm
  git -C "${TEMP_DIR}" add -f "${_OLD}"
  _ok apply
  _assert_untouched
  _assert_in 777m compose.yaml
  TEMP_DIR="${_root}"
}

@test "apply keeps legacy settings when git is unavailable inside a repo (base#2853)" {
  _old_shm
  git -C "${TEMP_DIR}" init -q
  git() {
    return 127
  }
  _ok apply
  [[ "${output}" =~ [Gg]it|[Tt]rack ]]
  _assert_untouched
  _assert_in 777m compose.yaml
}

_assert_settled() {
  _ok check-drift
  _assert_one_notice "${_OLD}" "${_NEW}" "$@"
}

@test "check-drift stays quiet after apply rejected an unusable build argument (base#2853)" {
  _team
  _old '[build]' 'arg_1 = TZ=Asia/Taipei"'
  _ok apply
  _assert_settled build.arg_1
  _old '[build]' 'arg_1 = TZ=Asia/Tokyo"'
  run main check-drift --base-path "${TEMP_DIR}"
  assert_failure 1
  _ok apply
  _assert_settled build.arg_1
  _old '[build]' 'arg_1 = TZ=Asia/Tokyo'
  _ok apply
  _assert_in TZ=Asia/Tokyo .env.generated
  _assert_retired_to "${_OLD}.bak"
}

@test "check-drift stays quiet after apply skipped a linked or unreadable .setup.conf.local (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in link unreadable; do
    TEMP_DIR="${_root}/${_kind}"
    _old_shm
    if [[ "${_kind}" == link ]]; then
      mv "${TEMP_DIR}/${_OLD}" "${TEMP_DIR}/target"
      ln -s target "${TEMP_DIR}/${_OLD}"
    else
      chmod 000 "${TEMP_DIR}/${_OLD}"
      sha256sum() {
        if [[ /proc/self/fd/0 -ef "${TEMP_DIR}/${_OLD}" ]]; then return 1; fi
        command sha256sum "$@"
      }
    fi
    _ok apply
    _assert_settled
    unset -f sha256sum
  done
  TEMP_DIR="${_root}"
}

@test "check-drift ignores .setup.conf.local when a directory or dangling link holds the new path (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in directory dangling; do
    TEMP_DIR="${_root}/${_kind}"
    _team
    _ok apply
    if [[ "${_kind}" == directory ]]; then
      mkdir "${TEMP_DIR}/${_NEW}"
    else
      ln -s absent "${TEMP_DIR}/${_NEW}"
    fi
    _ok check-drift
    _old '[resources]' 'shm_size = 777m'
    _ok check-drift
    _assert_untouched
  done
  TEMP_DIR="${_root}"
}

_recorded_without_git() {
  _both
  git -C "${TEMP_DIR}" init -q
  local _record="${TEMP_DIR}/.git/base-converted${_OLD}"
  sha256sum "${TEMP_DIR}/${_OLD}" > "${_record}"
  git() {
    return 128
  }
  _ok "$@"
  if [[ "$1" == apply ]]; then
    [[ "${output}" =~ [Gg]it|[Tt]rack ]]
  fi
  _assert_untouched
  assert [ -s "${_record}" ]
}

@test "apply explains an unavailable Git next to a recorded .setup.conf.local (base#2853)" {
  _recorded_without_git apply
  _assert_kept "${_OLD}"
  _assert_in 555m compose.yaml
}

@test "set --local still edits when Git is unavailable next to a recorded .setup.conf.local (base#2853)" {
  _recorded_without_git set --local network.ipc shareable
  _assert_in shareable "${_NEW}"
  _assert_in 555m "${_NEW}"
}

@test "set --local stops cleanly on HUP during conversion (base#2853)" {
  _interrupt_conversion HUP set --local network.ipc shareable
}

@test "set --local stops cleanly on INT during conversion (base#2853)" {
  _interrupt_conversion INT set --local network.ipc shareable
}

@test "set --local stops cleanly on TERM during conversion (base#2853)" {
  _interrupt_conversion TERM set --local network.ipc shareable
}

_interrupt_before_commit() {
  export TEMP_DIR BATS_TEST_TMPDIR
  export _signal="$1"
  _old_shm
  mv() {
    if [[ "${!#}" == */setup.local.toml && "${!#}" != "${TEMP_DIR}/setup.local.toml" ]]; then
      dirname "$(dirname "${!#}")" > "${BATS_TEST_TMPDIR}/work"
    fi
    command mv "$@"
  }
  flock() {
    if compgen -G "${TEMP_DIR}/.setup-apply.*/compose.yaml" > /dev/null; then
      touch "${BATS_TEST_TMPDIR}/sent"
      kill -s "${_signal}" "$$"
      kill -s "${_signal}" "${BASHPID}"
    fi
    command flock "$@"
  }
  export -f mv flock
  run env --default-signal=INT bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    toml_bridge_parse() {
      local _file="$1"
      shift
      /usr/local/bin/toml-bridge "$@" < "${_file}"
    }
    main "$@"
  ' _ apply --base-path "${TEMP_DIR}"
  assert_failure
  assert [ -f "${BATS_TEST_TMPDIR}/sent" ]
  run bash -c 'compgen -G "$1/setup.local.toml*" || compgen -G "$2/.setup-apply.*"' _ \
    "$(cat "${BATS_TEST_TMPDIR}/work")" "${TEMP_DIR}"
  assert_failure
  assert [ ! -e "${TEMP_DIR}/compose.yaml" ]
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _assert_untouched
}

@test "apply removes its private copies on HUP before the files are replaced (base#2853)" {
  _interrupt_before_commit HUP
}

@test "apply removes its private copies on INT before the files are replaced (base#2853)" {
  _interrupt_before_commit INT
}

@test "apply removes its private copies on TERM before the files are replaced (base#2853)" {
  _interrupt_before_commit TERM
}

_assert_mode_kept() {
  local _root="${TEMP_DIR}" _mode
  umask 022
  for _mode in 640 664; do
    TEMP_DIR="${_root}/${_mode}"
    _old_shm
    chmod "${_mode}" "${TEMP_DIR}/${_OLD}"
    _ok "$@"
    _assert_in 777m "${_NEW}"
    assert_equal "$(stat -c %a "${TEMP_DIR}/${_NEW}")" "${_mode}"
  done
  TEMP_DIR="${_root}"
}

@test "apply preserves group modes 0640 and 0664 (base#2853)" {
  _assert_mode_kept apply
}

@test "set --local preserves group modes 0640 and 0664 (base#2853)" {
  _assert_mode_kept set --local network.ipc shareable
}

@test "set --local preserves group modes 0640 and 0664 without hard links (base#2853)" {
  ln() {
    return 1
  }
  _assert_mode_kept set --local network.ipc shareable
}

@test "apply names setup.local.toml, not a temporary file, for a missing personal mount (base#2853)" {
  _team
  _old '[volumes]' "mount_1 = ${TEMP_DIR}/missing:/home/\${USER_NAME}/work"
  _ok apply
  assert_output --partial "was not found on this machine"
  run grep -E '/[^[:space:]]*setup[.]local[.]toml' <<< "${output//"${TEMP_DIR}/"/}"
  assert_failure 1
  _assert_retired_to "${_OLD}.bak"
}

_team_unreadable() {
  _old '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  printf '%s\n' "$1" > "${TEMP_DIR}/setup.toml"
  shift
  _ok "$@"
  refute_output --partial "Could not convert"
  _team
  _ok apply
  _assert_in "OLD_ONE='one'" .env
}

@test "set --local completes the edit next to an unknown team table (base#2853)" {
  _team_unreadable '[legacy]' set --local network.ipc shareable
  _assert_in IPC_MODE=shareable .env.generated
}

@test "add --local completes the edit next to an unknown team table (base#2853)" {
  _team_unreadable '[legacy]' add --local environment.env NEW_TWO=two
  _assert_in "NEW_TWO='two'" .env
}

@test "remove --local completes the edit next to an unknown team table (base#2853)" {
  _team_unreadable '[legacy]' remove --local resources.shm_size
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "set --local completes the edit next to a setup.toml with a syntax error (base#2853)" {
  _team_unreadable '[network' set --local network.ipc shareable
  _assert_in IPC_MODE=shareable .env.generated
}

@test "remove --local completes the edit next to a setup.toml with a syntax error (base#2853)" {
  _team_unreadable '[network' remove --local resources.shm_size
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "set --local keeps an unusable .setup.conf.local when setup.toml is invalid too (base#2853)" {
  _team_error
  _old '[build]' 'arg_1 = TZ=Asia/Taipei"'
  _ok set --local resources.shm_size 888m
  _assert_untouched
  _team
  _ok apply
  _assert_in 888m compose.yaml
  _assert_untouched
}

@test "remove --local honors legacy settings without setup.toml (base#2853)" {
  _old '[network]' 'ipc = private' '[resources]' 'shm_size = 777m' '[environment]' 'env_1 = OLD_ONE=one'
  _ok remove --local resources.shm_size
  _ok apply
  _assert_in "OLD_ONE='one'" .env
  run grep -F 777m "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "set --local leaves legacy links, directories and unreadable files alone (base#2853)" {
  local _root="${TEMP_DIR}" _kind
  for _kind in link dangling directory unreadable; do
    TEMP_DIR="${_root}/${_kind}"
    _old_shm
    local _path="${TEMP_DIR}/${_OLD}"
    case "${_kind}" in
      link)
        mv "${_path}" "${TEMP_DIR}/target"
        ln -s target "${_path}" ;;
      dangling)
        rm "${_path}"
        ln -s absent "${_path}" ;;
      directory)
        rm "${_path}"
        mkdir "${_path}" ;;
      unreadable)
        chmod 000 "${_path}"
        sha256sum() {
          if [[ /proc/self/fd/0 -ef "${_path}" ]]; then return 1; fi
          command sha256sum "$@"
        } ;;
    esac
    _ok set --local resources.shm_size 888m
    _ok apply
    _assert_in 888m compose.yaml
    case "${_kind}" in
      link)
        assert_equal "$(readlink "${_path}")" target
        _assert_kept target ;;
      dangling) assert_equal "$(readlink "${_path}")" absent ;;
      directory) assert [ -d "${_path}" ] ;;
      unreadable)
        chmod 600 "${_path}"
        _assert_untouched ;;
    esac
  done
  TEMP_DIR="${_root}"
}

@test "neither --output nor an upgrade counts .setup.conf.local as handled (base#2853)" {
  _old_unconvertible
  _ok apply --output "${BATS_TEST_TMPDIR}/out"
  _BASE_INIT_APPLY=1 _ok apply
  run main check-drift --base-path "${TEMP_DIR}"
  assert_failure 1
  _assert_no_values
  _assert_untouched
}

@test "apply keeps base local settings and backups out of git status (base#2853)" {
  _old_shm
  cp /source/.gitignore "${TEMP_DIR}/.gitignore"
  git -C "${TEMP_DIR}" init -q
  echo older > "${TEMP_DIR}/${_OLD}.bak"
  _ok apply
  _assert_retired_to "${_OLD}.bak.1"
  assert [ -s "${TEMP_DIR}/${_NEW}" ]
  run git -C "${TEMP_DIR}" status --porcelain -- "${_NEW}" "${_OLD}.bak" "${_OLD}.bak.1"
  assert_success
  assert_output ''
}

@test "set keeps base local settings and backups out of git status (base#2853)" {
  _old_shm
  cp /source/.gitignore "${TEMP_DIR}/.gitignore"
  git -C "${TEMP_DIR}" init -q
  echo older > "${TEMP_DIR}/${_OLD}.bak"
  _ok set --local network.ipc shareable
  _assert_retired_to "${_OLD}.bak.1"
  assert [ -s "${TEMP_DIR}/${_NEW}" ]
  run git -C "${TEMP_DIR}" status --porcelain -- "${_NEW}" "${_OLD}.bak" "${_OLD}.bak.1"
  assert_success
  assert_output ''
}

_interrupt_replacement() {
  export TEMP_DIR BATS_TEST_TMPDIR
  export _signal="$1" _stop_at="${2:-compose.yaml}"
  _old_shm
  echo 'services: {}' | tee "${BATS_TEST_TMPDIR}/compose" > "${TEMP_DIR}/compose.yaml"
  echo 'CUSTOM=original' | tee "${BATS_TEST_TMPDIR}/env" > "${TEMP_DIR}/.env"
  echo 'PREVIOUS=1' | tee "${BATS_TEST_TMPDIR}/previous" > "${TEMP_DIR}/.env.generated"
  mv() {
    command mv "$@" || return 1
    if [[ "${!#}" == "${TEMP_DIR}/${_stop_at}" && ! -e "${BATS_TEST_TMPDIR}/sent" ]]; then
      touch "${BATS_TEST_TMPDIR}/sent"
      kill -s "${_signal}" "$$"
      kill -s "${_signal}" "${BASHPID}"
    fi
  }
  export -f mv
  run env --default-signal=INT bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    toml_bridge_parse() {
      local _file="$1"
      shift
      /usr/local/bin/toml-bridge "$@" < "${_file}"
    }
    main "$@"
  ' _ apply --base-path "${TEMP_DIR}"
  assert_failure
  echo "${_signal} status=${status}"
  assert [ -f "${BATS_TEST_TMPDIR}/sent" ]
  unset -f mv
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  run find "${TEMP_DIR}" -name 'setup.local.toml*'
  assert_output ''
  local _file _copy
  for _file in compose env previous; do
    _copy="$(find "${TEMP_DIR}" -type f -exec cmp -s "${BATS_TEST_TMPDIR}/${_file}" {} \; -print)"
    echo "${_file}=${_copy##*/}"
    assert [ -n "${_copy}" ]
  done
  _ok apply
  _assert_in 777m compose.yaml
}

@test "apply preserves handwritten files on HUP during replacement (base#2853)" {
  _interrupt_replacement HUP
}

@test "apply preserves handwritten files on INT during replacement (base#2853)" {
  _interrupt_replacement INT
}

@test "apply preserves handwritten files on TERM during replacement (base#2853)" {
  _interrupt_replacement TERM
}

_huge_index() {
  _team
  _old '[build]' 'arg_100000000 = HUGE=secret-value'
  run timeout -k 2s 8s bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    toml_bridge_parse() {
      local _file="$1"
      shift
      /usr/local/bin/toml-bridge "$@" < "${_file}"
    }
    main "$@"
  ' _ "$@" --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial 'build.arg_100000000'
  refute_output --partial 'secret-value'
  _assert_untouched
}

@test "apply skips an enormous legacy list index promptly (base#2853)" {
  _huge_index apply
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  assert [ -s "${TEMP_DIR}/compose.yaml" ]
}

@test "set --local skips an enormous legacy list index promptly (base#2853)" {
  _huge_index set --local resources.shm_size 888m
  _assert_in 888m "${_NEW}"
}

@test "apply converts sparse legacy build arguments through index 1000 (base#2853)" {
  _team
  _old '[build]' 'arg_1 = FIRST=one' 'arg_1000 = LAST=thousand'
  _ok apply
  _assert_retired_to "${_OLD}.bak"
  _assert_in FIRST "${_NEW}"
  _assert_in LAST "${_NEW}"
  _assert_in thousand "${_NEW}"
}

@test "apply preserves previous files when interrupted at an earlier replacement (base#2853)" {
  local _root="${TEMP_DIR}" _step
  for _step in .env.generated .env; do
    TEMP_DIR="${_root}/${_step}"
    rm -f "${BATS_TEST_TMPDIR}/sent"
    _interrupt_replacement TERM "${_step}"
  done
  TEMP_DIR="${_root}"
}

_run_separately() {
  export TEMP_DIR BATS_TEST_TMPDIR
  run "${_launcher[@]}" bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    toml_bridge_parse() {
      local _file="$1"
      shift
      /usr/local/bin/toml-bridge "$@" < "${_file}"
    }
    main "$@"
  ' _ "$@" --base-path "${TEMP_DIR}"
}

_interrupt_at() {
  local _root="${TEMP_DIR}" _at="$1"
  local -a _launcher=(env --default-signal=INT) _paths=()
  export _point _signal
  shift
  _stop() {
    touch "${BATS_TEST_TMPDIR}/sent"
    kill -s "${_signal}" "$$"
    kill -s "${_signal}" "${BASHPID}"
  }
  mktemp() {
    local _made
    _made="$(command mktemp "$@")" || return 1
    printf '%s\n' "${_made}" | tee -a "${BATS_TEST_TMPDIR}/made"
    if [[ "${_point}" == generation && "${_made}" == "${TEMP_DIR}"/.setup-apply.* ]]; then
      _stop
    fi
  }
  ln() {
    command ln "$@" || return 1
    if [[ "${_point}" == publish && "${!#}" == "${TEMP_DIR}/setup.local.toml" ]]; then
      _stop
    fi
  }
  cp() {
    command cp "$@" || return 1
    if [[ "${_point}" == backup && "${!#}" == "${TEMP_DIR}/.setup.conf.local.bak" ]]; then
      _stop
    fi
  }
  export -f _stop mktemp ln cp
  for _signal in HUP INT TERM; do
    TEMP_DIR="${_root}/${_signal}"
    rm -f "${BATS_TEST_TMPDIR}/sent" "${BATS_TEST_TMPDIR}/made"
    _old_shm
    _point="${_at}"
    _run_separately "$@"
    _point=""
    echo "${_signal} status=${status}"
    assert_failure
    assert [ -f "${BATS_TEST_TMPDIR}/sent" ]
    _assert_kept "${_OLD}"
    mapfile -t _paths < "${BATS_TEST_TMPDIR}/made"
    run grep -rlsF 777m -- "${_paths[@]}"
    assert_output ''
    _ok apply
    _assert_in 777m compose.yaml
  done
  unset -f _stop mktemp ln cp
  TEMP_DIR="${_root}"
}

@test "apply removes its private copies when interrupted while generating files (base#2853)" {
  _interrupt_at generation apply
}

@test "apply removes its private copies when interrupted after creating setup.local.toml (base#2853)" {
  _interrupt_at publish apply
}

@test "apply removes its private copies when interrupted while backing up the original (base#2853)" {
  _interrupt_at backup apply
}

_unusable_index() {
  local _section="$1" _entry="$2"
  local -a _launcher=(timeout -k 2s 8s)
  shift 2
  _team
  _old "[${_section}]" "${_entry}"
  _run_separately "$@"
  assert_success
  assert_output --partial "${_section}.${_entry%% *}"
  refute_output --partial secret-value
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
}

@test "apply skips an enormous mount index promptly (base#2853)" {
  _unusable_index volumes 'mount_100000000 = /secret-value:/data' apply
}

@test "set --local removes its private copies when interrupted after creating setup.local.toml (base#2853)" {
  _interrupt_at publish set --local network.ipc shareable
}

@test "set --local removes its private copies when interrupted while backing up the original (base#2853)" {
  _interrupt_at backup set --local network.ipc shareable
}

@test "apply --output names an enormous legacy list index promptly (base#2853)" {
  _unusable_index build 'arg_100000000 = HUGE=secret-value' apply --output "${BATS_TEST_TMPDIR}/out"
}

@test "apply skips padded and overflowing legacy list indices (base#2853)" {
  local _root="${TEMP_DIR}" _index
  for _index in 08 99999999999999999999; do
    TEMP_DIR="${_root}/${_index}"
    _unusable_index build "arg_${_index} = HUGE=secret-value" apply
  done
  TEMP_DIR="${_root}"
}

@test "remove --local converts the old settings and returns 1 for a missing key (base#2853)" {
  _old_shm
  run main remove --local network.ipc --base-path "${TEMP_DIR}"
  assert_failure 1
  _assert_in 'shm_size = "777m"' "${_NEW}"
  _assert_retired_to "${_OLD}.bak"
  _ok apply
  _assert_in 777m compose.yaml
}

@test "apply clears temporary personal settings when .env.generated is invalid (base#2853)" {
  local -a _launcher=(env SHELLOPTS=errexit:nounset:pipefail) _paths=()
  local _path
  _team
  _old '[environment]' 'env_1 = HANDOVER_MARKER=private2853'
  echo INVALID > "${TEMP_DIR}/.env.generated"
  mktemp() {
    local _made
    _made="$(command mktemp "$@")" || return 1
    printf '%s\n' "${_made}" | tee -a "${BATS_TEST_TMPDIR}/made"
  }
  export -f mktemp
  _run_separately apply
  unset -f mktemp
  assert_failure 1
  assert_output --partial '.env.generated:1: expected KEY=VALUE'
  _assert_untouched
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  mapfile -t _paths < "${BATS_TEST_TMPDIR}/made"
  assert [ "${#_paths[@]}" -gt 0 ]
  for _path in "${_paths[@]}"; do
    [[ -e "${_path}" ]] || continue
    run grep -rlF private2853 "${_path}"
    assert_failure 1
  done
}

@test "apply --output with --local-conf ignores conversion flags in .env.generated (base#2853)" {
  local _out="${BATS_TEST_TMPDIR}/out" _mine="${BATS_TEST_TMPDIR}/mine.toml"
  _old_shm
  mkdir -p "${_out}"
  echo '_pending_ini=1' > "${_out}/.env.generated"
  printf '[resources]\nshm_size = "555m"\n' > "${_mine}"
  _ok apply --output "${_out}" --local-conf "${_mine}"
  assert [ ! -e "${TEMP_DIR}/${_NEW}" ]
  _assert_untouched
  run grep -F 555m "${_out}/compose.yaml"
  assert_success
}
