#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s72"
  GOLDEN="${TESTDATA}/golden/s72"
  UPGRADE=/source/dist/script/base/upgrade.sh
  INIT=/source/dist/script/base/init.sh
}

_fn_body() {
  local _body
  _body="$(sed -n "/^$2() {\$/,/^}\$/p" "$1")"
  [[ -n "${_body}" ]] || { echo "no $2 in $1" >&2; return 1; }
  printf '%s\n' "${_body}"
}

_lsremote_result() {
  local _stub="${BATS_TEST_TMPDIR}/stub" _nover="${BATS_TEST_TMPDIR}/nover" _latest _detect
  _latest="$(_fn_body "${UPGRADE}" _get_latest_version)" || return 1
  _detect="$(_fn_body "${INIT}" _detect_template_version)" || return 1
  mkdir -p "${_stub}" "${_nover}"
  cat > "${_stub}/git" <<'STUB'
#!/bin/sh
[ "$*" = "ls-remote --tags --sort=-v:refname stub-remote" ] || { echo "unexpected git $*" >&2; exit 1; }
cat -- "${STUB_REFS}"
STUB
  chmod +x "${_stub}/git"
  printf 'latest='
  PATH="${_stub}:${PATH}" STUB_REFS="${CORPUS}/$1.txt" TEMPLATE_REMOTE=stub-remote \
    bash -c 'eval "$1"; _strict() { set -euo pipefail; _get_latest_version; }; _strict' _ "${_latest}" || return 1
  printf '\ndetect='
  PATH="${_stub}:${PATH}" STUB_REFS="${CORPUS}/$1.txt" BASE_UPSTREAM_REMOTE=stub-remote TEMPLATE_DIR="${_nover}" \
    env -u TEMPLATE_REMOTE bash -c 'eval "$1"; _strict() { set -euo pipefail; _detect_template_version; }; _strict' _ "${_detect}" || return 1
  printf '\n'
}

@test "s72 lsremote: the mixed and empty corpora each have a golden and no lsremote file lacks its pair" {
  local _f _stem _bad=0
  for _stem in s72_lsremote_mixed s72_lsremote_empty; do
    [[ -f "${CORPUS}/${_stem}.txt" ]] || { echo "missing corpus: ${_stem}"; _bad=1; }
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "missing golden: ${_stem}"; _bad=1; }
  done
  for _f in "${CORPUS}"/s72_lsremote_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .txt)"
    [[ -f "${GOLDEN}/${_stem}.golden" ]] || { echo "corpus with no golden: ${_f##*/}"; _bad=1; }
  done
  for _f in "${GOLDEN}"/s72_lsremote_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .golden)"
    [[ -f "${CORPUS}/${_stem}.txt" ]] || { echo "golden with no corpus: ${_f##*/}"; _bad=1; }
  done
  [ "${_bad}" -eq 0 ]
}

@test "s72 lsremote: the mixed corpus holds the issue's four refs" {
  printf '1111111111111111111111111111111111111111\t%s\n' \
    'refs/tags/v0.43.0-rc1' \
    'refs/tags/v0.43.0^{}' \
    'refs/tags/v0.43.0' \
    'refs/tags/v0.42.1' > "${BATS_TEST_TMPDIR}/want"
  cmp -- "${BATS_TEST_TMPDIR}/want" "${CORPUS}/s72_lsremote_mixed.txt"
}

@test "s72 lsremote: the empty corpus is zero bytes" {
  cmp -- /dev/null "${CORPUS}/s72_lsremote_empty.txt"
}

@test "s72 lsremote: the goldens hold the issue's results" {
  printf 'latest=v0.43.0\ndetect=v0.43.0\n' > "${BATS_TEST_TMPDIR}/mixed"
  printf 'latest=\ndetect=\n' > "${BATS_TEST_TMPDIR}/empty"
  cmp -- "${BATS_TEST_TMPDIR}/mixed" "${GOLDEN}/s72_lsremote_mixed.golden"
  cmp -- "${BATS_TEST_TMPDIR}/empty" "${GOLDEN}/s72_lsremote_empty.golden"
}

@test "s72 lsremote: both functions match the mixed golden" {
  _lsremote_result s72_lsremote_mixed > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_lsremote_mixed.golden"
}

@test "s72 lsremote: both functions match the empty golden" {
  _lsremote_result s72_lsremote_empty > "${BATS_TEST_TMPDIR}/got"
  cmp -- "${BATS_TEST_TMPDIR}/got" "${GOLDEN}/s72_lsremote_empty.golden"
}
