#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_remove_arg() {
  local conf="${TEMP_DIR}/setup.toml"
  local first='[[build.args]]
key = "A"
value = "1"'
  local second='[[build.args]]
key = "B"
value = "2"'
  local notes=$'# note right after A\n\n# my notes about B, do not delete'
  local network=$'# my notes about the network\n[network]\nmode = "host"'
  printf '%s\n%s\n%s\n\n%s\n' "${first}" "${notes}" "${second}" "${network}" > "${conf}"

  run main remove build.arg "$1" --base-path "${TEMP_DIR}"
  assert_success
  if [[ "$1" == A=1 ]]; then
    first=''
  else
    second=''
  fi
  run grep -v '^$' "${conf}"
  assert_success
  assert_output "$(printf '%s\n' "${first}" "${notes}" "${second}" "${network}" | grep -v '^$')"
}

@test "remove build.arg A keeps notes before B (#2968)" {
  _remove_arg A=1
}

@test "remove build.arg B keeps notes before network (#2968)" {
  _remove_arg B=2
}

@test "remove volumes.mount keeps the environment notes in place (#2968)" {
  local conf="${TEMP_DIR}/setup.toml"
  local remaining=$'# environment settings\n[environment]\nenv_1 = "A=1"\n# keep B\nenv_2 = "B=2"'
  local kept=$'[[volumes]]\nsource = "/b"\ntarget = "/b"'
  printf '%s\n' "${kept}" '[[volumes]]' 'source = "/a"' 'target = "/a"' "${remaining}" > "${conf}"
  run main remove environment.env B=2 --base-path "${TEMP_DIR}"
  assert_success
  run main remove volumes.mount /a:/a --base-path "${TEMP_DIR}"
  assert_success
  run grep -v '^$' "${conf}"
  assert_success
  assert_output "${kept}"$'\n'"${remaining%$'\n'*}"
}

@test "_write_setup_conf keeps trailing notes at EOF after removing the last entry (#2968)" {
  local conf="${TEMP_DIR}/setup.toml"
  local -a keys=() values=()
  printf '%s\n' '[[build.args]]' 'key = "A"' 'value = "1"' \
    '[[build.args]]' 'key = "B"' 'value = "2"' '# end of arguments' > "${conf}"
  _write_setup_conf "${conf}" "${conf}" keys values build.arg_2
  run toml_bridge_parse "${conf}" --kv
  assert_success
  assert_line $'build\targ_1\tA=1'
  refute_output --partial 'B=2'
  run grep -v '^$' "${conf}"
  assert_success
  assert_output $'[[build.args]]\nkey = "A"\nvalue = "1"\n# end of arguments'
}
