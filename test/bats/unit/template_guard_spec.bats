#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/lib/template_guard.sh
# (_assert_not_template_source) -- the init/upgrade self-run guard.
#
# init.sh / upgrade.sh self-locate the subtree root by walking up to the
# dir carrying `.version` + `dist/` (ADR-00000011 sec.8). A real `.base/`
# subtree never carries `.git` (the consumer's `.git` lives at the repo
# root, not inside the subtree). The standalone base checkout / worktree,
# by contrast, has `.git` AT the subtree root -- so `.git` at the resolved
# root means "this is the base template source itself", and running init /
# upgrade there would scaffold / subtree-pull into base's PARENT dir. The
# guard refuses that.
#
# why: Unit coverage for `lib/template_guard.sh`
# (`_assert_not_template_source`) -- the init/upgrade self-run guard
# (ADR-00000011 sec.8). A vendored `.base/` subtree never carries `.git`;
# the base checkout/worktree does, so `.git` at the resolved subtree root
# means "this is the base template source itself".

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  LIB="/source/dist/script/docker/lib/_lib.sh"
  GUARD="/source/dist/script/docker/lib/template_guard.sh"
}

# why: `.git` present -> non-zero + actionable error
@test "_assert_not_template_source: refuses when the subtree root carries .git (base self)" {
  local root
  root="$(mktemp -d)"
  mkdir -p "${root}/.git"
  run bash -c "source '${LIB}'; source '${GUARD}'; _assert_not_template_source '${root}'"
  rm -rf "${root}"
  assert_failure
  assert_output --partial "template source"
}

# why: real subtree -> no-op passthrough
@test "_assert_not_template_source: passes when the subtree root has no .git (vendored subtree)" {
  local root
  root="$(mktemp -d)"
  # a real .base/ subtree carries .version + dist/ but never .git
  echo "v0.0.0-test" > "${root}/.version"
  mkdir -p "${root}/dist"
  run bash -c "source '${LIB}'; source '${GUARD}'; _assert_not_template_source '${root}'"
  rm -rf "${root}"
  assert_success
  refute_output --partial "template source"
}

_enclosing_repo() {
  OUTER="$(cd -P -- "${BATS_TEST_TMPDIR}" && pwd -P)/outer"
  mkdir -p "${OUTER}/docker/.base"
  git -C "${OUTER}" init -q -b main
  printf 'v0.0.0-test\n' > "${OUTER}/docker/.base/.version"
}

@test "_subtree_git_root: names the top of the repo that tracks the subtree (base#2281)" {
  _enclosing_repo
  git -C "${OUTER}" add -A
  run bash -c "source '${LIB}'; source '${GUARD}'; _subtree_git_root '${OUTER}/docker' .base"
  assert_success
  assert_output "${OUTER}"
}

@test "_subtree_git_root: stays at the consumer root when the enclosing repo does not track the subtree (base#2281)" {
  _enclosing_repo
  run bash -c "source '${LIB}'; source '${GUARD}'; _subtree_git_root '${OUTER}/docker' .base"
  assert_success
  assert_output "${OUTER}/docker"
}

@test "_subtree_git_root: is the consumer root when the subtree is at the top, or outside any repo (base#2281)" {
  _enclosing_repo
  mkdir -p "${OUTER}/.base"
  printf 'v0.0.0-test\n' > "${OUTER}/.base/.version"
  git -C "${OUTER}" add -A
  run bash -c "source '${LIB}'; source '${GUARD}'; _subtree_git_root '${OUTER}' .base"
  assert_success
  assert_output "${OUTER}"

  rm -rf "${OUTER}/.git"
  run bash -c "source '${LIB}'; source '${GUARD}'; _subtree_git_root '${OUTER}/docker' .base"
  assert_success
  assert_output "${OUTER}/docker"
}
