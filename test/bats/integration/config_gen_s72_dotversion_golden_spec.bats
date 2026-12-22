#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  STEMS=(s72_dotversion_plain s72_dotversion_spaced s72_dotversion_rc
    s72_dotversion_empty)
}

_detect_in() {
  local _fn _out
  _fn="$(sed -n '/^_detect_template_version() {$/,/^}$/p' \
    /source/dist/script/base/init.sh)"
  _out="$(cd -- "$1" && TEMPLATE_DIR="$1" FN="${_fn}" bash -c 'eval "${FN}"; _detect_template_version')"
  printf 'version=%s\n' "${_out}"
}

_shell_result() {
  local _stem="$1" _dir="${BATS_TEST_TMPDIR}/tpl-${1}"
  mkdir -p -- "${_dir}"
  cp -- "${CORPUS}/${_stem}.txt" "${_dir}/.version"
  _detect_in "${_dir}"
}

@test "s72: the dotversion corpus and golden exist" {
  local _s _bad=0
  for _s in "${STEMS[@]}"; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; _bad=1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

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

@test "s72: an empty .version stays empty when the remote has a release tag" {
  local _remote="${BATS_TEST_TMPDIR}/remote" _none="${BATS_TEST_TMPDIR}/no-version"
  git init -q -- "${_remote}"
  git -C "${_remote}" -c user.name=test -c user.email=test@example.invalid \
    commit -q --allow-empty -m release
  git -C "${_remote}" tag v9.9.9
  mkdir -p -- "${_none}"
  export TEMPLATE_REMOTE="${_remote}"
  run _detect_in "${_none}"
  assert_success
  assert_output 'version=v9.9.9'
  run _shell_result s72_dotversion_empty
  assert_success
  assert_output 'version='
}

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
