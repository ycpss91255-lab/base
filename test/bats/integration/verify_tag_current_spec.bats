#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  SCRIPT=/source/script/ci/verify_tag_current.sh
  WF=/source/.github/workflows/self-test.yaml
  create_mock_dir
  mock_cmd sleep 'exit 0'
  REMOTE="${BATS_TEST_TMPDIR}/remote"
  WORK="${BATS_TEST_TMPDIR}/work"
  git init -q -b main "${REMOTE}"
  git -C "${REMOTE}" config user.email test@example.com
  git -C "${REMOTE}" config user.name test
  git -C "${REMOTE}" commit -q --allow-empty -m A
  CHECKED="$(git -C "${REMOTE}" rev-parse HEAD)"
  git -C "${REMOTE}" commit -q --allow-empty -m B
  OTHER="$(git -C "${REMOTE}" rev-parse HEAD)"
  git init -q "${WORK}"
  git -C "${WORK}" remote add origin "file://${REMOTE}"
  cd "${WORK}"
}

teardown() {
  cleanup_mock_dir
}

_tag() {
  case "$1" in
    light) git -C "${REMOTE}" tag -f v1.2.3 "$2" ;;
    annotated) git -C "${REMOTE}" tag -f -a -m release v1.2.3 "$2" ;;
  esac
}

_verify() {
  run --separate-stderr env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash "${SCRIPT}"
}

_assert_refused() {
  assert_failure 1
  assert_output ''
  [[ "${stderr}" == *"::error::"*"$1"* ]] || fail "the refusal does not say '$1': ${stderr}"
  [[ "${stderr}" == *"not a re-run"* ]] || fail "the refusal does not say how to release: ${stderr}"
}

_step_index() {
  EXPR="$1" yq '.jobs.release.steps | to_entries | .[] | select((.value.run // .value.uses) | test(strenv(EXPR))) | .key' "${WF}"
}

@test "verify_tag_current.sh: a tag that still points at the checked commit is admitted (base#2856)" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    _verify
    assert_success
  done
}

@test "verify_tag_current.sh: a tag that now points at another commit is refused, naming both commits (base#2856)" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${OTHER}"
    _verify
    _assert_refused "${OTHER}"
    _assert_refused "${CHECKED}"
  done
}

@test "verify_tag_current.sh: a deleted tag is refused, even when a branch ends in the same name (base#2856)" {
  _verify
  _assert_refused 'refs/tags/v1.2.3 no longer exists'
  git -C "${REMOTE}" branch refs/tags/v1.2.3 "${CHECKED}"
  _verify
  _assert_refused 'refs/tags/v1.2.3 no longer exists'
}

@test "verify_tag_current.sh: tags that cannot be read are refused, not taken as unchanged (base#2856)" {
  _tag light "${CHECKED}"
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  _verify
  assert_failure 1
  assert_output ''
  [[ "${stderr}" == *"::error::"*"could not be read"*"re-run this run"* ]] \
    || fail "the refusal does not say to re-run: ${stderr}"
  [[ "${stderr}" != *"not a re-run"* ]] || fail "the refusal says the tag moved: ${stderr}"
}

@test "verify_tag_current.sh: the tags are asked for three times before it gives up (base#2856)" {
  _tag light "${CHECKED}"
  mock_cmd git '
    [[ "$1" != ls-remote ]] || echo asked >> "'"${BATS_TEST_TMPDIR}"'/calls"
    exit 128'
  _verify
  assert_failure 1
  run cat "${BATS_TEST_TMPDIR}/calls"
  assert_output $'asked\nasked\nasked'
}

@test "verify_tag_current.sh: a reply cut off by a failure is dropped before the retry (base#2856)" {
  local _git
  _git="$(command -v git)"
  _tag light "${CHECKED}"
  mock_cmd git '
    if [[ "$1" == ls-remote && ! -e "'"${BATS_TEST_TMPDIR}"'/failed" ]]; then
      touch "'"${BATS_TEST_TMPDIR}"'/failed"
      printf "%s\t%s\n" "'"${OTHER}"'" "refs/tags/v1.2.3^{}"
      exit 128
    fi
    exec "'"${_git}"'" "$@"'
  _verify
  assert_success
  [ -e "${BATS_TEST_TMPDIR}/failed" ] || fail "the first call never failed, so no retry was tried"
}

@test "verify_tag_current.sh: a ref that is not a tag is refused (base#2856)" {
  run --separate-stderr env GITHUB_REF=refs/heads/main GITHUB_SHA="${OTHER}" bash "${SCRIPT}"
  _assert_refused 'refs/heads/main is not a tag'
}

@test "self-test.yaml: the last step before the Release asks whether the tag moved, and its refusal stops the job (base#2856)" {
  local _check _publish _key _kind
  _check="$(_step_index 'script/ci/verify_tag_current\.sh')"
  _publish="$(_step_index '^softprops/action-gh-release@')"
  [[ "${_publish}" =~ ^[0-9]+$ ]] || fail "expected one publish step, got '${_publish}'"
  [[ "${_check}" =~ ^[0-9]+$ ]] || fail "no release step runs script/ci/verify_tag_current.sh"
  (( _check == _publish - 1 )) || fail "the tag check is step ${_check}, the publish is step ${_publish}"
  for _key in if continue-on-error shell env working-directory; do
    [[ "$(I="${_check}" K="${_key}" yq '.jobs.release.steps[env(I)] | has(strenv(K))' "${WF}")" == false ]] \
      || fail "the tag check sets '${_key}:'"
  done
  [[ "$(I="${_publish}" yq '.jobs.release.steps[env(I)] | has("if")' "${WF}")" == false ]] \
    || fail "the publish step has its own if:, so it can run after a refusal"

  I="${_check}" yq '.jobs.release.steps[env(I)].run' "${WF}" > "${BATS_TEST_TMPDIR}/step.sh"
  mkdir -p script/ci
  cp /source/script/ci/verify_tag_current.sh /source/script/ci/retry.sh script/ci/
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
    assert_success
    _tag "${_kind}" "${OTHER}"
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
    assert_failure
  done
}

_tag_name() {
  case "$1" in
    light) git -C "${REMOTE}" tag -f "$2" "$3" ;;
    annotated) git -C "${REMOTE}" tag -f -a -m release "$2" "$3" ;;
  esac
}

_verify_release() {
  run --separate-stderr env GITHUB_REF="$1" GITHUB_SHA="${3:-${CHECKED}}" RELEASE_TAG="$2" bash "${SCRIPT}"
}

_assert_direct_refused() {
  assert_failure 1
  assert_output ''
  [[ "${stderr}" == *"::error::"*"$1"* ]] || fail "the refusal does not say '$1': ${stderr}"
  [[ "${stderr}" != *"not a re-run"* ]] || fail "the refusal says not a re-run: ${stderr}"
  [[ "${stderr}" != *"the run that the current tag started"* ]] \
    || fail "the refusal points to a tag-started run: ${stderr}"
  [[ "${stderr,,}" == *"version"* ]] || fail "the refusal does not suggest another version: ${stderr}"
  [[ "${stderr,,}" == *"commit"* ]] || fail "the refusal does not mention the tag commit: ${stderr}"
  [[ "${stderr,,}" =~ publish|release ]] || fail "the refusal does not say how to release: ${stderr}"
}

_assert_unreadable() {
  assert_failure 1
  assert_output ''
  [[ "${stderr}" == *"::error::"*"could not be read"*"re-run this run"* ]] \
    || fail "the refusal does not say to re-run: ${stderr}"
  [[ "${stderr}" != *"not a re-run"* ]] || fail "the refusal says the tag moved: ${stderr}"
}

@test "verify_tag_current.sh: a direct call with RELEASE_TAG admits a tag that does not exist yet" {
  _verify_release refs/heads/main v1.2.3
  assert_success
  assert_output ''
  git -C "${REMOTE}" branch refs/tags/v1.2.3 "${OTHER}"
  _verify_release refs/heads/main v1.2.3
  assert_success
  assert_output ''
}

@test "verify_tag_current.sh: a direct call with RELEASE_TAG admits a tag that points at the checked commit" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    _verify_release refs/heads/main v1.2.3
    assert_success
    assert_output ''
  done
}

@test "verify_tag_current.sh: a direct call with RELEASE_TAG refuses a tag pointing at another commit, naming both commits" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${OTHER}"
    _verify_release refs/heads/main v1.2.3
    _assert_direct_refused "refs/tags/v1.2.3"
    _assert_direct_refused "${OTHER}"
    _assert_direct_refused "${CHECKED}"
  done
}

@test "verify_tag_current.sh: a direct call with RELEASE_TAG refuses when origin cannot be read" {
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  _verify_release refs/heads/main v1.2.3
  _assert_unreadable
}

@test "verify_tag_current.sh: a tag run with matching RELEASE_TAG admits a tag pointing at the checked commit" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    _verify_release refs/tags/v1.2.3 v1.2.3
    assert_success
    assert_output ''
  done
}

@test "verify_tag_current.sh: a tag run with matching RELEASE_TAG refuses a moved tag, naming both commits" {
  local _kind
  for _kind in light annotated; do
    _tag "${_kind}" "${OTHER}"
    _verify_release refs/tags/v1.2.3 v1.2.3
    _assert_refused "refs/tags/v1.2.3"
    _assert_refused "${OTHER}"
    _assert_refused "${CHECKED}"
  done
}

@test "verify_tag_current.sh: a tag run with matching RELEASE_TAG refuses a deleted tag" {
  _verify_release refs/tags/v1.2.3 v1.2.3
  _assert_refused 'refs/tags/v1.2.3 no longer exists'
  git -C "${REMOTE}" branch refs/tags/v1.2.3 "${CHECKED}"
  _verify_release refs/tags/v1.2.3 v1.2.3
  _assert_refused 'refs/tags/v1.2.3 no longer exists'
}

@test "verify_tag_current.sh: a tag run with matching RELEASE_TAG refuses when origin cannot be read" {
  _tag light "${CHECKED}"
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  _verify_release refs/tags/v1.2.3 v1.2.3
  _assert_unreadable
}

@test "verify_tag_current.sh: RELEASE_TAG differing from GITHUB_REF checks RELEASE_TAG and allows it to be absent or match" {
  local _kind
  _tag_name light v1.0.0 "${OTHER}"
  _verify_release refs/tags/v1.0.0 v1.2.3
  assert_success
  assert_output ''
  for _kind in light annotated; do
    _tag_name "${_kind}" v1.2.3 "${CHECKED}"
    _verify_release refs/tags/v1.0.0 v1.2.3
    assert_success
    assert_output ''
  done
}

@test "verify_tag_current.sh: RELEASE_TAG differing from GITHUB_REF refuses when RELEASE_TAG points at another commit or cannot be read" {
  local _kind
  _tag_name light v1.0.0 "${CHECKED}"
  for _kind in light annotated; do
    _tag_name "${_kind}" v1.2.3 "${OTHER}"
    _verify_release refs/tags/v1.0.0 v1.2.3
    _assert_direct_refused "refs/tags/v1.2.3"
    _assert_direct_refused "${OTHER}"
    _assert_direct_refused "${CHECKED}"
  done
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  _verify_release refs/tags/v1.0.0 v1.2.3
  _assert_unreadable
}

@test "verify_tag_current.sh: an empty RELEASE_TAG keeps the unset tag-ref behaviour and messages" {
  _verify_release refs/heads/main ""
  _assert_refused 'refs/heads/main is not a tag'
  _tag light "${CHECKED}"
  _verify_release refs/tags/v1.2.3 ""
  assert_success
  assert_output ''
  _tag light "${OTHER}"
  _verify_release refs/tags/v1.2.3 ""
  _assert_refused "${OTHER}"
  _assert_refused "${CHECKED}"
}

_worker_step_index() {
  EXPR="$1" yq '.jobs.release.steps | to_entries | .[] | select((.value.run // .value.uses) | test(strenv(EXPR))) | .key' \
    /source/.github/workflows/release-worker.yaml
}

@test "release-worker.yaml: the last step before the Release verifies RELEASE_TAG and its refusal stops the job" {
  local _wf _check _publish _key _env_keys _env_val _kind
  _wf=/source/.github/workflows/release-worker.yaml
  _check="$(_worker_step_index 'script/ci/verify_tag_current\.sh')"
  _publish="$(_worker_step_index '^softprops/action-gh-release@')"
  [[ "${_publish}" =~ ^[0-9]+$ ]] || fail "expected one publish step, got '${_publish}'"
  [[ "${_check}" =~ ^[0-9]+$ ]] || fail "no release step runs script/ci/verify_tag_current.sh"
  (( _check == _publish - 1 )) || fail "the tag check is step ${_check}, the publish is step ${_publish}"
  for _key in if continue-on-error shell working-directory; do
    [[ "$(I="${_check}" K="${_key}" yq '.jobs.release.steps[env(I)] | has(strenv(K))' "${_wf}")" == false ]] \
      || fail "the tag check sets '${_key}:'"
  done
  [[ "$(I="${_publish}" yq '.jobs.release.steps[env(I)] | has("if")' "${_wf}")" == false ]] \
    || fail "the publish step has its own if:, so it can run after a refusal"
  [[ "$(I="${_check}" yq '.jobs.release.steps[env(I)] | has("env")' "${_wf}")" == true ]] \
    || fail "the tag check does not set env:"
  _env_keys="$(I="${_check}" yq '.jobs.release.steps[env(I)].env | keys | .[]' "${_wf}")"
  assert_equal "${_env_keys}" "RELEASE_TAG"
  _env_val="$(I="${_check}" yq '.jobs.release.steps[env(I)].env.RELEASE_TAG' "${_wf}")"
  assert_equal "${_env_val}" '${{ steps.version.outputs.version }}'

  I="${_check}" yq '.jobs.release.steps[env(I)].run' "${_wf}" > "${BATS_TEST_TMPDIR}/worker_step.sh"
  run grep -F '${{' "${BATS_TEST_TMPDIR}/worker_step.sh"
  assert_failure 1
  mkdir -p .release-base/script/ci
  cp /source/script/ci/verify_tag_current.sh /source/script/ci/retry.sh .release-base/script/ci/
  run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
  assert_success
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_success
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_success
    _tag "${_kind}" "${OTHER}"
    run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_failure
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_failure
  done
  git -C "${REMOTE}" tag -d v1.2.3
  run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
  assert_failure
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" "${_env_keys}=v1.2.3" bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
  assert_failure
}

@test "verify_tag_current.sh: only the exact tag ref of RELEASE_TAG counts as its tag run, not a ref with a similar name" {
  local _ref _kind
  for _ref in refs/heads/v1.2.3 refs/tags/v1.2.3-rc1 refs/tags/old/v1.2.3; do
    _verify_release "${_ref}" v1.2.3
    assert_success
    assert_output ''
    for _kind in light annotated; do
      _tag "${_kind}" "${OTHER}"
      _verify_release "${_ref}" v1.2.3
      _assert_direct_refused "${OTHER}"
      _assert_direct_refused "${CHECKED}"
    done
    git -C "${REMOTE}" tag -d v1.2.3
  done
}

@test "release-worker.yaml: the tag check reads the tags of the calling repo, not those of the base checkout" {
  local _check _base _kind
  _check="$(_worker_step_index 'script/ci/verify_tag_current\.sh')"
  [[ "${_check}" =~ ^[0-9]+$ ]] || fail "no release step runs script/ci/verify_tag_current.sh"
  I="${_check}" yq '.jobs.release.steps[env(I)].run' /source/.github/workflows/release-worker.yaml \
    > "${BATS_TEST_TMPDIR}/worker_step.sh"
  _base="${BATS_TEST_TMPDIR}/base"
  git init -q --bare "${_base}"
  git init -q .release-base
  git -C .release-base remote add origin "file://${_base}"
  mkdir -p .release-base/script/ci
  cp /source/script/ci/verify_tag_current.sh /source/script/ci/retry.sh .release-base/script/ci/

  git -C "${REMOTE}" push -q "${_base}" "${OTHER}:refs/tags/v1.2.3"
  run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" RELEASE_TAG=v1.2.3 bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
  assert_success
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" RELEASE_TAG=v1.2.3 bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_success
  done

  git -C "${REMOTE}" push -q -f "${_base}" "${CHECKED}:refs/tags/v1.2.3"
  for _kind in light annotated; do
    _tag "${_kind}" "${OTHER}"
    run env GITHUB_REF=refs/heads/main GITHUB_SHA="${CHECKED}" RELEASE_TAG=v1.2.3 bash -e "${BATS_TEST_TMPDIR}/worker_step.sh"
    assert_failure 1
    assert_output --partial "${OTHER}"
  done
}
