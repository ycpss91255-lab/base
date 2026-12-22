#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  load "${BATS_TEST_DIRNAME}/s43_arg_user_helper"
}

@test "s43 arg_user golden: long_split3" {
  run _check_case long_split3
  assert_success
}

@test "s43 arg_user golden: long_linepair" {
  run _check_case long_linepair
  assert_success
}

@test "s43 arg_user golden: long_split45" {
  run _check_case long_split45
  assert_success
}

@test "s43 arg_user golden: long_split3 events golden equals the issue's literal events" {
  local _port='manual port: in sys declare ARG USER_NAME / USER_GROUP / USER_UID / USER_GID and create the user from them (dist/dockerfile/Dockerfile:214, :298), then in each later stage alias ARG USER="${USER_NAME}" (dist/dockerfile/Dockerfile:329)'
  local _root='ARG USER defaults to USER_NAME (an earlier upgrade'"'"'s rewrite) or could not be read -- if sys never declares USER_NAME and creates the user from it, the image may run as root; '
  run cat "${GOLDEN}/s43_arg_user_long_split3.events"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:2: '"${_root}${_port}"' (base#1322)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:7: '"${_root}${_port}"' (base#1322)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten\tmatched=1\tavailable=1\tnames=arg_user\trewritten=0')"
}

@test "s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in long_split3 long_linepair long_split45; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

@test "s43 arg_user golden: every case has one fixture and exactly its three goldens" {
  run _check_partition long_split3 long_linepair long_split45
  assert_success
}
