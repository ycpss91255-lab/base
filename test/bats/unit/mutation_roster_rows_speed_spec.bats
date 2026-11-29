#!/usr/bin/env bats
#
# mutation_roster_rows_speed_spec.bats -- the two row-by-row cases of
# mutation_roster_rows_spec.bats keep the mechanism that made them fast
# (base#2412), counted in subprocesses, not in seconds.
#
# why: both cases walk every row of the committed roster. Per-row `cut` /
# `awk` / `sed` subprocesses made them 49778 ms and 23015 ms on an idle
# host and timed the first out at 120 s on a loaded CI shard. Wall-clock is
# load-dependent (a CI run measured 72164 ms and 102197 ms for the fixed
# cases), so no case here reads a clock: a counting stub in front of PATH
# records how often each tool is started while the real case runs.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SPEC="/source/test/bats/unit/mutation_roster_rows_spec.bats"
  cd "${BATS_TEST_TMPDIR}"
  unset COMPOSE_PROJECT_NAME MUTATION_REQUIRED_JOBS MUTATION_REQUIRED_PROBE \
    GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE PER_TEST_TIMEOUT
}

# _rows -- the number of committed roster rows, counted here and not read
# from the spec under test.
_rows() {
  cat /source/script/test/mutation_required/*.tsv | grep -cvE '^(#|$)'
}

# _count_run <name-regex> <tool>... -- run the one case of the rows spec whose
# name matches, with a counting stub for each <tool> ahead of PATH; leaves the
# case's exit status in _rc and each tool's start count in _n_<tool>.
_count_run() {
  local _re="${1}" _t _real
  shift
  mkdir -p "${BATS_TEST_TMPDIR}/stub" "${BATS_TEST_TMPDIR}/count"
  for _t in "$@"; do
    _real="$(command -v "${_t}")"
    : > "${BATS_TEST_TMPDIR}/count/${_t}"
    printf '#!/bin/bash\nprintf x >> "%s/count/%s"\nexec %s "$@"\n' \
      "${BATS_TEST_TMPDIR}" "${_t}" "${_real}" > "${BATS_TEST_TMPDIR}/stub/${_t}"
    chmod +x "${BATS_TEST_TMPDIR}/stub/${_t}"
  done
  _rc=0
  PATH="${BATS_TEST_TMPDIR}/stub:${PATH}" bats --filter "${_re}" "${SPEC}" \
    > "${BATS_TEST_TMPDIR}/out" 2>&1 || _rc=$?
  for _t in "$@"; do
    printf -v "_n_${_t}" '%s' "$(wc -c < "${BATS_TEST_TMPDIR}/count/${_t}")"
  done
}

# why: 五欄列案例每列拆欄曾 spawn 多個 cut/basename (347 列 x 多次),現在以參數展開切欄;cut 與 basename 的啟動次數必須遠小於列數,不看牆鐘 (base#2412)
@test "roster speed: the five-column row case starts no per-row cut or basename (base#2412)" {
  local _rows _rc _n_cut _n_basename
  _rows="$(_rows)"
  (( _rows >= 166 )) || fail "the roster has ${_rows} rows"
  _count_run '^roster: every committed row is a five-column row' cut basename
  [[ "${_rc}" == 0 ]] || fail "the five-column row case did not pass: $(head -n 5 "${BATS_TEST_TMPDIR}/out")"
  echo "# rows=${_rows} cut=${_n_cut} basename=${_n_basename}" >&3
  (( _n_cut + _n_basename < _rows / 4 )) \
    || fail "cut started ${_n_cut} and basename ${_n_basename} times over ${_rows} rows"
}

# why: witness 列案例曾每列重讀 spec 的 @test 名稱 (一列一個 sed);現在一個 spec 只讀一次,sed 的啟動次數必須遠小於列數,不看牆鐘 (base#2412)
@test "roster speed: the witness row case reads each spec once, not once per row (base#2412)" {
  local _rows _rc _n_sed _n_cut _n_awk
  _rows="$(_rows)"
  (( _rows >= 166 )) || fail "the roster has ${_rows} rows"
  _count_run '^roster: every committed row carries a witness' sed cut awk
  [[ "${_rc}" == 0 ]] || fail "the witness row case did not pass: $(head -n 5 "${BATS_TEST_TMPDIR}/out")"
  echo "# rows=${_rows} sed=${_n_sed} cut=${_n_cut} awk=${_n_awk}" >&3
  (( _n_sed + _n_cut + _n_awk < _rows / 4 )) \
    || fail "sed started ${_n_sed}, cut ${_n_cut}, awk ${_n_awk} times over ${_rows} rows"
}
