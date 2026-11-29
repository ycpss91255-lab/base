#!/usr/bin/env bats
#
# config_gen_s72_dotversion_golden_spec.bats -- the s72 corpus of .version
# file contents against what today's shell makes of it (base#2305, S72f of
# base#1807 under base#1395).
#
# why: Before any Go code reads the template version, the shell's reading of
# the .version branch of _detect_template_version (dist/script/base/init.sh)
# is pinned. Each corpus file testdata/corpus/s72/s72_dotversion_*.txt is the
# content of a .version file; the matching golden
# testdata/golden/s72/s72_dotversion_*.golden is one line "version=<output>".
# The spec extracts the function body with sed, evals it with TEMPLATE_DIR
# pointing at a temp directory holding the corpus as .version, and fails on
# any byte difference, on a corpus with no golden, and on a golden with no
# corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  STEMS=(s72_dotversion_plain s72_dotversion_spaced s72_dotversion_rc
    s72_dotversion_empty)
}

# _shell_result STEM -- print the golden line the shell yields for the corpus
# file: "version=<output of _detect_template_version>".
_shell_result() {
  local _stem="$1" _dir="${BATS_TEST_TMPDIR}/tpl-${1}" _fn _out
  mkdir -p -- "${_dir}"
  cp -- "${CORPUS}/${_stem}.txt" "${_dir}/.version"
  _fn="$(sed -n '/^_detect_template_version() {$/,/^}$/p' \
    /source/dist/script/base/init.sh)"
  _out="$(TEMPLATE_DIR="${_dir}" FN="${_fn}" bash -c 'eval "${FN}"; _detect_template_version')"
  printf 'version=%s\n' "${_out}"
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the dotversion corpus and golden exist" {
  local _s _bad=0
  for _s in "${STEMS[@]}"; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; _bad=1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

# why: the inputs must be the issue's own four, byte for byte, or the golden
# pins other cases (base#2305).
@test "s72: the corpus holds the issue's four inputs" {
  local _s _bad=0
  declare -A _want=(
    [s72_dotversion_plain]=$'v0.43.0\n'
    [s72_dotversion_spaced]=$' v0.43.0 \n\n'
    [s72_dotversion_rc]=$'v0.43.0-rc1\n'
    [s72_dotversion_empty]=''
  )
  for _s in "${STEMS[@]}"; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; _bad=1; continue; }
    [ "$(cat -- "${CORPUS}/${_s}.txt"; echo x)" = "${_want[${_s}]}x" ] \
      || { echo "wrong corpus bytes: ${_s}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

# why: the worked results come from the issue's list, not from the shell. The
# empty file stays an empty version: the file exists, so no ls-remote.
@test "s72: the golden holds the issue's results" {
  local _s _bad=0
  declare -A _want=(
    [s72_dotversion_plain]=$'version=v0.43.0\n'
    [s72_dotversion_spaced]=$'version=v0.43.0\n'
    [s72_dotversion_rc]=$'version=v0.43.0-rc1\n'
    [s72_dotversion_empty]=$'version=\n'
  )
  for _s in "${STEMS[@]}"; do
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; _bad=1; continue; }
    [ "$(cat -- "${GOLDEN}/${_s}.golden"; echo x)" = "${_want[${_s}]}x" ] \
      || { echo "wrong golden bytes: ${_s}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

# why: the .version branch of _detect_template_version reads each corpus file
# the way the golden says; the shell result must match it byte for byte.
@test "s72: the shell result matches the golden" {
  local _s _bad=0
  for _s in "${STEMS[@]}"; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; _bad=1; continue; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; _bad=1; continue; }
    _shell_result "${_s}" > "${BATS_TEST_TMPDIR}/got-${_s}"
    cmp -- "${BATS_TEST_TMPDIR}/got-${_s}" "${GOLDEN}/${_s}.golden" \
      || { echo "golden differs: ${_s}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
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
