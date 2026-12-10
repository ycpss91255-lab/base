#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
}

_AGGREGATE_FIGURE_RE='\*\*[0-9]+ tests?\*\*|\*\*[0-9]+\*\*|\| Count \||in the [0-9]+ figure|System \([0-9]+\) and smoke \([0-9]+\)'
_REMOVED_FIGURE_POINTER_RE='grand total|System \([0-9N]+\) and smoke|in the [0-9N]+ figure'
_CATALOGUE_RE='<!-- /?generated|^#+ .*\.bats`? \([0-9]+\)|^\| *(Test|`[^`]+`) *\| *(Description|-) *\|'

_catalogue_hits() {
  grep -nE "${_CATALOGUE_RE}|${_AGGREGATE_FIGURE_RE}" "$@" || true
}

@test "doc/test: no document carries a per-test catalogue or a test count (base#2643)" {
  local -a _docs=(/source/doc/test/*.md)
  [ "${#_docs[@]}" -ge 6 ] || fail "read ${#_docs[@]} documents under doc/test"
  run _catalogue_hits "${_docs[@]}"
  assert_output ''
}

@test "doc/test: each shape the removed catalogue had is recognised (base#2643)" {
  local _doc="${BATS_TEST_TMPDIR}/unit.md" _line
  while IFS= read -r _line; do
    printf '%s\n' "${_line}" > "${_doc}"
    run _catalogue_hits "${_doc}"
    assert_output "1:${_line}"
  done <<'EOF'
<!-- generated: catalogue sections -->
<!-- /generated -->
### test/bats/unit/lib_spec.bats (54)
| Test | Description |
| `a test` | - |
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

@test "the catalogue's generator, drift check and conflict resolver have no caller left (base#2643)" {
  local _re='sync-doc''-counts|resolve-doc''-counts|check_test_md''_drift|doc_count''s|doc-count''s|sync''-docs|resolve''-docs'
  run grep -rnIE "${_re}" /source/script /source/test /source/.github /source/justfile
  assert_failure 1
}

@test "doc/PRD.md counts no doc-count gate among base's guards (base#2643)" {
  run grep -niE 'doc-count' /source/doc/PRD.md
  assert_failure 1
}
