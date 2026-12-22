#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  load "${BATS_TEST_DIRNAME}/s43_arg_user_helper"
}

@test "s43 arg_user edge golden: bom_arg" {
  run _check_case bom_arg
  assert_success
}

@test "s43 arg_user edge golden: bom_escape" {
  run _check_case bom_escape
  assert_success
}

@test "s43 arg_user edge golden: cr_formfeed" {
  run _check_case cr_formfeed
  assert_success
}

@test "s43 arg_user edge golden: unicode_ws" {
  run _check_case unicode_ws
  assert_success
}

@test "s43 arg_user edge golden: onbuild" {
  run _check_case onbuild
  assert_success
}

@test "s43 arg_user edge golden: unclosed_quote" {
  run _check_case unclosed_quote
  assert_success
}

@test "s43 arg_user edge golden: unclosed_expansion" {
  run _check_case unclosed_expansion
  assert_success
}

@test "s43 arg_user edge golden: bom_arg events golden equals the issue's literal events" {
  local _port='manual port: in sys declare ARG USER_NAME / USER_GROUP / USER_UID / USER_GID and create the user from them (dist/dockerfile/Dockerfile:214, :298), then in each later stage alias ARG USER="${USER_NAME}" (dist/dockerfile/Dockerfile:329)'
  run cat "${GOLDEN}/s43_arg_user_bom_arg.events"
  assert_success
  assert_output "$(printf '%s\n%s' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:1: ARG USER has no default and compose passes no USER build arg -- unless a parent stage declares ARG USER (which this stage then inherits), the image does not get the user compose passes; '"${_port}"' (base#1322)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten\tmatched=1\tavailable=1\tnames=arg_user\trewritten=0')"
}

@test "s43 arg_user edge golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in bom_arg bom_escape cr_formfeed unicode_ws onbuild unclosed_quote unclosed_expansion; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

@test "s43 arg_user edge golden: every case has one fixture and exactly its three goldens" {
  run _check_partition bom_arg bom_escape cr_formfeed unicode_ws onbuild unclosed_quote unclosed_expansion
  assert_success
}
