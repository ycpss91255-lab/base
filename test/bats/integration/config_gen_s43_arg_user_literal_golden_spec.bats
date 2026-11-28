#!/usr/bin/env bats
#
# config_gen_s43_arg_user_literal_golden_spec.bats -- the s43 arg_user
# (migration 7) literal-default corpus (literal_mix / literal_edge /
# literal_unicode / literal_backtick / literal_escaped_space) against the
# .dockerfile / .files / .events goldens (base#2356, S43n-8 of base#2074).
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

# why: double-quoted / bare / single-quoted / multi-word literal defaults, mixed with one bare ARG USER.
@test "s43 arg_user golden: literal_mix" {
  run _check_case literal_mix
  assert_success
}

# why: empty, blank, spaced, repeated and ${VAR:-x} defaults plus the root-alias forms.
@test "s43 arg_user golden: literal_edge" {
  run _check_case literal_edge
  assert_success
}

# why: NBSP / ideographic space / U+2028 inside a default are carried through byte for byte.
@test "s43 arg_user golden: literal_unicode" {
  run _check_case literal_unicode
  assert_success
}

# why: with `# escape=`` the backtick is the line-continuation character.
@test "s43 arg_user golden: literal_backtick" {
  run _check_case literal_backtick
  assert_success
}

# why: a backslash before a non-ASCII space is kept in the reported default.
@test "s43 arg_user golden: literal_escaped_space" {
  run _check_case literal_escaped_space
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the literal_mix events as literals; pin them so a wrong
# golden cannot pass by being regenerated the same way.
@test "s43 arg_user golden: literal_mix events golden equals the issue's literal events" {
  local _pl='manual port: in sys declare ARG USER_NAME / USER_GROUP / USER_UID / USER_GID and create the user from them (dist/dockerfile/Dockerfile:214, :298), then in each later stage alias ARG USER="${USER_NAME}" (dist/dockerfile/Dockerfile:329)'
  local _lit=' and compose passes no USER build arg -- the image builds that user, not the one compose passes, unless the build is given --build-arg USER; '
  run cat "${GOLDEN}/s43_arg_user_literal_mix.events"
  assert_success
  assert_output "$(printf '%s\n%s\n%s\n%s\n%s\n%s' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:2: ARG USER defaults to "dq-name"'"${_lit}${_pl}"' (base#1348)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:3: ARG USER has no default and compose passes no USER build arg -- unless a parent stage declares ARG USER (which this stage then inherits), the image does not get the user compose passes; '"${_pl}"' (base#1322)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:5: ARG USER defaults to "plain-name"'"${_lit}${_pl}"' (base#1348)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:7: ARG USER defaults to "sq-name"'"${_lit}${_pl}"' (base#1348)' \
    $'dockerfile_unchanged\t  Dockerfile unchanged: Dockerfile:9: ARG USER defaults to "multi-name"'"${_lit}${_pl}"' (base#1348)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten\tmatched=1\tavailable=1\tnames=arg_user\trewritten=0')"
}

# why: arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty.
@test "s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes" {
  local _c
  for _c in literal_mix literal_edge literal_unicode literal_backtick literal_escaped_space; do
    cmp -- "${CORPUS}/s43_arg_user_${_c}.Dockerfile" "${GOLDEN}/s43_arg_user_${_c}.dockerfile"
    [[ -f "${GOLDEN}/s43_arg_user_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_arg_user_${_c}.files" ]]
  done
}

# ── the partition check ─────────────────────────────────────────────────────

# why: each case has exactly one fixture and exactly three goldens.
@test "s43 arg_user golden: every case has one fixture and exactly its three goldens" {
  run _check_partition literal_mix literal_edge literal_unicode literal_backtick literal_escaped_space
  assert_success
}
