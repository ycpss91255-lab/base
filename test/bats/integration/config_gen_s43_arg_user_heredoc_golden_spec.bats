#!/usr/bin/env bats
#
# config_gen_s43_arg_user_heredoc_golden_spec.bats -- the s43 arg_user
# (migration 7) heredoc / quoted-<< corpus (heredoc / heredoc_numeric /
# heredoc_literal / heredoc_escape_term) against the .dockerfile / .files /
# .events goldens (base#2352, S43n-4 of base#2074).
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

# why: a RUN heredoc before the ARG does not swallow it; ARG USER_NAME inside a
# heredoc body is not a declaration (warnings at lines 5 and 10).
@test "s43 arg_user golden: heredoc" {
  run _check_case heredoc
  assert_success
}

# why: a numeric heredoc delimiter (<<1) still lets the following ARG USER warn.
@test "s43 arg_user golden: heredoc_numeric" {
  run _check_case heredoc_numeric
  assert_success
}

# why: quoted << and JSON-form << open no heredoc; each ARG after is real.
@test "s43 arg_user golden: heredoc_literal" {
  run _check_case heredoc_literal
  assert_success
}

# why: a heredoc terminator ending in the escape char continues nothing.
@test "s43 arg_user golden: heredoc_escape_term" {
  run _check_case heredoc_escape_term
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the heredoc events as literals; pin them so a wrong
# golden cannot pass by being regenerated the same way.
@test "s43 arg_user golden: heredoc events golden equals the issue's literal events" {
  local _port='manual port: in sys declare ARG USER_NAME / USER_GROUP / USER_UID / USER_GID and create the user from them (dist/dockerfile/Dockerfile:214, :298), then in each later stage alias ARG USER="${USER_NAME}" (dist/dockerfile/Dockerfile:329)'
  run cat "${GOLDEN}/s43_arg_user_heredoc.events"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:5: ARG USER has no default and compose passes no USER build arg -- unless a parent stage declares ARG USER (which this stage then inherits), the image does not get the user compose passes; '"${_port}"' (base#1322)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:10: ARG USER defaults to USER_NAME (an earlier upgrade\'s rewrite) or could not be read -- if sys never declares USER_NAME and creates the user from it, the image may run as root; '"${_port}"' (base#1322)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten\tmatched=1\tavailable=1\tnames=arg_user\trewritten=0')"
}

# why: arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty.
@test "s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in heredoc heredoc_numeric heredoc_literal heredoc_escape_term; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

# ── the partition check ─────────────────────────────────────────────────────

# why: each case has exactly one fixture and exactly three goldens.
@test "s43 arg_user golden: every case has one fixture and exactly its three goldens" {
  run _check_partition heredoc heredoc_numeric heredoc_literal heredoc_escape_term
  assert_success
}
