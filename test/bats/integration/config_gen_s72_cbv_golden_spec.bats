#!/usr/bin/env bats
#
# config_gen_s72_cbv_golden_spec.bats -- the s72 corpus of version strings
# against what check-base-version.sh's _strip_v and semver_gt make of them
# (base#2302, S72c of base#1807 under base#1395).
#
# why: Before any Go code compares versions, the shell's reading of version
# strings is pinned. The corpus file testdata/corpus/s72/s72_cbv_strip.txt
# holds one input per line; its golden s72_cbv_strip.golden holds
# "<input>TAB<_strip_v output>" per line. The corpus file s72_cbv_gt.txt holds
# "<a> <b>" per line; its golden s72_cbv_gt.golden holds
# "<a> <b>TAB<semver_gt exit code>" per line
# (dist/script/base/check-base-version.sh, which runs no main when sourced).
# The spec regenerates both goldens from the shell and fails on any byte
# difference, on a corpus with no golden, and on a golden with no corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  CBV=/source/dist/script/base/check-base-version.sh
}

# _strip_result -- print "<input>TAB<_strip_v output>" for each corpus line.
_strip_result() {
  local _l _out
  while IFS= read -r _l || [[ -n "${_l}" ]]; do
    _out="$(bash -c 'source "$1"; _strip_v "$2"' _ "${CBV}" "${_l}")"
    printf '%s\t%s\n' "${_l}" "${_out}"
  done < "${CORPUS}/s72_cbv_strip.txt"
}

# _gt_result -- print "<a> <b>TAB<semver_gt exit code>" for each corpus line.
_gt_result() {
  local _l _a _b _rc
  while IFS= read -r _l || [[ -n "${_l}" ]]; do
    _a="${_l% *}"
    _b="${_l#* }"
    _rc=0
    bash -c 'source "$1"; semver_gt "$2" "$3"' _ "${CBV}" "${_a}" "${_b}" \
      || _rc=$?
    printf '%s\t%s\n' "${_l}" "${_rc}"
  done < "${CORPUS}/s72_cbv_gt.txt"
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the cbv corpus and golden files exist" {
  local _s
  for _s in s72_cbv_strip s72_cbv_gt; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; return 1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; return 1; }
  done
}

# why: the inputs must be the issue's own, in its order, or the golden pins
# other cases (base#2302). The empty string is the fifth line.
@test "s72: the strip corpus holds the issue's six inputs" {
  local _want
  _want=$'v1.2.3\n1.2.3\nv1.2.3-rc9\nv1\n\nabc\n'
  [[ -f "${CORPUS}/s72_cbv_strip.txt" ]] || { echo "missing corpus"; return 1; }
  [ "$(cat -- "${CORPUS}/s72_cbv_strip.txt"; echo x)" = "${_want}x" ]
}

# why: the worked results come from the issue's list, not from the shell.
@test "s72: the strip golden holds the issue's results" {
  local _want
  _want=$'v1.2.3\t1.2.3\n1.2.3\t1.2.3\nv1.2.3-rc9\t1.2.3\nv1\t1\n\t\nabc\tabc\n'
  [[ -f "${GOLDEN}/s72_cbv_strip.golden" ]] || { echo "missing golden"; return 1; }
  [ "$(cat -- "${GOLDEN}/s72_cbv_strip.golden"; echo x)" = "${_want}x" ]
}

# why: the pairs must be the issue's nine, in its order.
@test "s72: the gt corpus holds the issue's nine pairs" {
  local _want
  _want=$'v0.10.0 v0.9.7\nv0.9.7 v0.10.0\nv1.2.3 v1.2.3\n'
  _want+=$'v1.2.3-rc1 v1.2.3\nv1.2.4-rc1 v1.2.3\nv01.02.03 v1.2.3\n'
  _want+=$'v1.2 v1.2.0\nv1.2.x v1.2.0\nv1.2.1 v1.2.x\n'
  [[ -f "${CORPUS}/s72_cbv_gt.txt" ]] || { echo "missing corpus"; return 1; }
  [ "$(cat -- "${CORPUS}/s72_cbv_gt.txt"; echo x)" = "${_want}x" ]
}

# why: the exit codes come from the issue's table (0 means a > b).
@test "s72: the gt golden holds the issue's exit codes" {
  local _want
  _want=$'v0.10.0 v0.9.7\t0\nv0.9.7 v0.10.0\t1\nv1.2.3 v1.2.3\t1\n'
  _want+=$'v1.2.3-rc1 v1.2.3\t1\nv1.2.4-rc1 v1.2.3\t0\n'
  _want+=$'v01.02.03 v1.2.3\t1\nv1.2 v1.2.0\t1\nv1.2.x v1.2.0\t1\n'
  _want+=$'v1.2.1 v1.2.x\t0\n'
  [[ -f "${GOLDEN}/s72_cbv_gt.golden" ]] || { echo "missing golden"; return 1; }
  [ "$(cat -- "${GOLDEN}/s72_cbv_gt.golden"; echo x)" = "${_want}x" ]
}

# why: _strip_v must read each input the way the golden says.
@test "s72: the _strip_v result matches the golden" {
  [[ -f "${CORPUS}/s72_cbv_strip.txt" ]] || { echo "missing corpus"; return 1; }
  [[ -f "${GOLDEN}/s72_cbv_strip.golden" ]] || { echo "missing golden"; return 1; }
  _strip_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_strip.golden"
}

# why: semver_gt must order each pair the way the golden says.
@test "s72: the semver_gt result matches the golden" {
  [[ -f "${CORPUS}/s72_cbv_gt.txt" ]] || { echo "missing corpus"; return 1; }
  [[ -f "${GOLDEN}/s72_cbv_gt.golden" ]] || { echo "missing golden"; return 1; }
  _gt_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_gt.golden"
}
