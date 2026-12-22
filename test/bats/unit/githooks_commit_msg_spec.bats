#!/usr/bin/env bats
#
# Unit tests for the tracked commit-msg hook: .githooks/commit-msg and its
# body script/githooks/commit-msg.sh. Every case runs in a throwaway git
# repo with HOME pointed at a scratch dir, so no real config is read or
# written. The hook is reached through `core.hooksPath`, the same way an
# installed checkout reaches it.
#
# The marker strings are assembled at run time from fragments, so this file
# never carries a complete one: a scanner over the tree must not flag the
# spec that defines what it scans for.
#
# why: Unit tests for the local commit-msg hook (`.githooks/commit-msg`),
# which refuses a commit whose final message carries an AI attribution
# marker. git hands the hook the final message, so one check covers `-m`,
# `-F`, `--amend` and the editor alike; the cases below hold each entry
# point to that, and hold the hook to leaving ordinary messages alone.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  HOOKS_DIR="/source/.githooks"
  HOOK="${HOOKS_DIR}/commit-msg"

  SCRATCH="$(mktemp -d)"
  export HOME="${SCRATCH}/home"
  mkdir -p "${HOME}"
  export GIT_CONFIG_NOSYSTEM=1
  unset GIT_CONFIG_GLOBAL

  REPO="${SCRATCH}/repo"
  git init -q "${REPO}"

  # Fragments, joined only here: no complete marker is written in the file.
  AI_NAME="Cl""aude"
  AI_ADDR="noreply@""anthropic"".com"
  CO_AUTHOR="Co-Authored-By: ${AI_NAME} Opus 5 <${AI_ADDR}>"
  GENERATED_BRACKETED="Generated with [${AI_NAME}]"
  GENERATED_PLAIN="Generated with ${AI_NAME} Code"
  CO_AUTHOR_ADDR_ONLY="co-authored-by: Bot <${AI_ADDR}>"
}

teardown() {
  if [[ -n "${SCRATCH:-}" ]]; then
    rm -rf "${SCRATCH}"
  fi
}

# _git <args...> -- git in the fixture repo with the tracked hooks active.
_git() {
  git -C "${REPO}" -c core.hooksPath="${HOOKS_DIR}" \
    -c user.name=fixture -c user.email=fixture@example.invalid \
    -c commit.gpgSign=false "$@"
}

# _try_commit <git commit args...> -- run `git commit` through the hooks,
# keeping stderr apart so the refusal text can be asserted on.
_try_commit() {
  run --separate-stderr _git commit -q --allow-empty "$@"
}

# _head -- the fixture repo's HEAD sha, or empty when there is no commit.
_head() {
  git -C "${REPO}" rev-parse -q --verify HEAD || true
}

# _msg <lines...> -- a commit message: a subject, a blank line, the rest.
_msg() {
  printf '%s\n\n' "${1}"
  shift
  [[ $# -eq 0 ]] || printf '%s\n' "$@"
}

# why: The baseline every other case leans on: with the hook installed, an
# ordinary message still commits. It also pins that the hook is executable,
# because git skips a non-executable hook without a word and every refusal
# below would then quietly stop happening.
@test "commit-msg: a message without a marker commits (base#2485)" {
  assert_spec_subject "${HOOK}" "the tracked commit-msg hook"
  [[ -x "${HOOK}" ]] || fail "${HOOK} is not executable: git would skip it silently"
  _try_commit -m "feat: 新增一般功能"
  assert_success
  [[ -n "$(_head)" ]] || fail "no commit was created"
  assert_equal "$(git -C "${REPO}" log -1 --format=%s)" "feat: 新增一般功能"
}

# why: The trailer the issue exists for. The refusal has to name what it
# hit and say to remove it, or the author is left guessing which line of a
# long message is the problem.
@test "commit-msg: a co-author trailer naming the AI is refused (base#2485)" {
  _try_commit -m "$(_msg "feat: 新增功能" "${CO_AUTHOR}")"
  assert_failure
  [[ -z "$(_head)" ]] || fail "a commit was created despite the marker"
  [[ "${stderr}" == *"${AI_NAME}"* ]] || fail "stderr does not name the marker: ${stderr}"
  [[ "${stderr}" == *"移除"* ]] || fail "stderr does not say to remove it: ${stderr}"
}

# why: The footer form is the other marker tools append. Both spellings of
# it, bracketed and plain, are in the marker set, so both are held here.
@test "commit-msg: a generated-with footer is refused, bracketed or not (base#2485)" {
  local _footer
  for _footer in "${GENERATED_BRACKETED}" "${GENERATED_PLAIN}"; do
    _try_commit -m "$(_msg "docs: 更新說明" "${_footer}")"
    assert_failure
    [[ -z "$(_head)" ]] || fail "a commit was created despite: ${_footer}"
    [[ "${stderr}" == *"${AI_NAME}"* ]] || fail "stderr does not name the marker: ${stderr}"
    [[ "${stderr}" == *"移除"* ]] || fail "stderr does not say to remove it: ${stderr}"
  done
}

# why: The address is the marker, not the display name: a renamed co-author
# with the vendor's noreply address is the same attribution. Lowercase
# holds the case-insensitive half of the rule.
@test "commit-msg: a lowercase co-author trailer with the vendor address is refused (base#2485)" {
  _try_commit -m "$(_msg "fix: 修正錯誤" "${CO_AUTHOR_ADDR_ONLY}")"
  assert_failure
  [[ -z "$(_head)" ]] || fail "a commit was created despite the address"
  [[ "${stderr}" == *"移除"* ]] || fail "stderr does not say to remove it: ${stderr}"
}

# why: The reason the check is a commit-msg hook at all: the message from a
# file and the message of an amend reach it the same way, so neither is a
# way around it. An amend that slipped through would rewrite a clean commit
# into a marked one.
@test "commit-msg: the same marked message is refused through -F and --amend (base#2485)" {
  local _file="${SCRATCH}/msg.txt"
  _msg "feat: 新增功能" "${CO_AUTHOR}" > "${_file}"

  _try_commit -F "${_file}"
  assert_failure
  [[ -z "$(_head)" ]] || fail "-F created a commit despite the marker"

  _try_commit -m "feat: 乾淨的提交"
  assert_success
  local _before
  _before="$(_head)"

  _try_commit --amend -m "$(cat "${_file}")"
  assert_failure
  assert_equal "$(_head)" "${_before}"
  assert_equal "$(git -C "${REPO}" log -1 --format=%s)" "feat: 乾淨的提交"
}

# why: A message about the tooling is not attribution. A hook that matched
# on a bare word or path would refuse the commits that document the hooks
# themselves.
@test "commit-msg: a message that only mentions a path is not refused (base#2485)" {
  assert_spec_subject "${HOOK}" "the tracked commit-msg hook"
  _try_commit -m "docs: 說明 .claude/hooks 的用途"
  assert_success
  [[ -n "$(_head)" ]] || fail "no commit was created"
}

# why: The hook's own contract, outside git: exit 1 on a marker and 0
# without one. Callers other than git (a CI check, a wrapper) rely on the
# exact status, not just non-zero.
@test "commit-msg: called directly, exits 1 on a marker and 0 without one (base#2485)" {
  local _marked="${SCRATCH}/marked.txt" _clean="${SCRATCH}/clean.txt"
  _msg "feat: 新增功能" "${CO_AUTHOR}" > "${_marked}"
  _msg "feat: 新增功能" "Signed-off-by: fixture <fixture@example.invalid>" > "${_clean}"

  run --separate-stderr bash -c 'cd "$1" && "$2" "$3"' _ "${REPO}" "${HOOK}" "${_marked}"
  assert_failure 1

  run --separate-stderr bash -c 'cd "$1" && "$2" "$3"' _ "${REPO}" "${HOOK}" "${_clean}"
  assert_success
}
