#!/usr/bin/env bats
#
# mutation_roster_rows_speed_spec.bats -- the two row-by-row cases of
# mutation_roster_rows_spec.bats stay inside a wall-clock budget (base#2412).
#
# why: both cases walk every row of the committed roster; per-row `cut` /
# `awk` / `sed` subprocesses made them 49778 ms and 23015 ms on an idle
# host, and the first timed out at 120 s on a loaded CI shard. The budgets
# are the ones base#2412 sets, read from bats' own `--timing` TAP suffix
# (" in <n>ms"), so the budget is the case's own duration, not this
# wrapper's.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SPEC="/source/test/bats/unit/mutation_roster_rows_spec.bats"
  cd "${BATS_TEST_TMPDIR}"
  unset COMPOSE_PROJECT_NAME MUTATION_REQUIRED_JOBS MUTATION_REQUIRED_PROBE \
    GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE PER_TEST_TIMEOUT
}

# _case_ms <name-regex> -- run the one case of the rows spec whose name
# matches and print its duration in ms; non-zero if it did not pass.
_case_ms() {
  local _out
  _out="$(bats --timing --filter "${1}" "${SPEC}" 2>&1)" || return 1
  [[ "${_out}" =~ ^ok\ 1\ .*\ in\ ([0-9]+)ms$ ]] \
    || [[ "${_out}" =~ $'\n'ok\ 1\ .*\ in\ ([0-9]+)ms ]] || return 1
  printf '%s' "${BASH_REMATCH[1]}"
}

# why: five-column 列案例逐列跑 --apply,曾在負載高的 CI shard 逾時,預算 25000 ms 擋住耗時回退 (base#2412)
# bats test_tags=kcov-fragile
@test "roster speed: the five-column --apply row case runs under 25000 ms (base#2412)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "wall-clock budget is for the uninstrumented run (base#2412)"
  local _ms
  _ms="$(_case_ms '^roster: every committed row is a five-column row')" \
    || fail "the five-column row case did not pass with a timing line"
  (( _ms < 25000 )) || fail "the five-column row case took ${_ms} ms, budget 25000 ms"
}

# why: witness 列案例逐列檢查窄化證據,預算 12000 ms 擋住耗時回退 (base#2412)
# bats test_tags=kcov-fragile
@test "roster speed: the narrowing-witness row case runs under 12000 ms (base#2412)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "wall-clock budget is for the uninstrumented run (base#2412)"
  local _ms
  _ms="$(_case_ms '^roster: every committed row carries a witness')" \
    || fail "the witness row case did not pass with a timing line"
  (( _ms < 12000 )) || fail "the witness row case took ${_ms} ms, budget 12000 ms"
}

# why: kcov 插樁後牆鐘時間會數倍放大,預算只對不插樁的執行有意義;COVERAGE=1 時兩條預算測試必須 skip 而非失敗 (base#2412)
@test "roster speed: both budget cases skip under COVERAGE=1 (base#2412)" {
  run --separate-stderr env COVERAGE=1 bats --timing \
    --filter '^roster speed: the (five-column|narrowing-witness)' \
    "${BATS_TEST_DIRNAME}/mutation_roster_rows_speed_spec.bats"
  assert_success
  assert_line --regexp '^ok 1 .*# skip wall-clock budget is for the uninstrumented run \(base#2412\)'
  assert_line --regexp '^ok 2 .*# skip wall-clock budget is for the uninstrumented run \(base#2412\)'
}
