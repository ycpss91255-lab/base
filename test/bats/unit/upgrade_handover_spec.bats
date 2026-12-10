#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck source=dist/script/docker/lib/_lib.sh
  source /source/dist/script/docker/lib/_lib.sh
  REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${REPO}/.base"
  git -C "${REPO}" init -q
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t
  echo one > "${REPO}/.base/seed"
  git -C "${REPO}" add .base/seed
  git -C "${REPO}" commit -q -m one
  unset _WRAPPER_VERB
}

_subtree_merge() {
  local _tree _side _merge
  _tree="$(git -C "${REPO}" write-tree)"
  _side="$(git -C "${REPO}" commit-tree "${_tree}" -m "Squashed changes" -m "git-subtree-dir: $1")"
  _merge="$(git -C "${REPO}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m pull)"
  git -C "${REPO}" reset -q --hard "${_merge}"
}

_state_is() {
  run _upgrade_state "${REPO}" .base
  assert_equal "${status}" "$1"
  assert_output ""
}

@test "_upgrade_state: 0 only for upgrade.sh on top of base's own subtree merge (base#2732)" {
  _subtree_merge .base
  _WRAPPER_VERB=upgrade
  _state_is 0
}

@test "_upgrade_state: 1 for a plain init (base#2732)" {
  _state_is 1
  _WRAPPER_VERB=setup
  _state_is 1
}

@test "_upgrade_state: 2 when only one of the two signs is there (base#2732)" {
  _WRAPPER_VERB=upgrade
  _state_is 2
  _subtree_merge vendor/other
  _state_is 2
  unset _WRAPPER_VERB
  _state_is 1
  _subtree_merge .base
  _state_is 2
}

@test "_upgrade_state: the merge counts only while it is HEAD (base#2732)" {
  _subtree_merge .base
  git -C "${REPO}" commit -q --allow-empty -m later
  _state_is 1
}

@test "_upgrade_state: the first subtree add is not an upgrade (base#2732)" {
  git -C "${REPO}" rm -q -r .base
  git -C "${REPO}" commit -q -m "before base"
  mkdir -p "${REPO}/.base"
  echo two > "${REPO}/.base/seed"
  git -C "${REPO}" add .base/seed
  _subtree_merge .base
  _state_is 1
}

@test "_upgrade_state: a repo below the top level compares its own subtree path (base#2732)" {
  mkdir -p "${REPO}/sub/.base"
  echo one > "${REPO}/sub/.base/seed"
  git -C "${REPO}" add sub
  git -C "${REPO}" commit -q -m sub
  _subtree_merge sub/.base
  run _upgrade_state "${REPO}/sub" .base
  assert_equal "${status}" 2
  _state_is 1
}

@test "_upgrade_detect leaves no sign behind when init is not run by an upgrade (base#2732)" {
  export _BASE_UPGRADE_RUNNING=1
  _upgrade_detect "${REPO}" .base
  run _upgrade_is_running
  assert_failure
}
