#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_redpath_helper"

# _redpath_sequence -- the case each runner call of one full redpath run
# is told, in call order: every row but mut-timeout, then mut-timeout,
# which runs alone once the pool drains (base#1547), rerun twice, retro
# (base#1467). There is no control call: rerun's first call is the
# control (base#1547).
_redpath_sequence() {
  _redpath_rows | cut -d'|' -f2 | grep -vx mut-timeout
  printf '%s\n' mut-timeout rerun rerun retro
}

# _redpath_all_shared -- point ${S} at the file's one unsharded run of the
# scratch redpath on every case, as _run_redpath_all runs it, and load
# its status, output and stderr; read it, never write under it
# (base#1547). The four tests that only read such a run share it rather
# than each running its own: under mutation-required (four specs at once
# on a four-core runner, 32 bats jobs each) the file's whole-table runs
# starved one another and the spec's other tests past the 480 s per-test
# bound. The first caller runs it under BATS_FILE_TMPDIR, the mkdir lock
# making it the only one, in a subshell with errexit on, so any failed
# step, a failed bound check included, ends it before its status is
# written; it then writes the done marker whatever the run's fate. Every
# other caller waits for that marker, and each fails with the run's own
# messages when the run recorded no status.
_redpath_all_shared() {
  local _d="${BATS_FILE_TMPDIR}/redpath-all"
  if mkdir "${_d}" 2>/dev/null; then
    set +e
    (
      set -e
      S="${_d}/S"
      mkdir -p "${S}/bin"
      _redpath_repo
      _run_redpath_all
      printf '%s' "${output}" > "${_d}/output"
      printf '%s' "${stderr}" > "${_d}/stderr"
      printf '%s\n' "${status}" > "${_d}/status"
    ) > "${_d}/log" 2>&1
    set -e
    : > "${_d}/done"
  fi
  until [[ -e "${_d}/done" ]]; do sleep 0.2; done
  [[ -s "${_d}/status" ]] || fail "the shared whole-table redpath run recorded no status: $(cat "${_d}/log")"
  S="${_d}/S"
  status="$(cat "${_d}/status")"
  output="$(cat "${_d}/output")"
  stderr="$(cat "${_d}/stderr")"
}

# why: The redpath proves each gate CAN fail; calling `just test go` from it
# would recurse into itself, and reusing one scratch tree would let one
# case's defect leak into the next. rerun's first call, the control, proves
# the reds come from the defects and not from the copy (base#1547). Each call is told its case. The case
# list is this spec's own, so a case dropped from the redpath's tables is
# a missing call here, and the canned answers (built from this spec's
# wants) pass only when the redpath judges each case by the same want
# (base#1465).
@test "config_gen_redpath.sh: runs the runner once per case and twice for rerun on one copy, each other case on its own copy (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # One case at a time, so the calls reach the runner in run order
  # (base#1547: cases otherwise run in parallel).
  _run_redpath_all CONFIG_GEN_REDPATH_JOBS=1
  assert_success
  assert_equal "$(_ran_cases)" "$(_redpath_sequence)"
  assert_equal "$(grep -c . "${S}/runner.trees")" "$(_redpath_sequence | grep -c .)"
  local _roots
  _roots="$(for _f in "${S}"/runner.*.argv; do awk 'p == "--root" {print} {p=$0}' "${_f}"; done)"
  # The two rerun calls share one copy; every other call has its own.
  assert_equal "$(sort -u <<<"${_roots}" | grep -c .)" "$(( $(_redpath_sequence | grep -c .) - 1 ))"
  run grep -Fx "${S}/repo" <<<"${_roots}"
  assert_failure
  [[ ! -s "${S}/nested" ]] || fail "the redpath reached just or docker itself: $(cat "${S}/nested")"
}

# why: 20-gomod-oracle and 30-watch-gosum read the same files in every
# copy, so the redpath runs them once per job, on a pristine copy, through
# the runner's --steps-only, and finishes that shared pass before any case
# starts (base#1547). On the whole table the runner sees --steps-only
# exactly once, and its start and end are the first two entries of the
# order log, ahead of every case call.
@test "config_gen_redpath.sh: runs the shared --steps-only pass exactly once, before the first case call (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_all_shared
  assert_success
  [[ -s "${S}/runner.order" ]] || fail "the runner was never called"
  assert_equal "$(grep -cx 'steps-only start' "${S}/runner.order")" 1
  assert_equal "$(sed -n '1,2p' "${S}/runner.order")" $'steps-only start\nsteps-only end'
  assert_equal "$(grep -c '^case ' "${S}/runner.order")" "$(_redpath_sequence | grep -c .)"
}

# why: The shared pass already ran 20-gomod-oracle and 30-watch-gosum on a
# pristine copy, and each case's reuse check proves its plant left their
# inputs unchanged, so a case call that runs them again repeats work whose
# verdict is known: 75 serial reruns of them made most of the redpath's
# 91 min (base#1547). Every case call, both rerun calls included, tells the
# runner CONFIG_GEN_STEPS_REUSED='20-gomod-oracle 30-watch-gosum', the two
# names typed from the issue.
@test "config_gen_redpath.sh: every case call, both rerun calls included, tells the runner the shared steps are reused (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_all_shared
  assert_success
  local _n _calls
  _calls="$(cat "${S}/runner.n" 2>/dev/null || echo 0)"
  assert_equal "${_calls}" "$(_redpath_sequence | grep -c .)"
  for (( _n = 1; _n <= _calls; _n++ )); do
    assert_equal "$(cat "${S}/runner.${_n}.case"):$(cat "${S}/runner.${_n}.reused")" \
      "$(cat "${S}/runner.${_n}.case"):20-gomod-oracle 30-watch-gosum"
  done
}

# _unplanted_cases -- the case each runner call was told whose copy's
# fingerprint (files, index, HEAD tree, status) equals that of the shared
# pass's pristine copy, in call order.
_unplanted_cases() {
  local _n _p
  _p="$(cat "${S}/runner.pristine.fp")" || fail "_unplanted_cases: no shared pass recorded a pristine fingerprint"
  for (( _n = 1; _n <= $(cat "${S}/runner.n" 2>/dev/null || echo 0); _n++ )); do
    [[ "$(cat "${S}/runner.${_n}.fp")" == "${_p}" ]] || continue
    cat "${S}/runner.${_n}.case"
  done
}

# why: The unmodified copy's verdict is one value per commit, but a control
# run on every redpath invocation repeats it once per way the run is split;
# rerun's first call already holds that copy to rc 0 and exactly the six ok
# lines, a stronger check than the control's (base#1547). So rerun is the
# only check on the unmodified copy: an unsharded run calls the runner on
# an unplanted copy exactly twice, both told rerun, and no call is told
# control.
@test "config_gen_redpath.sh: an unsharded run calls the runner on the unmodified copy twice, both as rerun, and never as control (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_all_shared
  assert_success
  assert_equal "$(_unplanted_cases | paste -sd' ')" 'rerun rerun'
  assert_equal "$(_ran_cases | grep -cx control)" 0
}

# _redpath_reset -- clear the stub runner's records from ${S}, so the next
# redpath run's calls are counted from 1. The canned answers and the repo
# copy stay.
_redpath_reset() {
  rm -rf "${S}"/runner.* "${S}"/calls.* "${S}"/barrier.*
}

# why: The config-gen job's redpath is split into shards so each job ends
# inside its bound (base#1547). A split may not drop a case, run one
# twice, or repeat the unmodified copy's check once per shard: that check
# is one value per commit, and rerun has one row in
# script/test/config_gen_redpath_shards.tsv like every other case. So the
# N shards the tsv's header names, run one after another, ran exactly the
# cases the unsharded run ran, each once, rerun in exactly one shard, two
# calls on the unmodified copy in all, and no shard ran nothing. Each
# shard's success line says where the control ran: rerun call 1 in the
# shard that ran it, the shard holding rerun's row in every other.
@test "config_gen_redpath.sh: the tsv's shards partition the unsharded run, rerun in one shard, two unmodified-copy calls in all (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _tsv="${S}/repo/script/test/config_gen_redpath_shards.tsv"
  [[ -f "${_tsv}" ]] || fail "no shard table at script/test/config_gen_redpath_shards.tsv"
  local _n _k _i _u _c _all='' _ran _unplanted=0 _holders=0
  _n="$(sed -n '1s/^# shards=\([1-9][0-9]*\)$/\1/p' "${_tsv}")"
  [[ -n "${_n}" ]] || fail "the shard table's first line is not '# shards=<N>': $(head -n 1 "${_tsv}")"
  _k="$(awk -F'\t' '$1 == "rerun" { print $2 }' "${_tsv}")"
  [[ "${_k}" =~ ^[1-9][0-9]*$ ]] || fail "the shard table gives rerun no single shard: '${_k}'"
  # The unsharded run is the file's shared one, read under its own ${S};
  # the shards then run on this test's scratch repo.
  _redpath_all_shared
  assert_success
  _u="$(_ran_cases | LC_ALL=C sort)"
  assert_equal "$(_unplanted_cases | paste -sd' ')" 'rerun rerun'
  S="${BATS_TEST_TMPDIR}"
  for (( _i = 1; _i <= _n; _i++ )); do
    _redpath_reset
    _redpath_exec CONFIG_GEN_REDPATH_SHARD="${_i}/${_n}"
    (( status == 0 )) || fail "shard ${_i}/${_n} exited ${status}: $(grep -v '^config-gen redpath case=' <<<"${stderr}" | head -n 5)"
    _ran="$(_ran_cases)"
    [[ -n "${_ran}" ]] || fail "shard ${_i}/${_n} ran no case"
    _all+="${_ran}"$'\n'
    # grep -c exits 1 on a zero count, which every shard but rerun's has.
    _c="$(_unplanted_cases)"
    _unplanted=$(( _unplanted + $(grep -c . <<<"${_c}" || true) ))
    if grep -qx rerun <<<"${_ran}"; then
      _holders=$(( _holders + 1 ))
      assert_output --partial 'the control passed (rerun call 1)'
    else
      assert_output --partial "the control runs in shard ${_k}/${_n}"
    fi
  done
  assert_equal "$(grep . <<<"${_all}" | LC_ALL=C sort)" "${_u}"
  assert_equal "$(grep . <<<"${_all}" | grep -vx rerun | LC_ALL=C sort | uniq -d | paste -sd' ')" ''
  assert_equal "unplanted:${_unplanted}" 'unplanted:2'
  assert_equal "holders:${_holders}" 'holders:1'
}
