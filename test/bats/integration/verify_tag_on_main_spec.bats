#!/usr/bin/env bats
#
# verify_tag_on_main_spec.bats -- tests for script/ci/verify-tag-on-main.sh,
# the release worker's on-main guard.
#
# why: Tests for `script/ci/verify-tag-on-main.sh`, the guard the release
# worker runs before cutting a Release. The org's tag rulesets (base#1124)
# admit any commit that passed CI, including one that went green inside a PR
# that was never merged, because a tag ruleset can only ask whether the
# target commit passed its checks -- not whether it is on main. This guard
# asserts the one thing the ruleset cannot: the commit under release is an
# ancestor of the remote's main (base#1143). It is deliberately ONE rule for
# both of the worker's entry paths -- a pushed tag and the direct
# auto-release call whose commit is main's own tip -- so these drive a real
# git graph: a historical main commit and the tip pass, a commit on an
# unmerged branch is refused, and every unreadable case (no GITHUB_SHA, an
# unfetched main ref) fails CLOSED with a message rather than passing, since
# failing to know where main is is not evidence the commit is on it. The
# refusal writes to stderr only, so a caller cannot mistake it for a pass.
#
# Level: integration -- the subject's whole job is a `git merge-base
# --is-ancestor` query, so the fixtures are real repositories rather than
# stubs.

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  SCRIPT="/source/script/ci/verify-tag-on-main.sh"
  assert_spec_subject "${SCRIPT}" \
      "the release-worker on-main guard under test"

  # A repo with main = A -> C, and an unmerged feature commit B off A.
  REPO="$(mktemp -d)"
  git init -q -b main "${REPO}"
  git -C "${REPO}" config user.email test@example.com
  git -C "${REPO}" config user.name test
  git -C "${REPO}" commit -q --allow-empty -m A
  ON_MAIN="$(git -C "${REPO}" rev-parse HEAD)"
  git -C "${REPO}" checkout -q -b feature
  git -C "${REPO}" commit -q --allow-empty -m B
  OFF_MAIN="$(git -C "${REPO}" rev-parse HEAD)"
  git -C "${REPO}" checkout -q main
  git -C "${REPO}" commit -q --allow-empty -m C
  MAIN_TIP="$(git -C "${REPO}" rev-parse HEAD)"
}

teardown() {
  [[ -n "${REPO:-}" ]] && rm -rf "${REPO}"
}

# _verify <sha> -- run the guard in the fixture, testing ancestry against the
# fixture's local `main` (no remote, which is exactly what makes the git
# query host-testable).
_verify() {
  cd "${REPO}"
  GITHUB_SHA="${1}" VTM_MAIN_REF="main" run bash "${SCRIPT}"
}

# ── on main: admitted ────────────────────────────────────────────────────────

# why: A historical main commit (not the tip) is on main and must pass -- the
# guard tests reachability, not equality with the tip, so releasing an older
# main commit is admitted.
@test "verify-tag-on-main: a commit on main is admitted" {
  _verify "${ON_MAIN}"
  assert_success
  assert_output ""
}

# why: The direct auto-release path (release-version.sh's `version` input)
# runs on a push to main, so GITHUB_SHA is main's tip. The single rule admits
# it with no special case -- this pins that the tip passes.
@test "verify-tag-on-main: main's own tip is admitted (the auto-release path)" {
  _verify "${MAIN_TIP}"
  assert_success
  assert_output ""
}

# ── off main: refused ────────────────────────────────────────────────────────

# why: The whole point. A commit on a branch that was never merged is exactly
# what the tag ruleset admits (it passed CI) and what this refuses, naming the
# commit so the failure says which tag to delete.
@test "verify-tag-on-main: a commit that is not on main is refused, naming it" {
  _verify "${OFF_MAIN}"
  assert_failure
  [[ "${output}" == *"${OFF_MAIN}"* ]]
  [[ "${output}" == *"not an ancestor"* ]]
}

# ── unreadable cases fail closed ─────────────────────────────────────────────

# why: No commit to check is a caller-contract error, not a pass. The release
# job always has GITHUB_SHA; its absence means this was wired wrong, and
# guessing "on main" would defeat the guard.
@test "verify-tag-on-main: an unset GITHUB_SHA is refused" {
  cd "${REPO}"
  GITHUB_SHA="" VTM_MAIN_REF="main" run bash "${SCRIPT}"
  assert_failure
  [[ "${output}" == *"GITHUB_SHA"* ]]
}

# why: The fail-closed property. If main was never fetched the ref does not
# resolve, and "not an ancestor of nothing" must NOT read as off-main -- it is
# refused by name so a missing fetch step fails loudly rather than quietly
# blocking every release or, worse, passing one it never checked.
@test "verify-tag-on-main: an unresolvable main ref is refused, not treated as off-main" {
  cd "${REPO}"
  GITHUB_SHA="${MAIN_TIP}" VTM_MAIN_REF="origin/main" run bash "${SCRIPT}"
  assert_failure
  [[ "${output}" == *"origin/main"* ]]
}

# why: The release step must never mistake a refusal for a pass. A refusal
# writes to stderr and prints nothing on stdout, so no wiring that keys off
# this step's stdout can misread it.
@test "verify-tag-on-main: a refusal prints nothing on stdout" {
  cd "${REPO}"
  GITHUB_SHA="${OFF_MAIN}" VTM_MAIN_REF="main" \
    run --separate-stderr bash "${SCRIPT}"
  assert_failure
  assert_output ""
  [[ -n "${stderr}" ]]
}

# ── the release jobs' guard step ─────────────────────────────────────────────

_GUARD_STEP='Verify the tagged commit is on main'
_SELF_TEST_WF='/source/.github/workflows/self-test.yaml'
_WORKER_WF='/source/.github/workflows/release-worker.yaml'

_guard_step() {
  local _wf="${1}" _expr="${2}" _count
  _count="$(GUARD="${_GUARD_STEP}" yq \
    '[.jobs.release.steps[] | select(.name == strenv(GUARD))] | length' "${_wf}")"
  [[ "${_count}" == 1 ]] \
    || fail "${_wf}: want exactly one '${_GUARD_STEP}' step in the release job, found '${_count}'"
  GUARD="${_GUARD_STEP}" yq -r \
    ".jobs.release.steps[] | select(.name == strenv(GUARD)) | ${_expr}" "${_wf}"
}

_assert_guard_step_unconditional() {
  local _wf="${1}" _key _has
  for _key in if continue-on-error; do
    _has="$(_guard_step "${_wf}" "has(\"${_key}\")")"
    [[ "${_has}" == false ]] \
      || fail "${_wf}: the guard step has '${_key}:' (has() says '${_has}'), so the job can publish after a refusal"
  done
}

_tag_both_kinds() {
  git -C "${REPO}" tag "${1}-light" "${2}"
  git -C "${REPO}" tag -a -m "${1}" "${1}-annotated" "${2}"
  [[ "$(git -C "${REPO}" cat-file -t "${1}-light")" == commit ]]
  [[ "$(git -C "${REPO}" cat-file -t "${1}-annotated")" == tag ]]
}

_checkout_tag_like_actions_checkout() {
  local _dir="${1}" _ref="refs/tags/${2}"
  git init -q "${_dir}"
  git -C "${_dir}" remote add origin "file://${REPO}"
  git -C "${_dir}" -c protocol.version=2 fetch -q --no-tags --prune \
    --no-recurse-submodules --depth=1 origin "+${_ref}:${_ref}"
  git -C "${_dir}" -c advice.detachedHead=false checkout -q --force "${_ref}"
  [[ "$(git -C "${_dir}" rev-parse --is-shallow-repository)" == true ]] \
    || fail "${_dir} is not shallow, so it does not stand for the release checkout"
  ! git -C "${_dir}" rev-parse --verify --quiet refs/remotes/origin/main \
    || fail "${_dir} already has origin/main, so the step's own fetch would go untested"
}

_run_guard_step() {
  local _wf="${1}" _base="${2}" _tag="${3}"
  local _dir="${BATS_TEST_TMPDIR}/${_tag}" _body="${BATS_TEST_TMPDIR}/step.sh"
  _checkout_tag_like_actions_checkout "${_dir}" "${_tag}"
  mkdir -p "${_dir}/${_base}/script/ci"
  cp "${SCRIPT}" "${_dir}/${_base}/script/ci/"
  _guard_step "${_wf}" '.run' > "${_body}"
  cd "${_dir}"
  run env -u VTM_MAIN_REF \
    GITHUB_SHA="$(git rev-parse "refs/tags/${_tag}^{commit}")" bash -e "${_body}"
}

_assert_guard_step_admits_main() {
  local _tag
  _tag_both_kinds v1.0.0 "${ON_MAIN}"
  _tag_both_kinds v1.1.0 "${MAIN_TIP}"
  for _tag in v1.0.0-light v1.0.0-annotated v1.1.0-light v1.1.0-annotated; do
    _run_guard_step "${1}" "${2}" "${_tag}"
    [[ "${status}" -eq 0 ]] \
      || fail "${_tag} is on main but the guard step exited ${status}: ${output}"
  done
}

_assert_guard_step_refuses_off_main() {
  local _tag
  _tag_both_kinds v2.0.0 "${OFF_MAIN}"
  for _tag in v2.0.0-light v2.0.0-annotated; do
    _run_guard_step "${1}" "${2}" "${_tag}"
    [[ "${status}" -ne 0 ]] \
      || fail "${_tag} is not on main but the guard step exited 0: ${output}"
    assert_output --partial "${OFF_MAIN} is not an ancestor of origin/main"
  done
}

@test "self-test.yaml: the release on-main guard step has no if: and no continue-on-error: (base#1738)" {
  _assert_guard_step_unconditional "${_SELF_TEST_WF}"
}

@test "release-worker.yaml: the release on-main guard step has no if: and no continue-on-error: (base#1738)" {
  _assert_guard_step_unconditional "${_WORKER_WF}"
}

@test "self-test.yaml: the guard step's run body admits light and annotated tags on main from a depth-1 tag checkout (base#1738)" {
  _assert_guard_step_admits_main "${_SELF_TEST_WF}" .
}

@test "self-test.yaml: the guard step's run body refuses light and annotated tags off main from a depth-1 tag checkout (base#1738)" {
  _assert_guard_step_refuses_off_main "${_SELF_TEST_WF}" .
}

@test "release-worker.yaml: the guard step's run body admits light and annotated tags on main from a depth-1 tag checkout (base#1738)" {
  _assert_guard_step_admits_main "${_WORKER_WF}" .release-base
}

@test "release-worker.yaml: the guard step's run body refuses light and annotated tags off main from a depth-1 tag checkout (base#1738)" {
  _assert_guard_step_refuses_off_main "${_WORKER_WF}" .release-base
}
