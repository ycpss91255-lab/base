#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  WF=/source/.github/workflows/self-test.yaml
  TEMPLATE=/source/.github/pull_request_template.md
  GEN=/source/script/release/changelog_generate.sh
  STEP="Check the PR's changelog section"
  assert_spec_subject "${WF}" "the self-test workflow"
  assert_spec_subject "${TEMPLATE}" "the pull request template"
  assert_spec_subject "${GEN}" "the changelog generator"
  RUNNER_TEMP="${BATS_TEST_TMPDIR}/runner"
  mkdir -p "${RUNNER_TEMP}" "${BATS_TEST_TMPDIR}/bin"
  export RUNNER_TEMP REPO=o/r PR_NUMBER=7 GH_TOKEN=x
  export PR_JSON="${BATS_TEST_TMPDIR}/pr.json" PR_FILES="${BATS_TEST_TMPDIR}/files"
  cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$*" in
  "api repos/o/r/pulls/7") cat "${PR_JSON}" ;;
  "api --paginate repos/o/r/pulls/7/files --jq .[].filename") cat "${PR_FILES}" ;;
  *) echo "unexpected gh $*" >&2; exit 9 ;;
esac
GH
  chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
}

_step() {
  STEP="${STEP}" yq -r ".jobs.single-issue-pr.steps[] | select(.name == strenv(STEP)) | ${1}" "${WF}"
}

_run_step() {
  jq -n --arg t "${1}" --arg b "${2}" '{title: $t, body: $b}' > "${PR_JSON}"
  printf '%s\n' "${3}" > "${PR_FILES}"
  _step .run > "${BATS_TEST_TMPDIR}/step.sh"
  [[ -s "${BATS_TEST_TMPDIR}/step.sh" ]] || fail "no step named '${STEP}'"
  cd /source || return 1
  run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
}

@test "self-test.yaml: single-issue-pr checks the changelog section on a pull request only (base#2206)" {
  run _step .if
  assert_output "github.event_name == 'pull_request'"
  run _step .continue-on-error
  assert_output null
}

@test "self-test.yaml: the changelog step reads the live title, body and files (base#2206)" {
  _run_step 'fix: a' $'Closes #9\n\n## Changelog\n\n修正 a。' 'script/a.sh'
  assert_success
  assert_output --partial '- 修正 a。'
  _run_step '修正 a' $'Closes #9\n\n## Changelog\n\n修正 a。' 'script/a.sh'
  assert_failure
  assert_output --partial 'maps to no category'
  _run_step 'fix: a' $'## Changelog\n\n修正 a。' 'doc/changelog/v0.43.md'
  assert_failure
  assert_output --partial 'not both'
}

@test "self-test.yaml: a PR that still hand-writes its entry passes the changelog step (base#2206)" {
  _run_step '修正 a' $'Closes #9\n\n## 變更\n\n- 內容' 'doc/changelog/v0.43.md'
  assert_success
  jq -n '{title: "fix: a", body: null}' > "${PR_JSON}"
  run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" bash -e "${BATS_TEST_TMPDIR}/step.sh"
  assert_success
}

@test "self-test.yaml: a PR with no section or an empty one passes and the step says it adds no entry (base#3280)" {
  local _body
  for _body in 'Closes #9' $'Closes #9\n\n## Changelog\n' \
      $'Closes #9\n\n## Changelog\n\n<!-- 說明 -->\n\n## 變更\n\n- 內容'; do
    _run_step '修正 a' "${_body}" 'script/a.sh'
    assert_success
    assert_output --partial 'adds no changelog entry'
  done
}

@test "pull_request_template: holds an empty changelog section that adds no entry (base#2206)" {
  run grep -cx '## Changelog' "${TEMPLATE}"
  assert_output 1
  run "${GEN}" check '修正 a' "${TEMPLATE}"
  assert_success
  assert_output --partial 'adds no changelog entry'
}

@test "self-test.yaml: a badly written section fails the changelog step, which says how to write it (base#3280)" {
  _run_step 'fix: a' $'Closes #9\n\n### Changelog\n\n修正 a。' 'script/a.sh'
  assert_failure
  assert_output --partial "write '## Changelog'"
  _run_step 'fix: a' $'Closes #9\n\n## Changelog\n\n- 修正 a。' 'script/a.sh'
  assert_failure
  assert_output --partial 'an entry is one plain paragraph'
  _run_step '修正 a' $'Closes #9\n\n## Changelog\n\n修正 a。' 'script/a.sh'
  assert_failure
  assert_output --partial "put 'Category: X' first in the section"
  _run_step '修正 a' $'Closes #9\n\n## Changelog\n\nCategory: Removed\n移除 a。' 'script/a.sh'
  assert_success
  assert_output --partial 'under Removed'
}

@test "self-test.yaml: the changelog step is given the token, the repo and the number of its own PR (base#3280)" {
  run _step .env.GH_TOKEN
  assert_output '${{ github.token }}'
  run _step .env.REPO
  assert_output '${{ github.repository }}'
  run _step .env.PR_NUMBER
  assert_output '${{ github.event.pull_request.number }}'
}
