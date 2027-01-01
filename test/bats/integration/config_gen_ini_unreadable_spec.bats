#!/usr/bin/env bats

setup() {
  [[ -f "${CONFIG_GEN_BIN:-}" && -x "${CONFIG_GEN_BIN:-}" ]]
  shared="$(mktemp -d /tmp/ini-unreadable.XXXXXXXX)"
  chmod 755 "${shared}"
  cp "${CONFIG_GEN_BIN}" "${shared}/config-gen"
  chmod 755 "${shared}/config-gen"
  first="${shared}/z.ini"
  second="${shared}/a.ini"
  readable="${shared}/ok.ini"
  printf '[a]\nx = 1\n' > "${readable}"
  chmod 644 "${readable}"
  cp "${readable}" "${first}"
  cp "${readable}" "${second}"
  chmod 000 "${first}" "${second}"
}

teardown() {
  if [[ -n "${shared:-}" ]]; then
    rm -rf -- "${shared}"
  fi
}

check_unreadable() {
  local _rc=0 _cmd
  local -a _args=("${shared}/config-gen" ini "$@")
  if (( $(id -u) == 0 )); then
    printf -v _cmd '%q ' "${_args[@]}"
    _args=(su -s /bin/sh nobody -c "${_cmd}")
  fi
  "${_args[@]}" > "${shared}/out" 2> "${shared}/err" || _rc=$?
  echo "exit ${_rc}, expected 4"
  [[ "${_rc}" == 4 ]]
  [[ ! -s "${shared}/out" ]]
  cmp "${shared}/want" "${shared}/err"
}

expect_frame() {
  printf '%s\0' D error config_gen_input_unreadable "$1" '' '' '' "open $1: permission denied" >> "${shared}/want"
}

@test "ini tokens reports unreadable input" {
  expect_frame "${first}"
  check_unreadable tokens "${first}"
}

@test "ini dump-section reports unreadable input" {
  expect_frame "${first}"
  check_unreadable dump-section "${first}" a
}

@test "ini merge reports unreadable input" {
  expect_frame "${first}"
  check_unreadable merge "${first}"
}

@test "ini merge reports both unreadable layers in order without partial output" {
  expect_frame "${first}"
  expect_frame "${second}"
  check_unreadable merge "${first}" "${readable}" "${second}"
}
