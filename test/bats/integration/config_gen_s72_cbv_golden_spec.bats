#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  CBV=/source/dist/script/base/check-base-version.sh
}

_strip_result() {
  local _l
  while IFS= read -r _l || [[ -n "${_l}" ]]; do
    printf '%s\t' "${_l}"
    bash -c 'source "$1"; shift; _strict() { set -euo pipefail; _strip_v "$@"; }; _strict "$@"' _ "${CBV}" "${_l}" || return 1
    printf '\n'
  done < "${CORPUS}/s72_cbv_strip.txt"
}

_gt_result() {
  local _a _b _rc
  while read -r _a _b || [[ -n "${_a}" ]]; do
    _rc=0
    bash -c 'source "$1"; shift; _strict() { set -euo pipefail; semver_gt "$@"; }; _strict "$@"' _ "${CBV}" "${_a}" "${_b}" || _rc=$?
    printf '%s %s\t%s\n' "${_a}" "${_b}" "${_rc}"
  done < "${CORPUS}/$1.txt"
}

@test "s72 cbv: the strip, gt and gt_rc corpora each have a golden and no cbv file lacks its pair" {
  local _f _stem _bad=0
  for _stem in s72_cbv_strip s72_cbv_gt s72_cbv_gt_rc; do
    [[ -f "${CORPUS}/${_stem}.txt" ]] || { echo "missing corpus: ${_stem}"; _bad=1; }
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "missing golden: ${_stem}"; _bad=1; }
  done
  for _f in "${CORPUS}"/s72_cbv_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .txt)"
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "corpus with no golden: ${_f##*/}"; _bad=1; }
  done
  for _f in "${GOLDEN}"/s72_cbv_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .golden)"
    [[ -f "${CORPUS}/${_stem}.txt" ]] || { echo "golden with no corpus: ${_f##*/}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

@test "s72 cbv: the strip corpus holds the issue's six inputs" {
  printf '%s\n' v1.2.3 1.2.3 v1.2.3-rc9 v1 '' abc > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${CORPUS}/s72_cbv_strip.txt"
}

@test "s72 cbv: the strip golden holds the issue's results" {
  printf '%s\t%s\n' \
    v1.2.3 1.2.3 \
    1.2.3 1.2.3 \
    v1.2.3-rc9 1.2.3 \
    v1 1 \
    '' '' \
    abc abc > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${GOLDEN}/s72_cbv_strip.golden"
}

@test "s72 cbv: the gt corpus holds the issue's nine pairs" {
  printf '%s %s\n' \
    v0.10.0 v0.9.7 \
    v0.9.7 v0.10.0 \
    v1.2.3 v1.2.3 \
    v1.2.3-rc1 v1.2.3 \
    v1.2.4-rc1 v1.2.3 \
    v01.02.03 v1.2.3 \
    v1.2 v1.2.0 \
    v1.2.x v1.2.0 \
    v1.2.1 v1.2.x > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${CORPUS}/s72_cbv_gt.txt"
}

@test "s72 cbv: the gt golden holds the issue's exit codes" {
  printf '%s %s\t%s\n' \
    v0.10.0 v0.9.7 0 \
    v0.9.7 v0.10.0 1 \
    v1.2.3 v1.2.3 1 \
    v1.2.3-rc1 v1.2.3 1 \
    v1.2.4-rc1 v1.2.3 0 \
    v01.02.03 v1.2.3 1 \
    v1.2 v1.2.0 1 \
    v1.2.x v1.2.0 1 \
    v1.2.1 v1.2.x 0 > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${GOLDEN}/s72_cbv_gt.golden"
}

@test "s72 cbv: _strip_v output matches the golden" {
  _strip_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_strip.golden"
}

@test "s72 cbv: semver_gt exit codes match the golden" {
  _gt_result s72_cbv_gt > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_gt.golden"
}

@test "s72 cbv: the gt_rc golden puts a release over its rc and orders rc numbers by value" {
  printf '%s %s\t%s\n' \
    v1.2.3 v1.2.3-rc1 0 \
    v1.2.3-rc10 v1.2.3-rc9 0 \
    v1.2.3-rc9 v1.2.3-rc10 1 \
    v1.2.3-rc9 v1.2.3-rc9 1 > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${GOLDEN}/s72_cbv_gt_rc.golden"
}

@test "s72 cbv: semver_gt exit codes match the gt_rc golden" {
  _gt_result s72_cbv_gt_rc > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_cbv_gt_rc.golden"
}
