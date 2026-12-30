#!/usr/bin/env bats
#
# config_gen_s43_hadolint_golden_spec.bats -- the s43 hadolint (migration 5)
# corpus against the .dockerfile / .files / .events goldens (base#2071, S43l
# of base#1776).
#
# why: Before any Go migration exists, the shell `apply_migrations`
# (dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
# dockerfile/config-gen/testdata/corpus/s43/s43_hadolint_<case>.Dockerfile has
# three goldens under testdata/golden/s43/ (same shape as base#2057):
#   .dockerfile  the Dockerfile bytes after apply_migrations
#   .files       `migrated_files` stdout (0 bytes when nothing was rewritten)
#   .events      one projected event per line, tab separated:
#                <body> TAB <display> [TAB matched=.. TAB available=.. TAB
#                names=.. TAB rewritten=..]
# The fixture is run as the relative path `Dockerfile` in a scratch directory.
# The prefix is s43_hadolint_, which does not collide with s43_migrate_ or
# s43_wcopy_ (internal/testcorpus wants unique basenames).

bats_require_minimum_version 1.5.0

# The eight cases the issue lists; _REWRITTEN_CASES is the subset whose
# .files golden is the single path Dockerfile.
_ALL_CASES=(pin_latest useradd_mid useradd_usermod cd_lint pip_r from_param user_root_pragma user_other)
_REWRITTEN_CASES=(pin_latest useradd_mid useradd_usermod cd_lint pip_r from_param user_root_pragma)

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

# _regen_case <case> -- run apply_migrations on s43_hadolint_<case>.Dockerfile
# and leave out.{dockerfile,files,events} in ${BATS_TEST_TMPDIR}/<case>/.
_regen_case() {
  local _name="s43_hadolint_${1}" _d="${BATS_TEST_TMPDIR}/${1}"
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
  local _name="s43_hadolint_${1}" _d="${BATS_TEST_TMPDIR}/${1}" _e _bad=0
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
@test "s43 hadolint golden: pin_latest is rewritten" {
  run _check_case pin_latest
  assert_success
}

# why: DL3046 adds -l to a useradd with options before -u.
@test "s43 hadolint golden: useradd_mid is rewritten" {
  run _check_case useradd_mid
  assert_success
}

# why: only useradd gets -l; the usermod -l on the same line stays.
@test "s43 hadolint golden: useradd_usermod leaves usermod -l alone" {
  run _check_case useradd_usermod
  assert_success
}

# why: DL3003 pragma above each `RUN cd /lint`, same indent, echo line untouched.
@test "s43 hadolint golden: cd_lint gets a DL3003 pragma" {
  run _check_case cd_lint
  assert_success
}

# why: DL3042 adds --no-cache-dir to pip install.
@test "s43 hadolint golden: pip_r is rewritten" {
  run _check_case pip_r
  assert_success
}

# why: DL3006 pragma above each parameterised FROM.
@test "s43 hadolint golden: from_param gets a DL3006 pragma" {
  run _check_case from_param
  assert_success
}

# why: an existing DL3002 pragma above USER root is extended with DL3066.
@test "s43 hadolint golden: user_root_pragma extends the pragma" {
  run _check_case user_root_pragma
  assert_success
}

# why: non-root USER lines are the fixed point, nothing is rewritten.
@test "s43 hadolint golden: user_other is unchanged" {
  run _check_case user_other
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the rewritten pin_latest events as literals; pin them so
# a wrong golden cannot pass by being regenerated the same way.
@test "s43 hadolint golden: pin_latest events golden equals the issue's literal events" {
  run cat "${GOLDEN}/s43_hadolint_pin_latest.events"
  assert_success
  assert_output "$(printf '%s\n%s' \
    $'dockerfile_patched\t  Dockerfile patched: hadolint DL3007/DL3046/DL3003/DL3042/DL4006/DL3006/DL3066 (#567 m5, #946)' \
    $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 16 matched (hadolint), 1 file(s) rewritten\tmatched=1\tavailable=16\tnames=hadolint\trewritten=1')"
}

# why: the issue gives the pin_latest Dockerfile as a literal.
@test "s43 hadolint golden: pin_latest dockerfile golden equals the issue's literal" {
  local _bats _alpine _df="/source/dockerfile/Dockerfile.test-tools"
  _bats="$(sed -n 's|^ARG BATS_VERSION=\(.*\)$|\1|p' "${_df}")"
  _alpine="$(sed -n 's|^ARG ALPINE_VERSION=\(.*\)$|\1|p' "${_df}")"
  [[ -n "${_bats}" && "${_bats}" != *$'\n'* ]] || fail \
    "could not read ARG BATS_VERSION from dockerfile/Dockerfile.test-tools"
  [[ -n "${_alpine}" && "${_alpine}" != *$'\n'* ]] || fail \
    "could not read ARG ALPINE_VERSION from dockerfile/Dockerfile.test-tools"
  run cat "${GOLDEN}/s43_hadolint_pin_latest.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' \
    "FROM bats/bats:${_bats} AS bats-helper" \
    "FROM alpine:${_alpine} AS lint-tools" \
    'SHELL ["/bin/ash", "-o", "pipefail", "-c"]')"
}

# why: a rewrite is recorded as the Dockerfile path, one line.
@test "s43 hadolint golden: rewritten cases have the single path Dockerfile as files golden" {
  local _c
  for _c in "${_REWRITTEN_CASES[@]}"; do
    run cat "${GOLDEN}/s43_hadolint_${_c}.files"
    assert_output "Dockerfile" || fail "case: ${_c}"
  done
}

# why: the issue gives the useradd_usermod result: only useradd gets -l.
@test "s43 hadolint golden: useradd_usermod dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_useradd_usermod.dockerfile"
  assert_success
  assert_output 'RUN useradd -l -m -s /bin/bash -u "${USER_UID}" "${USER_NAME}" && usermod -l "${USER_NAME}" "$(id -nu 1000)"'
}

# why: the issue gives the user_root_pragma result.
@test "s43 hadolint golden: user_root_pragma dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_user_root_pragma.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s' '# hadolint ignore=DL3002,DL3066' 'USER root')"
}

# why: the fixed point is a no-op: 0-byte .files, one report event, dockerfile == fixture.
@test "s43 hadolint golden: user_other files golden is 0 bytes and events literal" {
  [[ -f "${GOLDEN}/s43_hadolint_user_other.files" ]]
  [[ ! -s "${GOLDEN}/s43_hadolint_user_other.files" ]]
  run cat "${GOLDEN}/s43_hadolint_user_other.events"
  assert_success
  assert_output $'dockerfile_migrations_reported\t  Dockerfile migrations: 0 of 16 matched (none), 0 file(s) rewritten\tmatched=0\tavailable=16\tnames=none\trewritten=0'
}

# why: nothing is rewritten, so the dockerfile golden must be the fixture bytes.
@test "s43 hadolint golden: user_other dockerfile golden equals its fixture" {
  cmp -- "${CORPUS}/s43_hadolint_user_other.Dockerfile" "${GOLDEN}/s43_hadolint_user_other.dockerfile"
}

# ── the partition check ─────────────────────────────────────────────────────

# why: each hadolint fixture has exactly the three goldens and no golden lacks a
# fixture; the case set is exactly the eight the issue lists.
@test "s43 hadolint golden: every fixture has exactly its three goldens and no extra" {
  local _f _stem _e _n=0 _bad=0
  for _f in "${CORPUS}"/s43_hadolint_*.Dockerfile; do
    [[ -e "${_f}" ]] || continue
    [[ "${_f##*/}" == s43_hadolint_dl3007_* ]] && continue
    [[ "${_f##*/}" == s43_hadolint_dl3066_* ]] && continue
    (( ++_n ))
    _stem="$(basename -- "${_f}" .Dockerfile)"
    for _e in dockerfile files events; do
      if [[ ! -f "${GOLDEN}/${_stem}.${_e}" ]]; then
        echo "fixture with no golden: ${_stem}.${_e}" >&2
        _bad=1
      fi
    done
  done
  for _f in "${GOLDEN}"/s43_hadolint_*; do
    [[ -e "${_f}" ]] || continue
    [[ "${_f##*/}" == s43_hadolint_dl3007_* ]] && continue
    [[ "${_f##*/}" == s43_hadolint_dl3066_* ]] && continue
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
  for _stem in "${_ALL_CASES[@]}"; do
    [[ -f "${CORPUS}/s43_hadolint_${_stem}.Dockerfile" ]] || {
      echo "fixture missing: s43_hadolint_${_stem}" >&2
      _bad=1
    }
  done
  (( _n == 8 )) || {
    echo "expected 8 s43_hadolint fixtures, found ${_n}" >&2
    _bad=1
  }
  (( _bad == 0 ))
}
