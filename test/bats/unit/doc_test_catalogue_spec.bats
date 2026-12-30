#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
}

_lint_document() {
  _load_catalogue
  cp "/source/doc/test/$1" "${REPO_ROOT}/doc/test/"
  run _run_doc_catalogue
  assert_success
}

@test "doc/test: no document carries a per-test catalogue or a test count (base#2643)" {
  local -a _docs=(/source/doc/test/*.md)
  [ "${#_docs[@]}" -ge 6 ] || fail "read ${#_docs[@]} documents under doc/test"
  _load_catalogue
  cp "${_docs[@]}" "${REPO_ROOT}/doc/test/"
  run _run_doc_catalogue
  assert_success
}

_reject_catalogue() {
  local _line
  local -a _lines=()
  mapfile -t _lines
  [ "${#_lines[@]}" -gt 0 ] || fail "no catalogue lines to check"
  for _line in "${_lines[@]}"; do
    printf '%s\n' "${_line}" > "${REPO_ROOT}/doc/test/unit.md"
    run _run_doc_catalogue
    assert_failure 1
    assert_output --partial "doc/test/unit.md:1:${_line}"
  done
}

@test "doc/test: each shape the removed catalogue had is recognised (base#2643)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
<!-- generated: catalogue sections -->
<!-- /generated -->
### test/bats/unit/lib_spec.bats (54)
| Test | Description |
### test/bats/unit/lib_spec.bats (5 tests)
| `a test` | - |
| `a test` | what it protects |
Unit specs: 648 tests.
Integration specs under `test/bats/integration/`: **648 tests**.
1 test
**1 test**
**648**
| Count |
| lib_spec.bats | 54 tests |
| lib_spec.bats | **54** |
The unit level has 648 tests
in the 648 figure
System (12) and smoke (3)
EOF
}

@test "doc/test/TEST.md commits no aggregate suite figure (#978)" {
  _lint_document TEST.md
}

@test "doc/test/unit.md commits no aggregate suite figure (#978)" {
  _lint_document unit.md
}

@test "doc/test: no catalogue points at an aggregate figure TEST.md no longer records (#978)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
grand total
System (N) and smoke
System (12) and smoke
in the N figure
EOF
}

@test "the catalogue generator, drift check, conflict resolver and driver are gone with no caller left (base#2643)" {
  local _path
  for _path in \
    /source/script/test/sync-doc-counts.sh \
    /source/script/test/resolve-doc-counts.sh \
    /source/script/test/check_test_md_drift.sh \
    /source/script/test/drivers/doc_counts.sh; do
    [ ! -e "${_path}" ] || fail "removed script still exists: ${_path}"
  done
  local _re='sync-doc''-counts|resolve-doc''-counts|check_test_md''_drift|doc_count''s|doc-count''s|sync''-docs|resolve''-docs'
  run grep -rnIE --exclude=doc_test_catalogue_spec.bats "${_re}" \
    /source/script /source/test /source/.github /source/justfile
  assert_failure 1
}

@test "test.sh: removes doc-counts lint option and keeps other lint dispatch working (base#2643)" {
  assert_spec_subject /source/script/test/test.sh \
    "the self-test dispatcher whose lint surface this spec checks"
  run bash -c '
    source /source/script/test/test.sh
    printf "%s\n" "${_LINT_TOOLS[@]}"
  '
  assert_success
  refute_line "doc-counts"

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    _run_via_compose() { echo REACHED_COMPOSE; return 0; }
    main --lint --doc-counts
  '
  assert_failure

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    _run_doc_counts() { echo REACHED_DRIVER; return 0; }
    main --doc-counts-only
  '
  assert_failure

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    LINT_ONLY=1 LINT_TOOL=doc-counts main --ci
  '
  assert_failure
  assert_output --partial "Unknown LINT_TOOL"

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    LINT_ONLY=1 LINT_TOOL=readme-sync main --ci
  '
  assert_success
  assert_output --partial "localized README sync lint: clean"
}

@test "self-test.yaml: ci-rollup and release no longer depend on or require doc-counts (base#2643)" {
  local _wf=/source/.github/workflows/self-test.yaml
  assert_spec_subject "${_wf}" \
    "base's own CI workflow whose rollup and release gates this spec checks"

  run yq '.jobs | has("doc-counts")' "${_wf}"
  assert_success
  assert_output "false"

  run yq '.jobs["ci-rollup"].needs[]' "${_wf}"
  assert_success
  refute_line "doc-counts"

  run yq '.jobs["release"].needs[]' "${_wf}"
  assert_success
  refute_line "doc-counts"

  run yq '.jobs["ci-rollup"].steps[].run // ""' "${_wf}"
  assert_success
  refute_output --partial '"doc-counts"'
}

@test "doc/test: no document sends the reader to a removed catalogue command, lint or script (base#2643)" {
  local -a _docs=(/source/doc/test/*.md)
  [ "${#_docs[@]}" -ge 6 ] || fail "read ${#_docs[@]} documents under doc/test"
  run grep -rnEi 'sync-docs|resolve-docs|doc-counts|check_test_md_drift|drivers/doc_counts' "${_docs[@]}" /source/doc/agents
  assert_failure 1
  local _path='doc/test/[[:alnum:]_.-]+\.md'
  local _action='regenerat|re-generat|sync|commit|rebuild|generat|重新產生|同步|提交'
  run grep -rnEi "test catalog(ue)?\b|doc/test/\*\.md|(${_action}).*${_path}|${_path}.*(${_action})" /source/doc/agents
  assert_failure 1
}

_load_catalogue() {
  export LOG_FORMAT=text
  source /source/dist/script/docker/lib/_lib.sh
  _die() { local _ev="$1"; shift; _log_err ci "${_ev}" "display=$*"; return 1; }
  source /source/script/test/drivers/doc_catalogue.sh
  REPO_ROOT="${BATS_TEST_TMPDIR}"
  mkdir -p "${REPO_ROOT}/doc/test"
}

@test "doc-catalogue: report the file, line and offending text for a count (base#2643)" {
  _load_catalogue
  printf '%s\n' '# Integration' 'Integration: 42 tests.' > "${REPO_ROOT}/doc/test/integration.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial 'doc/test/integration.md:2:Integration: 42 tests.'
}

@test "doc-catalogue: fail when no Markdown documents were read (base#2643)" {
  _load_catalogue
  touch "${REPO_ROOT}/doc/test/ignored.txt"
  run _run_doc_catalogue
  assert_failure 1
}

_accept_prose() {
  _load_catalogue
  printf '%s\n' "$1" > "${REPO_ROOT}/doc/test/${2:-unit.md}"
  run _run_doc_catalogue
  assert_success
}

@test "doc-catalogue: accept instructions without a catalogue (base#2643)" {
  _accept_prose 'Run just test unit.'
}

@test "doc-catalogue: allow an HTTP status in a heading (base#2643)" {
  _accept_prose '## HTTP errors (403)'
}

@test "doc-catalogue: allow a table of environment variables (base#2643)" {
  _accept_prose '| `DOCKER_HOST` | Docker socket |'
}

@test "doc-catalogue: allow a command option in a table (base#2643)" {
  _accept_prose '| `--filter` | Select tests by name |'
}

@test "doc-catalogue: allow a file name in a table (base#2643)" {
  _accept_prose '| `compose.yaml` | Compose file |'
}

@test "doc-catalogue: allow a worker count in instructions (base#2643)" {
  _accept_prose 'Use 2 test workers.'
}

@test "doc-catalogue: allow a bold HTTP status in prose (base#2643)" {
  _accept_prose 'Use **403** for a forbidden request.' integration.md
}

@test "doc-catalogue: allow a bold number beside words that only contain test or spec (base#2643)" {
  _accept_prose 'Use **403** for the latest specification.' integration.md
}

@test "doc-catalogue: report the awk exit code without blaming the documents (base#2643)" {
  _load_catalogue
  printf '%s\n' '# Unit' > "${REPO_ROOT}/doc/test/unit.md"
  awk() { return 143; }
  run _run_doc_catalogue
  assert_failure
  assert_output --regexp '(^|[^0-9])143([^0-9]|$)'
  refute_output --regexp '[Pp]ermission|[Mm]issing|[Cc]annot read|[Rr]estore the level guides'
}

@test "doc-catalogue: register in test.sh and reach a lint-static matrix group (base#2643)" {
  run yq '.jobs["lint-static"].strategy.matrix.group[]' /source/.github/workflows/self-test.yaml
  assert_success
  local -a _groups=("${lines[@]}")
  run bash -c '
    source /source/script/test/test.sh
    for group in "$@"; do
      _lint_group_members "$group" || exit 1
    done
  ' bash "${_groups[@]}"
  assert_success
  assert_line "doc-catalogue"
  run bash -c 'source /source/script/test/test.sh; printf "%s\n" "${_LINT_TOOLS[@]}"'
  assert_success
  assert_line "doc-catalogue"
}

@test "doc-catalogue: check every document, TEST.md included (base#2643)" {
  _load_catalogue
  local _dir="${REPO_ROOT}/doc/test"
  printf '%s\n' '# Tests' '<!-- generated: catalogue sections -->' \
    '### test/bats/unit/lib_spec.bats (54)' 'Suite: **648 tests**.' > "${_dir}/TEST.md"
  printf '%s\n' '# Acceptance' 'Acceptance specs under `test/bats/acceptance/`: **0 tests**.' \
    > "${_dir}/acceptance.md"
  printf '%s\n' '# Smoke' 'Shared smoke specs that ship under `dist/test/bats/smoke/`: **39 tests**.' \
    > "${_dir}/smoke.md"
  printf '%s\n' '# System' 'System specs under `test/bats/system/`: **40 tests**.' \
    > "${_dir}/system.md"
  printf '%s\n' '# Unit' > "${_dir}/unit.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial 'doc/test/TEST.md:2:<!-- generated: catalogue sections -->'
  assert_output --partial 'doc/test/TEST.md:3:### test/bats/unit/lib_spec.bats (54)'
  assert_output --partial 'doc/test/TEST.md:4:Suite: **648 tests**.'
  assert_output --partial 'doc/test/acceptance.md:2:Acceptance specs under `test/bats/acceptance/`: **0 tests**.'
  assert_output --partial 'doc/test/smoke.md:2:Shared smoke specs that ship under `dist/test/bats/smoke/`: **39 tests**.'
  assert_output --partial 'doc/test/system.md:2:System specs under `test/bats/system/`: **40 tests**.'
}

@test "doc-catalogue: reject table headers and aggregate figures in TEST.md (base#2643)" {
  _load_catalogue
  local _line
  local -a _lines=()
  mapfile -t _lines <<'EOF'
<!-- /generated -->
| Test | Description |
| Count |
**648**
**1 test**
in the 648 figure
in the N figure
System (12) and smoke (3)
System (N) and smoke
grand total
EOF
  for _line in "${_lines[@]}"; do
    printf '%s\n' "${_line}" > "${REPO_ROOT}/doc/test/TEST.md"
    run _run_doc_catalogue
    assert_failure 1
    assert_output --partial "doc/test/TEST.md:1:${_line}"
  done
}

@test "doc-catalogue: recognise lines copied from the removed catalogue (base#2643)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
### test/bats/integration/apk_mirror_spec.bats (2)
### dist/test/bats/smoke/devel-test/display_env.bats (5)
| `build.sh -h exits 0` | Wrapper smoke |
| `run.sh grants the X11 host ACL under an X11 session` | X11 session grants `+local:` and not `+SI:localuser` |
| `_run_errexit_bang: PASSES on '\|\| return 1' / '\|\| fail', which CAN fail the test (#956)` | - |
| `no spec opens with a fail-open '\|\| skip' existence guard` | The repo-wide invariant, so the idiom cannot creep back in |
EOF
}

@test "doc-catalogue: raise ci_doc_catalogue and say how to fix a catalogue (base#2643)" {
  _load_catalogue
  export LOG_FORMAT=json
  printf '%s\n' 'Integration: 42 tests.' > "${REPO_ROOT}/doc/test/integration.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial '"body":"ci_doc_catalogue"'
  assert_output --partial 'Listing the tests'
  assert_output --partial 'doc/test/TEST.md'
}

@test "doc-catalogue: raise ci_doc_catalogue when doc/test is empty or missing (base#2643)" {
  _load_catalogue
  export LOG_FORMAT=json
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial '"body":"ci_doc_catalogue"'
  rmdir "${REPO_ROOT}/doc/test"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial '"body":"ci_doc_catalogue"'
}

@test "test.sh: dispatch doc-catalogue from its lint options and LINT_TOOL (base#2643)" {
  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    _run_doc_catalogue() { echo REACHED_DRIVER; }
    LINT_ONLY=1 LINT_TOOL=doc-catalogue main --ci
  '
  assert_success
  assert_output --partial "REACHED_DRIVER"

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    _run_doc_catalogue() { echo REACHED_DRIVER; }
    main --doc-catalogue-only
  '
  assert_success
  assert_output --partial "REACHED_DRIVER"

  run bash -c '
    unset GITHUB_ACTIONS
    source /source/script/test/test.sh
    _run_via_compose() { echo "COMPOSE_TOOL=${LINT_TOOL}"; }
    main --lint --doc-catalogue
  '
  assert_success
  assert_output --partial "COMPOSE_TOOL=doc-catalogue"
}

@test "doc-catalogue: reject a bold test total in TEST.md prose (base#2643)" {
  _load_catalogue
  printf '%s\n' 'Total tests: **648**.' > "${REPO_ROOT}/doc/test/TEST.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial 'doc/test/TEST.md:1:Total tests: **648**.'
}

@test "doc-catalogue: reject a bold suite count in unit.md prose (base#2643)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
The unit suite holds **648**.
EOF
}

@test "doc-catalogue: reject a bold count beside any word for tests, in any case (base#2643)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
This level runs **1** test.
This level runs **648** tests.
This level runs **1** spec.
This level runs **54** specs.
Both suites hold **648**.
The total is **648**.
Totals: **648**.
This level covers **1** case.
This level covers **648** cases.
UNIT SPECS: **54**.
EOF
}

@test "doc-catalogue: allow a count of test-related options (base#2643)" {
  _accept_prose 'Use 2 test-related options.'
}

@test "doc-catalogue: allow a worker count wrapped after test (base#2643)" {
  _accept_prose $'Run 2 test\nworkers.'
}

@test "doc-catalogue: reject a bold count without keywords in unit.md (base#2643)" {
  _load_catalogue
  _reject_catalogue <<'EOF'
Unit: **648**
EOF
}

@test "doc-catalogue: reject a bold count without keywords in TEST.md (base#2643)" {
  _load_catalogue
  printf '%s\n' 'Unit: **648**' > "${REPO_ROOT}/doc/test/TEST.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --partial 'doc/test/TEST.md:1:Unit: **648**'
}

@test "doc-catalogue: allow a bold HTTP status beside test in integration.md (base#2643)" {
  _accept_prose 'The test expects HTTP **403**.' integration.md
}

@test "doc-catalogue: reject catalogue shapes in every other level guide (base#2643)" {
  _load_catalogue
  local _doc _line
  local -a _lines=()
  mapfile -t _lines <<'EOF'
**648**
| lib_spec.bats | **54** |
| lib_spec.bats | 54 tests |
**648 tests**
| Count |
| Test | Description |
<!-- generated: catalogue sections -->
### test/bats/unit/lib_spec.bats (54)
| `a test` | what it protects |
grand total
System (N) and smoke
in the N figure
EOF
  for _doc in acceptance integration smoke system; do
    for _line in "${_lines[@]}"; do
      printf '%s\n' "${_line}" > "${REPO_ROOT}/doc/test/${_doc}.md"
      run _run_doc_catalogue
      assert_failure 1
      assert_output --partial "doc/test/${_doc}.md:1:${_line}"
    done
    rm "${REPO_ROOT}/doc/test/${_doc}.md"
  done
}

@test "doc-catalogue: reject a bold number anywhere in unit.md and TEST.md prose (base#2643)" {
  _load_catalogue
  local _doc
  for _doc in unit TEST; do
    printf '%s\n' 'Use **403** for a forbidden request.' > "${REPO_ROOT}/doc/test/${_doc}.md"
    run _run_doc_catalogue
    assert_failure 1
    assert_output --partial "doc/test/${_doc}.md:1:Use **403** for a forbidden request."
    rm "${REPO_ROOT}/doc/test/${_doc}.md"
  done
}

@test "doc-catalogue: reject two columns with an escaped pipe in the description in every level guide (base#2643)" {
  _load_catalogue
  local _doc _row='| `a test` | accepts a\|b |'
  for _doc in unit acceptance integration smoke system; do
    printf '%s\n' "${_row}" > "${REPO_ROOT}/doc/test/${_doc}.md"
    run _run_doc_catalogue
    assert_failure 1
    assert_output --partial "doc/test/${_doc}.md:1:${_row}"
    rm "${REPO_ROOT}/doc/test/${_doc}.md"
  done
}

@test "doc-catalogue: allow a three-column command table in integration.md (base#2643)" {
  _accept_prose '| `just test unit` | Run unit tests | Local |' integration.md
}

@test "doc-catalogue: suggest adding a column or using a list for a two-column command table (base#2643)" {
  _load_catalogue
  printf '%s\n' '| `just test unit` | Run unit tests |' > "${REPO_ROOT}/doc/test/integration.md"
  run _run_doc_catalogue
  assert_failure 1
  assert_output --regexp '[Aa]dd (a |an |one |another )?(extra |third |more )?column'
  assert_output --regexp '[Uu]se (a )?([[:alpha:]-]+ )?list\b'
}

@test "doc-catalogue: reject two-column test rows in TEST.md (base#2643)" {
  _load_catalogue
  local _row
  for _row in '| `a test` | what it protects |' '| `a test` | accepts a\|b |'; do
    printf '%s\n' "${_row}" > "${REPO_ROOT}/doc/test/TEST.md"
    run _run_doc_catalogue
    assert_failure 1
    assert_output --partial "doc/test/TEST.md:1:${_row}"
  done
}

@test "doc-catalogue: allow a three-column command table in every other level guide (base#2643)" {
  local _doc
  for _doc in unit acceptance smoke system; do
    _accept_prose '| `just test unit` | Run unit tests | Local |' "${_doc}.md"
    rm "${REPO_ROOT}/doc/test/${_doc}.md"
  done
}
