#!/usr/bin/env bats
#
# config_gen_s43_hadolint_dl3066_golden_spec.bats -- the s43 hadolint DL3066
# (migration 5, literal `USER root`) corpus against the .dockerfile / .files /
# .events goldens (base#2343, S43l-2 of base#2071).
#
# why: Before any Go migration exists, the shell `apply_migrations`
# (dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
# dockerfile/config-gen/testdata/corpus/s43/s43_hadolint_dl3066_<case>.Dockerfile
# has three goldens under testdata/golden/s43/ (same shape as base#2057 and
# config_gen_s43_hadolint_golden_spec.bats):
#   .dockerfile  the Dockerfile bytes after apply_migrations
#   .files       `migrated_files` stdout (0 bytes when nothing was rewritten)
#   .events      one projected event per line, tab separated:
#                <body> TAB <display> [TAB matched=.. TAB available=.. TAB
#                names=.. TAB rewritten=..]
# The fixture is run as the relative path `Dockerfile` in a scratch directory.
# The prefix s43_hadolint_dl3066_ keeps basenames unique (internal/testcorpus).

bats_require_minimum_version 1.5.0

_ALL_CASES=(insert merge nonroot current)
_REWRITTEN_CASES=(insert merge)

# The literal events from base#2343, written out independently of the goldens.
_EV_PATCHED=$'dockerfile_patched\t  Dockerfile patched: hadolint DL3007/DL3046/DL3003/DL3042/DL4006/DL3006/DL3066 (#567 m5, #946)'
_EV_REWRITTEN=$'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 16 matched (hadolint), 1 file(s) rewritten\tmatched=1\tavailable=16\tnames=hadolint\trewritten=1'
_EV_NONE=$'dockerfile_migrations_reported\t  Dockerfile migrations: 0 of 16 matched (none), 0 file(s) rewritten\tmatched=0\tavailable=16\tnames=none\trewritten=0'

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

# _regen_case <case> -- run apply_migrations on s43_hadolint_dl3066_<case>.Dockerfile
# and leave out.{dockerfile,files,events} in ${BATS_TEST_TMPDIR}/<case>/.
_regen_case() {
  local _name="s43_hadolint_dl3066_${1}" _d="${BATS_TEST_TMPDIR}/${1}"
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
  local _name="s43_hadolint_dl3066_${1}" _d="${BATS_TEST_TMPDIR}/${1}" _e _bad=0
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

# why: hadolint binds an ignore to the next LINE, so the pragma goes directly
# above the literal USER root.
@test "s43 hadolint dl3066 golden: insert adds a pragma line above USER root" {
  run _check_case insert
  assert_success
}

# why: an existing DL3002 pragma is extended, not displaced.
@test "s43 hadolint dl3066 golden: merge extends the existing pragma" {
  run _check_case merge
  assert_success
}

# why: only the literal `root` is silenced; every other USER is the fixed point.
@test "s43 hadolint dl3066 golden: nonroot is unchanged" {
  run _check_case nonroot
  assert_success
}

# why: a file that already carries the DL3066 pragma is the fixed point.
@test "s43 hadolint dl3066 golden: current is unchanged" {
  run _check_case current
  assert_success
}

# ── literal expectations, independent of the goldens ────────────────────────

# why: the issue gives the insert result as a literal.
@test "s43 hadolint dl3066 golden: insert dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_dl3066_insert.dockerfile"
  assert_success
  assert_output "$(printf '%s\n' \
    'FROM busybox AS devel-test' \
    '# hadolint ignore=DL3066' \
    'USER root' \
    'COPY x /y' \
    'USER "${USER}"')"
}

# why: the issue gives the merge result as a literal.
@test "s43 hadolint dl3066 golden: merge dockerfile golden equals the issue's literal" {
  run cat "${GOLDEN}/s43_hadolint_dl3066_merge.dockerfile"
  assert_success
  assert_output "$(printf '%s\n' '# hadolint ignore=DL3002,DL3066' 'USER root')"
}

# why: a rewrite is two events and the single path Dockerfile.
@test "s43 hadolint dl3066 golden: rewritten cases have the literal two events and files golden" {
  local _c
  for _c in "${_REWRITTEN_CASES[@]}"; do
    run cat "${GOLDEN}/s43_hadolint_dl3066_${_c}.events"
    assert_success
    assert_output "$(printf '%s\n%s' "${_EV_PATCHED}" "${_EV_REWRITTEN}")" || fail "events, case: ${_c}"
    run cat "${GOLDEN}/s43_hadolint_dl3066_${_c}.files"
    assert_output "Dockerfile" || fail "files, case: ${_c}"
  done
}

# why: nonroot and current are no-ops: the dockerfile golden is the fixture
# bytes, .files is 0 bytes, .events is the single 0-matched report.
@test "s43 hadolint dl3066 golden: no-op cases are byte-identical with a 0-byte files golden and the literal event" {
  local _c
  for _c in nonroot current; do
    cmp -- "${CORPUS}/s43_hadolint_dl3066_${_c}.Dockerfile" "${GOLDEN}/s43_hadolint_dl3066_${_c}.dockerfile" \
      || fail "dockerfile, case: ${_c}"
    [[ -f "${GOLDEN}/s43_hadolint_dl3066_${_c}.files" ]] || fail "files missing, case: ${_c}"
    [[ ! -s "${GOLDEN}/s43_hadolint_dl3066_${_c}.files" ]] || fail "files not empty, case: ${_c}"
    run cat "${GOLDEN}/s43_hadolint_dl3066_${_c}.events"
    assert_success
    assert_output "${_EV_NONE}" || fail "events, case: ${_c}"
  done
}

# why: the nonroot input is the three USER lines the issue lists.
@test "s43 hadolint dl3066 golden: nonroot fixture is the three non-root USER lines" {
  run cat "${CORPUS}/s43_hadolint_dl3066_nonroot.Dockerfile"
  assert_success
  assert_output "$(printf '%s\n' 'USER "${USER}"' 'USER someoperator' 'USER 1000')"
}

# why: the current fixture is built from the insert and merge results (the
# issue's item 4), so each of their lines is present as a whole line.
@test "s43 hadolint dl3066 golden: current fixture carries the insert and merge results" {
  local _l
  for _l in '# hadolint ignore=DL3066' '# hadolint ignore=DL3002,DL3066' 'USER root'; do
    grep -Fxq -- "${_l}" "${CORPUS}/s43_hadolint_dl3066_current.Dockerfile" || fail "missing line: ${_l}"
  done
}

# ── the partition check ─────────────────────────────────────────────────────

# why: each dl3066 fixture has exactly the three goldens and no golden lacks a
# fixture; the case set is exactly the four the issue lists.
@test "s43 hadolint dl3066 golden: every fixture has exactly its three goldens and no extra" {
  local _f _stem _e _n=0 _bad=0
  for _f in "${CORPUS}"/s43_hadolint_dl3066_*.Dockerfile; do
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
  for _f in "${GOLDEN}"/s43_hadolint_dl3066_*; do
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
  for _stem in "${_ALL_CASES[@]}"; do
    [[ -f "${CORPUS}/s43_hadolint_dl3066_${_stem}.Dockerfile" ]] || {
      echo "fixture missing: s43_hadolint_dl3066_${_stem}" >&2
      _bad=1
    }
  done
  (( _n == 4 )) || {
    echo "expected 4 s43_hadolint_dl3066 fixtures, found ${_n}" >&2
    _bad=1
  }
  (( _bad == 0 ))
}
