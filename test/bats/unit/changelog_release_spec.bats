#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  WF=/source/.github/workflows/self-test.yaml
  assert_spec_subject "${WF}" "the self-test workflow"
  export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
  printf '[user]\n\tname = t\n\temail = t@t\n[init]\n\tdefaultBranch = main\n' > "${GIT_CONFIG_GLOBAL}"
  REPO="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${REPO}/script/release" "${REPO}/doc/changelog"
  cp /source/script/release/{changelog_generate,changelog_categories,tag_format}.sh "${REPO}/script/release/"
  git init -q "${REPO}"
  cd "${REPO}" || return 1
  _merge 1 'chore: release v1.0.0-rc1' v1.0.0-rc1 '- 舊的。 (#0)'
  git tag -a -m rc1 v1.0.0-rc1
  _merge 2 'fix: two' v1.0.0-rc1 '- 舊的。 (#0)' '## Changelog' '' '第二個修正。'
}

_merge() {
  local _number="${1}" _title="${2}" _version="${3}" _entry="${4}"
  shift 4
  printf '%s\n' "${_version}" > .version
  printf '%s\n' "## [${_version}] - 2026-01-01" '' '### Fixed' '' "${_entry}" > doc/changelog/v1.0.md
  [[ "${_version}" == v1.0.0-rc1 ]] \
    || printf '%s\n' '' '## [v1.0.0-rc1] - 2026-01-01' '' '### Fixed' '' '- 舊的。 (#0)' >> doc/changelog/v1.0.md
  git add -A
  { printf '%s (#%s)\n\n' "${_title}" "${_number}"; printf '%s\n' 'Closes #9' '' "$@"; } \
    | git commit -q --allow-empty -F -
}

_index_of() {
  JOB="${1}" PATTERN="${2}" yq '.jobs[strenv(JOB)].steps | to_entries | .[]
    | select((.value.run // .value.uses // "") | test(strenv(PATTERN))) | .key' "${WF}" | head -1
}

_run_block() {
  local _index
  _index="$(_index_of "${1}" 'changelog_generate\.sh')"
  [[ -n "${_index}" ]] || fail "job ${1} never runs changelog_generate.sh"
  JOB="${1}" I="${_index}" yq '.jobs[strenv(JOB)].steps[env(I)].run' "${WF}" > "${BATS_TEST_TMPDIR}/step.sh"
  run bash -e "${BATS_TEST_TMPDIR}/step.sh"
}

_checkout_tag() {
  git tag -a -m release v1.0.0-rc2
  GITHUB_SHA="$(git rev-parse HEAD)"
  git init -q "${BATS_TEST_TMPDIR}/ci"
  cd "${BATS_TEST_TMPDIR}/ci" || return 1
  git remote add origin "file://${REPO}"
  git fetch -q --no-tags --depth 1 origin "+${GITHUB_SHA}:refs/tags/v1.0.0-rc2"
  git checkout -q v1.0.0-rc2
  export GITHUB_REF_NAME=v1.0.0-rc2 GITHUB_SHA
}

@test "self-test.yaml: release refuses a tag whose changelog lacks a merged PR (base#2206)" {
  _merge 3 'chore: release v1.0.0-rc2' v1.0.0-rc2 '- 別的條目，提到 #2。 (#8)'
  _checkout_tag
  _run_block release
  assert_failure
  assert_output --partial '#2 fix: two'
}

@test "self-test.yaml: release passes a tag whose changelog holds every merged PR (base#2206)" {
  _merge 3 'chore: release v1.0.0-rc2' v1.0.0-rc2 '- 第二個修正。 (#2)'
  _checkout_tag
  _run_block release
  assert_success
}

@test "self-test.yaml: the changelog check runs before the release is published (base#2206)" {
  local _check _publish
  _check="$(_index_of release 'changelog_generate\.sh verify')"
  _publish="$(_index_of release '^softprops/action-gh-release@')"
  [[ -n "${_check}" && -n "${_publish}" ]] || fail "check='${_check}' publish='${_publish}'"
  (( _check < _publish )) || fail "check is step ${_check}, publish is step ${_publish}"
}

@test "self-test.yaml: release-checks refuses the missing entry before any tag exists (base#2206)" {
  _merge 3 'chore: release v1.0.0-rc2' v1.0.0-rc2 '- 別的。 (#8)'
  _run_block release-gate
  assert_failure
  assert_output --partial '#2 fix: two'
  _merge 4 'docs: fix the section' v1.0.0-rc2 '- 第二個修正。 (#2)'
  _run_block release-gate
  assert_success
}

@test "self-test.yaml: release-checks has nothing to check between releases (base#2206)" {
  _run_block release-gate
  assert_success
  assert_output --partial 'v1.0.0-rc1 is already tagged'
}

@test "self-test.yaml: release-gate reads the changelog on a release run only, with full history (base#2206)" {
  local _want _check _checkout
  _want="needs.classify.outputs.select_mutation_roster == 'true' && needs.classify.outputs.select_config_gen_redpath == 'true'"
  _check="$(_index_of release-gate 'changelog_generate\.sh')"
  _checkout="$(_index_of release-gate '^actions/checkout@')"
  [[ -n "${_check}" && -n "${_checkout}" ]] || fail "check='${_check}' checkout='${_checkout}'"
  run env I="${_check}" yq '.jobs.release-gate.steps[env(I)].if' "${WF}"
  assert_output "${_want}"
  run env I="${_checkout}" yq '.jobs.release-gate.steps[env(I)].if' "${WF}"
  assert_output "${_want}"
  run env I="${_checkout}" yq '.jobs.release-gate.steps[env(I)].with.fetch-depth' "${WF}"
  assert_output 0
}
