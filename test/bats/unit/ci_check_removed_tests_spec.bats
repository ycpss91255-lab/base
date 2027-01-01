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

@test "check_removed_tests.sh: a test moved to a directory no suite runs counts as deleted (base#2690)" {
  mkdir -p test/bats/legacy
  git mv "${A}" test/bats/legacy/a_spec.bats
  _commit "refactor: x"

  _check
  assert_failure 1
  assert_line "Removed-tests: ${A} 3"
}

@test "check_removed_tests.sh: every directory of this repo that holds a spec is checked (base#2690)" {
  local _dir _n=0
  local -a _dirs
  mapfile -t _dirs < <(cd /source && find . -name '.?*' -prune -o -name '*.bats' -type f -print \
    | sed 's#^\./##; s#/[^/]*$##' | sort -u)
  ((${#_dirs[@]} >= 5))
  git switch -q main
  for _dir in "${_dirs[@]}"; do
    _n=$((_n + 1))
    _spec "${_dir}/gone_spec.bats" "only here ${_n}"
  done
  _commit "base 2"
  git switch -q work
  git merge -q main
  for _dir in "${_dirs[@]}"; do
    git rm -q "${_dir}/gone_spec.bats"
  done
  _commit "fix: x"

  _check
  assert_failure 1
  for _dir in "${_dirs[@]}"; do
    assert_line "Removed-tests: ${_dir}/gone_spec.bats 1"
  done
}

@test "check_removed_tests.sh: two common ancestors fail and ask for a merge of the base (base#2690)" {
  _spec "${B}" four five
  _commit "feat: lower"
  local _lower _base
  _lower="$(git rev-parse HEAD)"
  git switch -q main
  _commit "base 2"
  _base="$(git rev-parse HEAD)"
  git merge -q --no-ff -m "merge lower" "${_lower}"
  git switch -q work
  git merge -q --no-ff -m "sync" "${_base}"

  _check
  assert_failure 1
  assert_output "::error::the branch and its base have 2 common ancestors, so a removal cannot be attributed; merge the base branch into this one and check again"

  git merge -q -m "sync 2" main
  _check
  assert_success
}

@test "check_removed_tests.sh: one move covers one deletion, not every one of that name (base#2690)" {
  git switch -q main
  _spec "${B}" four two
  _commit "base 2"
  git switch -q work
  git merge -q main
  _spec "${A}" one three
  _spec "${B}" four
  _spec test/bats/unit/c_spec.bats two
  _commit "refactor: x"

  _check
  assert_failure 1
  assert_output --partial "::1 test(s) removed or renamed, 0 declared"
}

@test "check_removed_tests.sh: a declaration may carry its reason on the same line (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 1 covered by b_spec' "${A}")"

  _check
  assert_success
}

@test "check_removed_tests.sh: a declaration it cannot read is named, not dropped in silence (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nRemoved-tests: %s one' "${A}")"

  _check
  assert_failure 1
  assert_line "::warning::not a declaration this check can read: Removed-tests: ${A} one"
}

@test "check_removed_tests.sh: a declaration quoted inside a line does not count (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nwrite Removed-tests: %s 1' "${A}")"

  _check
  assert_failure 1
  assert_line "::error file=${A}::1 test(s) removed or renamed, 0 declared"
}

@test "check_removed_tests.sh: declaring more than was removed passes with a notice (base#2690)" {
  _spec "${A}" one three
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 3\nRemoved-tests: %s 1' "${A}" "${B}")"

  _check
  assert_success
  assert_line "::notice file=${A}::3 declared, 1 removed or renamed"
  assert_line "::notice file=${B}::1 declared, 0 removed or renamed"
}

@test "check_removed_tests.sh: the failure says a new empty commit can carry the line (base#2690)" {
  _spec "${A}" one three
  _commit "fix: x"

  _check
  assert_failure 1
  assert_output --partial "git commit --allow-empty"
}

@test "check_removed_tests.sh: a carriage return in the spec or in the declaration changes nothing (base#2690)" {
  sed -i 's/$/\r/' "${B}"
  _spec "${A}" one three
  git add -A
  printf 'test: x\r\n\r\nRemoved-tests: %s 1\r\nreason\r\n' "${A}" \
    | git commit -q --cleanup=verbatim -F -
  git log -1 --format=%B | grep -q "${A} 1"$'\r'

  _check
  assert_success
}

@test "check_removed_tests.sh: a spec git takes for binary is still read (base#2690)" {
  git switch -q main
  printf '\0\n' >> "${A}"
  _commit "base 2"
  git switch -q work
  git merge -q main
  _spec "${A}" one three
  printf '\0\n' >> "${A}"
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line "Removed-tests: ${A} 1"
}

@test "check_removed_tests.sh: git grep output settings of the user change nothing (base#2690)" {
  _spec "${A}" one five
  sed -i '1i\\' "${A}"
  _commit "$(printf 'test: x\n\nRemoved-tests: %s 1' "${A}")"
  git config grep.lineNumber true
  git config grep.column true
  git config color.grep always

  _check
  assert_failure 1
  assert_line "::error file=${A}::2 test(s) removed or renamed, 1 declared"
}

@test "check_removed_tests.sh: a git grep that fails fails the check (base#2690)" {
  local _git
  _git="$(command -v git)"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/usr/bin/env bash\n[[ "$1" == grep ]] && exit 2\nexec %q "$@"\n' "${_git}" \
    > "${BATS_TEST_TMPDIR}/bin/git"
  chmod +x "${BATS_TEST_TMPDIR}/bin/git"

  EVENT_NAME=pull_request BASE_SHA="$(git rev-parse main)" HEAD_SHA="$(git rev-parse work)" \
    PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" run bash "${CHECK}"
  assert_failure
}

@test "check_removed_tests.sh: zero tests at the fork point fails with an error (base#2921)" {
  git switch -q main
  git rm -q "${A}" "${B}"
  _commit "base without tests"
  git switch -q work
  git merge -q main
  _commit "fix: x"

  _check
  assert_failure 1
  assert_line --regexp '^::error::.*([Nn]o tests?|0 test)'
  assert_line --regexp '^::error::.*fork point'
  refute_output --partial 'all declared'
}

@test "check_removed_tests.sh: GIT_LITERAL_PATHSPECS=1 fails when the fork point has tests (base#2921)" {
  _commit "fix: x"

  GIT_LITERAL_PATHSPECS=1 EVENT_NAME=pull_request BASE_SHA="$(git rev-parse main)" \
    HEAD_SHA="$(git rev-parse work)" run bash "${CHECK}"
  assert_failure 1
  assert_line --regexp '^::error::.*([Nn]o tests?|0 test)'
  assert_line --regexp '^::error::.*fork point'
  refute_output --partial 'all declared'
}

@test "check_removed_tests.sh: zero tests at the fork point fails even when the branch adds one (base#2921)" {
  git switch -q main
  git rm -q "${A}" "${B}"
  _commit "base without tests"
  git switch -q work
  git merge -q main
  _spec "${A}" one
  _commit "test: x"

  _check
  assert_failure 1
  assert_line --regexp '^::error::.*([Nn]o tests?|0 test)'
  assert_line --regexp '^::error::.*fork point'
  refute_output --partial 'all declared'
}
