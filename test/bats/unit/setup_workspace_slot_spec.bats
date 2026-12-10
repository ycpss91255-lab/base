#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_WORKSPACE='${WS_PATH}:/home/${USER_NAME}/work'

_repo() {
  REPO="${TEMP_DIR}/repo"
  DATA="${TEMP_DIR}/data"
  mkdir -p "${REPO}/reldata" "${DATA}"
  printf 'x\n' > "${TEMP_DIR}/one.conf"
  REPO_REAL="$(cd "${REPO}" && pwd -P)"
}

_write_mounts() {
  local _file="$1" _m _rest
  shift
  : > "${_file}"
  for _m in "$@"; do
    _rest="${_m#*:}"
    if [[ -z "${_m}" ]]; then
      printf '[[volumes]]\nsource = ""\ntarget = ""\n\n' >> "${_file}"
    else
      printf '[[volumes]]\nsource = "%s"\ntarget = "%s"\n\n' \
        "${_m%%:*}" "${_rest}" >> "${_file}"
    fi
  done
}

_setup() {
  run main "$@" --base-path "${REPO}"
  assert_success
}

_apply() {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${REPO}' 2>&1
  "
}

_assert_ws() {
  run grep '^WS_PATH=' "${REPO}/.env.generated"
  assert_success
  assert_output "WS_PATH=$1"
}

_assert_mount() {
  run toml_bridge_parse "${REPO}/setup.toml" --kv
  assert_success
  assert_line "volumes	mount_$1	$2"
}

_assert_in_compose() {
  run grep -F -- "- $1" "${REPO}/compose.yaml"
  assert_success
}

_assert_no_workspace_in_compose() {
  run grep -F -- ':/home/${USER_NAME}/work' "${REPO}/compose.yaml"
  assert_failure
}

_assert_added_mount_survives() {
  local _mount="$1"
  _repo
  _write_mounts "${REPO}/setup.toml" "${_WORKSPACE}"
  _setup set volumes.mount_1 ''
  _setup add volumes.mount "${_mount}"
  cp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _apply
  assert_success
  cmp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _assert_mount 1 ''
  _assert_mount 2 "${_mount}"
  _assert_in_compose "${_mount}"
  _assert_no_workspace_in_compose
  _assert_ws "${REPO_REAL}"
}

_assert_first_mount_kept() {
  local _mount="$1" _ws="$2"
  _write_mounts "${REPO}/setup.toml" "${_mount}" "/dev:/dev"
  cp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _apply
  assert_success
  APPLY_OUTPUT="${output}"
  cmp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _assert_in_compose "${_mount}"
  _assert_ws "${_ws}"
}

@test "add volumes.mount after clearing the workspace: an existing directory keeps WS_PATH (#2929)" {
  _assert_added_mount_survives "${TEMP_DIR}/data:/data"
}

@test "add volumes.mount after clearing the workspace: a missing directory survives apply (#2929)" {
  _assert_added_mount_survives "${TEMP_DIR}/absent:/data"
}

@test "add volumes.mount after clearing the workspace: a file survives apply (#2929)" {
  _assert_added_mount_survives "${TEMP_DIR}/one.conf:/etc/one.conf"
}

@test "add volumes.mount after clearing the workspace: a named volume survives apply (#2929)" {
  _assert_added_mount_survives 'myvol:/data'
}

@test "add volumes.mount after clearing the workspace: a relative directory survives apply (#2929)" {
  _assert_added_mount_survives './reldata:/data'
}

@test "add volumes.mount after clearing the workspace: a \${HOME} source survives apply (#2929)" {
  _assert_added_mount_survives '${HOME}:/data'
}

@test "add volumes.mount after removing the only mount leaves slot 1 empty (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" "${_WORKSPACE}"
  _setup remove volumes.mount_1
  _setup add volumes.mount "${DATA}:/data"
  _apply
  assert_success
  _assert_mount 1 ''
  _assert_mount 2 "${DATA}:/data"
  _assert_no_workspace_in_compose
  _assert_ws "${REPO_REAL}"
}

@test "add volumes.mount to a setup.toml without [[volumes]] leaves slot 1 empty (#2929)" {
  _repo
  printf '[network]\nmode = "host"\n' > "${REPO}/setup.toml"
  _setup add volumes.mount "${DATA}:/data"
  _apply
  assert_success
  _assert_mount 1 ''
  _assert_mount 2 "${DATA}:/data"
  _assert_ws "${REPO_REAL}"
}

@test "add volumes.mount after clearing slot 1 of two mounts appends as the third (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" "${_WORKSPACE}" "/dev:/dev"
  _setup set volumes.mount_1 ''
  _setup add volumes.mount "${DATA}:/data"
  _assert_mount 1 ''
  _assert_mount 2 '/dev:/dev'
  _assert_mount 3 "${DATA}:/data"
}

@test "add --local after clearing the workspace leaves setup.toml byte-identical (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" ''
  cp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _setup add --local volumes.mount "${TEMP_DIR}/absent:/data"
  _apply
  assert_success
  cmp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _assert_in_compose "${TEMP_DIR}/absent:/data"
  _assert_no_workspace_in_compose
  _assert_ws "${REPO_REAL}"
}

@test "a data mount alone in slot 1 of setup.local.toml leaves setup.toml byte-identical (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" ''
  _write_mounts "${REPO}/setup.local.toml" "${TEMP_DIR}/absent:/data"
  cp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  _apply
  assert_success
  cmp "${REPO}/setup.toml" "${TEMP_DIR}/before"
}

@test "add warns when the source directory is missing and names the whole mount (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" "${_WORKSPACE}"
  run main add volumes.mount "${TEMP_DIR}/absent:/data" --base-path "${REPO}"
  assert_success
  assert_output --partial "[[volumes]] '${TEMP_DIR}/absent:/data'"
  assert_output --partial 'was not found on this machine'
}

@test "add does not warn for a file, named volume, relative or variable source (#2929)" {
  _repo
  _write_mounts "${REPO}/setup.toml" "${_WORKSPACE}"
  local _m
  for _m in "${TEMP_DIR}/one.conf:/c" 'myvol:/d' './absent:/e' '/media/${USER}:/f' "${DATA}:/g"; do
    run main add volumes.mount "${_m}" --base-path "${REPO}"
    assert_success
    refute_output --partial 'was not found on this machine'
  done
}

@test "add still reuses an empty slot of the other lists (#2929)" {
  _repo
  printf '[environment]\nenv_1 = ""\nenv_2 = "KEEP=1"\n' \
    > "${REPO}/setup.toml"
  _setup add environment.env FOO=bar
  run toml_bridge_parse "${REPO}/setup.toml" --kv
  assert_success
  assert_line 'environment	env_1	FOO=bar'
  assert_line 'environment	env_2	KEEP=1'
}

@test "apply keeps a custom container path in slot 1 and still takes WS_PATH from it (#2929)" {
  _repo
  _assert_first_mount_kept "${DATA}:/workspace" "${DATA}"
}

@test "apply keeps a missing source mounted at a custom container path and says what it did (#2929)" {
  _repo
  _assert_first_mount_kept "${TEMP_DIR}/absent:/workspace" "${REPO_REAL}"
  [[ "${APPLY_OUTPUT}" == *"volumes.mount_1 '${TEMP_DIR}/absent:/workspace'"* ]]
  [[ "${APPLY_OUTPUT}" == *"was not found on this machine"* ]]
  [[ "${APPLY_OUTPUT}" == *"WS_PATH is auto-detected as '${REPO_REAL}'"* ]]
  [[ "${APPLY_OUTPUT}" != *"stale"* ]]
}

@test "apply keeps a file, named volume, relative or variable source in slot 1 and prints WS_PATH (#2929)" {
  _repo
  local _m
  for _m in "${TEMP_DIR}/one.conf:/c" 'myvol:/d' './reldata:/e' '${HOME}:/f' \
      '${HOME}:/home/${USER_NAME}/work' 'myvol:/home/${USER_NAME}/work' \
      '/media/${USER}/ws:/home/${USER_NAME}/work' "${TEMP_DIR}/one.conf:/work"; do
    _assert_first_mount_kept "${_m}" "${REPO_REAL}"
    [[ "${APPLY_OUTPUT}" == *"volumes.mount_1 '${_m}'"* ]]
    [[ "${APPLY_OUTPUT}" == *"WS_PATH is auto-detected as '${REPO_REAL}'"* ]]
    [[ "${APPLY_OUTPUT}" != *"was not found on this machine"* ]]
  done
}

@test "apply says nothing about the portable workspace mount or a cleared slot 1 (#2929)" {
  _repo
  local _m
  for _m in "${_WORKSPACE}" ''; do
    _write_mounts "${REPO}/setup.toml" "${_m}"
    _apply
    assert_success
    refute_output --partial 'WS_PATH is auto-detected'
    refute_output --partial 'was not found on this machine'
  done
}

@test "apply rewrites a stale workspace mount, naming the whole mount and the replacement (#2929)" {
  _repo
  local _old="${TEMP_DIR}/other-machine/repo:/home/\${USER_NAME}/work"
  _write_mounts "${REPO}/setup.toml" "${_old}" '/dev:/dev'
  _apply
  assert_success
  assert_output --partial "'${_old}'"
  assert_output --partial "with '${_WORKSPACE}'"
  _assert_mount 1 "${_WORKSPACE}"
  _assert_mount 2 '/dev:/dev'
  _assert_ws "${REPO_REAL}"
}

_assert_personal_stale_mount_changes_no_file() {
  local _first="$1" _old="${TEMP_DIR}/other-machine/ws:/home/\${USER_NAME}/work"
  _write_mounts "${REPO}/setup.toml" "${_first}"
  _write_mounts "${REPO}/setup.local.toml" "${_old}"
  cp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  cp "${REPO}/setup.local.toml" "${TEMP_DIR}/before.local"
  _apply
  assert_success
  assert_output --partial "'${_old}'"
  assert_output --partial "${REPO}/setup.local.toml"
  refute_output --partial 'Replaced it in'
  cmp "${REPO}/setup.toml" "${TEMP_DIR}/before"
  cmp "${REPO}/setup.local.toml" "${TEMP_DIR}/before.local"
  _assert_in_compose "${_old}"
  _assert_ws "${REPO_REAL}"
}

@test "a stale workspace mount in setup.local.toml leaves a custom slot 1 of setup.toml alone (#2962)" {
  _repo
  _assert_personal_stale_mount_changes_no_file "${DATA}:/workspace"
}

@test "a stale workspace mount in setup.local.toml leaves a cleared slot 1 of setup.toml cleared (#2962)" {
  _repo
  _assert_personal_stale_mount_changes_no_file ''
}

@test "a stale workspace mount in both files changes neither file (#2962)" {
  _repo
  _assert_personal_stale_mount_changes_no_file "${TEMP_DIR}/other-machine/ws:/home/\${USER_NAME}/work"
}
