#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
}

_AGGREGATE_FIGURE_RE='\*\*[0-9]+ tests?\*\*|\*\*[0-9]+\*\*|\| Count \||in the [0-9]+ figure|System \([0-9]+\) and smoke \([0-9]+\)'
_REMOVED_FIGURE_POINTER_RE='grand total|System \([0-9N]+\) and smoke|in the [0-9N]+ figure'
_CATALOGUE_RE='<!-- /?generated|^#+ .*\([0-9]+( tests?)?\)|^\| *Test *\| *Description *\||\b[0-9]+ tests?\b'
_TEST_ROW_RE='^\| *`[^`]+` *\|'

_catalogue_hits() {
  local _doc _re
  for _doc in "$@"; do
    _re="${_CATALOGUE_RE}|${_AGGREGATE_FIGURE_RE}"
    [[ "${_doc##*/}" == TEST.md ]] || _re+="|${_TEST_ROW_RE}"
    grep -HnE "${_re}" "${_doc}" || true
  done
}

@test "doc/test: no document carries a per-test catalogue or a test count (base#2643)" {
  local -a _docs=(/source/doc/test/*.md)
  [ "${#_docs[@]}" -ge 6 ] || fail "read ${#_docs[@]} documents under doc/test"
  run _catalogue_hits "${_docs[@]}"
  [ -z "${output}" ] || fail "$(printf '%s\n' "${lines[@]:0:10}")
${#lines[@]} line(s) of a test catalogue or a test count are in doc/test. After a merge conflict, take main's version of the file and re-apply only your own prose. A list or a count is read from the specs: see 'Listing the tests' in doc/test/TEST.md."
}

@test "doc/test: each shape the removed catalogue had is recognised (base#2643)" {
  local _doc="${BATS_TEST_TMPDIR}/unit.md" _line
  while IFS= read -r _line; do
    printf '%s\n' "${_line}" > "${_doc}"
    run _catalogue_hits "${_doc}"
    assert_output "${_doc}:1:${_line}"
  done <<'EOF'
<!-- generated: catalogue sections -->
<!-- /generated -->
### test/bats/unit/lib_spec.bats (54)
| Test | Description |
### test/bats/unit/lib_spec.bats (5 tests)
| `a test` | - |
| `a test` | what it protects |
Unit specs: 648 tests.
Integration specs under `test/bats/integration/`: **648 tests**.
EOF
}

@test "doc/test/TEST.md commits no aggregate suite figure (#978)" {
  run grep -nE "${_AGGREGATE_FIGURE_RE}" /source/doc/test/TEST.md
  assert_failure 1
}

@test "doc/test/unit.md commits no aggregate suite figure (#978)" {
  run grep -nE "${_AGGREGATE_FIGURE_RE}" /source/doc/test/unit.md
  assert_failure 1
}

@test "doc/test: no catalogue points at an aggregate figure TEST.md no longer records (#978)" {
  run grep -nE "${_REMOVED_FIGURE_POINTER_RE}" /source/doc/test/*.md
  assert_failure 1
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
  run grep -rnEi 'test catalog(ue)?\b|doc/test/\*\.md' /source/doc/agents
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
  printf '%s\n' "$1" > "${REPO_ROOT}/doc/test/unit.md"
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

@test "doc-catalogue: lint the repository documents (base#2643)" {
  _load_catalogue
  REPO_ROOT=/source
  run _run_doc_catalogue
  assert_success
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
