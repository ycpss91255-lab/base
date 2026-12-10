#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_mount_block() {
  printf '[[volumes]]\nsource = "%s"\ntarget = "%s"\n\n' "$1" "$2"
}

_applied_ws_path() {
  run main apply --base-path "$1"
  assert_success
  run sed -n 's/^WS_PATH=//p' "$1/.env.generated"
  assert_success
}

@test "workspace slot: after a refused remove --local of slot 1, apply keeps the workspace (base#1233)" {
  local _repo="${TEMP_DIR}/repo" _ws="${TEMP_DIR}/pinned" _data="${TEMP_DIR}/data"
  mkdir -p "${_repo}" "${_ws}" "${_data}"
  cp /source/dist/setup.toml "${_repo}/setup.toml"
  { _mount_block "${_ws}" /work; _mount_block "${_data}" /data; } \
    > "${_repo}/setup.local.toml"
  run main remove --local volumes.mount_1 --base-path "${_repo}"
  assert_failure
  _applied_ws_path "${_repo}"
  assert_output "${_ws}"
}

@test "workspace slot: after a refused remove by value of slot 1, apply keeps the workspace (base#1233)" {
  local _repo="${TEMP_DIR}/repo" _ws="${TEMP_DIR}/pinned" _data="${TEMP_DIR}/data"
  mkdir -p "${_repo}" "${_ws}" "${_data}"
  { _mount_block "${_ws}" /work; _mount_block "${_data}" /data; } \
    > "${_repo}/setup.toml"
  run main remove volumes.mount "${_ws}:/work" --base-path "${_repo}"
  assert_failure
  _applied_ws_path "${_repo}"
  assert_output "${_ws}"
}

@test "workspace slot: a later mount at the default workspace target does not become the workspace (base#1233)" {
  local _repo="${TEMP_DIR}/repo" _ws="${TEMP_DIR}/pinned" _other="${TEMP_DIR}/other"
  mkdir -p "${_repo}" "${_ws}" "${_other}"
  # shellcheck disable=SC2016
  { _mount_block "${_ws}" /work; _mount_block "${_other}" '/home/${USER_NAME}/work'; } \
    > "${_repo}/setup.toml"
  _applied_ws_path "${_repo}"
  assert_output "${_ws}"
}
