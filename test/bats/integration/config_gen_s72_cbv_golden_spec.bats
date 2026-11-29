#!/usr/bin/env bats
#
# config_gen_s72_cbv_golden_spec.bats -- the s72 corpus of version strings
# against what check-base-version.sh's _strip_v and semver_gt make of them
# (base#2302, S72c of base#1807 under base#1395).
#
# why: Before any Go code reads a version string, the shell's reading is
# pinned. testdata/corpus/s72/s72_cbv_strip.txt holds one input per line;
# its golden s72_cbv_strip.golden holds "<input>TAB<_strip_v output>" per
# line. s72_cbv_gt.txt holds "<a> <b>" per line; its golden s72_cbv_gt.golden
# holds "<a> <b>TAB<semver_gt exit code>" per line (0 means a > b). The spec
# sources dist/script/base/check-base-version.sh (sourcing does not run
# main), regenerates both goldens and fails on any byte difference, on a
# corpus with no golden, and on a golden with no corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  CBV=/source/dist/script/base/check-base-version.sh
}

# _strip_result -- print "<input>TAB<_strip_v output>" for every corpus line.
_strip_result() {
  CORPUS_FILE="${CORPUS}/s72_cbv_strip.txt" CBV="${CBV}" bash -c '
    source "${CBV}"
    while IFS= read -r _l || [[ -n "${_l}" ]]; do
      printf "%s\t%s\n" "${_l}" "$(_strip_v "${_l}")"
    done < "${CORPUS_FILE}"
  '
}

# _gt_result -- print "<a> <b>TAB<semver_gt exit code>" for every corpus line.
_gt_result() {
  CORPUS_FILE="${CORPUS}/s72_cbv_gt.txt" CBV="${CBV}" bash -c '
    source "${CBV}"
    while IFS= read -r _l || [[ -n "${_l}" ]]; do
      _rc=0
      semver_gt "${_l%% *}" "${_l#* }" || _rc=$?
      printf "%s\t%s\n" "${_l}" "${_rc}"
    done < "${CORPUS_FILE}"
  '
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the cbv corpus and golden files exist" {
  local _s
  for _s in s72_cbv_strip s72_cbv_gt; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; return 1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; return 1; }
  done
}

# why: the worked results come from the issue's list, not from the shell.
# The empty string is the fifth input (an empty line).
@test "s72: the strip golden holds the issue's results" {
  local _want
  _want=$'v1.2.3\t1.2.3\n1.2.3\t1.2.3\nv1.2.3-rc9\t1.2.3\nv1\t1\n'
  _want+=$'\t\nabc\tabc\n'
  [[ -f "${GOLDEN}/s72_cbv_strip.golden" ]] || { echo "missing golden"; return 1; }
  [ "$(cat -- "${GOLDEN}/s72_cbv_strip.golden"; echo x)" = "${_want}x" ]
}

# why: the worked exit codes come from the issue's table.
@test "s72: the gt golden holds the issue's exit codes" {
  local _want
  _want=$'v0.10.0 v0.9.7\t0\nv0.9.7 v0.10.0\t1\nv1.2.3 v1.2.3\t1\n'
  _want+=$'v1.2.3-rc1 v1.2.3\t1\nv1.2.4-rc1 v1.2.3\t0\n'
  _want+=$'v01.02.03 v1.2.3\t1\nv1.2 v1.2.0\t1\nv1.2.x v1.2.0\t1\n'
  _want+=$'v1.2.1 v1.2.x\t0\n'
  [[ -f "${GOLDEN}/s72_cbv_gt.golden" ]] || { echo "missing golden"; return 1; }
  [ "$(cat -- "${GOLDEN}/s72_cbv_gt.golden"; echo x)" = "${_want}x" ]
}

# why: the corpus must be the issue's own inputs, in its order, or the
# goldens pin other cases.
@test "s72: the corpus files hold the issue's inputs" {
  local _s _gt
  _s=$'v1.2.3\n1.2.3\nv1.2.3-rc9\nv1\n\nabc\n'
  _gt=$'v0.10.0 v0.9.7\nv0.9.7 v0.10.0\nv1.2.3 v1.2.3\nv1.2.3-rc1 v1.2.3\n'
  _gt+=$'v1.2.4-rc1 v1.2.3\nv01.02.03 v1.2.3\nv1.2 v1.2.0\nv1.2.x v1.2.0\n'
  _gt+=$'v1.2.1 v1.2.x\n'
  [[ -f "${CORPUS}/s72_cbv_strip.txt" ]] || { echo "missing strip corpus"; return 1; }
  [[ -f "${CORPUS}/s72_cbv_gt.txt" ]] || { echo "missing gt corpus"; return 1; }
  [ "$(cat -- "${CORPUS}/s72_cbv_strip.txt"; echo x)" = "${_s}x" ]
  [ "$(cat -- "${CORPUS}/s72_cbv_gt.txt"; echo x)" = "${_gt}x" ]
}

# why: _strip_v must read the corpus the way the golden says, byte for byte.
@test "s72: the _strip_v result matches the golden" {
  [[ -f "${CORPUS}/s72_cbv_strip.txt" ]] || { echo "missing corpus"; return 1; }
  [[ -f "${GOLDEN}/s72_cbv_strip.golden" ]] || { echo "missing golden"; return 1; }
  _strip_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_strip.golden"
}

# why: semver_gt must order the corpus the way the golden says, byte for byte.
@test "s72: the semver_gt result matches the golden" {
  [[ -f "${CORPUS}/s72_cbv_gt.txt" ]] || { echo "missing corpus"; return 1; }
  [[ -f "${GOLDEN}/s72_cbv_gt.golden" ]] || { echo "missing golden"; return 1; }
  _gt_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_gt.golden"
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
