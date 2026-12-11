#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_redpath_helper"

# _redpath_call <case> -- the 1-based runner call that ran <case> (its
# first, for rerun), read from the stub's records after a run.
_redpath_call() {
  local _f
  for _f in "${S}"/runner.*.case; do
    [[ "$(cat "${_f}")" == "${1}" ]] || continue
    _f="${_f#"${S}/runner."}"
    echo "${_f%.case}"
    return 0
  done
  echo "_redpath_call: no call ran ${1}" >&2
  return 1
}

# _assert_case_failed <case> [<attribution>...] -- assert_logged_event
# config_gen_redpath_case_failed on <case>'s own record. Cases run in
# parallel and print as each finishes (base#1547), so with two failing
# cases the first record in ${stderr} may be either one's.
_assert_case_failed() {
  local _case="${1}" _all="${stderr}"
  shift
  local stderr
  stderr="$(grep -F '"body":"config_gen_redpath_case_failed"' <<<"${_all}" \
    | grep -F "\"case\":\"${_case}\"" || true)"
  assert_logged_event config_gen_redpath_case_failed "case=${_case}" "$@"
}

# why: Sourced, the redpath only defines its tables and functions (the case
# tables are read that way); a caller that sources it must not come back
# with nounset or errexit turned on, the #869 contract (base#1465).
@test "config_gen_redpath.sh: sourced, it leaves its caller's nounset, errexit and pipefail as they were (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  run bash -c 'source "$1"
    case $- in *u*) printf "nounset " ;; esac
    case $- in *e*) printf "errexit " ;; esac
    case :${SHELLOPTS}: in *:pipefail:*) printf "pipefail " ;; esac
    printf "END\n"' _ "${REDPATH}"
  assert_success
  assert_output END
}

# why: The pool drains with `while (( ${#_RP_PIDS[@]} > 0 )); do _rp_reap;
# done` (base#1547). When `wait -n -p` hands back no pid in _RP_PIDS (a pid
# that is no child of this shell, so rc 127 and an empty name), no case
# leaves the pool; a reap that returned anyway would spin that loop
# forever and count no status. It must refuse with
# config_gen_redpath_reap_lost and exit 1, so the caller never resumes.
@test "config_gen_redpath.sh: a reap whose wait names no running case is refused as reap_lost and exits 1 (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  run --separate-stderr env LOG_FORMAT=json bash -c 'source "$1"
    _RP_PIDS=(2147483646) _RP_ERRS=(/dev/null)
    _rp_reap
    printf "returned\n"' _ "${REDPATH}"
  assert_equal "${status}" 1
  assert_equal "${output}" ""
  [[ "${stderr}" == *'"body":"config_gen_redpath_reap_lost"'* ]] \
    || fail "want a config_gen_redpath_reap_lost event on stderr, got: ${stderr}"
}

# One case of each kind, the rerun among them: what a copy-level property
# (each scratch root's contents, its git state, its environment) is checked
# on. Every kind reaches the runner through the same _rp_copy and
# _rp_gates.
_ONE_PER_KIND='vet no-context stale-edit rename-move cov-lowered rerun'

# why: Each driver scales the per-test bound to its load (base#1413), and
# a redpath call held to a shorter wall-clock bound is stopped before the
# one the driver chose (base#1527). The runner stub records every
# `timeout` between it and the test; _redpath_bounds_check, which every
# redpath call in this spec passes through, refuses one shorter than the
# per-test bound by name. 480 s is mutation-required's bound at 4 jobs.
# A bound at the per-test bound, or none, passes, so a wrapper derived
# from the driver's bound is not refused.
@test "config_gen_redpath.sh: a redpath call under a timeout shorter than the per-test bound is refused by name (base#1527)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _runner="${S}/runner-stub.sh"
  _redpath_runner_stub "${_runner}"
  REDPATH_TOP="${BASHPID}" timeout 120 "${_runner}" >/dev/null 2>&1 || true
  run _redpath_bounds_check 480
  assert_failure
  assert_output --partial "the redpath ran under 'timeout 120 ${_runner}' (120s), shorter than the per-test bound of 480s"
  rm -f "${S}/runner.bounds"
  REDPATH_TOP="${BASHPID}" timeout -k 5 --foreground 2m "${_runner}" >/dev/null 2>&1 || true
  run _redpath_bounds_check 480
  assert_failure
  assert_output --partial "(120s), shorter than the per-test bound of 480s"
  run _redpath_bounds_check 120
  assert_success
  rm -f "${S}/runner.bounds"
  REDPATH_TOP="${BASHPID}" timeout 480 "${_runner}" >/dev/null 2>&1 || true
  assert_equal "$(cat "${S}/runner.bounds")" "timeout 480 ${_runner}"
  run _redpath_bounds_check 480
  assert_success
  rm -f "${S}/runner.bounds"
  REDPATH_TOP="${BASHPID}" "${_runner}" >/dev/null 2>&1 || true
  [[ ! -e "${S}/runner.bounds" ]] || fail "an unbounded runner call recorded a bound: $(cat "${S}/runner.bounds")"
}

# why: Each redpath test runs only the cases it asserts, so the spec stays
# inside the per-test bound under parallel mutation probes (base#1465).
# CONFIG_GEN_REDPATH_ONLY is what scopes a run: the named cases in the
# redpath's own order, whatever order they are named in, rerun twice in
# its own place (base#1547), and no other call.
@test "config_gen_redpath.sh: CONFIG_GEN_REDPATH_ONLY runs only the named cases and rerun, in run order (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # One case at a time, so the calls reach the runner in run order
  # (base#1547: cases otherwise run in parallel).
  _redpath_exec CONFIG_GEN_REDPATH_JOBS=1 CONFIG_GEN_REDPATH_ONLY='rerun cov-lowered stale-edit lint'
  assert_success
  assert_equal "$(_ran_cases | paste -sd' ')" 'lint stale-edit cov-lowered rerun rerun'
}

# _case_line <case> -- the redpath's timed line for <case> in ${stderr},
# `config-gen redpath case=<case> start= end= secs= result=` (base#1547).
_case_line() {
  grep -E "^config-gen redpath case=${1} " <<<"${stderr}" || true
}

# _case_field <line> <field> -- the value of <field>= in <line>.
_case_field() {
  tr ' ' '\n' <<<"${1}" | sed -n "s/^${2}=//p"
}

# why: The redpath took 91 min in CI with no word of which case took the
# time (base#1547). Each case streams one line the moment it finishes,
# naming when it started and ended and how long it took, and its pool
# slot goes to the next case at once. With two slots, fmt starts first
# and stays running until the redpath's stderr holds vet's and lint's
# lines; vet and lint, second and third in run order, sleep 1 s each. A
# pool that waits on its oldest case (fmt) starts lint only after fmt
# ends and prints vet's line only then, so fmt waits in vain and the run
# fails; a secs written down instead of measured fails the secs checks.
@test "config_gen_redpath.sh: streams a timed line for each case as it finishes (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf 'vet lint\n' > "${S}/canned/fmt.await"
  printf '1\n' > "${S}/canned/vet.sleep"
  printf '1\n' > "${S}/canned/lint.sleep"
  : > "${S}/canned/fmt.snap"
  _redpath_exec CONFIG_GEN_REDPATH_JOBS=2 CONFIG_GEN_REDPATH_ONLY='fmt vet lint'
  assert_success
  local _c _line _start _end _secs _num='^[0-9]+(\.[0-9]+)?$'
  for _c in fmt vet lint; do
    _line="$(_case_line "${_c}")"
    [[ "$(grep -c . <<<"${_line}")" == 1 ]] \
      || fail "the redpath printed $(grep -c . <<<"${_line}") timed lines for ${_c}, not 1: ${_line}"
    _start="$(_case_field "${_line}" start)"
    _end="$(_case_field "${_line}" end)"
    _secs="$(_case_field "${_line}" secs)"
    [[ "${_start}" =~ ${_num} && "${_end}" =~ ${_num} && "${_secs}" =~ ${_num} ]] \
      || fail "${_c}'s line has no numeric start, end and secs: ${_line}"
    [[ -n "$(_case_field "${_line}" result)" ]] || fail "${_c}'s line names no result: ${_line}"
    awk -v s="${_start}" -v e="${_end}" -v d="${_secs}" \
      'BEGIN { x = e - s - d; exit !(x <= 0.5 && x >= -0.5) }' \
      || fail "${_c}'s secs is not end minus start: ${_line}"
  done
  [[ ! -e "${S}/await.missed.fmt" ]] \
    || fail "vet's and lint's lines never reached the redpath's stderr while fmt ran: lines wait behind the oldest case"
  for _c in vet lint; do
    awk -v d="$(_case_field "$(_case_line "${_c}")" secs)" 'BEGIN { exit !(d >= 1) }' \
      || fail "${_c}'s stub slept 1 s, its line says less: $(_case_line "${_c}")"
  done
  awk -v s="$(_case_field "$(_case_line lint)" start)" -v e="$(_case_field "$(_case_line fmt)" end)" \
    'BEGIN { exit !(s < e) }' \
    || fail "lint started only once fmt ended: the pool slot vet freed sat idle behind fmt"
  local _snap
  _snap="${S}/runner.$(_redpath_call fmt).snap"
  [[ -f "${_snap}" ]] || fail "fmt's stub found no redpath stderr to copy"
  for _c in vet lint; do
    grep -qE "^config-gen redpath case=${_c} " "${_snap}" \
      || fail "${_c}'s line was not on the redpath's stderr when fmt ended: it is printed in start order, not as it finishes"
  done
  run grep -qE '^config-gen redpath case=fmt ' "${_snap}"
  assert_failure
}

# why: The redpath hands each case's runner the verdict of 20-gomod-oracle
# and 30-watch-gosum instead of running them again (base#1547). That verdict
# holds only while no plant touches what those steps read, so each case
# recomputes their digest on its planted copy first. Here vet's plant also
# appends a line to script/watch/lib.sh, a file 30-watch-gosum reads: vet
# fails reused_input_changed, and lint, whose plant leaves those inputs as
# they were, does not.
@test "config_gen_redpath.sh: a case whose plant changes an input of a reused step fails reused_input_changed (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _rp="${S}/repo/script/test/config_gen_redpath.sh"
  cat > "${S}/plant-extra.sh" <<'EOF'
eval "_rp_plant_real () $(declare -f _rp_plant | tail -n +2)"
_rp_plant() {
  _rp_plant_real "$@"
  [[ "${1}" != vet ]] || printf '# zz base#1547\n' >> "${2}/script/watch/lib.sh"
}
EOF
  # The wrapper goes in once, before the last BASH_SOURCE guard (the main
  # guard): the redpath has an earlier one, above _rp_plant's definition,
  # where the wrapper would wrap nothing and be overwritten by the real plant.
  local _main _def _wrap
  _main="$(grep -nE '^if \[\[ "\$\{BASH_SOURCE\[0\]' "${_rp}" | tail -n 1 | cut -d: -f1)"
  [[ -n "${_main}" ]] || fail "no main guard found in the scratch redpath"
  awk -v f="${S}/plant-extra.sh" -v n="${_main}" 'NR == n { while ((getline l < f) > 0) print l; close(f) } { print }' \
    "${_rp}" > "${_rp}.new"
  mv "${_rp}.new" "${_rp}"
  _def="$(grep -nE '^_rp_plant ?\(\)' "${_rp}" | head -n 1 | cut -d: -f1)"
  _wrap="$(grep -nF '_rp_plant_real "$@"' "${_rp}" | cut -d: -f1)"
  [[ -n "${_def}" ]] || fail "no _rp_plant definition found in the scratch redpath"
  [[ "$(grep -cF '_rp_plant_real "$@"' "${_rp}")" == 1 ]] \
    || fail "the plant wrapper was not inserted exactly once into the scratch redpath"
  (( _wrap > _def )) || fail "the plant wrapper sits above _rp_plant's definition, so it wraps nothing"
  _redpath_exec CONFIG_GEN_REDPATH_ONLY='vet lint'
  assert_failure
  assert_equal "$(_case_failures)" 'vet|reused_input_changed'
}

# why: `just test go` runs the gates first, and their 20-gomod-oracle and
# 30-watch-gosum already passed on the same tree, so the redpath reuses
# that verdict instead of running its shared pass again (base#1547). A
# CONFIG_GEN_STEPS_VERDICT file naming status 0 and the digest D that a
# pristine copy gives means no --steps-only call, and the redpath says so
# on stderr as shared=reused-from-gates. D is taken on the scratch repo,
# whose reused-step inputs every copy carries unchanged, by
# _cg_inputs_digest, whose output the digest test pins to worked literals.
@test "config_gen_redpath.sh: a CONFIG_GEN_STEPS_VERDICT with the pristine digest and status 0 skips the shared pass (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _d
  _d="$(cd "${S}/repo" && bash -c 'source "$1"; source "$2"; _cg_inputs_digest 20-gomod-oracle 30-watch-gosum' \
    _ /source/dist/script/docker/lib/log.sh /source/script/test/config_gen_inputs.sh)"
  [[ "${_d}" =~ ^[0-9a-f]{64}$ ]] || fail "no digest of the scratch repo's reused-step inputs: '${_d}'"
  printf 'digest=%s steps=20-gomod-oracle,30-watch-gosum status=0\n' "${_d}" > "${S}/steps.verdict"
  _run_redpath CONFIG_GEN_STEPS_VERDICT="${S}/steps.verdict" vet
  assert_success
  if grep -qx 'steps-only start' "${S}/runner.order"; then
    fail "the runner was called with --steps-only although the verdict file matched"
  fi
  grep -qF 'shared=reused-from-gates' <<<"${stderr}" \
    || fail "the redpath did not log shared=reused-from-gates; stderr: ${stderr}"
}

# why: A CONFIG_GEN_STEPS_VERDICT is the gates' verdict on the tree they
# saw; when its digest is not the one a pristine copy gives, the inputs
# of 20-gomod-oracle and 30-watch-gosum changed since, and that verdict
# says nothing about them (base#1547). The redpath then runs its shared
# pass itself, exactly once, and says why on stderr as shared=ran
# reason=digest_mismatch. The file's digest is 64 zeros, which no
# sha256 over the scratch repo's inputs gives.
@test "config_gen_redpath.sh: a CONFIG_GEN_STEPS_VERDICT with another digest runs the shared pass once, as digest_mismatch (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf 'digest=%s steps=20-gomod-oracle,30-watch-gosum status=0\n' \
    0000000000000000000000000000000000000000000000000000000000000000 > "${S}/steps.verdict"
  _run_redpath CONFIG_GEN_STEPS_VERDICT="${S}/steps.verdict" vet
  assert_success
  assert_equal "$(grep -cx 'steps-only start' "${S}/runner.order")" 1
  grep -qF 'shared=ran reason=digest_mismatch' <<<"${stderr}" \
    || fail "the redpath did not log shared=ran reason=digest_mismatch; stderr: ${stderr}"
}

# why: A CONFIG_GEN_STEPS_VERDICT that names no file is a caller's mistake
# (a wrong tmp path, a gates run that never wrote it), not a reason to
# rerun the shared pass quietly as if nothing had been asked (base#1547).
# The redpath refuses it as usage, exit 2, naming the variable, before the
# runner is called at all.
@test "config_gen_redpath.sh: a CONFIG_GEN_STEPS_VERDICT naming no file is refused as usage before any runner call (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _redpath_exec CONFIG_GEN_STEPS_VERDICT="${S}/no-such.verdict" CONFIG_GEN_REDPATH_ONLY=vet
  assert_refusal 2 config_gen_usage_invalid arg=CONFIG_GEN_STEPS_VERDICT
  if [[ -s "${S}/runner.order" ]]; then
    fail "the runner was called although the verdict file is missing: $(paste -sd' ' "${S}/runner.order")"
  fi
}

# why: CONFIG_GEN_REDPATH_SHARD=<n>/<N> picks one of the N shards the
# shard table's header names (base#1547). A value that is not two positive
# integers, or whose n is past N, names no shard: read as a filter it
# would select nothing, or the wrong rows, and the job would pass having
# checked nothing. So the redpath refuses each such value as usage, exit
# 2, naming the variable, before the runner is called at all, the shared
# pass included. N is read from the real table's header so the values stay
# malformed when the table is rebalanced.
@test "config_gen_redpath.sh: a malformed CONFIG_GEN_REDPATH_SHARD is refused as usage before any runner call (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _n _v
  _n="$(sed -n '1s/^# shards=\([1-9][0-9]*\)$/\1/p' "${S}/repo/script/test/config_gen_redpath_shards.tsv")"
  [[ -n "${_n}" ]] || fail "the shard table's first line is not '# shards=<N>'"
  for _v in "0/${_n}" "$(( _n + 1 ))/${_n}" 1/0 x 1/ "1/${_n}/"; do
    rm -f "${S}/runner.order"
    run --separate-stderr timeout 30 env -u CONFIG_GEN_REDPATH_ACTIVE -u CONFIG_GEN_REDPATH_ONLY \
        REDPATH_TOP="${BASHPID}" PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
        CONFIG_GEN_REDPATH_SHARD="${_v}" \
        bash "${S}/repo/script/test/config_gen_redpath.sh"
    (( status == 2 )) || fail "SHARD=${_v}: exited ${status}, not 2: $(tail -n 1 <<<"${output}")"
    assert_refusal 2 config_gen_usage_invalid arg=CONFIG_GEN_REDPATH_SHARD
    if [[ -s "${S}/runner.order" ]]; then
      fail "SHARD=${_v}: the runner was called: $(paste -sd' ' "${S}/runner.order")"
    fi
  done
}

# _redpath_plan_refused <label> <attr> [VAR=value...] -- run the scratch
# redpath with the VAR=value words under `timeout 30`; fail unless it exits
# 2 with a config_gen_usage_invalid record naming <attr>, and the runner
# was never called, the shared pass included.
_redpath_plan_refused() {
  local _label="${1}" _attr="${2}"
  shift 2
  rm -f "${S}/runner.order" "${S}/runner.n"
  run --separate-stderr timeout 30 env -u CONFIG_GEN_REDPATH_ACTIVE -u CONFIG_GEN_REDPATH_ONLY \
      REDPATH_TOP="${BASHPID}" PATH="${S}/bin:${PATH}" LOG_FORMAT=json "$@" \
      bash "${S}/repo/script/test/config_gen_redpath.sh"
  (( status == 2 )) || fail "${_label}: exited ${status}, not 2: $(tail -n 3 <<<"${stderr}")"
  assert_refusal 2 config_gen_usage_invalid "${_attr}"
  if [[ -s "${S}/runner.order" || -s "${S}/runner.n" ]]; then
    fail "${_label}: the runner was called: $(cat "${S}/runner.order" "${S}/runner.n" 2>/dev/null | paste -sd' ')"
  fi
}

# why: The shard table is the plan's only record of which job runs which
# case (base#1547). A CONFIG_GEN_REDPATH_SHARD whose N is not the table's
# `# shards=<N>` names a split the workflow does not run: a 1..3 matrix
# against a table of N > 3 shards would silently skip shards 4..N, rerun
# among them (base#1547 review round 1 finding 5). A table that drops a
# case, gives rerun no row or two, names a case that does not exist, gives
# a row a shard outside 1..N or leaves a shard 1..N with no row splits the
# run into something other than a partition of it. Each one, and SHARD
# together with ONLY, or an ONLY that names no case, is refused as usage,
# exit 2, naming what is wrong, before the runner is called at all. Every
# table here is the real one with one edit, so a rebalance keeps each edit
# meaningful.
@test "config_gen_redpath.sh: a SHARD or shard table that does not partition the run is refused as usage before any runner call (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _tsv="${S}/repo/script/test/config_gen_redpath_shards.tsv" _real _n
  _real="$(cat "${_tsv}")"
  _n="$(sed -n '1s/^# shards=\([1-9][0-9]*\)$/\1/p' "${_tsv}")"
  [[ -n "${_n}" ]] || fail "the shard table's first line is not '# shards=<N>'"
  _redpath_plan_refused "SHARD=1/$(( _n + 1 )) against shards=${_n}" arg=CONFIG_GEN_REDPATH_SHARD \
    CONFIG_GEN_REDPATH_SHARD="1/$(( _n + 1 ))"
  if (( _n > 1 )); then
    _redpath_plan_refused "SHARD=1/$(( _n - 1 )) against shards=${_n}" arg=CONFIG_GEN_REDPATH_SHARD \
      CONFIG_GEN_REDPATH_SHARD="1/$(( _n - 1 ))"
  fi
  _redpath_plan_refused "SHARD with ONLY" arg=CONFIG_GEN_REDPATH_SHARD \
    CONFIG_GEN_REDPATH_SHARD="1/${_n}" CONFIG_GEN_REDPATH_ONLY=lint
  _redpath_plan_refused "ONLY naming no case" case=no-such-case CONFIG_GEN_REDPATH_ONLY='lint no-such-case'
  grep -v $'^lint\t' <<<"${_real}" > "${_tsv}"
  _redpath_plan_refused "lint's row deleted" case=lint CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  grep -v $'^rerun\t' <<<"${_real}" > "${_tsv}"
  _redpath_plan_refused "rerun's row deleted" case=rerun CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  printf '%s\nrerun\t1\n' "${_real}" > "${_tsv}"
  _redpath_plan_refused "rerun given two rows" case=rerun CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  printf '%s\nno-such\t1\n' "${_real}" > "${_tsv}"
  _redpath_plan_refused "a row naming no case" case=no-such CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  sed $'s/^lint\t.*/lint\t'"$(( _n + 1 ))"'/' <<<"${_real}" > "${_tsv}"
  _redpath_plan_refused "lint on shard $(( _n + 1 )) of ${_n}" case=lint CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  sed $'s/^lint\t.*/lint\t0/' <<<"${_real}" > "${_tsv}"
  _redpath_plan_refused "lint on shard 0" case=lint CONFIG_GEN_REDPATH_SHARD="1/${_n}"
  sed "1s/.*/# shards=$(( _n + 1 ))/" <<<"${_real}" > "${_tsv}"
  _redpath_plan_refused "shards=$(( _n + 1 )) with no row on shard $(( _n + 1 ))" "shard=$(( _n + 1 ))" \
    CONFIG_GEN_REDPATH_SHARD="1/$(( _n + 1 ))"
}

# why: The redpath runs its cases one after another, so a job's time is the
# sum of every case's build (base#1547). With CONFIG_GEN_REDPATH_JOBS=4 up
# to four cases run at once. fmt, vet, lint and race each wait at a barrier
# until all four have reached the runner: a serial loop leaves the first
# one waiting alone until its stub gives up and exits 9, so only cases run
# at the same time pass.
@test "config_gen_redpath.sh: with CONFIG_GEN_REDPATH_JOBS=4, four cases run at the same time (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _c
  for _c in fmt vet lint race; do : > "${S}/canned/${_c}.barrier"; done
  _redpath_exec CONFIG_GEN_REDPATH_JOBS=4 CONFIG_GEN_REDPATH_ONLY='fmt vet lint race'
  local _missed
  _missed="$(ls "${S}" | sed -n 's/^barrier\.missed\.//p' | LC_ALL=C sort | paste -sd' ')"
  assert_equal "missed:${_missed}" 'missed:'
  assert_equal "$(ls "${S}" | grep -c '^barrier\.arrived\.')" 4
  assert_success
}

# why: CONFIG_GEN_REDPATH_JOBS is how many cases run at once (base#1547).
# 0, a negative number or a word is not a pool size, so the redpath
# refuses each as usage, exit 2, naming the variable, before the runner is
# called at all. Each value runs under `timeout 30`, so a redpath that
# loops on a bad value fails here instead of hanging the suite.
@test "config_gen_redpath.sh: a CONFIG_GEN_REDPATH_JOBS of 0, -1 or x is refused as usage before any runner call (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _j
  for _j in 0 -1 x; do
    rm -f "${S}/runner.order"
    run --separate-stderr timeout 30 env -u CONFIG_GEN_REDPATH_ACTIVE -u CONFIG_GEN_REDPATH_ONLY \
        REDPATH_TOP="${BASHPID}" PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
        CONFIG_GEN_REDPATH_JOBS="${_j}" CONFIG_GEN_REDPATH_ONLY=vet \
        bash "${S}/repo/script/test/config_gen_redpath.sh"
    assert_refusal 2 config_gen_usage_invalid arg=CONFIG_GEN_REDPATH_JOBS
    if [[ -s "${S}/runner.order" ]]; then
      fail "JOBS=${_j}: the runner was called: $(paste -sd' ' "${S}/runner.order")"
    fi
  done
}

# _procs_with <argv> -- the pid of every live process whose argv, words
# joined by single spaces, is exactly <argv>, read from /proc so no
# pgrep flavour decides what matches.
_procs_with() {
  local _f _p
  local -a _w
  for _f in /proc/[0-9]*/cmdline; do
    _w=()
    mapfile -d '' -t _w < "${_f}" 2>/dev/null || continue
    [[ "${_w[*]:-}" == "${1}" ]] || continue
    _p="${_f#/proc/}"
    echo "${_p%/cmdline}"
  done
}

# why: Cases run in the background (base#1547), and a background child of
# a bash script outlives the script when the script is stopped: a
# cancelled CI job would leave docker builds running into the next job.
# So SIGTERM to the redpath stops every running case with it. vet's stub
# sleeps for a marker number of seconds no other process uses; once that
# sleep is live the redpath gets SIGTERM, and within 10 s of it exiting no
# process may still be running that sleep. Any left over are killed here
# before the test fails, so a red run leaves nothing behind.
@test "config_gen_redpath.sh: SIGTERM to the redpath leaves no case process running (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _mark=$(( 900000 + BASHPID )) _rp _t _left
  printf '%s\n' "${_mark}" > "${S}/canned/vet.sleep"
  env -u CONFIG_GEN_REDPATH_ACTIVE -u CONFIG_GEN_REDPATH_ONLY \
    REDPATH_TOP="${BASHPID}" PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
    CONFIG_GEN_REDPATH_ONLY=vet \
    bash "${S}/repo/script/test/config_gen_redpath.sh" > "${S}/term.out" 2> "${S}/term.err" &
  _rp=$!
  for (( _t = 0; _t < 100; _t++ )); do
    [[ -z "$(_procs_with "sleep ${_mark}")" ]] || break
    sleep 0.1
  done
  if [[ -z "$(_procs_with "sleep ${_mark}")" ]]; then
    kill -KILL "${_rp}" 2>/dev/null
    fail "vet's stub never reached its sleep: $(paste -sd' ' "${S}/runner.order" 2>/dev/null)"
  fi
  kill -TERM "${_rp}"
  wait "${_rp}" || true
  for (( _t = 0; _t < 100; _t++ )); do
    _left="$(_procs_with "sleep ${_mark}")"
    [[ -n "${_left}" ]] || break
    sleep 0.1
  done
  if [[ -n "${_left}" ]]; then
    kill -KILL ${_left} 2>/dev/null
    fail "SIGTERM to the redpath left vet's stub running: pid(s) $(paste -sd' ' <<<"${_left}")"
  fi
}

# why: mut-timeout's expected record counts a timed-out mutant (3 killed,
# 1 timed out), and a timeout count depends on how loaded the host is
# while the mutants run, so the case must not share the host with other
# cases once cases run in parallel (base#1547). With JOBS=4 and four cases
# selected, each stub sleeps 1 s and logs its own start and end: fmt, vet
# and lint overlap one another (the pool is parallel), and mut-timeout's
# interval overlaps none of theirs. fmt, vet and lint also wait at the
# barrier for one another, so their overlap does not rest on the 1 s
# sleep: on a loaded host each case builds its own copy first and the
# three reached the stub up to 3 s apart, after the earlier ones had
# already ended.
@test "config_gen_redpath.sh: mut-timeout runs alone, its call overlapping no other case's, while the others run in parallel (base#1547)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _c
  for _c in fmt vet lint mut-timeout; do
    printf '1\n' > "${S}/canned/${_c}.sleep"
    : > "${S}/canned/${_c}.span"
  done
  for _c in fmt vet lint; do : > "${S}/canned/${_c}.barrier"; done
  _redpath_exec CONFIG_GEN_REDPATH_JOBS=4 CONFIG_GEN_REDPATH_ONLY='fmt vet lint mut-timeout'
  assert_success
  [[ -s "${S}/runner.spans" ]] || fail "no stub logged a span"
  # _span <case> <start|end> -- the time the case's stub logged.
  _span() { awk -v c="${1}" -v k="${2}" '$1 == c && $2 == k { print $3 }' "${S}/runner.spans"; }
  for _c in fmt vet lint mut-timeout; do
    [[ -n "$(_span "${_c}" start)" && -n "$(_span "${_c}" end)" ]] \
      || fail "${_c}'s stub logged no full span: $(paste -sd' ' "${S}/runner.spans")"
  done
  # _overlap <a> <b> -- true when the two cases' stub calls overlapped.
  _overlap() {
    awk -v s1="$(_span "${1}" start)" -v e1="$(_span "${1}" end)" \
        -v s2="$(_span "${2}" start)" -v e2="$(_span "${2}" end)" \
        'BEGIN { exit !(s1 < e2 && s2 < e1) }'
  }
  _overlap fmt vet && _overlap vet lint \
    || fail "fmt, vet and lint did not run at the same time: $(paste -sd' ' "${S}/runner.spans")"
  for _c in fmt vet lint; do
    if _overlap mut-timeout "${_c}"; then
      fail "mut-timeout ran at the same time as ${_c}: $(paste -sd' ' "${S}/runner.spans")"
    fi
  done
}

# why: The runner's attribute filter matched no file= or reason= word
# under en_US.UTF-8 on a glibc host until _cg_attr_ok pinned LC_ALL=C
# (base#1465); a host whose own locale is C never runs that filter under
# any other. stale-edit-locale is the case that does: its runner call, and
# only its, runs under LC_ALL=en_US.UTF-8 whatever the redpath inherited.
# The test-tools image is musl, the one libc let through on the name as it
# is, so it goes through with no LOCPATH.
@test "config_gen_redpath.sh: stale-edit-locale runs the runner under LC_ALL=en_US.UTF-8, stale-edit under the caller's locale (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # One case at a time, so the calls reach the runner in run order
  # (base#1547: cases otherwise run in parallel).
  _run_redpath LC_ALL=C CONFIG_GEN_REDPATH_JOBS=1 stale-edit stale-edit-locale
  assert_success
  local _n _got=""
  for (( _n = 1; _n <= $(cat "${S}/runner.n"); _n++ )); do
    _got+="$(cat "${S}/runner.${_n}.case") $(cat "${S}/runner.${_n}.locale")"$'\n'
  done
  assert_equal "${_got%$'\n'}" "stale-edit C|unset
stale-edit-locale en_US.UTF-8|unset
rerun C|unset
rerun C|unset"
}

# _glibc_getconf -- put a getconf on ${S}/bin that answers
# GNU_LIBC_VERSION as glibc 2.35 does and hands every other query to the
# real one, so the redpath takes this host for glibc (base#1465).
_glibc_getconf() {
  local real
  real="$(command -v getconf || echo false)"
  printf '#!%s\n[[ "${1:-}" == GNU_LIBC_VERSION ]] && { echo "glibc 2.35"; exit 0; }\nexec %s "$@"\n' \
    "$(command -v bash)" "${real}" > "${S}/bin/getconf"
  chmod +x "${S}/bin/getconf"
}

# why: A localedef that yields no en_US.UTF-8 in which [!-~] drops the
# word leaves the case with a locale that proves nothing; it must fail as
# locale_not_affected, before any runner call, not pass on the C behaviour
# it falls back to (base#1465). In the musl test-tools image bash matches
# the word under every locale, so a glibc getconf and a stub localedef
# that writes nothing are that host.
@test "config_gen_redpath.sh: stale-edit-locale fails as locale_not_affected when localedef makes no locale that drops the word (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _glibc_getconf
  printf '#!%s\nexit 0\n' "$(command -v bash)" > "${S}/bin/localedef"
  chmod +x "${S}/bin/localedef"
  _redpath_exec CONFIG_GEN_REDPATH_ONLY='stale-edit-locale'
  assert_failure 1
  assert_equal "$(_case_failures)" "stale-edit-locale|locale_not_affected"
  assert_equal "$(_ran_cases | paste -sd' ')" 'rerun rerun'
}

# why: A glibc host with no localedef and no en_US.UTF-8 installed falls
# back to C behaviour under LC_ALL=en_US.UTF-8, so the case would pass with
# _cg_attr_ok's LC_ALL=C taken out and prove nothing (base#1465, review
# round 2). A missing localedef is no reason to run the case: only a musl
# libc is let through under the name as it is. The musl test-tools image
# has no localedef; a glibc getconf makes it that glibc host.
@test "config_gen_redpath.sh: stale-edit-locale fails as locale_not_affected on a glibc host with no localedef and no affected locale (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _glibc_getconf
  assert_equal "$(PATH="${S}/bin:${PATH}" command -v localedef || echo none)" none
  _redpath_exec CONFIG_GEN_REDPATH_ONLY='stale-edit-locale'
  assert_failure 1
  assert_equal "$(_case_failures)" "stale-edit-locale|locale_not_affected"
  assert_equal "$(_ran_cases | paste -sd' ')" 'rerun rerun'
}

# why: The go.mod oracle step (base#1463) runs the scanner from
# script/watch with the logger from dist/script/docker/lib over
# test/fixtures/gomod, all relative to its own root; a scratch copy without
# them turns every redpath case red on the step instead of on its gate.
@test "config_gen_redpath.sh: each scratch root carries script/watch, the log library and the go.mod fixtures (base#1463)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # shellcheck disable=SC2086 # one word per case
  _run_redpath ${_ONE_PER_KIND}
  assert_success
  local _n _want
  _want="$(printf '%s\n' script/watch/lib.sh dist/script/docker/lib/log.sh test/fixtures/gomod)"
  for (( _n = 1; _n <= $(cat "${S}/runner.n"); _n++ )); do
    assert_equal "${_n}:$(cat "${S}/runner.${_n}.copied" 2>/dev/null)" "${_n}:${_want}"
  done
}

# why: The row-loop tests call _redpath_repo 10-11 times each. When every
# call regenerated all the canned answers, that took 74-83% of the wall of
# tests 32/34/35 across 68 spec runs on hosted runners and brought them to
# the 480s mutation-required bound (base#1555). The answers depend only on /source and the row table, so
# they are made once per file, in setup_file, and each call copies them.
@test "config_gen_redpath.sh: the canned answers are generated once per file and never by _redpath_repo (base#1555)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  rm -rf "${S}/repo" "${S}/canned"
  _redpath_repo
  assert_equal "$(cat "${BATS_FILE_TMPDIR}/canned.generations" 2>/dev/null)" \
    "${BATS_FILE_TMPDIR}/canned-template"
}

# why: A missing canned template means setup_file did not run or did not
# finish. Rebuilding it inside _redpath_repo would hide that and bring back
# the per-call cost that took the row-loop tests to the 480s bound
# (base#1555), so _redpath_repo refuses instead, naming base#1555.
@test "config_gen_redpath.sh: _redpath_repo refuses a missing canned template instead of rebuilding it (base#1555)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  mkdir -p "${S}/empty"
  BATS_FILE_TMPDIR="${S}/empty" run _redpath_repo
  assert_failure
  assert_output --partial "base#1555"
  assert [ ! -e "${S}/empty/canned.generations" ]
}

# why: The redpath's copies run the real steps, and the 00-manifest step
# (base#1464) reads Git history: each copy must be a Git checkout with
# origin/main, and must run with context pr and no override whatever the
# caller inherited -- a CI main push exports main-push, and HEAD^1 does not
# exist in a one-commit copy.
@test "config_gen_redpath.sh: every copy is a Git checkout run with context pr and no base override (base#1464)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # shellcheck disable=SC2086 # one word per case
  _run_redpath CONFIG_GEN_MUTATION_CONTEXT=main-push CONFIG_GEN_MUTATION_BASE=deadbeef ${_ONE_PER_KIND}
  assert_success
  local _calls
  _calls="$(cat "${S}/runner.n")"
  assert_equal "$(grep -c . "${S}/runner.mutenv")" "${_calls}"
  assert_equal "$(grep -cvx 'ctx=pr base=' "${S}/runner.mutenv")" 0
  assert_equal "$(grep -c . "${S}/runner.git")" "${_calls}"
  assert_equal "$(grep -cEx '[0-9a-f]{40}' "${S}/runner.git")" "${_calls}"
}

# why: A gate that never goes red is indistinguishable from a working one on
# a clean tree; each verdict below is a way a broken gate would otherwise
# pass the redpath. Every case is reported before the run fails.
@test "config_gen_redpath.sh: a case whose runner exited 0 fails with reason rc_zero, and the rest still run (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf '0\n' > "${S}/canned/vet.rc"
  # lint runs after vet; _run_redpath fails the test unless it still ran.
  _run_redpath vet lint
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=vet reason=rc_zero gate=vet
}

# why: A red gate's build ends the way every refusal does, exit 1; a runner
# that crashed with another status after logging the gate's id is not a gate
# that went red, and must not pass the redpath (base#1465).
@test "config_gen_redpath.sh: a gate case whose runner exited other than 1 fails with reason rc_not_one (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _rc
  for _rc in 2 42; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    printf '%s\n' "${_rc}" > "${S}/canned/vet.rc"
    _run_redpath vet
    assert_equal "${_rc}:${status}" "${_rc}:1"
    assert_equal "${_rc}:$(_case_failures)" "${_rc}:vet|rc_not_one"
  done
}

# why: A verdict RUN the build cache served prints no line, so a runner
# that excluded only `test` (or only `admit`) from the cache passes its
# first call and reports cache state on the next. The rerun case calls the
# runner twice on one unchanged copy and holds each call to the six ok
# lines exactly (base#1465).
@test "config_gen_redpath.sh: a second rerun call missing the admission line fails with reason stdout_mismatch (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf 'gate=%s ok\n' fmt vet lint race coverage > "${S}/canned/rerun.2.out"
  cp "${S}/canned/rerun.err" "${S}/canned/rerun.2.err"
  cp "${S}/canned/rerun.rc" "${S}/canned/rerun.2.rc"
  _run_redpath rerun
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=rerun call=2 reason=stdout_mismatch
}

# why: A stale case's change must happen after 00-manifest wrote the
# baseline and 01-admit installed the checker, or the baseline already
# holds it and admission has nothing to refuse; a green case's change must
# reach 00-manifest as the git state it names. The steps and module each
# call ran with are what the real build would see (base#1465).
@test "config_gen_redpath.sh: a stale case changes the copy in a step after every real one, and a green case reaches the runner as its git state (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _run_redpath stale-edit rename-move
  assert_success
  local _n _steps
  _n="$(_redpath_call stale-edit)"
  # The runner runs config_gen_steps/*.sh in C-locale glob order.
  _steps="$(cd "${S}/runner.${_n}.steps" && printf '%s\n' *.sh | LC_ALL=C sort | tail -n 1)"
  assert_equal "${_steps}" 99-zz-stale-edit.sh
  # The module the runner got is the unchanged one: the step edits it.
  run diff -r "${S}/runner.${_n}.mod" "${S}/repo/dockerfile/config-gen"
  assert_success
  _n="$(_redpath_call rename-move)"
  local _g="${S}/runner.${_n}.mod/cmd/config-gen/testdata/zzg"
  [[ -f "${_g}/a.txt" && -f "${_g}/d.txt" ]] \
    || fail "rename-move did not leave cmd/config-gen/testdata/zzg/a.txt and d.txt"
  [[ ! -e "${_g}/c.txt" ]] || fail "rename-move left cmd/config-gen/testdata/zzg/c.txt"
  assert_equal "$(cat "${_g}/a.txt")" c
}

# why: The mutation gate maps a file under the module-root testdata/ to
# every corpus importer, so a green case planted there re-mutates four
# unchanged packages. Each producer-state green case, and untrack-ignored
# that shares its path, must leave its files under the one small package's
# cmd/config-gen/testdata/ and nothing under the module-root testdata/zzg
# or testdata/zznames; a half move or a leftover copy would keep the slow
# mapping (base#1615).
@test "config_gen_redpath.sh: the producer-state green cases plant under cmd/config-gen/testdata, not the module-root testdata (base#1615)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _case _n _m _row
  # case|file the case's git state leaves in the copy, under cmd/config-gen/testdata/
  local -a _rows=(
    'names|zznames/a b.txt'
    'rename-recreate|zzg/d.txt'
    'untrack|zzg/a.txt'
    'rename-move|zzg/d.txt'
    'untrack-ignored|zzg/a.txt'
    'copies|zzg/e.txt'
    'typechange|zzg/c.txt'
  )
  _run_redpath names rename-recreate untrack rename-move untrack-ignored copies typechange
  for _row in "${_rows[@]}"; do
    _case="${_row%%|*}"
    _n="$(_redpath_call "${_case}")"
    _m="${S}/runner.${_n}.mod"
    [[ -f "${_m}/cmd/config-gen/testdata/${_row#*|}" ]] \
      || fail "${_case} did not plant cmd/config-gen/testdata/${_row#*|}"
    [[ ! -e "${_m}/testdata/zzg" && ! -e "${_m}/testdata/zznames" ]] \
      || fail "${_case} left a plant under the module-root testdata/"
  done
}

@test "config_gen_redpath.sh: a case that went red on another gate's id fails with reason wrong_id (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _gate_record config_gen_gate_vet_failed gate=vet status=1 display=vet > "${S}/canned/lint.err"
  _run_redpath lint
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=lint reason=wrong_id gate=lint
}

# why: The id a case must produce is the runner's own record of the gate
# that went red. A substring scan over stderr would also accept the id
# quoted inside unrelated text, a longer id that starts with it, or the
# build log line the runner streams ahead of its verdict; each of those is
# a run that did not report the planted gate.
@test "config_gen_redpath.sh: the id only quoted in text or in the build log, with no record, is wrong_id (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf 'unrelated: config_gen_gate_fmt_failed_extra\n#9 0.31 config_gen_gate_fmt_failed\n' > "${S}/canned/fmt.err"
  printf 'unrelated: config_gen_gate_vet_failed\n' > "${S}/canned/vet.err"
  _run_redpath fmt vet
  assert_equal "${status}" 1
  _assert_case_failed fmt reason=wrong_id gate=fmt
  grep -F '"body":"config_gen_redpath_case_failed"' <<<"${stderr}" | grep -F '"case":"vet"' | grep -qF '"reason":"wrong_id"' \
    || fail "case vet passed on an id quoted in text: ${stderr}"
}

# why: Even among JSON records only the body names the gate that went red;
# a match on a body prefix, or on display text, would let an unrelated
# event or a longer id stand in for the planted gate's record.
@test "config_gen_redpath.sh: a record whose body is a longer id, or another event naming the id, is wrong_id (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _gate_record config_gen_gate_fmt_failed gate=fmt status=1 display=fmt \
    | sed 's/"body":"config_gen_gate_fmt_failed"/"body":"config_gen_gate_fmt_failed_extra"/' > "${S}/canned/fmt.err"
  grep -qF '"body":"config_gen_gate_fmt_failed_extra"' "${S}/canned/fmt.err" || fail "fixture: no suffixed body"
  _gate_record config_gen_build_failed status=1 "display=not config_gen_gate_vet_failed" > "${S}/canned/vet.err"
  _run_redpath fmt vet
  assert_equal "${status}" 1
  _assert_case_failed fmt reason=wrong_id gate=fmt
  grep -F '"body":"config_gen_redpath_case_failed"' <<<"${stderr}" | grep -F '"case":"vet"' | grep -qF '"reason":"wrong_id"' \
    || fail "case vet passed on another event naming its id: ${stderr}"
}

# why: The verdict reads JSON records; a caller exporting LOG_FORMAT=text
# would otherwise turn every case into wrong_id, or (with a looser parse)
# into a scrape of display text.
@test "config_gen_redpath.sh: runs the runner with JSON logging whatever the caller's LOG_FORMAT (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  # shellcheck disable=SC2086 # one word per case
  _run_redpath LOG_FORMAT=text ${_ONE_PER_KIND}
  assert_success
  assert_equal "$(sort -u "${S}/runner.formats")" json
}

@test "config_gen_redpath.sh: a case whose earlier gate printed no ok fails with reason earlier_gate_missing (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf 'gate=admission ok\ngate=fmt ok\ngate=vet ok\n' > "${S}/canned/race.out"
  _run_redpath race
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=race reason=earlier_gate_missing gate=race
}

@test "config_gen_redpath.sh: the race-fuzz case must produce the race gate's id (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _gate_record config_gen_gate_coverage_failed gate=coverage status=1 display=coverage > "${S}/canned/race-fuzz.err"
  _run_redpath race-fuzz
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=race-fuzz reason=wrong_id gate=race
}

# why: A _test.go file is outside `go build`, so a syntax error there
# passes the build stage and reaches the fmt gate first. gofmt then exits
# non-zero instead of listing a file; a fmt RUN that let that status kill
# it before printing its own id would report the case as a build failure,
# and the fmt gate would be green on a file it never read (base#1462).
@test "config_gen_redpath.sh: the fmt-parse case plants a _test.go file gofmt cannot parse and must produce the fmt gate's id (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _run_redpath fmt-parse
  assert_success
  local _mod _new
  _mod="${S}/runner.$(_redpath_call fmt-parse).mod"
  _new="$(cd "${_mod}" && find . -type f | sort | comm -23 - <(cd /source/dockerfile/config-gen && find . -type f | sort))"
  assert_equal "${_new}" "./cmd/config-gen/zz_parse_test.go"
  # Unbalanced braces: no Go parser accepts the file.
  local _open _close
  _open="$(tr -cd '{' < "${_mod}/cmd/config-gen/zz_parse_test.go" | wc -c)"
  _close="$(tr -cd '}' < "${_mod}/cmd/config-gen/zz_parse_test.go" | wc -c)"
  (( _open != _close )) || fail "zz_parse_test.go balances its braces: $(cat "${_mod}/cmd/config-gen/zz_parse_test.go")"
  # A build-failure record in place of the fmt id fails the case.
  rm -rf "${S}"/runner.* "${S}"/calls.*
  _gate_record config_gen_build_failed status=1 display=build > "${S}/canned/fmt-parse.err"
  _run_redpath fmt-parse
  assert_equal "${status}" 1
  assert_logged_event config_gen_redpath_case_failed case=fmt-parse reason=wrong_id gate=fmt
}

# why: A control whose runner exited non-zero means the copy itself is red,
# so no case's red can be attributed to its defect. rerun's first call is
# the control (base#1547): a scoped run that does not name rerun still
# runs it, and a red first call fails the run as case=rerun call=1.
@test "config_gen_redpath.sh: a red control (rerun call 1) fails the run (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  printf '1\n' > "${S}/canned/rerun.rc"
  _redpath_exec CONFIG_GEN_REDPATH_ONLY=vet
  assert_equal "${status}" 1
  assert_equal "$(_ran_cases | paste -sd' ')" 'vet rerun'
  assert_logged_event config_gen_redpath_case_failed case=rerun call=1 reason=rc_not_zero
}

# why: `just test go` runs the redpath, and the redpath runs the runner; a
# redpath that reached `just test go` again would recurse without bound. The
# guard refuses a nested entry and runs nothing.
@test "config_gen_redpath.sh: a nested entry is refused with config_gen_redpath_reentered and runs nothing (base#1462)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  _redpath_exec CONFIG_GEN_REDPATH_ACTIVE=1
  assert_refusal 1 config_gen_redpath_reentered
  [[ ! -e "${S}/runner.n" ]] || fail "the guarded redpath still called the runner $(cat "${S}/runner.n") time(s)"
  [[ ! -s "${S}/nested" ]] || fail "the guarded redpath reached just or docker: $(cat "${S}/nested")"
}

# why: base#2509 -- under kcov on an 8-core host the whole-table redpath run
# took 80 s (21 s for the shard partition test), and it scaled with the
# load of the host, because every one of its 74 runner calls made its own
# one-commit copy with 4 git and about 8 cp processes. Measured on the
# unchanged redpath: 648 git and 594 cp processes for one whole-table run,
# 8.8 and 8.0 per runner call. The speedup is held by counting those
# processes, never by timing them: a git and cp shim in front of PATH
# counts every start. Of the git starts, 4 per runner call are the stub's
# own fingerprint (a status, an index listing, a tree id and a root), so
# the budget allows 5 per call: one copy may add at most one git start.
# cp may start 4 times per call: the stub itself runs cp -a twice (its
# runner.N.mod and runner.N.steps copies), one is for the copy, one spare.
# Each budget is above what a copy made from a template once needs and far
# below what the per-case git init, add and commit and the per-file cp
# calls need.
@test "config_gen_redpath.sh: a whole-table run starts at most 5 git and 4 cp processes per runner call (base#2509)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  local _t _calls
  for _t in git cp; do
    printf '#!%s\necho x >> "%s/spawns.%s"\nexec %s "$@"\n' \
      "$(command -v bash)" "${S}" "${_t}" "$(command -v "${_t}")" > "${S}/bin/${_t}"
    chmod +x "${S}/bin/${_t}"
  done
  # One case at a time, so the counts do not depend on the pool.
  _run_redpath_all CONFIG_GEN_REDPATH_JOBS=1
  assert_success
  _calls="$(cat "${S}/runner.n")"
  (( _calls > 0 )) || fail "the runner stub was never called"
  (( $(grep -c . "${S}/spawns.git") <= 5 * _calls )) \
    || fail "git started $(grep -c . "${S}/spawns.git") times for ${_calls} runner calls, over 5 per call (base#2509)"
  (( $(grep -c . "${S}/spawns.cp") <= 4 * _calls )) \
    || fail "cp started $(grep -c . "${S}/spawns.cp") times for ${_calls} runner calls, over 4 per call (base#2509)"
}
