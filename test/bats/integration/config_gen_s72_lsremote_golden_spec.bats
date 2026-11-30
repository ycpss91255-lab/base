#!/usr/bin/env bats
#
# config_gen_s72_lsremote_golden_spec.bats -- the s72 corpus of `git
# ls-remote` output against what today's shell picks as the newest stable tag
# (base#2304, S72e of base#1807 under base#1395).
#
# why: Before any Go code reads `git ls-remote --tags --sort=-v:refname`
# output, the shell's reading of it is pinned. Each corpus file
# testdata/corpus/s72/s72_lsremote_*.txt holds what a stub `git` prints
# (one "<sha>TAB<ref>" per line); the matching golden holds two lines,
# "latest=<_get_latest_version output>" (dist/script/base/upgrade.sh) and
# "detect=<_detect_template_version output>" (the ls-remote branch of
# dist/script/base/init.sh). Neither function prints a newline; the golden
# adds one with printf '%s\n'. upgrade.sh refuses to be sourced inside a git
# checkout, so both function bodies are cut out with sed and eval'd, the way
# test/bats/unit/upgrade_spec.bats does. The spec regenerates the golden from
# the shell and fails on any byte difference, on a corpus with no golden, and
# on a golden with no corpus.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
}

# _shell_result <stem> -- print the two golden lines the shell yields for the
# corpus file <stem>.txt, with a stub `git` that prints that file.
_shell_result() {
  local _stem="$1" _stub="${BATS_TEST_TMPDIR}/stub" _empty="${BATS_TEST_TMPDIR}/nover"
  mkdir -p "${_stub}" "${_empty}"
  printf '#!/bin/sh\ncat -- "%s"\n' "${CORPUS}/${_stem}.txt" > "${_stub}/git"
  chmod +x "${_stub}/git"
  PATH="${_stub}:${PATH}" EMPTY_DIR="${_empty}" bash -c '
    eval "$(sed -n "/^_get_latest_version() {\$/,/^}\$/p" /source/dist/script/base/upgrade.sh)"
    eval "$(sed -n "/^_detect_template_version() {\$/,/^}\$/p" /source/dist/script/base/init.sh)"
    TEMPLATE_REMOTE=anything
    TEMPLATE_DIR="${EMPTY_DIR}"
    BASE_UPSTREAM_REMOTE=anything
    printf "latest=%s\n" "$(_get_latest_version)"
    unset TEMPLATE_REMOTE
    printf "detect=%s\n" "$(_detect_template_version)"
  '
}

# why: a missing corpus or golden would silently pin nothing.
@test "s72: the lsremote corpus and golden exist" {
  local _s
  for _s in s72_lsremote_mixed s72_lsremote_empty; do
    [[ -f "${CORPUS}/${_s}.txt" ]] || { echo "missing corpus: ${_s}"; return 1; }
    [[ -f "${GOLDEN}/${_s}.golden" ]] || { echo "missing golden: ${_s}"; return 1; }
  done
}

# why: the mixed input must be the issue's four refs in its order, each sha
# forty identical digits, or the golden pins another case (base#2304).
@test "s72: the mixed corpus holds the issue's four refs" {
  local _sha _t=$'\t' _want
  _sha=1111111111111111111111111111111111111111
  _want="${_sha}${_t}refs/tags/v0.43.0-rc1"$'\n'
  _want+="${_sha}${_t}refs/tags/v0.43.0^{}"$'\n'
  _want+="${_sha}${_t}refs/tags/v0.43.0"$'\n'
  _want+="${_sha}${_t}refs/tags/v0.42.1"$'\n'
  [[ -f "${CORPUS}/s72_lsremote_mixed.txt" ]] || { echo "missing corpus: mixed"; return 1; }
  [ "$(cat -- "${CORPUS}/s72_lsremote_mixed.txt"; echo x)" = "${_want}x" ]
}

# why: the empty case is a stub git that succeeds with no output at all.
@test "s72: the empty corpus is zero bytes" {
  [[ -f "${CORPUS}/s72_lsremote_empty.txt" ]] || { echo "missing corpus: empty"; return 1; }
  [ ! -s "${CORPUS}/s72_lsremote_empty.txt" ]
}

# why: the worked results come from the issue, not from the shell: rc and
# peeled ^{} refs are skipped, the first vX.Y.Z wins; no tags gives "".
@test "s72: the goldens hold the issue's results" {
  [[ -f "${GOLDEN}/s72_lsremote_mixed.golden" ]] || { echo "missing golden: mixed"; return 1; }
  [[ -f "${GOLDEN}/s72_lsremote_empty.golden" ]] || { echo "missing golden: empty"; return 1; }
  [ "$(cat -- "${GOLDEN}/s72_lsremote_mixed.golden"; echo x)" = $'latest=v0.43.0\ndetect=v0.43.0\nx' ]
  [ "$(cat -- "${GOLDEN}/s72_lsremote_empty.golden"; echo x)" = $'latest=\ndetect=\nx' ]
}

# why: the two functions read the corpus the way the golden says; the shell
# result must match it byte for byte.
@test "s72: the shell result matches every lsremote golden" {
  local _f _stem _n=0
  for _f in "${CORPUS}"/s72_lsremote_*.txt; do
    [[ -e "${_f}" ]] || continue
    _n=$((_n + 1))
    _stem="$(basename -- "${_f}" .txt)"
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "missing golden: ${_stem}"; return 1; }
    _shell_result "${_stem}" > "${BATS_TEST_TMPDIR}/got"
    cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/${_stem}.golden" || { echo "differs: ${_stem}"; return 1; }
  done
  [ "${_n}" -ge 1 ] || { echo "no s72 lsremote corpus files"; return 1; }
}

# why: a golden whose corpus file was deleted would stand for nothing.
@test "s72: every lsremote golden has a corpus file" {
  local _g _stem _bad=0
  for _g in "${GOLDEN}"/s72_lsremote_*.golden; do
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
@test "s72: every lsremote corpus file has a golden" {
  local _f _stem _n=0 _bad=0
  for _f in "${CORPUS}"/s72_lsremote_*.txt; do
    [[ -e "${_f}" ]] || continue
    _n=$((_n + 1))
    _stem="$(basename -- "${_f}" .txt)"
    if [[ ! -f "${GOLDEN}/${_stem}.golden" ]]; then
      printf 'corpus with no golden: %s\n' "${_stem}"
      _bad=1
    fi
  done
  [ "${_n}" -ge 1 ] || { echo "no s72 lsremote corpus files"; return 1; }
  [ "${_bad}" -eq 0 ]
}
