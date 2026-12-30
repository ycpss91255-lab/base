#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  SCRIPT=/source/script/ci/verify_tag_current.sh
  WF=/source/.github/workflows/self-test.yaml
  RTT_WF=/source/.github/workflows/release-test-tools.yaml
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

_merge_step_index() {
  EXPR="$1" yq '.jobs.merge.steps | to_entries | .[] | select(((.value.run // .value.uses // "") | split("\n") | map(select(test("^[[:space:]]*#") | not)) | join("\n")) | test(strenv(EXPR))) | .key' "${RTT_WF}"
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

@test "release-test-tools.yaml: the last step before manifest creation asks whether the tag moved on tag pushes, and its refusal stops the job (base#2937)" {
  local _checkout _check _publish _if _shell _key _kind
  _checkout="$(_merge_step_index '^actions/checkout@')"
  _check="$(_merge_step_index 'script/ci/verify_tag_current\.sh')"
  _publish="$(_merge_step_index 'imagetools[[:space:]]+create')"
  [[ "${_checkout}" =~ ^[0-9]+$ ]] || fail "expected one checkout step, got '${_checkout}'"
  [[ "${_publish}" =~ ^[0-9]+$ ]] || fail "expected one publish step, got '${_publish}'"
  [[ "${_check}" =~ ^[0-9]+$ ]] || fail "no merge step runs script/ci/verify_tag_current.sh"
  (( _checkout < _check )) || fail "the tag check is step ${_check}, before checkout step ${_checkout}"
  (( _check == _publish - 1 )) || fail "the tag check is step ${_check}, the publish is step ${_publish}"

  _if="$(I="${_check}" yq '.jobs.merge.steps[env(I)].if // ""' "${RTT_WF}")"
  assert_equal "${_if}" "startsWith(github.ref, 'refs/tags/')"
  for _key in continue-on-error env working-directory; do
    [[ "$(I="${_check}" K="${_key}" yq '.jobs.merge.steps[env(I)] | has(strenv(K))' "${RTT_WF}")" == false ]] \
      || fail "the tag check sets '${_key}:'"
  done
  _shell="$(I="${_check}" yq '.jobs.merge.steps[env(I)].shell // ""' "${RTT_WF}")"
  [[ -z "${_shell}" || "${_shell}" == bash ]] || fail "the tag check sets shell '${_shell}'"
  [[ "$(yq '.jobs.merge | has("continue-on-error")' "${RTT_WF}")" == false ]] \
    || fail "the merge job sets continue-on-error:"
  [[ "$(I="${_publish}" yq '.jobs.merge.steps[env(I)] | has("if")' "${RTT_WF}")" == false ]] \
    || fail "the publish step has its own if:, so it can run after a refusal"

  I="${_check}" yq '.jobs.merge.steps[env(I)].run' "${RTT_WF}" > "${BATS_TEST_TMPDIR}/step.sh"
  mkdir -p script/ci
  cp -p /source/script/ci/verify_tag_current.sh /source/script/ci/retry.sh script/ci/
  for _kind in light annotated; do
    _tag "${_kind}" "${CHECKED}"
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
    assert_success
    _tag "${_kind}" "${OTHER}"
    run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
    assert_failure 1
    assert_output --partial "${OTHER}"
  done
  git -C "${REMOTE}" tag -d v1.2.3 >/dev/null
  run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
  assert_failure 1
  assert_output --partial 'no longer exists'
  _tag light "${CHECKED}"
  git remote set-url origin "file://${BATS_TEST_TMPDIR}/missing"
  run env GITHUB_REF=refs/tags/v1.2.3 GITHUB_SHA="${CHECKED}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
  assert_failure 1
  assert_output --partial 'could not be read'
}
