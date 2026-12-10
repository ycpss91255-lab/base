#!/usr/bin/env bats
#
# Unit tests for the tracked git hooks: .githooks/pre-push and
# script/githooks/install.sh. Every case runs in a throwaway git repo with
# HOME pointed at a scratch dir, so no real config is read or written.
#
# why: Unit tests for the local git hooks (`.githooks/pre-push`) and their
# installer (`script/githooks/install.sh`). The pre-push hook is the first,
# local gate for the workflow run-name rule and must run the same driver CI
# runs; CI stays the real gate. The installer is the one command that turns
# the hooks on for a checkout, sets only this repo's config, and refuses to
# silently disable hooks that are already in use.

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  HOOK="/source/.githooks/pre-push"
  INSTALL="/source/script/githooks/install.sh"

  SCRATCH="$(mktemp -d)"
  export HOME="${SCRATCH}/home"
  mkdir -p "${HOME}"
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_CONFIG_GLOBAL

  ZERO_SHA="0000000000000000000000000000000000000000"
  REPO="${SCRATCH}/repo"
  git init -q "${REPO}"
  mkdir -p "${REPO}/.github/workflows"
}

teardown() {
  if [[ -n "${SCRATCH:-}" ]]; then
    rm -rf "${SCRATCH}"
  fi
}

# _wf <name> <run-name line or empty> -- plant a workflow in the fixture repo.
_wf() {
  {
    printf 'name: Fixture\n'
    [[ -z "${2}" ]] || printf '%s\n' "${2}"
    printf 'on:\n  push:\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: true\n'
  } > "${REPO}/.github/workflows/${1}"
}

# _commit -- commit the fixture repo's tree; prints the new commit sha.
_commit() {
  git -C "${REPO}" add -A
  git -C "${REPO}" -c user.name=fixture -c user.email=fixture@example.invalid \
    commit -q --no-gpg-sign -m fixture
  git -C "${REPO}" rev-parse HEAD
}

# _push_hook <stdin lines> -- run the hook from the fixture repo the way git
# does: remote name and url as arguments, one ref line per pushed ref on stdin.
_push_hook() {
  run bash -c 'cd "$1" && printf "%s" "$3" | "$2" origin https://example.invalid/repo.git' \
    _ "${REPO}" "${HOOK}" "${1}"
}

# _ref_line <local sha> -- the stdin line git writes for pushing main.
_ref_line() {
  printf 'refs/heads/main %s refs/heads/main %s\n' "${1}" "${ZERO_SHA}"
}

# why: The hook blocks a push when a workflow has no dynamic run-name
@test "pre-push: blocks when a workflow lacks a dynamic run-name" {
  assert_spec_subject "${HOOK}" "the tracked pre-push hook"
  _wf good.yaml "run-name: \${{ github.event.merge_group.head_ref || github.event_name }}"
  _wf bad.yaml "run-name: static"
  _push_hook "$(_ref_line "$(_commit)")"
  assert_failure
  assert_output --partial "bad.yaml: run-name has no"
  refute_output --partial "good.yaml:"
}

# why: The hook blocks a workflow with no run-name at all
@test "pre-push: blocks when a workflow has no run-name" {
  _wf missing.yaml ""
  _push_hook "$(_ref_line "$(_commit)")"
  assert_failure
  assert_output --partial "missing.yaml: no top-level run-name"
}

# why: The hook lets a push through when every workflow passes
@test "pre-push: allows the push when every workflow has a dynamic run-name" {
  _wf a.yaml "run-name: \${{ github.event.merge_group.head_ref || github.event_name }}"
  _wf b.yml "run-name: \${{ github.event.merge_group.head_ref || github.ref_name || '?' }}"
  _push_hook "$(_ref_line "$(_commit)")"
  assert_success
}

# why: The hook checks the commit being pushed, not the working tree: a
# fix that is only in the working tree does not reach the remote
@test "pre-push: blocks a pushed commit that is bad even when the working tree is fixed" {
  _wf a.yaml "run-name: static"
  local _sha
  _sha="$(_commit)"
  _wf a.yaml "run-name: \${{ github.event.merge_group.head_ref || github.event_name }}"
  _push_hook "$(_ref_line "${_sha}")"
  assert_failure
  assert_output --partial "a.yaml: run-name has no"
}

# why: An unstaged mistake in the working tree is not what is pushed, so it
# does not block a good commit
@test "pre-push: allows a pushed commit that is good even when the working tree is broken" {
  _wf a.yaml "run-name: \${{ github.event.merge_group.head_ref || github.event_name }}"
  local _sha
  _sha="$(_commit)"
  _wf a.yaml "run-name: static"
  _push_hook "$(_ref_line "${_sha}")"
  assert_success
}

# why: Deleting a remote branch pushes no commit, so there is nothing to check
@test "pre-push: a branch deletion is not checked" {
  _wf a.yaml "run-name: static"
  local _sha
  _sha="$(_commit)"
  _push_hook "$(printf '(delete) %s refs/heads/old %s\n' "${ZERO_SHA}" "${_sha}")"
  assert_success
}

_good_commit() {
  _wf a.yaml "run-name: \${{ github.event.merge_group.head_ref || github.event_name }}"
  _commit
}

_tag_line() {
  printf 'refs/tags/%s %s refs/tags/%s %s\n' "${1}" "${2}" "${1}" "${ZERO_SHA}"
}

# why: A tag outside vX.Y.Z / vX.Y.Z-rcN is stopped before it reaches the
# remote, with the format printed, instead of failing the release later.
@test "pre-push: blocks a tag whose name is not vX.Y.Z or vX.Y.Z-rcN" {
  local _t _sha
  _sha="$(_good_commit)"
  for _t in v1.0 release-1 v1.2.3-rc.1; do
    _push_hook "$(_tag_line "${_t}" "${_sha}")"
    assert_failure
    assert_output --partial "'${_t}' is not a version tag"
    assert_output --partial "vX.Y.Z-rcN"
  done
  # A valid tag in the same push does not let the bad one through.
  _push_hook "$(_tag_line v1.2.3 "${_sha}"; _tag_line release-1 "${_sha}")"
  assert_failure
  assert_output --partial "'release-1' is not a version tag"
}

# why: The accepted shapes must still push.
@test "pre-push: allows a tag named vX.Y.Z or vX.Y.Z-rcN" {
  local _sha
  _sha="$(_good_commit)"
  _push_hook "$(_tag_line v1.2.3-rc1 "${_sha}")"
  assert_success
  _push_hook "$(_tag_line v1.2.3 "${_sha}")"
  assert_success
}

# why: Deleting a badly named tag is how it gets cleaned up, so it is never
# blocked.
@test "pre-push: a tag deletion is not checked" {
  local _sha
  _sha="$(_good_commit)"
  _push_hook "$(printf '(delete) %s refs/tags/v1.0 %s\n' "${ZERO_SHA}" "${_sha}")"
  assert_success
}

# why: The name rule is for tags; a branch called v1.0 is not a release.
@test "pre-push: a branch named like a bad tag is not checked as a tag" {
  local _sha
  _sha="$(_good_commit)"
  _push_hook "$(printf 'refs/heads/v1.0 %s refs/heads/v1.0 %s\n' "${_sha}" "${ZERO_SHA}")"
  assert_success
}

# why: `git push --follow-tags` sends the branch and its tag on one commit;
# skipping a commit already checked must not skip the tag's name.
@test "pre-push: a bad tag on a commit already pushed in the same push is still blocked" {
  local _sha
  _sha="$(_good_commit)"
  _push_hook "$(_ref_line "${_sha}"; _tag_line release-1 "${_sha}")"
  assert_failure
  assert_output --partial "'release-1' is not a version tag"
}

# why: `git push origin v1.2.3:refs/tags/v1.0` creates `v1.0` on the remote;
# the name that matters is the remote ref, not the local one.
@test "pre-push: the pushed tag name is the remote ref, not the local one" {
  local _sha
  _sha="$(_good_commit)"
  _push_hook "$(printf 'refs/tags/v1.2.3 %s refs/tags/v1.0 %s\n' "${_sha}" "${ZERO_SHA}")"
  assert_failure
  assert_output --partial "'v1.0' is not a version tag"
  assert_output --partial "pre-push: refused tag refs/tags/v1.0 (pushed from refs/tags/v1.2.3)"
  _push_hook "$(printf 'refs/tags/v1.0 %s refs/tags/v1.2.3 %s\n' "${_sha}" "${ZERO_SHA}")"
  assert_success
}

# why: The hook must be executable in the index, or git skips it on Linux
# and macOS checkouts
@test "pre-push: is tracked as an executable file" {
  [ -x "${HOOK}" ] || fail "${HOOK} is not executable"
  # /source is not always a git worktree; check the index mode where it is.
  git -c safe.directory='*' -C /source rev-parse --git-dir >/dev/null 2>&1 \
    || return 0
  run git -c safe.directory='*' -C /source ls-files -s .githooks/pre-push
  assert_success
  assert_output --regexp '^100755 '
}

# why: One command turns the hooks on, in this repo's own config only
@test "install: sets core.hooksPath to .githooks in the local config" {
  assert_spec_subject "${INSTALL}" "the hooks installer"
  run bash -c 'cd "$1" && "$2"' _ "${REPO}" "${INSTALL}"
  assert_success
  run git -C "${REPO}" config --local --get core.hooksPath
  assert_output ".githooks"
  run git config --global --get core.hooksPath
  assert_failure
}

# why: Running the installer twice is harmless
@test "install: is idempotent" {
  git -C "${REPO}" config --local core.hooksPath .githooks
  run bash -c 'cd "$1" && "$2"' _ "${REPO}" "${INSTALL}"
  assert_success
  run git -C "${REPO}" config --local --get core.hooksPath
  assert_output ".githooks"
}

# why: Setting core.hooksPath stops .git/hooks from running, so an active
# hook there is a refusal unless --force says it may stop
@test "install: refuses when .git/hooks has an active hook, --force overrides" {
  printf '#!/bin/sh\nexit 0\n' > "${REPO}/.git/hooks/pre-commit"
  chmod +x "${REPO}/.git/hooks/pre-commit"
  run bash -c 'cd "$1" && "$2"' _ "${REPO}" "${INSTALL}"
  assert_failure
  assert_output --partial "pre-commit"
  run git -C "${REPO}" config --local --get core.hooksPath
  assert_failure
  run bash -c 'cd "$1" && "$2" --force' _ "${REPO}" "${INSTALL}"
  assert_success
  run git -C "${REPO}" config --local --get core.hooksPath
  assert_output ".githooks"
}

# why: The verify step says whether the hooks are active, by exit status
@test "install --check: fails before install and passes after" {
  run bash -c 'cd "$1" && "$2" --check' _ "${REPO}" "${INSTALL}"
  assert_failure
  assert_output --partial "not active"
  git -C "${REPO}" config --local core.hooksPath .githooks
  run bash -c 'cd "$1" && "$2" --check' _ "${REPO}" "${INSTALL}"
  assert_success
  assert_output --partial "active"
}

# why: Other repos, such as the ones the suite creates, never get the hooks
@test "install: a different fresh repo stays without core.hooksPath" {
  run bash -c 'cd "$1" && "$2"' _ "${REPO}" "${INSTALL}"
  assert_success
  git init -q "${SCRATCH}/other"
  run git -C "${SCRATCH}/other" config --get core.hooksPath
  assert_failure
}

_plant_tracked_hooks() {
  cp -a /source/.githooks "${REPO}/.githooks"
  mkdir -p "${REPO}/script"
  copy_source_distinct /source/script/githooks "${REPO}/script/githooks"
  MARKED_MSG="$(printf 'fixture\n\nCo-Authored-By: %s Opus 5 <%s>' \
    "Cl""aude" "noreply@""anthropic"".com")"
}

_plant_other_hook() {
  mkdir -p "${REPO}/other-hooks"
  printf '#!/bin/sh\necho ran >> "%s/%s.log"\n%s\n' \
    "${SCRATCH}" "${1}" "${2:-}" > "${REPO}/other-hooks/${1}"
  chmod +x "${REPO}/other-hooks/${1}"
}

_use_other_hooks() {
  _plant_other_hook pre-commit
  git -C "${REPO}" config --local core.hooksPath other-hooks
}

_git_commit() {
  local _f="f-${RANDOM}${RANDOM}"
  echo x > "${REPO}/${_f}"
  git -C "${REPO}" add "${_f}"
  run git -C "${REPO}" -c user.name=fixture -c user.email=fixture@example.invalid \
    -c commit.gpgSign=false commit -q -m "${1}"
}

_install_in_repo() {
  run bash -c 'cd "$1" && shift && "$@"' _ "${REPO}" "${INSTALL}" "$@"
}

_assert_ran() {
  local _n=0
  if [[ -f "${SCRATCH}/${1}.log" ]]; then
    _n="$(grep -c . "${SCRATCH}/${1}.log")"
  fi
  [ "${_n}" = "${2}" ] || fail "other-hooks/${1} ran ${_n} times, want ${2}"
}

_push_to_checked_out_branch() {
  git -C "${REPO}" config --local receive.denyCurrentBranch updateInstead
  git clone -q "${REPO}" "${SCRATCH}/clone"
  echo pushed > "${SCRATCH}/clone/pushed.txt"
  git -C "${SCRATCH}/clone" add pushed.txt
  git -C "${SCRATCH}/clone" -c user.name=fixture \
    -c user.email=fixture@example.invalid -c commit.gpgSign=false \
    commit -q -m pushed
  run git -C "${SCRATCH}/clone" push -q origin HEAD
}

@test "install: fresh repo activates .githooks and commit-msg refuses a marked commit (base#2486)" {
  _plant_tracked_hooks
  _install_in_repo
  assert_success
  assert_output "git hooks: active (core.hooksPath=.githooks)"
  _git_commit "${MARKED_MSG}"
  assert_failure
  _git_commit "fixture: clean message"
  assert_success
}

@test "install: chains an existing core.hooksPath, its pre-commit still runs (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 1
  _git_commit "${MARKED_MSG}"
  assert_failure
}

@test "install: chaining keeps the existing commit-msg running (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook commit-msg
  local _orig
  _orig="$(cat "${REPO}/other-hooks/commit-msg")"
  _install_in_repo
  assert_success
  [ "$(cat "${REPO}/other-hooks/commit-msg")" = "${_orig}" ] \
    || fail "other-hooks/commit-msg was rewritten"
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran commit-msg 1
  _git_commit "${MARKED_MSG}"
  assert_failure
}

@test "install: a failing commit-msg in the chained dir still blocks the commit (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook commit-msg 'exit 3'
  _install_in_repo
  assert_success
  _git_commit "fixture: clean message"
  assert_failure
  _assert_ran commit-msg 1
}

@test "install: a chained pre-push and the tracked one both read the pushed refs (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook pre-push "{ echo \"\$1\"; cat; } > \"${SCRATCH}/pre-push.in\""
  _install_in_repo
  assert_success
  mkdir -p "${REPO}/script/test"
  copy_source_distinct /source/script/release "${REPO}/script/release"
  copy_source_distinct /source/script/test/drivers "${REPO}/script/test/drivers"
  local _sha
  _sha="$(_good_commit)"
  git init -q --bare "${SCRATCH}/remote.git"
  git -C "${REPO}" remote add origin "${SCRATCH}/remote.git"
  run git -C "${REPO}" push -q origin "${_sha}:refs/tags/release-1"
  assert_failure
  assert_output --partial "'release-1' is not a version tag"
  run cat "${SCRATCH}/pre-push.in"
  assert_line --index 0 "origin"
  assert_line --index 1 "${_sha} ${_sha} refs/tags/release-1 ${ZERO_SHA}"
  run git -C "${REPO}" push -q origin "${_sha}:refs/heads/main"
  assert_success
  _assert_ran pre-push 2
}

@test "install --check: passes after chaining an existing core.hooksPath (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo --check
  assert_failure
  _install_in_repo
  assert_success
  _install_in_repo --check
  assert_success
  assert_output --partial "active"
  refute_output --partial "not active"
}

@test "install: re-running on a chained repo is idempotent (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook commit-msg
  _install_in_repo
  assert_success
  local _first
  _first="$(git -C "${REPO}" config --local --list | sort)"
  _install_in_repo
  assert_success
  [ "$(git -C "${REPO}" config --local --list | sort)" = "${_first}" ] \
    || fail "local config changed on the second install"
  assert_output --partial "already active"
  run find "${REPO}/.git/base-hooks-chain" -name '*.installing.*' -o -name '*.replaced.*'
  assert_output ""
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 1
  _assert_ran commit-msg 1
  _git_commit "${MARKED_MSG}"
  assert_failure
}

@test "install: a hook added to the existing dir after chaining still runs (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  _plant_other_hook post-commit
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran post-commit 1
}

@test "install: re-chains after core.hooksPath is set back to the original dir (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  git -C "${REPO}" config --local core.hooksPath other-hooks
  _install_in_repo
  assert_success
  _install_in_repo --check
  assert_success
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 1
  _git_commit "${MARKED_MSG}"
  assert_failure
  git -C "${REPO}" config --local core.hooksPath .git/base-hooks-chain
  _install_in_repo --check
  assert_success
  git -C "${REPO}" config --local core.hooksPath other-hooks
  mv "${REPO}/.git/base-hooks-chain" "${SCRATCH}/moved-chain"
  ln -s "${SCRATCH}/moved-chain" "${REPO}/.git/base-hooks-chain"
  _install_in_repo
  assert_failure
  assert_output --partial "is a symlink"
}

@test "install --check: fails when the chained commit-msg link is missing (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  rm -f "${REPO}/.git/base-hooks-chain/commit-msg"
  _install_in_repo --check
  assert_failure
  assert_output --partial "not active"
}

@test "install: re-running restores a missing chained commit-msg link (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  rm -f "${REPO}/.git/base-hooks-chain/commit-msg"
  _install_in_repo
  assert_success
  _install_in_repo --check
  assert_success
  _git_commit "${MARKED_MSG}"
  assert_failure
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 2
}

@test "install: chaining keeps updateInstead updating the checked-out files (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  _commit
  _push_to_checked_out_branch
  assert_success
  [ -f "${REPO}/pushed.txt" ] || fail "the push did not update the checked-out files"
  git -C "${REPO}" checkout -q --orphan empty
  git -C "${REPO}" rm -rqf .
  run git -C "${SCRATCH}/clone" push -q origin HEAD:empty
  assert_success
  [ -f "${REPO}/pushed.txt" ] || fail "the push did not fill a checkout without commits"
}

@test "install: an existing push-to-checkout hook still runs after chaining (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook push-to-checkout
  git -C "${REPO}" config --local core.hooksPath "${REPO}/other-hooks"
  _install_in_repo
  assert_success
  _commit
  _push_to_checked_out_branch
  assert_success
  _assert_ran push-to-checkout 1
}

_chained_hook() {
  printf '%s/%s\n' \
    "$(cd "${REPO}" && git rev-parse --path-format=absolute --git-path hooks)" "${1}"
}

_overwrite_chained_hook() {
  printf '#!/bin/sh\necho ran >> "%s/third-party.log"\n' "${SCRATCH}" \
    > "${SCRATCH}/third-party"
  chmod +x "${SCRATCH}/third-party"
  cp "${SCRATCH}/third-party" "$(_chained_hook "${1}")"
}

@test "install: overwriting one chained hook file leaves the other hooks alone (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook post-commit
  _install_in_repo
  assert_success
  _overwrite_chained_hook post-commit
  _git_commit "${MARKED_MSG}"
  assert_failure
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 2
  _assert_ran third-party 1
}

@test "install --check: fails and names a chained hook that was changed (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  _overwrite_chained_hook commit-msg
  _install_in_repo --check
  assert_failure
  assert_output --partial "not active"
  assert_output --partial "commit-msg"
  refute_output --partial "pre-commit"
  _install_in_repo
  assert_success
  chmod -x "$(_chained_hook pre-push)"
  _install_in_repo --check
  assert_failure
  assert_output --partial "pre-push"
  _install_in_repo
  assert_success
  local _dir _bad
  _dir="$(dirname "$(_chained_hook pre-rebase)")"
  mv "${_dir}/pre-rebase" "${_dir}/real"
  ln -s real "${_dir}/pre-rebase"
  _install_in_repo --check
  assert_failure
  assert_output --partial "pre-rebase"
  _install_in_repo
  assert_success
  echo changed >> "${_dir}/.dispatch"
  _install_in_repo --check
  assert_failure
  assert_output --partial ".dispatch"
  _install_in_repo
  assert_success
  for _bad in 'other-hooks' '\0' remove; do
    if [[ "${_bad}" == remove ]]; then
      rm -rf "${_dir}"
    else
      printf "${_bad}" > "${_dir}/.original-path"
    fi
    _install_in_repo --check
    assert_failure
    assert_output --partial ".original-path"
    _install_in_repo
    assert_failure
    assert_output --partial "incomplete dispatcher"
  done
}

@test "install: re-running repairs an overwritten chained hook and keeps the replaced file (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  _overwrite_chained_hook commit-msg
  _install_in_repo
  assert_success
  local _kept
  _kept="$(printf '%s\n' "${output}" | sed -n "s/.*kept as '\([^']*\)'.*/\1/p")"
  [ -n "${_kept}" ] || fail "the output does not say where the replaced hook is: ${output}"
  cmp "${SCRATCH}/third-party" "${_kept}" || fail "the replaced hook was not kept"
  assert_output --partial "'other-hooks'"
  _install_in_repo --check
  assert_success
  _git_commit "${MARKED_MSG}"
  assert_failure
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 2
  _assert_ran third-party 0
  echo "second version" > "$(_chained_hook commit-msg)"
  _install_in_repo
  assert_success
  cmp "${SCRATCH}/third-party" "${_kept}" || fail "the first replaced hook was lost"
  grep -rqx "second version" "$(dirname "${_kept}")" || fail "the second replaced hook was not kept"
}

@test "install: re-running updates an older dispatcher and keeps its file (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _install_in_repo
  assert_success
  local _dir _layout _hook
  _dir="$(dirname "$(_chained_hook commit-msg)")"
  for _layout in symlink copy; do
    rm -f "${_dir}/.dispatch"
    printf '#!/bin/sh\necho %s > /dev/null\n' "${_layout}" > "${_dir}/.dispatch"
    chmod +x "${_dir}/.dispatch"
    for _hook in pre-commit commit-msg post-commit; do
      rm -f "${_dir:?}/${_hook}"
      if [[ "${_layout}" == symlink ]]; then
        ln -s .dispatch "${_dir}/${_hook}"
      else
        cp -p "${_dir}/.dispatch" "${_dir}/${_hook}"
      fi
    done
    _install_in_repo --check
    assert_failure
    _install_in_repo
    assert_success
    refute_output --partial "commit-msg"
    grep -rqF "echo ${_layout} " "${_dir}" \
      || fail "the older ${_layout} dispatcher was not kept"
    _install_in_repo --check
    assert_success
    _git_commit "${MARKED_MSG}"
    assert_failure
  done
  rm -f "${_dir}/.dispatch" "${_dir}/commit-msg" "${_dir}/post-commit"
  ln -s .dispatch "${_dir}/commit-msg"
  ln -s .dispatch "${_dir}/post-commit"
  _install_in_repo
  assert_success
  refute_output --partial "commit-msg"
  run find "${_dir}" -type l
  assert_output ""
  _git_commit "${MARKED_MSG}"
  assert_failure
  _git_commit "fixture: clean message"
  assert_success
  _assert_ran pre-commit 4
}

_use_absolute_push_to_checkout() {
  _plant_tracked_hooks
  _use_other_hooks
  echo other-hooks/ >> "${REPO}/.git/info/exclude"
  _plant_other_hook push-to-checkout "git read-tree -u -m HEAD \"\$1\""
  git -C "${REPO}" config --local core.hooksPath "${REPO}/other-hooks"
}

_push_file() {
  echo "${1}" > "${SCRATCH}/clone/${1}"
  git -C "${SCRATCH}/clone" add "${1}"
  git -C "${SCRATCH}/clone" -c user.name=fixture \
    -c user.email=fixture@example.invalid -c commit.gpgSign=false \
    commit -q -m "${1}"
  run git -C "${SCRATCH}/clone" push -q origin HEAD
}

@test "install: a push still updates the files once push-to-checkout stops being runnable (base#2486)" {
  _use_absolute_push_to_checkout
  _install_in_repo
  assert_success
  _commit
  _push_to_checked_out_branch
  assert_success
  _assert_ran push-to-checkout 1
  chmod -x "${REPO}/other-hooks/push-to-checkout"
  _push_file not-executable
  assert_success
  [ -f "${REPO}/not-executable" ] || fail "the push did not update the checked-out files"
  rm "${REPO}/other-hooks/push-to-checkout"
  _push_file removed
  assert_success
  [ -f "${REPO}/removed" ] || fail "the push did not update the checked-out files"
  run git -C "${REPO}" diff --cached --name-only
  assert_output ""
  _assert_ran push-to-checkout 1
}

@test "install: a push to a dirty checkout is refused once push-to-checkout stops being runnable (base#2486)" {
  _use_absolute_push_to_checkout
  _install_in_repo
  assert_success
  echo clean > "${REPO}/tracked.txt"
  _commit
  _push_to_checked_out_branch
  assert_success
  chmod -x "${REPO}/other-hooks/push-to-checkout"
  local _head
  _head="$(git -C "${REPO}" rev-parse HEAD)"
  echo dirty > "${REPO}/tracked.txt"
  _push_file unstaged
  assert_failure
  assert_output --partial "Working directory has unstaged changes"
  git -C "${REPO}" add tracked.txt
  _push_file staged
  assert_failure
  assert_output --partial "Working directory has staged changes"
  [ "$(git -C "${REPO}" rev-parse HEAD)" = "${_head}" ] || fail "the refused push moved HEAD"
  [ "$(cat "${REPO}/tracked.txt")" = dirty ] || fail "the refused push changed the files"
  [ ! -e "${REPO}/unstaged" ] || fail "the refused push wrote files"
  git -C "${REPO}" reset -q --hard
  echo mine > "${REPO}/untracked"
  _push_file untracked
  assert_failure
  assert_output --partial "Could not update working tree to new HEAD"
  [ "$(cat "${REPO}/untracked")" = mine ] || fail "the refused push overwrote an untracked file"
  rm "${REPO}/untracked"
  local _blob
  _blob="$(git -C "${REPO}" rev-parse HEAD:tracked.txt)"
  printf '0 %s\ttracked.txt\n100644 %s 1\ttracked.txt\n100644 %s 2\ttracked.txt\n' \
    "${ZERO_SHA}" "${_blob}" "${_blob}" | git -C "${REPO}" update-index --index-info
  _push_file conflicted
  assert_failure
  assert_output --partial "Up-to-date check failed"
}

@test "install: a push-to-checkout hook added after chaining runs without re-installing (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  git -C "${REPO}" config --local core.hooksPath "${REPO}/other-hooks"
  _install_in_repo
  assert_success
  _commit
  _plant_other_hook push-to-checkout 'exit 1'
  _push_to_checked_out_branch
  assert_failure
  _assert_ran push-to-checkout 1
}

@test "install: worktree add still runs post-checkout from a relative, untracked hooks dir (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook post-checkout
  echo other-hooks/ >> "${REPO}/.git/info/exclude"
  _commit
  git -C "${REPO}" worktree add -q "${SCRATCH}/before" -b before
  _assert_ran post-checkout 1
  _install_in_repo
  assert_success
  git -C "${REPO}/script" worktree add -q "${SCRATCH}/after" -b after
  _assert_ran post-checkout 2
  cp -a "${REPO}/other-hooks" "${SCRATCH}/after/other-hooks"
  git -C "${SCRATCH}/after" worktree add -q "${SCRATCH}/nested" -b nested
  _assert_ran post-checkout 3
  run bash -c 'cd "$1" && exec "$2"' _ "${REPO}" "$(_chained_hook pre-commit)"
  assert_success
  _assert_ran pre-commit 2
}

@test "install: a relative push-to-checkout that git never found stays unused after chaining (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  _plant_other_hook push-to-checkout 'exit 1'
  echo other-hooks/ >> "${REPO}/.git/info/exclude"
  _install_in_repo
  assert_success
  _commit
  _push_to_checked_out_branch
  assert_success
  [ -f "${REPO}/pushed.txt" ] || fail "the push did not update the checked-out files"
  _assert_ran push-to-checkout 0
}

_plant_args_hook() {
  mkdir -p "${REPO}/${1}"
  printf '#!/bin/sh\nprintf "%%s\\n" "$#" "$@" > "%s/%s-%s.args"\n' \
    "${SCRATCH}" "${1}" "${2}" > "${REPO}/${1}/${2}"
  chmod +x "${REPO}/${1}/${2}"
}

@test "install: the tracked and the existing hook both get every argument (base#2486)" {
  _plant_tracked_hooks
  _use_other_hooks
  local _dir _hook _old _new
  local _url="${SCRATCH}/remote repo.git"
  local -a _tracked=(/source/.githooks/*)
  for _dir in .githooks other-hooks; do
    for _hook in "${_tracked[@]##*/}"; do
      _plant_args_hook "${_dir}" "${_hook}"
    done
  done
  _plant_args_hook other-hooks post-checkout
  _install_in_repo
  assert_success
  _old="$(_commit)"
  git init -q --bare "${_url}"
  git -C "${REPO}" remote add origin "${_url}"
  run git -C "${REPO}" push -q origin "${_old}:refs/heads/main"
  assert_success
  _git_commit "fixture: clean message"
  assert_success
  _new="$(git -C "${REPO}" rev-parse HEAD)"
  git -C "${REPO}" checkout -q --detach "${_old}"
  for _dir in .githooks other-hooks; do
    for _hook in "${_tracked[@]##*/}"; do
      [ -s "${SCRATCH}/${_dir}-${_hook}.args" ] || fail "${_dir}/${_hook} did not run"
    done
    run cat "${SCRATCH}/${_dir}-commit-msg.args"
    assert_output "$(printf '%s\n' 1 .git/COMMIT_EDITMSG)"
    run cat "${SCRATCH}/${_dir}-pre-push.args"
    assert_output "$(printf '%s\n' 2 origin "${_url}")"
  done
  run cat "${SCRATCH}/other-hooks-post-checkout.args"
  assert_output "$(printf '%s\n' 3 "${_new}" "${_old}" 1)"
}

_plant_log_hooks() {
  local _dir="${1}" _log="${2}" _hook
  shift 2
  mkdir -p "${_dir}"
  for _hook in "$@"; do
    printf '#!/bin/sh\necho %s >> "%s/%s.log"\n' \
      "${_hook}" "${SCRATCH}" "${_log}" > "${_dir}/${_hook}"
    chmod +x "${_dir}/${_hook}"
  done
}

_use_receiver() {
  REPO="${SCRATCH}/receiver-${1}-${2}"
  git init -q "${REPO}"
  git -C "${REPO}" config user.name fixture
  git -C "${REPO}" config user.email fixture@example.invalid
  git -C "${REPO}" config commit.gpgSign false
  git -C "${REPO}" config receive.denyCurrentBranch "${1}"
  git -C "${REPO}" config receive.procReceiveRefs refs/for
  git -C "${REPO}" config receive.unpackLimit 1
  git -C "${REPO}" config gc.autoPackLimit 1
  git -C "${REPO}" config gc.autoDetach false
  _plant_tracked_hooks
  _plant_log_hooks "${REPO}.hooks" receiver "${RECEIVE_HOOKS[@]}"
  if [[ "${2}" == own-worktree ]]; then
    git -C "${REPO}" config core.worktree "${REPO}"
    rm "${REPO}.hooks/push-to-checkout"
  else
    printf 'cd "$GIT_WORK_TREE" && git read-tree -u -m HEAD "$1"\n' \
      >> "${REPO}.hooks/push-to-checkout"
  fi
  {
    printf '[ -e "%s/nested" ] || exit 0\nunset GIT_DIR\n' "${SCRATCH}"
    printf 'cd "%s" && git commit -q --allow-empty -m nested\n' "${REPO}"
    printf 'git push -q "%s.mirror" HEAD:refs/heads/nested\n' "${REPO}"
  } >> "${REPO}.hooks/post-receive"
  git init -q --bare "${REPO}.mirror"
  git -C "${REPO}" config core.hooksPath "${REPO}.hooks"
  _install_in_repo
  assert_success
  _commit > /dev/null
  rm -rf "${SCRATCH}/clone" "${SCRATCH}/receiver.log" "${SCRATCH}/pushed.log" "${SCRATCH}/nested"
  git clone -q "${REPO}" "${SCRATCH}/clone"
}

@test "install: a push runs the receiver's own hooks and never the pushed .githooks files (base#2486)" {
  local -a RECEIVE_HOOKS=(
    pre-receive update proc-receive post-receive post-update push-to-checkout
    reference-transaction pre-auto-gc post-index-change
  )
  local _mode _layout _hook
  for _mode in updateInstead ignore; do
    for _layout in plain own-worktree; do
      _use_receiver "${_mode}" "${_layout}"
      _plant_log_hooks "${SCRATCH}/clone/.githooks" pushed "${RECEIVE_HOOKS[@]}" \
        commit-msg pre-commit post-commit pre-push post-checkout
      git -C "${SCRATCH}/clone" add -A
      _push_file first
      assert_success
      [[ "${_mode}" == updateInstead ]] || git -C "${REPO}" reset -q --hard
      [ -x "${REPO}/.githooks/post-update" ] || fail "${_mode} ${_layout}: the pushed hooks are not checked out"
      touch "${SCRATCH}/nested"
      _push_file second
      assert_success
      run git -C "${REPO}.mirror" log -1 --format=%s nested
      assert_output nested
      run git -C "${SCRATCH}/clone" push -q origin HEAD:refs/for/review
      [ ! -e "${SCRATCH}/pushed.log" ] \
        || fail "${_mode} ${_layout}: ran pushed $(sort -u "${SCRATCH}/pushed.log" | tr '\n' ' ')"
      for _hook in "${RECEIVE_HOOKS[@]}"; do
        [[ "${_hook}" != push-to-checkout || "${_mode} ${_layout}" == "updateInstead plain" ]] || continue
        grep -qx "${_hook}" "${SCRATCH}/receiver.log" \
          || fail "${_mode} ${_layout}: the receiver's ${_hook} did not run"
      done
    done
  done
}
