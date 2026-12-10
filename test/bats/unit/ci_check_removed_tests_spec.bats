#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  CHECK="/source/script/ci/check_removed_tests.sh"
  REPO="${BATS_TEST_TMPDIR}/repo"
  A="test/bats/unit/a_spec.bats"
  B="test/bats/unit/b_spec.bats"

  git init -q -b main "${REPO}"
  cd "${REPO}" || return 1
  git config user.email t@example.com
  git config user.name t
  _spec "${A}" one two three
  _spec "${B}" four
  _commit "base"
  git switch -q -c work
}

_spec() {
  local _file="$1" _name
  shift
  mkdir -p "$(dirname "${_file}")"
  : > "${_file}"
  for _name in "$@"; do
    printf '%s "%s" {\n  true\n}\n' '@test' "${_name}" >> "${_file}"
  done
}

_commit() {
  git add -A
  git commit -q --allow-empty -m "$1"
}

_check() {
  EVENT_NAME="${1:-pull_request}" BASE_SHA="$(git rev-parse main)" \
    HEAD_SHA="$(git rev-parse work)" run bash "${CHECK}"
}

@test "check_removed_tests.sh: an undeclared deletion fails, names the test and prints the line to add (base#2690)" {
  _spec "${A}" one three
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line "::error file=${A}::1 test(s) removed or renamed, 0 declared"
  assert_line '  @test "two"'
  assert_line "Removed-tests: ${A} 1"
  refute_output --partial '"one"'
}

@test "check_removed_tests.sh: deleting a whole spec file undeclared fails and names every test in it (base#2690)" {
  git rm -q "${A}"
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line "Removed-tests: ${A} 3"
  assert_line '  @test "one"'
  assert_line '  @test "three"'
}

@test "check_removed_tests.sh: a deletion declared in a commit message passes (base#2690)" {
  _spec "${A}" one
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 2\nreason' "${A}")"

  _check
  assert_success
  assert_output "4 test(s) at the fork point, 2 removed or renamed, all declared"
}

@test "check_removed_tests.sh: declarations in two commits add up (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 1' "${A}")"
  _spec "${A}" one
  _commit "$(printf 'test: y\n\nRemoved-tests: %s 1' "${A}")"

  _check
  assert_success
}

@test "check_removed_tests.sh: one more deletion than declared fails and asks for the rest (base#2690)" {
  _spec "${A}" one
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 1' "${A}")"

  _check
  assert_failure 1
  assert_line "::error file=${A}::2 test(s) removed or renamed, 1 declared"
  assert_line "Removed-tests: ${A} 1"
}

@test "check_removed_tests.sh: a declaration for another spec does not cover the deletion (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 1' "${B}")"

  _check
  assert_failure 1
  assert_line "Removed-tests: ${A} 1"
}

@test "check_removed_tests.sh: a deletion hidden behind more added tests fails (base#2690)" {
  _spec "${A}" one three five six seven
  _commit "feat: x"

  _check
  assert_failure 1
  assert_line '  @test "two"'
}

@test "check_removed_tests.sh: a renamed test needs a declaration (base#2690)" {
  _spec "${A}" one deux three
  _commit "test: x"

  _check
  assert_failure 1
  assert_line '  @test "two"'
}

@test "check_removed_tests.sh: a commented-out test counts as deleted (base#2690)" {
  sed -i '/"two"/s/^/# /' "${A}"
  _commit "test: x"

  _check
  assert_failure 1
  assert_line '  @test "two"'
}

@test "check_removed_tests.sh: a test moved to another spec passes (base#2690)" {
  _spec "${A}" one three
  _spec "${B}" four two
  _commit "refactor: x"

  _check
  assert_success
}

@test "check_removed_tests.sh: a same-named test that was already elsewhere does not cover the deletion (base#2690)" {
  git switch -q main
  _spec "${B}" four two
  _commit "base 2"
  git switch -q work
  git merge -q main
  _spec "${A}" one three
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line "Removed-tests: ${A} 1"
}

@test "check_removed_tests.sh: a test added or deleted on the base after the fork is not charged to the branch (base#2690)" {
  git switch -q main
  _spec "${A}" one three nine
  _commit "base 2"
  git switch -q work
  _commit "fix: x"

  _check
  assert_success
}

@test "check_removed_tests.sh: a merge that drops a test the base added fails (base#2690)" {
  _spec "${A}" one two three five
  _commit "feat: x"
  git switch -q main
  _spec "${A}" one two three nine
  _commit "base 2"
  git switch -q work
  git merge -q main || true
  _spec "${A}" one two three five
  _commit "merge"

  _check
  assert_failure 1
  assert_line '  @test "nine"'
}

@test "check_removed_tests.sh: a declaration already on the base is not reused (base#2690)" {
  git switch -q main
  _commit "$(printf 'test: old\n\nRemoved-tests: %s 1' "${A}")"
  git switch -q work
  git merge -q main
  _spec "${A}" one three
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line "::error file=${A}::1 test(s) removed or renamed, 0 declared"
}

@test "check_removed_tests.sh: a merge_group range is checked too (base#2690)" {
  _spec "${A}" one three
  _commit "fix: x"

  _check merge_group
  assert_failure 1
  assert_line "Removed-tests: ${A} 1"
}

@test "check_removed_tests.sh: a push event has no range and passes with a notice (base#2690)" {
  EVENT_NAME=push run bash "${CHECK}"
  assert_success
  assert_output "::notice::no range to check for event push"
}

@test "check_removed_tests.sh: a sha that does not resolve fails and names it (base#2690)" {
  local _none=0123456789abcdef0123456789abcdef01234567
  EVENT_NAME=pull_request BASE_SHA="${_none}" HEAD_SHA="$(git rev-parse work)" \
    run bash "${CHECK}"
  assert_failure 1
  assert_output "::error::BASE_SHA ${_none} does not resolve to a commit"
  EVENT_NAME=pull_request BASE_SHA="$(git rev-parse main)" HEAD_SHA="${_none}" \
    run bash "${CHECK}"
  assert_failure 1
  assert_output "::error::HEAD_SHA ${_none} does not resolve to a commit"
}

@test "check_removed_tests.sh: histories with no common commit fail instead of passing (base#2690)" {
  git switch -q --orphan work2
  _commit "other root"
  EVENT_NAME=pull_request BASE_SHA="$(git rev-parse main)" \
    HEAD_SHA="$(git rev-parse work2)" run bash "${CHECK}"
  assert_failure 1
  assert_output --partial "share no commit to compare from"
}
