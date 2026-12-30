#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

_CASES=(latest pinned)

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  LIB="/source/dist/script/docker/lib"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  CORPUS="${TESTDATA}/corpus/s43"
  GOLDEN="${TESTDATA}/golden/s43"
}

_project_events() {
  jq -r '[.body, .attributes.display]
    + [ ("matched", "available", "names", "rewritten") as $k
        | select(.attributes[$k] != null)
        | "\($k)=\(.attributes[$k])" ]
    | join("\t")' "$1"
}

_regen_case() {
  local _name="s43_hadolint_dl3007_${1}" _d="${BATS_TEST_TMPDIR}/${1}"
  [[ -f "${CORPUS}/${_name}.Dockerfile" ]] || {
    echo "fixture missing: ${_name}.Dockerfile" >&2
    return 1
  }
  mkdir -p "${_d}"
  cp -- "${CORPUS}/${_name}.Dockerfile" "${_d}/Dockerfile"
  (
    cd "${_d}" || exit 1
    LOG_FORMAT=json bash -c '
      source "$1/_lib.sh"; source "$1/dockerfile_migrate.sh"
      apply_migrations Dockerfile > raw.events
      migrated_files > out.files
    ' _ "${LIB}"
  ) || return 1
  _project_events "${_d}/raw.events" > "${_d}/out.events"
  cp -- "${_d}/Dockerfile" "${_d}/out.dockerfile"
}

_check_case() {
  local _name="s43_hadolint_dl3007_${1}" _d="${BATS_TEST_TMPDIR}/${1}" _e _bad=0
  for _e in dockerfile files events; do
    [[ -f "${GOLDEN}/${_name}.${_e}" ]] || {
      echo "golden missing: ${_name}.${_e}" >&2
      _bad=1
    }
  done
  (( _bad == 0 )) || return 1
  _regen_case "$1" || return 1
  for _e in dockerfile files events; do
    cmp -- "${_d}/out.${_e}" "${GOLDEN}/${_name}.${_e}" || _bad=1
  done
  (( _bad == 0 ))
}

@test "s43 hadolint dl3007 golden: latest is pinned" {
  run _check_case latest
  assert_success
}

@test "s43 hadolint dl3007 golden: pinned keeps its tag" {
  run _check_case pinned
  assert_success
}

@test "s43 hadolint dl3007 golden: latest events golden equals the issue's literal events" {
  run cat "${GOLDEN}/s43_hadolint_dl3007_latest.events"
  assert_success
  assert_output "$(printf '%s\n%s' \
    $'dockerfile_patched\t  Dockerfile patched: hadolint DL3007/DL3046/DL3003/DL3042/DL4006/DL3006/DL3066 (#567 m5, #946)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 16 matched (hadolint), 1 file(s) rewritten\tmatched=1\tavailable=16\tnames=hadolint\trewritten=1')"
}

@test "s43 hadolint dl3007 golden: latest dockerfile golden equals the issue's literal" {
  local _bats _alpine _df="/source/dockerfile/Dockerfile.test-tools"
  _bats="$(sed -n 's|^ARG BATS_VERSION=\(.*\)$|\1|p' "${_df}")"
  _alpine="$(sed -n 's|^ARG ALPINE_VERSION=\(.*\)$|\1|p' "${_df}")"
  [[ -n "${_bats}" && "${_bats}" != *$'\n'* ]] || fail \
    "could not read ARG BATS_VERSION from dockerfile/Dockerfile.test-tools"
  [[ -n "${_alpine}" && "${_alpine}" != *$'\n'* ]] || fail \
    "could not read ARG ALPINE_VERSION from dockerfile/Dockerfile.test-tools"
  run cat "${GOLDEN}/s43_hadolint_dl3007_latest.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    "FROM bats/bats:${_bats} AS bats-helper" \
    "FROM alpine:${_alpine} AS lint-tools" \
    'SHELL ["/bin/ash", "-o", "pipefail", "-c"]')"
}

@test "s43 hadolint dl3007 golden: pinned dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_dl3007_pinned.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    '# tool-pin: ignore -- fixture bytes for the hadolint DL3007 migration, never built (base#2342)' \
    'FROM alpine:3.19 AS lint-tools' \
    'SHELL ["/bin/ash", "-o", "pipefail", "-c"]')"
}

@test "s43 hadolint dl3007 golden: both cases have files Dockerfile and the same events" {
  local _c
  for _c in "${_CASES[@]}"; do
    run cat "${GOLDEN}/s43_hadolint_dl3007_${_c}.files"
    assert_output "Dockerfile" || fail "case: ${_c}"
  done
  cmp -- "${GOLDEN}/s43_hadolint_dl3007_latest.events" \
    "${GOLDEN}/s43_hadolint_dl3007_pinned.events"
}

@test "s43 hadolint dl3007 golden: latest alpine tag equals ARG ALPINE_VERSION" {
  local _pinned _written
  _pinned="$(sed -n 's|^ARG ALPINE_VERSION=\(.*\)$|\1|p' \
    /source/dockerfile/Dockerfile.test-tools)"
  [[ -n "${_pinned}" ]] || fail "could not read ARG ALPINE_VERSION from dockerfile/Dockerfile.test-tools"
  [[ -f "${GOLDEN}/s43_hadolint_dl3007_latest.dockerfile" ]] || fail "golden missing: s43_hadolint_dl3007_latest.dockerfile"
  _written="$(sed -n 's|^FROM alpine:\([^[:space:]]*\).*|\1|p' \
    "${GOLDEN}/s43_hadolint_dl3007_latest.dockerfile")"
  [[ "${_written}" == "${_pinned}" ]] || fail "golden writes alpine:${_written}, Dockerfile.test-tools pins alpine:${_pinned}"
}

@test "s43 hadolint dl3007 golden: every fixture has exactly its three goldens and no extra" {
  local _f _stem _e _n=0 _bad=0
  for _f in "${CORPUS}"/s43_hadolint_dl3007_*.Dockerfile; do
    [[ -e "${_f}" ]] || continue
    (( ++_n ))
    _stem="$(basename -- "${_f}" .Dockerfile)"
    for _e in dockerfile files events; do
      if [[ ! -f "${GOLDEN}/${_stem}.${_e}" ]]; then
        echo "fixture with no golden: ${_stem}.${_e}" >&2
        _bad=1
      fi
    done
  done
  for _f in "${GOLDEN}"/s43_hadolint_dl3007_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}")"
    _stem="${_stem%.*}"
    case "${_f##*.}" in
      dockerfile | files | events) ;;
      *) echo "unexpected golden extension: ${_f}" >&2; _bad=1 ;;
    esac
    if [[ ! -f "${CORPUS}/${_stem}.Dockerfile" ]]; then
      echo "golden with no fixture: ${_f}" >&2
      _bad=1
    fi
  done
  for _stem in "${_CASES[@]}"; do
    [[ -f "${CORPUS}/s43_hadolint_dl3007_${_stem}.Dockerfile" ]] || {
      echo "fixture missing: s43_hadolint_dl3007_${_stem}" >&2
      _bad=1
    }
  done
  (( _n == 2 )) || {
    echo "expected 2 s43_hadolint_dl3007 fixtures, found ${_n}" >&2
    _bad=1
  }
  (( _bad == 0 ))
}
