#!/usr/bin/env bats
#
# config_gen_s72_up_cmp_golden_spec.bats -- the s72 corpus of version pairs
# against what today's shell makes of it (base#2303, S72d of base#1807 under
# base#1395).
#
# why: Before any Go code compares two version strings, the shell's reading of
# them is pinned. The corpus file testdata/corpus/s72/s72_up_cmp.txt holds one
# "<a> <b>" pair per line; the golden testdata/golden/s72/s72_up_cmp.golden
# holds, per pair, "<a> <b>TAB<_semver_cmp exit code>" (0 equal, 1 a older,
# 2 a newer) from dist/script/base/upgrade.sh. upgrade.sh refuses to run when
# sourced inside a git checkout (template_guard), so the function body is cut
# out with sed and eval'd, the way test/bats/unit/upgrade_spec.bats does. The
# spec regenerates the golden from the shell and fails on any byte difference,
# on a corpus with no golden, and on a golden with no corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  STEM=s72_up_cmp
  UPGRADE="/source/dist/script/base/upgrade.sh"
}

# _shell_result -- print, for each line of the corpus, the golden line the
# shell yields: "<a> <b>TAB<exit code>".
_shell_result() {
  local _a _b _rc _body
  _body="$(sed -n '/^_semver_cmp() {$/,/^}$/p' "${UPGRADE}")"
  while read -r _a _b || [[ -n "${_a}" ]]; do
    _rc=0
    A="${_a}" B="${_b}" BODY="${_body}" bash -c '
      eval "${BODY}"
      _semver_cmp "${A}" "${B}"
    ' || _rc=$?
    printf '%s %s\t%s\n' "${_a}" "${_b}" "${_rc}"
  done < "${CORPUS}/${STEM}.txt"
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the up_cmp corpus and golden exist" {
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
}

# why: the inputs must be the issue's own twelve pairs, in its order, or the
# golden pins other cases (base#2303).
@test "s72: the corpus holds the issue's twelve pairs" {
  local _want
  _want=$'v1.2.3 v1.2.3\nv1.2.3 1.2.3\nv1.2.3 v1.2.4\nv1.2.4 v1.2.3\n'
  _want+=$'v0.10.0 v0.9.7\nv0.9.7 v0.10.0\nv1.2.3-rc1 v1.2.3\n'
  _want+=$'v1.2.3 v1.2.3-rc1\nv1.2.3-rc9 v1.2.3-rc10\n'
  _want+=$'v1.2.3-rc10 v1.2.3-rc9\nv1.2.3-rc1 v1.2.3-rc1\nv1.2.4-rc1 v1.2.3\n'
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [ "$(cat -- "${CORPUS}/${STEM}.txt"; echo x)" = "${_want}x" ]
}

# why: the worked results come from the issue's table, not from the shell.
@test "s72: the golden holds the issue's results" {
  local _want _t=$'\t'
  _want="v1.2.3 v1.2.3${_t}0"$'\n'
  _want+="v1.2.3 1.2.3${_t}0"$'\n'
  _want+="v1.2.3 v1.2.4${_t}1"$'\n'
  _want+="v1.2.4 v1.2.3${_t}2"$'\n'
  _want+="v0.10.0 v0.9.7${_t}2"$'\n'
  _want+="v0.9.7 v0.10.0${_t}1"$'\n'
  _want+="v1.2.3-rc1 v1.2.3${_t}1"$'\n'
  _want+="v1.2.3 v1.2.3-rc1${_t}2"$'\n'
  _want+="v1.2.3-rc9 v1.2.3-rc10${_t}2"$'\n'
  _want+="v1.2.3-rc10 v1.2.3-rc9${_t}1"$'\n'
  _want+="v1.2.3-rc1 v1.2.3-rc1${_t}0"$'\n'
  _want+="v1.2.4-rc1 v1.2.3${_t}2"$'\n'
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
  [ "$(cat -- "${GOLDEN}/${STEM}.golden"; echo x)" = "${_want}x" ]
}

# why: _semver_cmp reads the corpus the way the golden says; the shell result
# must match it byte for byte.
@test "s72: the shell result matches the golden" {
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
  _shell_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/${STEM}.golden"
}

# why: a golden whose corpus file was deleted would stand for nothing.
@test "s72: every golden has a corpus file" {
  local _g _stem _bad=0
  for _g in "${GOLDEN}"/*.golden; do
    [[ -e "${_g}" ]] || continue
    _stem="$(basename -- "${_g}" .golden)"
    if [[ ! -f "${CORPUS}/${_stem}.txt" ]]; then
      printf 'golden with no corpus: %s\n' "${_stem}"
      _bad=1
    fi
  done
  [ "${_bad}" -eq 0 ]
}

# why: a corpus file with no golden would pin nothing; and with no files at
# all the loops above pass vacuously.
@test "s72: every corpus file has a golden" {
  local _f _stem _n=0 _bad=0
  for _f in "${CORPUS}"/*.txt; do
    [[ -e "${_f}" ]] || continue
    _n=$((_n + 1))
    _stem="$(basename -- "${_f}" .txt)"
    if [[ ! -f "${GOLDEN}/${_stem}.golden" ]]; then
      printf 'corpus with no golden: %s\n' "${_stem}"
      _bad=1
    fi
  done
  [ "${_n}" -ge 1 ] || { echo "no s72 corpus files"; return 1; }
  [ "${_bad}" -eq 0 ]
}
