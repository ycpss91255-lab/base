#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  STEM=s72_up_cmp
  UPGRADE="/source/dist/script/base/upgrade.sh"
}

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

@test "s72: the up_cmp corpus and golden exist" {
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
}

@test "s72: the corpus holds the issue's twelve pairs" {
  local _want
  _want=$'v1.2.3 v1.2.3\nv1.2.3 1.2.3\nv1.2.3 v1.2.4\nv1.2.4 v1.2.3\n'
  _want+=$'v0.10.0 v0.9.7\nv0.9.7 v0.10.0\nv1.2.3-rc1 v1.2.3\n'
  _want+=$'v1.2.3 v1.2.3-rc1\nv1.2.3-rc9 v1.2.3-rc10\n'
  _want+=$'v1.2.3-rc10 v1.2.3-rc9\nv1.2.3-rc1 v1.2.3-rc1\nv1.2.4-rc1 v1.2.3\n'
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [ "$(cat -- "${CORPUS}/${STEM}.txt"; echo x)" = "${_want}x" ]
}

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
  _want+="v1.2.3-rc9 v1.2.3-rc10${_t}1"$'\n'
  _want+="v1.2.3-rc10 v1.2.3-rc9${_t}2"$'\n'
  _want+="v1.2.3-rc1 v1.2.3-rc1${_t}0"$'\n'
  _want+="v1.2.4-rc1 v1.2.3${_t}2"$'\n'
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
  [ "$(cat -- "${GOLDEN}/${STEM}.golden"; echo x)" = "${_want}x" ]
}

@test "s72: the shell result matches the golden" {
  [[ -f "${CORPUS}/${STEM}.txt" ]] || { echo "missing corpus: ${STEM}"; return 1; }
  [[ -f "${GOLDEN}/${STEM}.golden" ]] || { echo "missing golden: ${STEM}"; return 1; }
  _shell_result > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/${STEM}.golden"
}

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
