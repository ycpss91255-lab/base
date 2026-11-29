#!/usr/bin/env bats
#
# config_gen_s72_dotversion_golden_spec.bats -- the s72 corpus of `.version`
# file contents against what today's shell prints as the template version
# (base#2305, S72f of base#1807 under base#1395).
#
# why: Before any Go code reads <TEMPLATE_DIR>/.version, the shell's reading of
# it is pinned. Each corpus file testdata/corpus/s72/s72_dotversion_*.txt holds
# the bytes of a `.version` file; the matching golden holds one line,
# "version=<_detect_template_version output>" (the `.version` branch of
# dist/script/base/init.sh). The function prints no newline; the golden adds
# one with printf '%s\n'. The function body is cut out with sed and eval'd,
# TEMPLATE_DIR points at a temp dir where the corpus file is copied to
# `.version`. The spec regenerates the golden from the shell and fails on any
# byte difference, on a corpus with no golden, and on a golden with no corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
}

# _shell_result <stem> -- print the golden line the shell yields for the
# corpus file <stem>.txt installed as <TEMPLATE_DIR>/.version. A stub `git`
# that would print a newer tag proves the ls-remote branch is never taken.
_shell_result() {
  local _stem="$1" _stub="${BATS_TEST_TMPDIR}/stub" _tdir="${BATS_TEST_TMPDIR}/tpl"
  mkdir -p "${_stub}" "${_tdir}"
  printf '#!/bin/sh\nprintf "sha\\trefs/tags/v9.9.9\\n"\n' > "${_stub}/git"
  chmod +x "${_stub}/git"
  cp -- "${CORPUS}/${_stem}.txt" "${_tdir}/.version"
  PATH="${_stub}:${PATH}" TDIR="${_tdir}" bash -c '
    eval "$(sed -n "/^_detect_template_version() {\$/,/^}\$/p" /source/dist/script/base/init.sh)"
    TEMPLATE_DIR="${TDIR}"
    TEMPLATE_REMOTE=anything
    BASE_UPSTREAM_REMOTE=anything
    printf "version=%s\n" "$(_detect_template_version)"
  '
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the dotversion corpus and golden exist" {
  local _s
  for _s in s72_dotversion_plain s72_dotversion_spaced s72_dotversion_rc s72_dotversion_empty; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; return 1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; return 1; }
  done
}

# why: the corpus bytes must be the issue's four inputs, or the golden pins
# another case (base#2305).
@test "s72: the dotversion corpus holds the issue's four inputs" {
  local _s
  for _s in s72_dotversion_plain s72_dotversion_spaced s72_dotversion_rc s72_dotversion_empty; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; return 1; }
  done
  [ "$(cat -- "${CORPUS}/s72_dotversion_plain.txt"; echo x)" = $'v0.43.0\nx' ]
  [ "$(cat -- "${CORPUS}/s72_dotversion_spaced.txt"; echo x)" = $' v0.43.0 \n\nx' ]
  [ "$(cat -- "${CORPUS}/s72_dotversion_rc.txt"; echo x)" = $'v0.43.0-rc1\nx' ]
  [ ! -s "${CORPUS}/s72_dotversion_empty.txt" ]
}

# why: the worked results come from the issue, not from the shell: whitespace
# is stripped, the text is not format-checked, an empty file gives "".
@test "s72: the dotversion goldens hold the issue's results" {
  local _s
  for _s in s72_dotversion_plain s72_dotversion_spaced s72_dotversion_rc s72_dotversion_empty; do
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; return 1; }
  done
  [ "$(cat -- "${GOLDEN}/s72_dotversion_plain.golden"; echo x)" = $'version=v0.43.0\nx' ]
  [ "$(cat -- "${GOLDEN}/s72_dotversion_spaced.golden"; echo x)" = $'version=v0.43.0\nx' ]
  [ "$(cat -- "${GOLDEN}/s72_dotversion_rc.golden"; echo x)" = $'version=v0.43.0-rc1\nx' ]
  [ "$(cat -- "${GOLDEN}/s72_dotversion_empty.golden"; echo x)" = $'version=\nx' ]
}

# why: the function reads the corpus the way the golden says; the shell
# result must match it byte for byte, and the empty file must not fall back
# to ls-remote (the stub git would print v9.9.9).
@test "s72: the shell result matches every dotversion golden" {
  local _f _stem _n=0
  for _f in "${CORPUS}"/s72_dotversion_*.txt; do
    [[ -e "${_f}" ]] || continue
    _n=$((_n + 1))
    _stem="$(basename -- "${_f}" .txt)"
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "missing golden: ${_stem}"; return 1; }
    _shell_result "${_stem}" > "${BATS_TEST_TMPDIR}/got"
    cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/${_stem}.golden" || { echo "differs: ${_stem}"; return 1; }
  done
  [ "${_n}" -ge 1 ] || { echo "no s72 dotversion corpus files"; return 1; }
}

# why: a golden whose corpus file was deleted would stand for nothing.
@test "s72: every dotversion golden has a corpus file" {
  local _g _stem _bad=0
  for _g in "${GOLDEN}"/s72_dotversion_*.golden; do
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
@test "s72: every dotversion corpus file has a golden" {
  local _f _stem _n=0 _bad=0
  for _f in "${CORPUS}"/s72_dotversion_*.txt; do
    [[ -e "${_f}" ]] || continue
    _n=$((_n + 1))
    _stem="$(basename -- "${_f}" .txt)"
    if [[ ! -f "${GOLDEN}/${_stem}.golden" ]]; then
      printf 'corpus with no golden: %s\n' "${_stem}"
      _bad=1
    fi
  done
  [ "${_n}" -ge 1 ] || { echo "no s72 dotversion corpus files"; return 1; }
  [ "${_bad}" -eq 0 ]
}
