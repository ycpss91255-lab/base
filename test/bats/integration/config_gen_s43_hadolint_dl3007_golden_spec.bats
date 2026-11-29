#!/usr/bin/env bats
#
# config_gen_s43_hadolint_dl3007_golden_spec.bats -- the s43 hadolint DL3007
# (migration 5, `:latest` pinned to a tag) corpus against the .dockerfile /
# .files / .events goldens (base#2342, S43l-1 of base#2071).
#
# why: before any Go migration exists, the shell apply_migrations
# (dist/script/docker/lib/dockerfile_migrate.sh) is the oracle; the Go side must
# match byte for byte. Fixtures are
# dockerfile/config-gen/testdata/corpus/s43/s43_hadolint_dl3007_<case>.Dockerfile,
# goldens testdata/golden/s43/s43_hadolint_dl3007_<case>.{dockerfile,files,events}
# (same shape as config_gen_s43_harness_golden_spec.bats). The fixture is run as
# the relative path `Dockerfile` in a scratch directory with LOG_FORMAT=json.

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

# _project_events <raw-json-lines-file> -- same projection as base#2057.
_project_events() {
  jq -r '[.body, .attributes.display]
    + [ ("matched", "available", "names", "rewritten") as $k
        | select(.attributes[$k] != null)
        | "\($k)=\(.attributes[$k])" ]
    | join("\t")' "$1"
}

# _regen_case <case> -- run apply_migrations on s43_hadolint_dl3007_<case>.Dockerfile
# and leave out.{dockerfile,files,events} in ${BATS_TEST_TMPDIR}/<case>/.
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

# _check_case <case> -- regenerate and compare each output with its golden.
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

# ── one test per case ───────────────────────────────────────────────────────

# why: DL3007 pins :latest of bats/bats and alpine; DL4006 adds the SHELL line.
@test "s43 hadolint dl3007 golden: latest is pinned" {
  run _check_case latest
  assert_success
}

# why: an already pinned tag is not rewritten; only the DL4006 SHELL line is added.
@test "s43 hadolint dl3007 golden: pinned keeps its tag" {
  run _check_case pinned
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the latest events as literals; pin them so a wrong golden
# cannot pass by being regenerated the same way.
@test "s43 hadolint dl3007 golden: latest events golden equals the issue's literal events" {
  run cat "${GOLDEN}/s43_hadolint_dl3007_latest.events"
  assert_success
  assert_output "$(printf '%s\n%s' \
    $'dockerfile_patched\t  Dockerfile patched: hadolint DL3007/DL3046/DL3003/DL3042/DL4006/DL3006/DL3066 (#567 m5, #946)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 16 matched (hadolint), 1 file(s) rewritten\tmatched=1\tavailable=16\tnames=hadolint\trewritten=1')"
}

# why: the issue gives the latest Dockerfile as a literal.
@test "s43 hadolint dl3007 golden: latest dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_dl3007_latest.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    'FROM bats/bats:1.13.0 AS bats-helper' \
    'FROM alpine:3.23 AS lint-tools' \
    'SHELL ["/bin/ash", "-o", "pipefail", "-c"]')"
}

# why: the issue gives the pinned Dockerfile as a literal: tag kept, SHELL added.
# The fixture's `FROM alpine:3.19` needs a `# tool-pin: ignore` marker above it
# (pin-coverage lint, base#2423); the migration keeps comments, so the marker is
# line 1 of the golden too.
@test "s43 hadolint dl3007 golden: pinned dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_dl3007_pinned.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    '# tool-pin: ignore -- fixture bytes for the hadolint DL3007 migration, never built (base#2342)' \
    'FROM alpine:3.19 AS lint-tools' \
    'SHELL ["/bin/ash", "-o", "pipefail", "-c"]')"
}

# why: both cases are rewritten (SHELL added), so .files is the single path
# Dockerfile and .events equals the latest events (issue item 2).
@test "s43 hadolint dl3007 golden: both cases have files Dockerfile and the same events" {
  local _c
  for _c in "${_CASES[@]}"; do
    run cat "${GOLDEN}/s43_hadolint_dl3007_${_c}.files"
    assert_output "Dockerfile" || fail "case: ${_c}"
  done
  cmp -- "${GOLDEN}/s43_hadolint_dl3007_latest.events" \
    "${GOLDEN}/s43_hadolint_dl3007_pinned.events"
}

# why: the alpine tag written by DL3007 is the series this repo pins, read from
# the source of truth rather than a literal (same check as the oracle's unit spec).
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

# ── the partition check ─────────────────────────────────────────────────────

# why: each dl3007 fixture has exactly the three goldens and no golden lacks a
# fixture; the case set is exactly the two the issue lists.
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
