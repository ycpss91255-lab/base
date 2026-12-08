#!/usr/bin/env bats
#
# template_951_scan_speed_spec.bats -- the base#951 claim sweep of
# template_spec.bats reads the swept roster in batches, not one file at a
# time (base#2502), counted in subprocesses, not in seconds.
#
# why: the sweep started awk / sed / tr / grep several times per swept file
# and hit the 120 s per-case limit even on an idle 32-core host. Wall-clock
# depends on the host load, so no case here reads a clock: counting stubs in
# front of PATH record how often each tool is started while the real case
# runs. Each stub also refuses to run past a cap, so a per-file loop fails
# fast instead of running out the limit.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SPEC="/source/test/bats/unit/template_spec.bats"
  cd "${BATS_TEST_TMPDIR}"
  unset COMPOSE_PROJECT_NAME GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE PER_TEST_TIMEOUT
}

# _files -- the number of files the sweep reads, counted here with its own
# find over the same roots and not read from the spec under test.
_files() {
  {
    find /source/dist /source/dockerfile /source/doc /source/script \
      /source/test /source/.github -type f
    find /source -maxdepth 1 -type f
  } | sort -u | wc -l
}

# _count_run <name-regex> <cap> <tool>... -- run the one case of the template
# spec whose name matches, with a counting stub for each <tool> ahead of PATH;
# a stub started more than <cap> times in total exits 1 without running.
# Leaves the case's exit status in _rc and each tool's start count in _n_<tool>.
_count_run() {
  local _re="${1}" _cap="${2}" _t _real
  shift 2
  mkdir -p "${BATS_TEST_TMPDIR}/stub" "${BATS_TEST_TMPDIR}/count"
  : > "${BATS_TEST_TMPDIR}/count/all"
  for _t in "$@"; do
    _real="$(command -v "${_t}")"
    : > "${BATS_TEST_TMPDIR}/count/${_t}"
    printf '#!/bin/bash\nprintf x >> "%s/count/%s"\nprintf x >> "%s/count/all"\nif (( $(wc -c < "%s/count/all") > %s )); then exit 1; fi\nexec %s "$@"\n' \
      "${BATS_TEST_TMPDIR}" "${_t}" "${BATS_TEST_TMPDIR}" \
      "${BATS_TEST_TMPDIR}" "${_cap}" "${_real}" \
      > "${BATS_TEST_TMPDIR}/stub/${_t}"
    chmod +x "${BATS_TEST_TMPDIR}/stub/${_t}"
  done
  _rc=0
  PATH="${BATS_TEST_TMPDIR}/stub:${PATH}" bats --filter "${_re}" "${SPEC}" \
    > "${BATS_TEST_TMPDIR}/out" 2>&1 || _rc=$?
  for _t in "$@"; do
    printf -v "_n_${_t}" '%s' "$(wc -c < "${BATS_TEST_TMPDIR}/count/${_t}")"
  done
}

# why: #951 掃描曾對每個檔案各啟動多次 awk / sed / tr / grep (1800 多個檔案 x 十餘次),主機空著也超過 120 秒;現在整份清單批次讀取,四種工具的啟動總次數必須遠小於檔案數,不看牆鐘 (base#2502)
@test "template 951 sweep: the claim sweep starts no per-file awk, sed, tr or grep (base#2502)" {
  local _files _rc _n_awk _n_sed _n_tr _n_grep
  _files="$(_files)"
  (( _files >= 500 )) || fail "the sweep reads ${_files} files"
  _count_run '^no shipped text repeats the claim a build disproves' \
    "${_files}" awk sed tr grep
  [[ "${_rc}" == 0 ]] \
    || fail "the claim sweep did not pass: $(head -n 5 "${BATS_TEST_TMPDIR}/out")"
  echo "# files=${_files} awk=${_n_awk} sed=${_n_sed} tr=${_n_tr} grep=${_n_grep}" >&3
  (( _n_awk + _n_sed + _n_tr + _n_grep < _files / 4 )) \
    || fail "awk ${_n_awk}, sed ${_n_sed}, tr ${_n_tr}, grep ${_n_grep} started over ${_files} files"
}
