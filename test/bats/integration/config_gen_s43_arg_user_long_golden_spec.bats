#!/usr/bin/env bats
#
# config_gen_s43_arg_user_long_golden_spec.bats -- the s43 arg_user
# (migration 7) long-ARG corpus (long_split3 / long_linepair / long_split45)
# against the .dockerfile / .files / .events goldens (base#2355, S43n-7 of
# base#2074).
#
# why: before any Go migration exists, the shell apply_migrations with
# _MIGRATIONS=( arg_user ) is the oracle; the Go side must match byte for
# byte. Shared generator: s43_arg_user_helper.bash.

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  load "${BATS_TEST_DIRNAME}/s43_arg_user_helper"
}

# ── one test per case ───────────────────────────────────────────────────────

# why: base#1336 -- USER split over three lines of a >4096-byte ARG is still warned (lines 2, 7).
@test "s43 arg_user golden: long_split3" {
  run _check_case long_split3
  assert_success
}

# why: base#1336 -- line-pair USER splits after a long value keep warning (lines 2, 6, 10).
@test "s43 arg_user golden: long_linepair" {
  run _check_case long_linepair
  assert_success
}

# why: base#1336 -- USER split over four and five lines of a long ARG is still warned (lines 2, 8).
@test "s43 arg_user golden: long_split45" {
  run _check_case long_split45
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the long_split3 events as literals; pin them so a wrong
# golden cannot pass by being regenerated the same way.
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

# why: arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty.
@test "s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in long_split3 long_linepair long_split45; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

# ── the partition check ─────────────────────────────────────────────────────

# why: each case has exactly one fixture and exactly three goldens.
@test "s43 arg_user golden: every case has one fixture and exactly its three goldens" {
  run _check_partition long_split3 long_linepair long_split45
  assert_success
}
