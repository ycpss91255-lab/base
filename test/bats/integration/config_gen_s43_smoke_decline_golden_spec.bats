#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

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

_build_tree() {
  local _line
  mkdir -p -- "$2"
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    [[ -n "${_line}" ]] || continue
    if [[ "${_line}" == */ ]]; then
      mkdir -p -- "$2/${_line}"
    else
      mkdir -p -- "$2/$(dirname -- "${_line}")"
      : > "$2/${_line}"
    fi
  done < "$1"
}

_regen_case() {
  local _name="s43_scdecl_${1}" _d="${BATS_TEST_TMPDIR}/${1}" _e
  for _e in Dockerfile tree; do
    [[ -f "${CORPUS}/${_name}.${_e}" ]] || {
      echo "fixture missing: ${_name}.${_e}" >&2
      return 1
    }
  done
  mkdir -p "${_d}" || return 1
  cp -- "${CORPUS}/${_name}.Dockerfile" "${_d}/Dockerfile" || return 1
  _build_tree "${CORPUS}/${_name}.tree" "${_d}/.base/dist/test/bats/smoke" \
    || return 1
  (
    cd "${_d}" || exit 1
    LOG_FORMAT=json bash -c '
      source "$1/_lib.sh" || exit 1
      source "$1/dockerfile_migrate.sh" || exit 1
      apply_migrations Dockerfile > raw.events 2>&1 || {
        echo "apply_migrations failed ($?)" >&2
        exit 1
      }
      migrated_files > out.files || {
        echo "migrated_files failed ($?)" >&2
        exit 1
      }
    ' _ "${LIB}"
  ) || return 1
  _project_events "${_d}/raw.events" > "${_d}/out.events" || {
    echo "event projection failed: ${_d}/raw.events" >&2
    return 1
  }
  cp -- "${_d}/Dockerfile" "${_d}/out.dockerfile" || return 1
}

_check_case() {
  local _name="s43_scdecl_${1}" _d="${BATS_TEST_TMPDIR}/${1}" _e _bad=0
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

@test "s43 scdecl golden: a retired spec is left alone and warned" {
  run _check_case retired
  assert_success
}

@test "s43 scdecl golden: an ambiguous spec is left alone and warned" {
  run _check_case ambiguous
  assert_success
}

@test "s43 scdecl golden: retired dockerfile golden equals the input literal" {
  run cat "${GOLDEN}/s43_scdecl_retired.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s' \
    'FROM devel AS devel-test' \
    'COPY .base/test/smoke/retired.bats /smoke_test/retired.bats')"
}

@test "s43 scdecl golden: ambiguous dockerfile golden equals the input literal" {
  run cat "${GOLDEN}/s43_scdecl_ambiguous.dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s' \
    'FROM devel AS devel-test' \
    'COPY .base/test/smoke/ambiguous.bats /smoke_test/ambiguous.bats')"
}

@test "s43 scdecl golden: both fixtures equal the issue's literal inputs" {
  run cat "${CORPUS}/s43_scdecl_retired.Dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s' \
    'FROM devel AS devel-test' \
    'COPY .base/test/smoke/retired.bats /smoke_test/retired.bats')"
  run cat "${CORPUS}/s43_scdecl_ambiguous.Dockerfile"
  assert_success
  assert_output "$(printf '%s\n%s' \
    'FROM devel AS devel-test' \
    'COPY .base/test/smoke/ambiguous.bats /smoke_test/ambiguous.bats')"
}

@test "s43 scdecl golden: both events goldens equal the issue's literal events" {
  local _c
  for _c in retired ambiguous; do
    run cat "${GOLDEN}/s43_scdecl_${_c}.events"
    assert_success
    assert_output "$(printf '%s\n%s' \
      $'dockerfile_needs_manual_fix\t  Dockerfile still COPYs a retired .base/test/smoke/ spec that is shipped at no single path — resolve it by hand (#928)' \
      $'dockerfile_migrations_reported\t  Dockerfile migrations: 1 of 16 matched (smoke_copy), 0 file(s) rewritten\tmatched=1\tavailable=16\tnames=smoke_copy\trewritten=0')"
  done
}

@test "s43 scdecl golden: both files goldens are 0 bytes" {
  local _c
  for _c in retired ambiguous; do
    [[ -f "${GOLDEN}/s43_scdecl_${_c}.files" ]]
    [[ ! -s "${GOLDEN}/s43_scdecl_${_c}.files" ]]
  done
}

@test "s43 scdecl golden: the trees match the issue's tables" {
  run cat "${CORPUS}/s43_scdecl_retired.tree"
  assert_success
  assert_output "shared/test_helper.bash"
  run cat "${CORPUS}/s43_scdecl_ambiguous.tree"
  assert_success
  assert_output "$(printf '%s\n%s' \
    'shared/ambiguous.bats' \
    'devel-test/ambiguous.bats')"
}

_check_partition() {
  local _corpus="$1" _golden="$2" _f _stem _e _bad=0
  for _f in "${_corpus}"/s43_scdecl_*.Dockerfile; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .Dockerfile)"
    [[ -f "${_corpus}/${_stem}.tree" ]] || {
      echo "fixture with no tree: ${_stem}.tree" >&2
      _bad=1
    }
    for _e in dockerfile files events; do
      if [[ ! -f "${_golden}/${_stem}.${_e}" ]]; then
        echo "fixture with no golden: ${_stem}.${_e}" >&2
        _bad=1
      fi
    done
  done
  for _f in "${_corpus}"/s43_scdecl_*; do
    [[ -e "${_f}" ]] || continue
    _e="$(basename -- "${_f}")"
    case "${_e#*.}" in
      Dockerfile | tree) ;;
      *) echo "unexpected corpus file: ${_f}" >&2; _bad=1 ;;
    esac
  done
  for _f in "${_corpus}"/s43_scdecl_*.tree; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}" .tree)"
    if [[ ! -f "${_corpus}/${_stem}.Dockerfile" ]]; then
      echo "tree with no fixture: ${_f}" >&2
      _bad=1
    fi
  done
  for _f in "${_golden}"/s43_scdecl_*; do
    [[ -e "${_f}" ]] || continue
    _stem="$(basename -- "${_f}")"
    _stem="${_stem%.*}"
    case "${_f##*.}" in
      dockerfile | files | events) ;;
      *) echo "unexpected golden extension: ${_f}" >&2; _bad=1 ;;
    esac
    if [[ ! -f "${_corpus}/${_stem}.Dockerfile" ]]; then
      echo "golden with no fixture: ${_f}" >&2
      _bad=1
    fi
  done
  for _stem in retired ambiguous; do
    [[ -f "${_corpus}/s43_scdecl_${_stem}.Dockerfile" ]] || {
      echo "fixture missing: s43_scdecl_${_stem}" >&2
      _bad=1
    }
  done
  (( _bad == 0 ))
}

_copy_partition() {
  mkdir -p "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
  cp -- "${CORPUS}"/s43_scdecl_* "${BATS_TEST_TMPDIR}/corpus/"
  cp -- "${GOLDEN}"/s43_scdecl_* "${BATS_TEST_TMPDIR}/golden/"
}

@test "s43 scdecl golden: every fixture has its tree and three goldens and no extra" {
  run _check_partition "${CORPUS}" "${GOLDEN}"
  assert_success
}

@test "s43 scdecl golden: the partition check passes on an untouched copy" {
  _copy_partition
  run _check_partition "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
  assert_success
}

@test "s43 scdecl golden: an extra corpus file for a case fails the partition check" {
  local _x
  for _x in s43_scdecl_retired.tree.bak s43_scdecl_ambiguous.Dockerfile.orig; do
    rm -rf "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
    _copy_partition
    : > "${BATS_TEST_TMPDIR}/corpus/${_x}"
    run _check_partition "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
    assert_failure
    assert_output --partial "${_x}"
  done
}

@test "s43 scdecl golden: an extra golden file for a case fails the partition check" {
  local _x
  for _x in s43_scdecl_retired.events.bak s43_scdecl_retired.bak; do
    rm -rf "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
    _copy_partition
    : > "${BATS_TEST_TMPDIR}/golden/${_x}"
    run _check_partition "${BATS_TEST_TMPDIR}/corpus" "${BATS_TEST_TMPDIR}/golden"
    assert_failure
    assert_output --partial "${_x}"
  done
}

_stub_lib() {
  local _s="${BATS_TEST_TMPDIR}/stub_lib"
  mkdir -p "${_s}"
  printf 'source %q\n' "${LIB}/_lib.sh" > "${_s}/_lib.sh"
  {
    printf 'source %q\n' "${LIB}/dockerfile_migrate.sh"
    printf '%s\n' 'eval "_real_$(declare -f apply_migrations)"'
    printf 'apply_migrations() { %s; }\n' "$1"
  } > "${_s}/dockerfile_migrate.sh"
  LIB="${_s}"
}

@test "s43 scdecl golden: a failing apply_migrations fails the case" {
  _stub_lib '_real_apply_migrations "$@"; return 3'
  run _check_case retired
  assert_failure
  assert_output --partial 'apply_migrations failed (3)'
}

@test "s43 scdecl golden: an unparsable raw event fails the case" {
  _stub_lib '_real_apply_migrations "$@"; local _rc=$?; echo "{not json"; return "${_rc}"'
  run _check_case retired
  assert_failure
  assert_output --partial 'event projection failed'
}
