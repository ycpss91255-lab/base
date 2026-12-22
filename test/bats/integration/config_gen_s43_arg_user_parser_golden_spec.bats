#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  load "${BATS_TEST_DIRNAME}/s43_arg_user_helper"
}

@test "s43 arg_user golden: crlf" {
  run _check_case crlf
  assert_success
}

@test "s43 arg_user golden: escaped_quote" {
  run _check_case escaped_quote
  assert_success
}

@test "s43 arg_user golden: join_nospace" {
  run _check_case join_nospace
  assert_success
}

@test "s43 arg_user golden: unknown_directive" {
  run _check_case unknown_directive
  assert_success
}

@test "s43 arg_user golden: crlf events golden equals the issue's literal events" {
  local _port='manual port: in sys declare ARG USER_NAME / USER_GROUP / USER_UID / USER_GID and create the user from them (dist/dockerfile/Dockerfile:214, :298), then in each later stage alias ARG USER="${USER_NAME}" (dist/dockerfile/Dockerfile:329)'
  local _bare _root
  _bare=$'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:@N@: ARG USER has no default and compose passes no USER build arg -- unless a parent stage declares ARG USER (which this stage then inherits), the image does not get the user compose passes; '"${_port}"' (base#1322)'
  _root=$'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:@N@: ARG USER defaults to USER_NAME (an earlier upgrade\'s rewrite) or could not be read -- if sys never declares USER_NAME and creates the user from it, the image may run as root; '"${_port}"' (base#1322)'
  run cat "${GOLDEN}/s43_arg_user_crlf.events"
  assert_success
  assert_output "${_bare/@N@/2}"$'\n'"${_bare/@N@/4}"$'\n'"${_root/@N@/7}"$'\n'$'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten\tmatched=1\tavailable=1\tnames=arg_user\trewritten=0'
}

@test "s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in crlf escaped_quote join_nospace unknown_directive; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

@test "s43 arg_user golden: crlf fixture keeps carriage returns" {
  run grep -c $'\r$' "${CORPUS}/s43_arg_user_crlf.Dockerfile"
  assert_success
  assert_output 7
}

_source_bytes() {
  local _unit="${BATS_TEST_DIRNAME}/../unit/dockerfile_migrate_spec.bats" _body
  _body="$(awk -v t="@test \"$1\" {" '
    $0 == t { on = 1; next }
    on && /_m7_assert_warn_only/ { found = 1; exit }
    on { print }
    END { exit !found }' "${_unit}")" || {
    echo "source test not found: $1" >&2
    return 1
  }
  DF="$2" bash -c "${_body}" || return 1
  [[ -s "$2" ]] || { echo "source test wrote nothing: $1" >&2; return 1; }
}

@test "s43 arg_user golden: every fixture equals the bytes its source unit test writes" {
  local -A _src=(
    [crlf]='migration 7 (arg-user) regression: CRLF line endings (base#1322)'
    [escaped_quote]='migration 7 (arg-user) regression: escaped quote before USER (base#1322)'
    [join_nospace]='migration 7 (arg-user) regression: a continuation joins without a space (base#1322)'
    [unknown_directive]='migration 7 (arg-user) regression: escape directive after an unknown directive (base#1322)'
  )
  local _c _bad=0
  for _c in crlf escaped_quote join_nospace unknown_directive; do
    run _source_bytes "${_src[${_c}]}" "${BATS_TEST_TMPDIR}/${_c}.src"
    assert_success
    run cmp -- "${BATS_TEST_TMPDIR}/${_c}.src" "${CORPUS}/s43_arg_user_${_c}.Dockerfile"
    [[ "${status}" -eq 0 ]] || { echo "${_c}: ${output}" >&2; _bad=1; }
  done
  (( _bad == 0 ))
}

@test "s43 arg_user golden: every case has one fixture and exactly its three goldens" {
  run _check_partition crlf escaped_quote join_nospace unknown_directive
  assert_success
  local _c
  for _c in crlf escaped_quote join_nospace unknown_directive; do
    run compgen -G "${CORPUS}/s43_arg_user_${_c}.*"
    assert_output "${CORPUS}/s43_arg_user_${_c}.Dockerfile"
  done
}
