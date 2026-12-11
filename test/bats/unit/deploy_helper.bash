#!/usr/bin/env bash

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/wrapper/setup.sh
}

_write_conf() {
  local _dir="${1}"; shift
  mkdir -p "${_dir}"
  printf '%s\n' "$@" > "${_dir}/setup.toml"
}
