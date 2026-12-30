#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/lib/transcript.sh.
#
# The wrapper transcript tees a non-interactive verb's combined output to
# log/<verb>/<ts>-<traceid8>.log (ANSI stripped) with a per-verb
# latest.log symlink, an exit-code+duration closing line, retention, and
# an atexit registry that owns the single EXIT trap. Pure helpers are
# tested directly; the tee + EXIT-finalize is exercised end-to-end by
# running a tiny harness in a subshell.
#
# why: Wrapper transcript capture (#606) + interactive orchestration capture
# (#608): tees a verb's combined output to `log/<verb>/<ts>-<traceid8>.log`
# (ANSI stripped) with a per-verb `latest.log` symlink, an
# exit-code+duration closing line, retention, and an `_atexit` registry that
# owns the single EXIT trap. Interactive verbs (run / exec / setup_tui)
# capture the orchestration phase then `_transcript_detach` before the
# session. Pure helpers are unit-tested; the tee + EXIT-finalize + detach
# are exercised end-to-end by running a tiny harness in a subshell.
# Activation is execution-only (`_transcript_begin` in each verb's
# `main()`), never at source time.
#
# Grouped by concern:
#
# - `_transcript_is_full_verb`: 5 captured verbs / interactive + unknown not
#
# - `_transcript_is_interactive_verb` + `_transcript_is_capture_verb`
# classification (#608)
#
# - `_transcript_filename` path shape; `_transcript_meta_line`
# lnav-parseable format
#
# - `_transcript_resolve_traceid`: inherits TRACEPARENT trace_id / generates
# 32-hex
#
# - `_transcript_enabled`: default true / `wrapper_transcript=false` kill
# switch; `WRAPPER_TRANSCRIPT` env override wins over conf both ways (#622)
#
# - `_atexit`: registered callbacks run LIFO on exit
#
# - `_transcript_prune`: keep-N-most-recent + drop-older-than-D-days
#
# - `_transcript_prune` keep=0 wipes all + read-side guard rejects
# hand-edited `wrapper_transcript_keep=0` (falls back to 20) (#691)
#
# - Degrade-to-no-op failure branches (#691): mkdir-fail /
# raw-file-unwritable / tee-missing each WARN + return 0, wrapper continues
#
# - Non-zero wrapper exit recorded (`transcript_complete exit_code=7`) AND
# propagated to caller (#691)
#
# - End-to-end: file produced with combined content; ANSI stripped in file
# (colour on terminal); exit-code+duration line; `latest.log` symlink;
# `wrapper_transcript=false` no-op
#
# - `_transcript_detach` (#608): no-detach full-captures (run -d path);
# detach captures orchestration only (`transcript_detached`, not the
# session); no-op when never begun
#
# - Wiring guards: 5 full verbs call `_transcript_begin`; run/exec/setup_tui
# call begin + detach

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/log.sh
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/transcript.sh
  TMP_DIR="$(mktemp -d)"
  TRANSCRIPT_SH="/source/dist/script/docker/lib/transcript.sh"
  LOG_SH="/source/dist/script/docker/lib/log.sh"
  # The self-test runner exports WRAPPER_TRANSCRIPT=false globally so
  # other specs never write a log/ tree into the checkout. This spec is the
  # one that exercises the conf-based enable logic, so clear the env override
  # here and let each test set it explicitly.
  unset WRAPPER_TRANSCRIPT
}

teardown() { rm -rf "${TMP_DIR}"; }

# ── verb classification ─────────────────────────────────────────────

@test "_transcript_is_full_verb: the 5 non-interactive verbs are captured (#606)" {
  for _v in build setup stop prune upgrade; do
    run _transcript_is_full_verb "${_v}"
    assert_success
  done
}

@test "_transcript_is_full_verb: interactive verbs + unknown are NOT captured (#606)" {
  for _v in run exec setup_tui "" foo; do
    run _transcript_is_full_verb "${_v}"
    assert_failure
  done
}

@test "_transcript_is_interactive_verb: run/exec/setup_tui yes; full verbs + unknown no (#608)" {
  for _v in run exec setup_tui; do
    run _transcript_is_interactive_verb "${_v}"
    assert_success
  done
  for _v in build setup stop prune upgrade "" foo; do
    run _transcript_is_interactive_verb "${_v}"
    assert_failure
  done
}

@test "_transcript_is_capture_verb: every full + interactive verb captures; unknown does not (#608)" {
  for _v in build setup stop prune upgrade run exec setup_tui; do
    run _transcript_is_capture_verb "${_v}"
    assert_success
  done
  for _v in "" foo; do
    run _transcript_is_capture_verb "${_v}"
    assert_failure
  done
}

# ── filename + meta line ────────────────────────────────────────────

@test "_transcript_filename: <root>/log/<verb>/<ts>-<traceid8>.log (#606)" {
  run _transcript_filename /repo build 20260618T101112Z deadbeef
  assert_output "/repo/log/build/20260618T101112Z-deadbeef.log"
}

@test "_transcript_meta_line: formats an lnav-parseable level line (#606)" {
  _WRAPPER_VERB=build run _transcript_meta_line INFO "transcript_complete exit_code=0"
  assert_output --partial "[build] INFO"
  assert_output --partial "transcript_complete exit_code=0"
}

# ── trace id resolution ─────────────────────────────────────────────

@test "_transcript_resolve_traceid: inherits a well-formed TRACEPARENT trace_id (#606)" {
  local _tid=""
  TRACEPARENT="00-0123456789abcdef0123456789abcdef-aabbccddeeff0011-01" \
    _transcript_resolve_traceid _tid
  assert_equal "${_tid}" "0123456789abcdef0123456789abcdef"
  assert_equal "${_TRANSCRIPT_TRACE_SOURCE}" "inherited"
}

@test "_transcript_resolve_traceid: generates a 32-hex id when TRACEPARENT absent (#606)" {
  local _tid=""
  unset TRACEPARENT
  _transcript_resolve_traceid _tid
  [[ "${_tid}" =~ ^[0-9a-f]{32}$ ]]
  assert_equal "${_TRANSCRIPT_TRACE_SOURCE}" "generated"
}

# ── enabled / kill switch ───────────────────────────────────────────

@test "_transcript_enabled: true by default when no setup.conf (#606)" {
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_success
}

@test "_transcript_enabled: false when wrapper_transcript = false (#606)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = false\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure
}

# why: An operator who turns a setting off is exactly the one who writes
# down why, and a comment after the value is part of a VALID TOML line.
# The reader is a deliberate source-time grep -- it may not reach the
# containerised bridge, because that would put docker in front of every
# wrapper invocation -- and it returned the whole right-hand side, so
# `wrapper_transcript = false # disable capture` read as
# `false # disable capture`, matched neither `false` nor `true`, and left
# recording ON against an explicit opt-out. The quoted spellings of the
# key and of the value are the same question: TOML allows them and the
# grep saw neither.
@test "_transcript_enabled: an annotated or quoted opt-out is still an opt-out (base#1148)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = false # disable capture\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure

  printf '[logging]\n"wrapper_transcript" = false\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure

  # A quoted value AND a trailing comment together. The first spelling of
  # this fix matched the quotes only when the closing one ended the line,
  # so the comment fell through to the unquoted branch, which stripped
  # the comment and left the quotes: `"false"` matched no boolean and
  # capture stayed on. Both quote forms.
  printf '[logging]\nwrapper_transcript = "false" # disable capture\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure

  printf "[logging]\nwrapper_transcript = 'false'  # disable capture\n" > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure

  # And the control: an annotated TRUE still reads true, so the fix is
  # not "anything with a comment is off".
  printf '[logging]\nwrapper_transcript = true  # keep capturing\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_success
}

# why: The same trailing comment on the INTEGER keys, which feed a
# numeric comparison rather than a string one -- an unparsed
# `20 # two weeks` is not a count, and the retention sweep reads it.
@test "_transcript_conf: an annotated integer reads back as the integer (base#1148)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript_keep = 5 # five runs\n' > "${TMP_DIR}/setup.toml"
  FILE_PATH="${TMP_DIR}" run _transcript_conf wrapper_transcript_keep 20
  assert_success
  assert_output "5"
}

@test "_transcript_enabled: WRAPPER_TRANSCRIPT=false env wins over conf=true (#622)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = true\n' > "${TMP_DIR}/setup.toml"
  WRAPPER_TRANSCRIPT=false FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure
}

@test "_transcript_enabled: WRAPPER_TRANSCRIPT=true env wins over conf=false (#622)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = false\n' > "${TMP_DIR}/setup.toml"
  WRAPPER_TRANSCRIPT=true FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_success
}

@test "_transcript_enabled: a non-boolean WRAPPER_TRANSCRIPT is refused, not ignored (#895)" {
  # The override outranks a conf key the user set and can read back in
  # `setup.sh show`, so a typo silently handing the decision BACK to that
  # key is the worst outcome: the user believes the environment won and
  # sees no sign that it did not. Refuse the run instead.
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = true\n' > "${TMP_DIR}/setup.toml"
  WRAPPER_TRANSCRIPT=flase FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure
  assert_output --partial "WRAPPER_TRANSCRIPT"
  assert_output --partial "flase"
}

@test "_transcript_enabled: an empty WRAPPER_TRANSCRIPT means unset, not invalid (#895)" {
  # `WRAPPER_TRANSCRIPT=` is how a caller clears an inherited override, and
  # `env -u` is not always available to it. Empty defers to the conf key.
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = false\n' > "${TMP_DIR}/setup.toml"
  WRAPPER_TRANSCRIPT= FILE_PATH="${TMP_DIR}" run _transcript_enabled
  assert_failure
  refute_output --partial "WRAPPER_TRANSCRIPT"
}

# ── atexit registry ─────────────────────────────────────────────────

@test "_atexit: registered callbacks run LIFO on exit (#606)" {
  run bash -c "
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    a() { printf 'a\n'; }; b() { printf 'b\n'; }
    _atexit a; _atexit b
  "
  assert_success
  # b registered last -> runs first.
  assert_line --index 0 "b"
  assert_line --index 1 "a"
}

# ── retention ───────────────────────────────────────────────────────

@test "_transcript_prune: keeps the N most recent, drops the rest (#606)" {
  local _d="${TMP_DIR}/log/build"
  mkdir -p "${_d}"
  local _i
  for _i in $(seq -w 1 25); do
    printf 'x\n' > "${_d}/2026010${_i}.log"
    touch -d "2026-01-01 00:00:${_i}" "${_d}/2026010${_i}.log" 2>/dev/null || true
  done
  _transcript_prune "${_d}" 20 3650
  run bash -c "ls ${_d}/*.log | wc -l"
  assert_output "20"
}

@test "_transcript_prune: keep=0 would delete every transcript (#691)" {
  # Pins the raw behaviour of prune itself: with keep=0 the count-based
  # drop removes ALL *.log files. This is why the read-side guard in
  # _transcript_begin MUST reject 0 (see next test) -- the validator
  # already does (^[1-9][0-9]*$), but a hand-edited setup.conf bypasses it.
  local _d="${TMP_DIR}/log/build"
  mkdir -p "${_d}"
  printf 'a\n' > "${_d}/a.log"
  printf 'b\n' > "${_d}/b.log"
  _transcript_prune "${_d}" 0 3650
  run bash -c "ls ${_d}/*.log 2>/dev/null | wc -l"
  assert_output "0"
}

@test "_transcript_begin: hand-edited wrapper_transcript_keep=0 is rejected, falls back to 20 (#691)" {
  # The validator rejects 0 (>=1) but the Apply/read path does not
  # revalidate; the read-side guard must reject an out-of-range 0 so a
  # hand-edited setup.conf cannot drive prune with keep=0 (wipe-all).
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript_keep = 0\n' \
    > "${TMP_DIR}/setup.toml"
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'KEEP=%s\n' \"\${_TRANSCRIPT_KEEP}\"
    exit 0
  "
  assert_success
  assert_output --partial "KEEP=20"
}

@test "_transcript_prune: drops files older than <days> regardless of count (#606)" {
  local _d="${TMP_DIR}/log/build"
  mkdir -p "${_d}"
  printf 'old\n' > "${_d}/old.log"; touch -d "60 days ago" "${_d}/old.log"
  printf 'new\n' > "${_d}/new.log"; touch -d "1 day ago" "${_d}/new.log"
  _transcript_prune "${_d}" 20 14
  assert [ ! -f "${_d}/old.log" ]
  assert [ -f "${_d}/new.log" ]
}

# ── end-to-end: tee + finalize ──────────────────────────────────────

_run_transcript_harness() {  # <verb> <extra-env...>
  local _verb="$1"; shift
  run bash -c "
    export _WRAPPER_VERB='${_verb}' FILE_PATH='${TMP_DIR}' ${*}
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'plain stdout line\n'
    printf '\033[1;31mcolored\033[0m\n'
    printf 'to stderr\n' >&2
    exit 0
  "
}

@test "transcript: a full verb produces log/<verb>/<ts>-<id>.log with content (#606)" {
  _run_transcript_harness build
  assert_success
  # output still reaches the caller (tee is transparent)
  assert_output --partial "plain stdout line"
  local _f
  _f="$(ls "${TMP_DIR}/log/build/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  run cat "${_f}"
  assert_output --partial "plain stdout line"
  assert_output --partial "to stderr"
}

@test "transcript: the file is ANSI-stripped while the terminal keeps colour (#606)" {
  _run_transcript_harness build
  # the caller saw the raw ANSI...
  assert_output --partial $'\033[1;31m'
  local _f
  _f="$(ls "${TMP_DIR}/log/build/"*.log | head -n1)"
  # ...but the file has the escape stripped.
  run grep -F $'\033[' "${_f}"
  assert_failure
  run grep -F "colored" "${_f}"
  assert_success
}

@test "transcript: closing line carries the exit code + duration (#606)" {
  _run_transcript_harness build
  local _f
  _f="$(ls "${TMP_DIR}/log/build/"*.log | head -n1)"
  run grep -F "transcript_complete exit_code=0" "${_f}"
  assert_success
  assert_output --partial "duration="
}

@test "transcript: a non-zero wrapper exit is recorded AND propagated (#691)" {
  # The whole point of the transcript is to record FAILING runs, yet the
  # shared harness always exits 0. Here the wrapper exits 7: the EXIT
  # handler must (a) write transcript_complete exit_code=7 to the file and
  # (b) `return "${_rc}"` so the real code reaches the caller (`just`),
  # not get swallowed/rewritten by finalize (wait/rm clobbering $?).
  run -7 bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'work then fail\n'
    exit 7
  "
  # (a) exit code propagated to the caller.
  assert_equal "${status}" 7
  assert_output --partial "work then fail"
  # (b) the recorded closing line carries the real non-zero code.
  local _f
  _f="$(ls "${TMP_DIR}/log/build/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  run grep -F "transcript_complete exit_code=7" "${_f}"
  assert_success
}

@test "_atexit_set_exit_code: a callback's rc wins WITHOUT skipping finalize (#956)" {
  # A callback whose rc must beat the command's own (a failing post-hook)
  # cannot get there by calling `exit` from inside the trap: that
  # terminates the shell in the middle of the atexit loop, before
  # _transcript_exit_handler ever reaches _transcript_finalize. The run
  # then leaves an unstripped .raw behind, with no transcript_complete
  # line and latest.log still naming the PREVIOUS run -- on precisely the
  # failing run the transcript exists to record (ADR-00000007). A callback
  # records the code instead; the handler finalizes, then exits with it.
  run -9 bash -c "
    export _WRAPPER_VERB=setup FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    _failing_hook() { printf 'hook ran\n'; _atexit_set_exit_code 9; }
    _atexit _failing_hook
    printf 'work then fail\n'
    exit 2
  "
  # (a) the callback's code is the process's code, not the command's 2.
  assert_equal "${status}" 9
  # (b) the transcript is complete: stripped file, no raw capture left.
  local _f
  _f="$(ls "${TMP_DIR}/log/setup/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  assert_equal "$(find "${TMP_DIR}/log/setup" -name '*.raw' | wc -l)" 0
  # (c) the closing line carries the code the caller actually saw...
  run grep -F "transcript_complete exit_code=9" "${_f}"
  assert_success
  # ...and the callback's own output is captured, not lost with the tee.
  run grep -F "hook ran" "${_f}"
  assert_success
  # (d) latest.log points at THIS run, not the one before it.
  assert [ -L "${TMP_DIR}/log/setup/latest.log" ]
  run cat "${TMP_DIR}/log/setup/latest.log"
  assert_output --partial "work then fail"
}

@test "transcript: latest.log symlink points at the run's file (#606)" {
  _run_transcript_harness build
  assert [ -L "${TMP_DIR}/log/build/latest.log" ]
  run cat "${TMP_DIR}/log/build/latest.log"
  assert_output --partial "plain stdout line"
}

@test "transcript: wrapper_transcript=false is a complete no-op (no file) (#606)" {
  mkdir -p "${TMP_DIR}"
  printf '[logging]\nwrapper_transcript = false\n' > "${TMP_DIR}/setup.toml"
  _run_transcript_harness build
  assert_success
  assert_output --partial "plain stdout line"
  assert [ ! -d "${TMP_DIR}/log/build" ]
}

# ── degrade-to-no-op failure branches ───────────────────────────────
#
# _transcript_begin has three failure-safe branches that must keep the
# wrapper running (return 0, WARN only) when the logging substrate is
# unavailable. A regression turning any into a hard failure would break
# every wrapper on a read-only checkout or a tee-less image, silently.

@test "_transcript_begin: mkdir-fail degrades to no-op + WARN, wrapper continues (#691)" {
  # Make log/ a regular FILE so `mkdir -p log/build` cannot succeed.
  printf '' > "${TMP_DIR}/log"
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}' LOG_FORMAT=text
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    rc=\$?
    printf 'wrapper still runs\n'
    exit \"\${rc}\"
  " 2>&1
  assert_success
  assert_output --partial "wrapper still runs"
  assert_output --partial "transcript_dir_create_failed"
  # No transcript directory was created (log/ is still the file).
  assert [ -f "${TMP_DIR}/log" ]
  assert [ ! -d "${TMP_DIR}/log/build" ]
}

@test "_transcript_begin: file-unwritable degrades to no-op + WARN (#691)" {
  # mkdir succeeds, but the raw capture path `: > <file>.raw` must fail.
  # chmod-based write denial is bypassed by root (the harness runs as
  # root), so instead PRE-CREATE the exact raw path as a DIRECTORY (the
  # same root-proof trick the entrypoint-logging spec uses): `: >` onto a
  # directory always fails. The raw path is deterministic once we pin both
  # the trace id (via TRACEPARENT) and the timestamp (via a `date` stub).
  local _bin="${TMP_DIR}/datestub"
  mkdir -p "${_bin}"
  local _real_date; _real_date="$(command -v date)"
  cat > "${_bin}/date" <<STUB
#!/usr/bin/env bash
# Fixed UTC filename timestamp; delegate every other date call to the real binary.
if [[ "\$*" == *"%Y%m%dT%H%M%SZ"* ]]; then
  printf '20260625T000000Z\n'
  exit 0
fi
exec "${_real_date}" "\$@"
STUB
  chmod +x "${_bin}/date"
  local _tid8="0123456789abcdef0123456789abcdef"
  local _raw="${TMP_DIR}/log/build/20260625T000000Z-${_tid8:0:8}.log.raw"
  mkdir -p "${_raw}"   # occupy the raw path with a directory -> `: >` fails
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}' LOG_FORMAT=text
    export TRACEPARENT='00-${_tid8}-aabbccddeeff0011-01'
    export PATH='${_bin}:'\"\${PATH}\"
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    rc=\$?
    printf 'wrapper still runs\n'
    exit \"\${rc}\"
  " 2>&1
  assert_success
  assert_output --partial "wrapper still runs"
  assert_output --partial "transcript_file_unwritable"
}

# bats test_tags=kcov-fragile
@test "_transcript_begin: tee-missing degrades to no-op + WARN (#691)" {
  # The tee-less PATH stub perturbs the kcov coverage wrapper (which itself
  # shells out through PATH), not the helper; the degrade path is covered by
  # the plain bats-unit run. Skip only under coverage.
  [ "${COVERAGE:-0}" = 1 ] && skip "tee-less PATH stub perturbs the kcov wrapper (#613)"
  # Build a stub PATH that has every external _transcript_begin reaches
  # BEFORE the tee check (mkdir, date) but NOT tee, so `command -v tee`
  # fails and the begin must warn-and-continue.
  local _bin="${TMP_DIR}/stubbin"
  mkdir -p "${_bin}"
  local _t
  for _t in bash mkdir date rm ls head od tr cat dirname basename grep; do
    ln -s "$(command -v "${_t}")" "${_bin}/${_t}" 2>/dev/null || true
  done
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}' LOG_FORMAT=text
    export PATH='${_bin}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    rc=\$?
    printf 'wrapper still runs\n'
    exit \"\${rc}\"
  " 2>&1
  assert_success
  assert_output --partial "wrapper still runs"
  assert_output --partial "transcript_tee_missing"
}

# ──interactive verbs (orchestration capture + detach) ────────

@test "transcript: an interactive verb without detach full-captures (the run -d path) (#608)" {
  _run_transcript_harness run
  assert_success
  assert_output --partial "plain stdout line"
  local _f
  _f="$(ls "${TMP_DIR}/log/run/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  run cat "${_f}"
  assert_output --partial "plain stdout line"
}

@test "transcript: _transcript_detach captures orchestration only, not the interactive session (#608)" {
  run bash -c "
    export _WRAPPER_VERB=exec FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'orchestration phase\n'
    _transcript_detach
    printf 'interactive session output\n'
    exit 0
  "
  assert_success
  # both lines still reach the caller's terminal
  assert_output --partial "orchestration phase"
  assert_output --partial "interactive session output"
  local _f
  _f="$(ls "${TMP_DIR}/log/exec/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  run cat "${_f}"
  assert_output --partial "orchestration phase"
  assert_output --partial "transcript_detached"
  refute_output --partial "interactive session output"
}

@test "transcript: _transcript_detach 之後 stderr 仍到使用者、結束碼不變 (#2751)" {
  run bash -c "
    (
      export _WRAPPER_VERB=exec FILE_PATH='${TMP_DIR}'
      source ${LOG_SH}; source ${TRANSCRIPT_SH}
      _transcript_begin
      printf 'orchestration phase\n'
      _transcript_detach
      printf 'ERRTOKEN\n' >&2
      sh -c 'printf CHILD_ERRTOKEN >&2'
      exit 7
    ) 2>'${TMP_DIR}/user_stderr'
  "
  assert_failure 7
  run cat "${TMP_DIR}/user_stderr"
  assert_output --partial "ERRTOKEN"
  assert_output --partial "CHILD_ERRTOKEN"
  local _f
  _f="$(ls "${TMP_DIR}/log/exec/"*.log 2>/dev/null | head -n1)"
  assert [ -n "${_f}" ]
  run cat "${_f}"
  assert_output --partial "transcript_detached"
  refute_output --partial "ERRTOKEN"
}

@test "transcript: _transcript_detach is a no-op when the transcript never began (#608)" {
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_detach
    printf 'ok\n'
  "
  assert_success
  assert_output --partial "ok"
}

# ── wiring guards ───────────────────────────────────────────────────

# Both wiring guards assert over `code_grep`, not the whole file. Every
# wrapper carries a header paragraph that names the helpers it sources --
# setup_tui.sh's runs to three lines of prose about `_transcript_begin` and
# `_transcript_detach` -- so a whole-file grep is satisfied by the
# explanation of the call rather than by the call. Deleting both real calls
# from setup_tui.sh left this guard green.

@test "wiring: the 5 full verbs call _transcript_begin (#606)" {
  for _w in build stop prune setup; do
    run code_grep -F '_transcript_begin' \
      "/source/dist/script/docker/wrapper/${_w}.sh"
    assert_success
  done
  run code_grep -F '_transcript_begin' /source/dist/script/base/upgrade.sh
  assert_success
}

@test "wiring: run/exec/setup_tui call both _transcript_begin and _transcript_detach (#608)" {
  for _w in run exec setup_tui; do
    run code_grep -F '_transcript_begin' \
      "/source/dist/script/docker/wrapper/${_w}.sh"
    assert_success
    run code_grep -F '_transcript_detach' \
      "/source/dist/script/docker/wrapper/${_w}.sh"
    assert_success
  done
}

_kill_transcript_run() {
  local _tp="${1:-}"
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}'
    if [[ -n '${_tp}' ]]; then export TRACEPARENT='${_tp}'; fi
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'output before the kill\n'
    printf '\033[1;31mcolored orphan\033[0m\n'
    _i=0
    while ! grep -qF 'colored orphan' \"\${_TRANSCRIPT_RAW}\" 2>/dev/null && (( _i < 100 )); do
      sleep 0.02
      _i=\$(( _i + 1 ))
    done
    kill -KILL \$\$
  "
  assert_failure
}

_count_build_files() {
  find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name "$1" | wc -l
}

_transcript_lnav_pattern() {
  grep '"pattern"' /source/dist/script/docker/lib/transcript.lnav-format.json \
    | sed -e 's/^[[:space:]]*"pattern": "//' -e 's/"$//' -e 's/\\\\/\\/g'
}

@test "transcript: 失去擁有者的 .log.raw 下次執行轉成去色 .log 並保留修改時間 (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  assert_equal "$(_count_build_files '*.log.raw')" 1
  local _raw _log _orig_mtime _pat
  _raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*.log.raw')"
  _log="${_raw%.raw}"
  touch -d '2 hours ago' "${_raw}"
  _orig_mtime="$(stat -c %Y "${_raw}")"
  _run_transcript_harness build "TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  assert_equal "$(_count_build_files '*.log.raw')" 0
  assert_equal "$(_count_build_files '*.log')" 2
  assert [ -f "${_log}" ]
  assert_equal "$(stat -c %Y "${_log}")" "${_orig_mtime}"
  run grep -F $'\033[' "${_log}"
  assert_failure
  run cat "${_log}"
  assert_output --partial "output before the kill"
  assert_output --partial "colored orphan"
  run cat "${TMP_DIR}/log/build/latest.log"
  assert_output --partial "plain stdout line"
  refute_output --partial "colored orphan"
  _pat="$(_transcript_lnav_pattern)"
  assert [ -n "${_pat}" ]
  run grep -Pq "${_pat}" <<< "$(head -n 1 "${_log}")"
  assert_success
  run grep -Pq "${_pat}" <<< "$(head -n 1 "${TMP_DIR}/log/build/latest.log")"
  assert_success
}

@test "transcript: 復原後的 .log 納入 wrapper_transcript_keep 與 wrapper_transcript_days 保留規則 (#2666)" {
  printf '[logging]\nwrapper_transcript_keep = 1\n' > "${TMP_DIR}/setup.toml"
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  touch -d '1 hour ago' "${TMP_DIR}/log/build/"*.log.raw
  _run_transcript_harness build "TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  assert_equal "$(_count_build_files '*.log.raw')" 0
  assert_equal "$(_count_build_files '*.log')" 1
  run cat "${TMP_DIR}/log/build/latest.log"
  assert_output --partial "plain stdout line"

  rm -rf "${TMP_DIR}/log"
  printf '[logging]\nwrapper_transcript_keep = 20\nwrapper_transcript_days = 14\n' > "${TMP_DIR}/setup.toml"
  _kill_transcript_run "00-33333333333333333333333333333333-aabbccddeeff0011-01"
  touch -d '30 days ago' "${TMP_DIR}/log/build/"*.log.raw
  _run_transcript_harness build "TRACEPARENT='00-44444444444444444444444444444444-aabbccddeeff0011-01'"
  assert_success
  assert_equal "$(_count_build_files '*.log.raw')" 0
  assert_equal "$(_count_build_files '*.log')" 1
  run cat "${TMP_DIR}/log/build/latest.log"
  assert_output --partial "plain stdout line"
}

@test "transcript: 執行中背景程序持鎖的 .log.raw 不受下次執行影響 (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  local _killed_raw _live_raw _bg_pid _i
  _killed_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  assert [ -f "${_killed_raw}" ]
  bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}'
    export TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'first half\n'
    : > '${TMP_DIR}/ready'
    _w=0
    while [[ ! -e '${TMP_DIR}/go' && -d '${TMP_DIR}' && _w -lt 400 ]]; do
      sleep 0.05
      _w=\$(( _w + 1 ))
    done
    printf 'second half\n'
    exit 0
  " > /dev/null 2>&1 3>&- &
  _bg_pid=$!
  for (( _i = 0; _i < 400; _i++ )); do
    [[ -e "${TMP_DIR}/ready" ]] && break
    sleep 0.05
  done
  assert [ -e "${TMP_DIR}/ready" ]
  _live_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  assert [ -f "${_live_raw}" ]
  run bash -c 'exec 9<"$1"; flock -n 9' _ "${_live_raw}"
  assert_failure
  touch -d '30 days ago' "${_live_raw}"
  _run_transcript_harness build "TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ -f "${_live_raw}" ]
  assert [ ! -e "${_live_raw%.raw}" ]
  assert [ ! -e "${_killed_raw}" ]
  assert [ -f "${_killed_raw%.raw}" ]
  : > "${TMP_DIR}/go"
  wait "${_bg_pid}"
  assert_equal "$(_count_build_files '*.log.raw')" 0
  assert [ -f "${_live_raw%.raw}" ]
  run cat "${_live_raw%.raw}"
  assert_output --partial "first half"
  assert_output --partial "second half"
  assert_output --partial "transcript_complete exit_code=0"
}

@test "transcript: 沒有擁有者記錄但逾期仍被背景程序持鎖的 .log.raw 鎖釋放後才刪除 (#2666)" {
  mkdir -p "${TMP_DIR}/log/build"
  printf 'no owner record\n' > "${TMP_DIR}/log/build/held.log.raw"
  touch -d '30 days ago' "${TMP_DIR}/log/build/held.log.raw"
  bash -c "
    exec 9<'${TMP_DIR}/log/build/held.log.raw'
    flock -n 9 || exit 1
    : > '${TMP_DIR}/lock_ready'
    _w=0
    while [[ ! -e '${TMP_DIR}/lock_go' && -d '${TMP_DIR}' && _w -lt 400 ]]; do
      sleep 0.05
      _w=\$(( _w + 1 ))
    done
  " > /dev/null 2>&1 3>&- &
  local _bg_pid=$! _i
  for (( _i = 0; _i < 400; _i++ )); do
    [[ -e "${TMP_DIR}/lock_ready" ]] && break
    sleep 0.05
  done
  assert [ -e "${TMP_DIR}/lock_ready" ]
  _run_transcript_harness build "TRACEPARENT='00-11111111111111111111111111111111-aabbccddeeff0011-01'"
  assert_success
  assert [ -f "${TMP_DIR}/log/build/held.log.raw" ]
  : > "${TMP_DIR}/lock_go"
  wait "${_bg_pid}"
  _run_transcript_harness build "TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${TMP_DIR}/log/build/held.log.raw" ]
  assert [ ! -e "${TMP_DIR}/log/build/held.log" ]
}

_make_no_flock_path() {
  local _dst="${TMP_DIR}/no_flock_bin" _dir _bin _name
  mkdir -p "${_dst}"
  local -a _dirs=()
  IFS=: read -r -a _dirs <<< "${PATH}"
  for _dir in "${_dirs[@]}"; do
    [[ -d "${_dir}" ]] || continue
    for _bin in "${_dir}"/*; do
      [[ -x "${_bin}" && ! -d "${_bin}" ]] || continue
      _name="$(basename -- "${_bin}")"
      [[ "${_name}" == "flock" ]] && continue
      [[ -e "${_dst}/${_name}" ]] || ln -s "${_bin}" "${_dst}/${_name}"
    done
  done
  printf '%s' "${_dst}"
}

@test "transcript: 沒有擁有者記錄的 .log.raw 超過 wrapper_transcript_days 才刪除且不轉成 .log (#2666)" {
  printf '[logging]\nwrapper_transcript_days = 3\n' > "${TMP_DIR}/setup.toml"
  mkdir -p "${TMP_DIR}/log/build"
  printf 'recent\n' > "${TMP_DIR}/log/build/recent.log.raw"
  touch -d '2 days ago' "${TMP_DIR}/log/build/recent.log.raw"
  printf 'expired\n' > "${TMP_DIR}/log/build/expired.log.raw"
  touch -d '5 days ago' "${TMP_DIR}/log/build/expired.log.raw"
  _run_transcript_harness build
  assert_success
  assert [ -f "${TMP_DIR}/log/build/recent.log.raw" ]
  assert [ ! -e "${TMP_DIR}/log/build/recent.log" ]
  assert [ ! -e "${TMP_DIR}/log/build/expired.log.raw" ]
  assert [ ! -e "${TMP_DIR}/log/build/expired.log" ]
}

@test "transcript: 沒有 flock 時一律保留 .log.raw 且 wrapper 照常完成 (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  printf 'old\n' > "${TMP_DIR}/log/build/old.log.raw"
  touch -d '30 days ago' "${TMP_DIR}/log/build/old.log.raw"
  local _no_flock
  _no_flock="$(_make_no_flock_path)"
  _run_transcript_harness build "PATH='${_no_flock}' TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  assert_equal "$(_count_build_files '*.log.raw')" 2
  run cat "${TMP_DIR}/log/build/latest.log"
  assert_output --partial "plain stdout line"
}

@test "transcript: 無 flock 時中斷留下的 .log.raw 沒有擁有者記錄，之後有 flock 時依逾期規則刪除 (#2666)" {
  local _no_flock _raw
  _no_flock="$(_make_no_flock_path)"
  run bash -c "
    export _WRAPPER_VERB=build FILE_PATH='${TMP_DIR}' PATH='${_no_flock}'
    export TRACEPARENT='00-55555555555555555555555555555555-aabbccddeeff0011-01'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _transcript_begin
    printf 'without flock\n'
    _i=0
    while ! grep -qF 'without flock' \"\${_TRANSCRIPT_RAW}\" 2>/dev/null && (( _i < 100 )); do
      sleep 0.02
      _i=\$(( _i + 1 ))
    done
    kill -KILL \$\$
  "
  assert_failure
  _raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-55555555.log.raw')"
  assert [ -f "${_raw}" ]
  _run_transcript_harness build "TRACEPARENT='00-66666666666666666666666666666666-aabbccddeeff0011-01'"
  assert_success
  assert [ -f "${_raw}" ]
  assert [ ! -e "${_raw%.raw}" ]
  touch -d '30 days ago' "${_raw}"
  _run_transcript_harness build "TRACEPARENT='00-77777777777777777777777777777777-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_raw}" ]
  assert [ ! -e "${_raw%.raw}" ]
}

_make_fail_sed_bin() {
  local _bin="$1" _target="$2" _real_sed
  _real_sed="$(command -v sed)"
  mkdir -p "${_bin}"
  cat > "${_bin}/sed" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  [[ "\${_a}" == '${_target}' ]] || continue
  printf 'partial'
  exit 1
done
exec '${_real_sed}' "\$@"
STUB
  chmod +x "${_bin}/sed"
}

@test "transcript: 同名 .log 屬於另一次執行時復原不覆蓋原檔 (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  local _raw _log _rec
  _raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _log="${_raw%.raw}"
  printf '2026-06-01T00:00:00.000000Z [build] INFO : transcript_started verb=build trace_id=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nanother run content\n' > "${_log}"
  cp "${_log}" "${TMP_DIR}/orig.log"
  _run_transcript_harness build "TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  run cmp "${_log}" "${TMP_DIR}/orig.log"
  assert_success
  assert_equal "$(_count_build_files '*.log.raw')" 0
  _rec="$(grep -rlF 'colored orphan' "${TMP_DIR}/log/build/"*.log | grep -vF '/latest.log' || true)"
  assert [ -n "${_rec}" ]
  assert [ "${_rec}" != "${_log}" ]
  assert [ -f "${_rec}" ]
}

@test "transcript: 轉換或改名失敗時保留 .log.raw 且不留下殘缺 .log (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  _kill_transcript_run "00-22222222222222222222222222222222-aabbccddeeff0011-01"
  local _bad_raw _ok_raw _bad_log
  _bad_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  touch -d '30 days ago' "${_bad_raw}"
  _make_fail_sed_bin "${TMP_DIR}/sedbin" "${_bad_raw}"
  _run_transcript_harness build "PATH='${TMP_DIR}/sedbin:'\"\${PATH}\" TRACEPARENT='00-66666666666666666666666666666666-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
  assert [ -f "${_bad_raw}" ]
  assert [ ! -e "${_bad_raw%.raw}" ]
  run cat "${_bad_raw}"
  assert_output --partial "colored orphan"

  rm -rf "${TMP_DIR}/log"
  _kill_transcript_run "00-33333333333333333333333333333333-aabbccddeeff0011-01"
  _kill_transcript_run "00-44444444444444444444444444444444-aabbccddeeff0011-01"
  _bad_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-33333333.log.raw')"
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-44444444.log.raw')"
  _bad_log="${_bad_raw%.raw}"
  local _mvbin="${TMP_DIR}/mvbin" _real_mv
  _real_mv="$(command -v mv)"
  mkdir -p "${_mvbin}"
  cat > "${_mvbin}/mv" <<STUB
#!/usr/bin/env bash
case "\$*" in *'${_bad_log}'*) exit 1 ;; esac
exec '${_real_mv}' "\$@"
STUB
  chmod +x "${_mvbin}/mv"
  _run_transcript_harness build "PATH='${_mvbin}:'\"\${PATH}\" TRACEPARENT='00-55555555555555555555555555555555-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
  assert [ -f "${_bad_raw}" ]
  assert [ ! -e "${_bad_log}" ]
  run cat "${_bad_raw}"
  assert_output --partial "colored orphan"
}

_make_race_flock_bin() {
  local _bin="$1" _target="$2" _action="$3" _real_flock
  _real_flock="$(command -v flock)"
  mkdir -p "${_bin}"
  cat > "${_bin}/flock" <<STUB
#!/usr/bin/env bash
if [[ ! -e '${_bin}/fired' ]]; then
  for _a in "\$@"; do
    if [[ "\${_a}" =~ ^[0-9]+$ && "/proc/self/fd/\${_a}" -ef '${_target}' ]]; then
      : > '${_bin}/fired'
      ${_action}
      break
    fi
  done
fi
exec '${_real_flock}' "\$@"
STUB
  chmod +x "${_bin}/flock"
}

@test "transcript: 取得鎖後路徑已換成不同檔案或清空時不動它 (#2666)" {
  local _swap_raw _ok_raw
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  _kill_transcript_run "00-22222222222222222222222222222222-aabbccddeeff0011-01"
  _swap_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  _make_race_flock_bin "${TMP_DIR}/race1" "${_swap_raw}" \
    "cp -- '${_swap_raw}' '${_swap_raw}.new' && printf 'replacement\n' >> '${_swap_raw}.new' && mv -f -- '${_swap_raw}.new' '${_swap_raw}'"
  _run_transcript_harness build "PATH='${TMP_DIR}/race1:'\"\${PATH}\" TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
  assert [ -f "${_swap_raw}" ]
  assert [ ! -e "${_swap_raw%.raw}" ]
  run cat "${_swap_raw}"
  assert_output --partial "replacement"

  rm -rf "${TMP_DIR}/log"
  _kill_transcript_run "00-44444444444444444444444444444444-aabbccddeeff0011-01"
  _kill_transcript_run "00-55555555555555555555555555555555-aabbccddeeff0011-01"
  _swap_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-44444444.log.raw')"
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-55555555.log.raw')"
  _make_race_flock_bin "${TMP_DIR}/race2" "${_swap_raw}" ": > '${_swap_raw}'"
  _run_transcript_harness build "PATH='${TMP_DIR}/race2:'\"\${PATH}\" TRACEPARENT='00-66666666666666666666666666666666-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
  assert [ -f "${_swap_raw}" ]
  assert [ ! -e "${_swap_raw%.raw}" ]
}

@test "transcript: 符號連結的 .log.raw 一律不處理 (#2666)" {
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  mv "${TMP_DIR}/log/build/"*-11111111.log.raw "${TMP_DIR}/outside_owned.raw"
  printf 'no owner\n' > "${TMP_DIR}/outside_old.raw"
  touch -d '30 days ago' "${TMP_DIR}/outside_old.raw"
  _kill_transcript_run "00-22222222222222222222222222222222-aabbccddeeff0011-01"
  local _ok_raw
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  ln -s "${TMP_DIR}/outside_owned.raw" "${TMP_DIR}/log/build/a.log.raw"
  ln -s "${TMP_DIR}/outside_old.raw" "${TMP_DIR}/log/build/b.log.raw"
  touch -h -d '30 days ago' "${TMP_DIR}/log/build/b.log.raw"
  _run_transcript_harness build "TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ -L "${TMP_DIR}/log/build/a.log.raw" ]
  assert [ -L "${TMP_DIR}/log/build/b.log.raw" ]
  assert [ -f "${TMP_DIR}/outside_owned.raw" ]
  assert [ -f "${TMP_DIR}/outside_old.raw" ]
  assert [ ! -e "${TMP_DIR}/log/build/a.log" ]
  assert [ ! -e "${TMP_DIR}/log/build/b.log" ]
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
}

@test "transcript: 持鎖期間與 _transcript_detach 釋放鎖後 stderr 照常輸出、鎖已關閉且結束碼不變 (#2666)" {
  local _rc=0
  bash -c "
    export _WRAPPER_VERB=exec FILE_PATH='${TMP_DIR}'
    source ${LOG_SH}; source ${TRANSCRIPT_SH}
    _cleanup() { printf 'cleanup err\n' >&2; }
    _atexit _cleanup
    _transcript_begin
    _raw=\"\$(find '${TMP_DIR}/log/exec' -maxdepth 1 -type f -name '*.log.raw')\"
    if ( exec 9<\"\${_raw}\"; flock -n 9 ); then printf 'LOCK_NOT_HELD\n'; fi
    printf 'during stdout\n'
    printf 'during stderr\n' >&2
    bash -c 'printf \"child during err\n\" >&2'
    _transcript_detach
    for _fd in /proc/\$\$/fd/*; do
      _tgt=\"\$(readlink \"\${_fd}\" 2>/dev/null || true)\"
      case \"\${_tgt}\" in *.log.raw|*.log.raw\ *) printf 'LEAKED_FD:%s\n' \"\${_tgt}\" ;; esac
    done
    printf 'after stdout\n'
    printf 'after stderr\n' >&2
    bash -c 'printf \"child after err\n\" >&2'
    exit 7
  " > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  run cat "${TMP_DIR}/out"
  assert_output "during stdout
after stdout"
  run cat "${TMP_DIR}/err"
  assert_output "during stderr
child during err
after stderr
child after err
cleanup err"
  run cat "${TMP_DIR}/log/exec/latest.log"
  assert_output --partial "during stdout"
  assert_output --partial "during stderr"
  assert_output --partial "child during err"
  assert_output --partial "transcript_detached"
  refute_output --partial "after stdout"
  refute_output --partial "after stderr"
  refute_output --partial "child after err"
  refute_output --partial "cleanup err"
  assert_equal "$(find "${TMP_DIR}/log/exec" -maxdepth 1 -type f -name '*.log.raw' | wc -l)" 0
}

_write_legacy_raw() {
  printf '%s\n' \
    '2026-06-18T10:11:12.123456Z [build] INFO : transcript_started verb=build trace_id=deadbeefdeadbeefdeadbeefdeadbeef' \
    '2026-06-18T10:11:12.123789Z [build] DEBUG: transcript_trace_generated' \
    'legacy output' > "$1"
}

@test "transcript: 舊版標頭的 .log.raw 不算有擁有者記錄，未逾期保留、逾期刪除且不轉成 .log (#2666)" {
  local _dir="${TMP_DIR}/log/build"
  local _recent="${_dir}/20260618T101112Z-deadbeef.log.raw"
  local _expired="${_dir}/20260518T101112Z-deadbeef.log.raw"
  mkdir -p "${_dir}"
  _write_legacy_raw "${_recent}"
  _write_legacy_raw "${_expired}"
  cp "${_recent}" "${TMP_DIR}/legacy.orig"
  touch -d '2 days ago' "${_recent}"
  touch -d '30 days ago' "${_expired}"
  _run_transcript_harness build
  assert_success
  run cmp "${_recent}" "${TMP_DIR}/legacy.orig"
  assert_success
  assert [ ! -e "${_recent%.raw}" ]
  assert [ ! -e "${_expired%.raw}" ]
  assert [ ! -e "${_expired}" ]
}

_write_strict_wrapper() {
  local _file="$1" _verb="$2" _body="$3"
  cat > "${_file}" <<WRAPPER
#!/usr/bin/env bash
set -euo pipefail
export _WRAPPER_VERB='${_verb}' FILE_PATH='${TMP_DIR}'
source '${LOG_SH}'
source '${TRANSCRIPT_SH}'
_transcript_begin
${_body}
WRAPPER
}

_kill_strict_run() {
  local _verb="$1" _id="$2"
  _write_strict_wrapper "${TMP_DIR}/killed.sh" "${_verb}" "
printf 'orphan output\n'
for (( _i = 0; _i < 100; _i++ )); do
  if grep -qF 'orphan output' \"\${_TRANSCRIPT_RAW}\"; then break; fi
  sleep 0.02
done
kill -KILL \$\$"
  run env TRACEPARENT="00-${_id}${_id}${_id}${_id}-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/killed.sh"
  assert_failure 137
}

@test "transcript: set -euo pipefail 的 wrapper 收尾時轉換孤兒、略過持鎖與未逾期檔案，結束碼不變 (#2666)" {
  local _dir="${TMP_DIR}/log/build" _orphan _bg_pid _i
  _kill_strict_run build 11111111
  _orphan="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  assert [ -f "${_orphan}" ]
  _write_legacy_raw "${_dir}/0-held.log.raw"
  _write_legacy_raw "${_dir}/0-recent.log.raw"
  touch -d '30 days ago' "${_dir}/0-held.log.raw"
  bash -c '
    exec 9<"$1"
    flock -n 9 || exit 1
    : > "$2/held_ready"
    for (( _w = 0; _w < 400; _w++ )); do
      [[ ! -e "$2/held_go" && -d "$2" ]] || break
      sleep 0.05
    done
  ' _ "${_dir}/0-held.log.raw" "${TMP_DIR}" > /dev/null 2>&1 3>&- &
  _bg_pid=$!
  for (( _i = 0; _i < 400; _i++ )); do
    [[ -e "${TMP_DIR}/held_ready" ]] && break
    sleep 0.05
  done
  assert [ -e "${TMP_DIR}/held_ready" ]
  _write_strict_wrapper "${TMP_DIR}/next.sh" build "
printf 'next run\n'
exit 7"
  run env TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/next.sh"
  : > "${TMP_DIR}/held_go"
  wait "${_bg_pid}"
  assert_failure 7
  assert_output "next run"
  assert [ -f "${_dir}/0-held.log.raw" ]
  assert [ -f "${_dir}/0-recent.log.raw" ]
  run cat "${_dir}/latest.log"
  assert_output --partial "next run"
  assert_output --partial "transcript_complete exit_code=7"
  assert [ ! -e "${_orphan}" ]
  run cat "${_orphan%.raw}"
  assert_success
  assert_output --partial "orphan output"
}

@test "transcript: _transcript_detach 處理孤兒 .log.raw 之後 stderr 仍到使用者、結束碼不變 (#2666)" {
  local _dir="${TMP_DIR}/log/exec" _orphan _other _rc=0
  _kill_strict_run exec 11111111
  _kill_strict_run build 33333333
  _orphan="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _other="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-33333333.log.raw')"
  assert [ -f "${_orphan}" ]
  assert [ -f "${_other}" ]
  _write_legacy_raw "${_dir}/0-recent.log.raw"
  _write_strict_wrapper "${TMP_DIR}/detach.sh" exec "
_transcript_detach
printf 'after stdout\n'
printf 'after stderr\n' >&2
bash -c 'printf \"child after err\n\" >&2'
exit 7"
  bash "${TMP_DIR}/detach.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  run cat "${TMP_DIR}/out"
  assert_output "after stdout"
  run cat "${TMP_DIR}/err"
  assert_output "after stderr
child after err"
  assert [ -f "${_dir}/0-recent.log.raw" ]
  assert [ -f "${_other}" ]
  assert [ ! -e "${_orphan}" ]
  run cat "${_orphan%.raw}"
  assert_success
  assert_output --partial "orphan output"
}

@test "transcript: 真實 setup apply 被 SIGKILL 後，下一次 setup apply 把 .log.raw 轉成 .log (#2666)" {
  local _repo="${TMP_DIR}/repo" _raw
  local _setup=/source/dist/script/docker/wrapper/setup.sh
  local MOCK_DIR="${TMP_DIR}/mock"
  mkdir -p "${MOCK_DIR}" "${_repo}/script/hooks/pre"
  export PATH="${MOCK_DIR}:${PATH}"
  mock_config_gen_docker
  cp /source/dist/setup.toml "${_repo}/setup.toml"
  printf 'FROM ubuntu AS devel\n' > "${_repo}/Dockerfile"
  printf '#!/usr/bin/env bash\nkill -KILL "${PPID}"\n' > "${_repo}/script/hooks/pre/setup.sh"
  chmod +x "${_repo}/script/hooks/pre/setup.sh"
  cd "${_repo}"
  run env -u FILE_PATH WRAPPER_TRANSCRIPT=true SETUP_LANG=en \
    TRACEPARENT="00-11111111111111111111111111111111-aabbccddeeff0011-01" \
    bash "${_setup}" apply --base-path "${_repo}"
  assert_failure 137
  _raw="$(find "${_repo}/log/setup" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  assert [ -f "${_raw}" ]
  rm "${_repo}/script/hooks/pre/setup.sh"
  run env -u FILE_PATH WRAPPER_TRANSCRIPT=true SETUP_LANG=en \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${_setup}" apply --base-path "${_repo}"
  assert_success
  run cat "${_repo}/log/setup/latest.log"
  assert_output --partial "transcript_complete exit_code=0"
  assert [ ! -e "${_raw}" ]
  run cat "${_raw%.raw}"
  assert_success
  assert_output --partial "transcript_started verb=setup"
}

@test "transcript: umask 022 下正常與復原的 .log 均沿用原始檔 0644 權限 (#2666)" {
  umask 022
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  local _orphan_raw _orphan_log _normal_log
  _orphan_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  assert [ -f "${_orphan_raw}" ]
  assert_equal "$(stat -c '%a' "${_orphan_raw}")" "644"
  _orphan_log="${_orphan_raw%.raw}"
  _run_transcript_harness build "TRACEPARENT='00-22222222222222222222222222222222-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_orphan_raw}" ]
  assert [ -f "${_orphan_log}" ]
  assert_equal "$(stat -c '%a' "${_orphan_log}")" "644"
  _normal_log="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_normal_log}" ]
  assert_equal "$(stat -c '%a' "${_normal_log}")" "644"
}

@test "transcript: 權限同步失敗時保留 .log.raw 且不留下殘缺 .log (#2666)" {
  umask 022
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  _kill_transcript_run "00-22222222222222222222222222222222-aabbccddeeff0011-01"
  local _bad_raw _ok_raw _bad_log _chmodbin="${TMP_DIR}/chmodbin" _real_chmod
  _bad_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _ok_raw="$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  _bad_log="${_bad_raw%.raw}"
  _real_chmod="$(command -v chmod)"
  mkdir -p "${_chmodbin}"
  cat > "${_chmodbin}/chmod" <<STUB
#!/usr/bin/env bash
case "\$*" in *'${_bad_log}'*|*'${_bad_raw}'*) exit 1 ;; esac
exec '${_real_chmod}' "\$@"
STUB
  chmod +x "${_chmodbin}/chmod"
  _run_transcript_harness build "PATH='${_chmodbin}:'\"\${PATH}\" TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_ok_raw}" ]
  assert [ -f "${_ok_raw%.raw}" ]
  assert [ -f "${_bad_raw}" ]
  assert [ ! -e "${_bad_log}" ]
  assert_equal "$(find "${TMP_DIR}/log/build" -maxdepth 1 -type f ! -name '*.log' ! -name '*.log.raw' | wc -l)" 0
  run cat "${_bad_raw}"
  assert_output --partial "colored orphan"
}

_make_pause_sed_bin() {
  local _bin="$1" _pattern="$2" _ready="$3" _go="$4" _real_sed
  _real_sed="$(command -v sed)"
  mkdir -p "${_bin}"
  cat > "${_bin}/sed" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  [[ "\${_a}" == *'${_pattern}' ]] || continue
  : > '${_ready}'
  _w=0
  while [[ ! -e '${_go}' && -d '${TMP_DIR}' && _w -lt 400 ]]; do
    sleep 0.05
    _w=\$(( _w + 1 ))
  done
  [[ -d '${TMP_DIR}' ]] || exit 0
  break
done
exec '${_real_sed}' "\$@"
STUB
  chmod +x "${_bin}/sed"
}

_make_kill_sed_bin() {
  local _bin="$1" _pattern="$2" _real_sed
  _real_sed="$(command -v sed)"
  mkdir -p "${_bin}"
  cat > "${_bin}/sed" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  [[ "\${_a}" == *'${_pattern}' ]] || continue
  printf 'partial'
  exec 1>&-
  for _fd in /proc/\$\$/fd/*; do
    _n="\${_fd##*/}"
    (( _n > 2 )) && { exec {_n}>&-; } 2>/dev/null || true
  done
  if [[ -n "\${_KILL_WRAPPER_PID:-}" ]]; then
    if [[ "\${PPID}" != "\${_KILL_WRAPPER_PID}" ]]; then
      kill -KILL "\${PPID}" 2>/dev/null || true
    fi
    kill -KILL "\${_KILL_WRAPPER_PID}" 2>/dev/null || true
  fi
  exit 137
done
exec '${_real_sed}' "\$@"
STUB
  chmod +x "${_bin}/sed"
}

_wait_marker() {
  local _path="$1" _i
  for (( _i = 0; _i < 400; _i++ )); do
    [[ -e "${_path}" ]] && return 0
    sleep 0.05
  done
  return 1
}

@test "transcript: 轉換途中被 SIGKILL 後下次收尾復原內容、清除殘留暫存檔且不碰使用中的檔案 (#2666)" {
  local _dir="${TMP_DIR}/log/build" _bg_pid _bg_rc=0
  local _live_raw _live_tmp _killed_raw _stale_tmp
  _make_pause_sed_bin "${TMP_DIR}/pausesed" "-22222222.log.raw" "${TMP_DIR}/conv_ready" "${TMP_DIR}/conv_go"
  _make_kill_sed_bin "${TMP_DIR}/killsed" "-11111111.log.raw"
  _write_strict_wrapper "${TMP_DIR}/inflight.sh" build "printf 'in-flight conversion\n'"
  PATH="${TMP_DIR}/pausesed:${PATH}" TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/inflight.sh" > /dev/null 2>&1 3>&- &
  _bg_pid=$!
  _wait_marker "${TMP_DIR}/conv_ready"
  _live_raw="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  _live_tmp="$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' ! -name '*.log.raw')"
  assert [ -f "${_live_raw}" ]
  assert [ -f "${_live_tmp}" ]
  _write_strict_wrapper "${TMP_DIR}/victim.sh" build "export _KILL_WRAPPER_PID=\$\$
printf '\033[1;31mmid-publish orphan\033[0m\n'"
  run env PATH="${TMP_DIR}/killsed:${PATH}" TRACEPARENT="00-11111111111111111111111111111111-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/victim.sh"
  assert_failure 137
  _killed_raw="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _stale_tmp="$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' ! -name '*.log.raw' ! -path "${_live_tmp}")"
  assert [ -f "${_killed_raw}" ]
  assert [ -f "${_stale_tmp}" ]
  assert [ ! -e "${_killed_raw%.raw}" ]
  assert [ -f "${_live_tmp}" ]
  _run_transcript_harness build "TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_killed_raw}" ]
  assert [ -f "${_killed_raw%.raw}" ]
  assert [ ! -e "${_stale_tmp}" ]
  run grep -F $'\033[' "${_killed_raw%.raw}"
  assert_failure
  run cat "${_killed_raw%.raw}"
  assert_output --partial "mid-publish orphan"
  assert [ -f "${_live_raw}" ]
  assert [ ! -e "${_live_raw%.raw}" ]
  assert [ -f "${_live_tmp}" ]
  : > "${TMP_DIR}/conv_go"
  wait "${_bg_pid}" || _bg_rc=$?
  assert_equal "${_bg_rc}" 0
  assert [ ! -e "${_live_raw}" ]
  assert [ -f "${_live_raw%.raw}" ]
  assert [ ! -e "${_live_tmp}" ]
  run cat "${_live_raw%.raw}"
  assert_output --partial "in-flight conversion"
  assert_output --partial "transcript_complete exit_code=0"
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

@test "transcript: 復原的 .log 沿用原始檔 0640 與 0600 權限，不受收尾時 umask 影響 (#2666)" {
  local _dir="${TMP_DIR}/log/build" _group_raw _private_raw
  umask 027
  _kill_transcript_run "00-11111111111111111111111111111111-aabbccddeeff0011-01"
  umask 077
  _kill_transcript_run "00-22222222222222222222222222222222-aabbccddeeff0011-01"
  _group_raw="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log.raw')"
  _private_raw="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  assert_equal "$(stat -c '%a' "${_group_raw}")" "640"
  assert_equal "$(stat -c '%a' "${_private_raw}")" "600"
  umask 022
  _run_transcript_harness build "TRACEPARENT='00-33333333333333333333333333333333-aabbccddeeff0011-01'"
  assert_success
  assert [ ! -e "${_group_raw}" ]
  assert [ ! -e "${_private_raw}" ]
  assert_equal "$(stat -c '%a' "${_private_raw%.raw}")" "600"
  assert_equal "$(stat -c '%a' "${_group_raw%.raw}")" "640"
}

_make_fail_cmd_bin() {
  local _bin="$1" _cmd="$2" _pattern="$3" _body="$4" _real
  _real="$(command -v "${_cmd}")"
  mkdir -p "${_bin}"
  cat > "${_bin}/${_cmd}" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  [[ "\${_a}" == *'${_pattern}'* ]] || continue
  : > '${_bin}/fired'
  ${_body}
  exit 1
done
exec '${_real}' "\$@"
STUB
  chmod +x "${_bin}/${_cmd}"
}

@test "transcript: 目前這次執行 sed 轉換失敗時直接改名成 .log 並更新 latest.log，結束碼與 stderr 不變 (#2666)" {
  local _dir="${TMP_DIR}/log/build" _prev_log _cur_log _rc=0
  _run_transcript_harness build "TRACEPARENT='00-11111111111111111111111111111111-aabbccddeeff0011-01'"
  assert_success
  _prev_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log')"
  assert [ -f "${_prev_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  _make_fail_cmd_bin "${TMP_DIR}/sedbin" sed "-22222222.log.raw" "printf 'partial'"
  _write_strict_wrapper "${TMP_DIR}/cur_sed.sh" build "
printf 'current run stdout\n'
printf 'current run stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/sedbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/cur_sed.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/sedbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "current run stdout"
  run cat "${TMP_DIR}/err"
  assert_output "current run stderr"
  _cur_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_cur_log}" ]
  run cat "${_cur_log}"
  assert_output --partial "current run stdout"
  assert_output --partial "current run stderr"
  assert_output --partial "transcript_complete exit_code=7"
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_cur_log}" ]
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

@test "transcript: 目前這次執行 chmod 失敗時直接改名成 .log 並更新 latest.log，結束碼與 stderr 不變 (#2666)" {
  local _dir="${TMP_DIR}/log/build" _prev_log _cur_log _rc=0
  umask 022
  _run_transcript_harness build "TRACEPARENT='00-11111111111111111111111111111111-aabbccddeeff0011-01'"
  assert_success
  _prev_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log')"
  assert [ -f "${_prev_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  _make_fail_cmd_bin "${TMP_DIR}/chmodbin" chmod "-22222222.log" ":"
  _write_strict_wrapper "${TMP_DIR}/cur_chmod.sh" build "
printf 'chmod fail stdout\n'
printf 'chmod fail stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/chmodbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/cur_chmod.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/chmodbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "chmod fail stdout"
  run cat "${TMP_DIR}/err"
  assert_output "chmod fail stderr"
  _cur_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_cur_log}" ]
  assert_equal "$(stat -c '%a' "${_cur_log}")" "644"
  run cat "${_cur_log}"
  assert_output --partial "chmod fail stdout"
  assert_output --partial "chmod fail stderr"
  assert_output --partial "transcript_complete exit_code=7"
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_cur_log}" ]
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

@test "transcript: 目前這次執行轉換失敗但同名 .log 已存在時不覆蓋原檔並保留 .log.raw (#2666)" {
  local _dir="${TMP_DIR}/log/build" _prev_log _cur_raw _rc=0
  _run_transcript_harness build "TRACEPARENT='00-11111111111111111111111111111111-aabbccddeeff0011-01'"
  assert_success
  _prev_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log')"
  assert [ -f "${_prev_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  _make_fail_cmd_bin "${TMP_DIR}/sedbin" sed "-22222222.log.raw" "printf 'partial'"
  _write_strict_wrapper "${TMP_DIR}/cur_collide.sh" build "
_raw=\"\$(find '${_dir}' -maxdepth 1 -type f -name '*-22222222.log.raw')\"
printf 'existing other run log\n' > \"\${_raw%.raw}\"
cp -- \"\${_raw%.raw}\" '${TMP_DIR}/existing.orig'
printf 'current run stdout\n'
printf 'current run stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/sedbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/cur_collide.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/sedbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "current run stdout"
  run cat "${TMP_DIR}/err"
  assert_output "current run stderr"
  _cur_raw="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log.raw')"
  assert [ -f "${_cur_raw}" ]
  run cat "${_cur_raw}"
  assert_output --partial "current run stdout"
  assert_output --partial "current run stderr"
  assert_output --partial "transcript_complete exit_code=7"
  run cmp "${_cur_raw%.raw}" "${TMP_DIR}/existing.orig"
  assert_success
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' ! -name '*.log.raw' | wc -l)" 0
}

_assert_current_step_fail_falls_back() {
  local _cmd="$1" _pattern="$2"
  local _dir="${TMP_DIR}/log/build" _prev_log _cur_log _rc=0
  _run_transcript_harness build "TRACEPARENT='00-11111111111111111111111111111111-aabbccddeeff0011-01'"
  assert_success
  _prev_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log')"
  assert [ -f "${_prev_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  _make_fail_cmd_bin "${TMP_DIR}/failbin" "${_cmd}" "${_pattern}" ":"
  _write_strict_wrapper "${TMP_DIR}/cur_step.sh" build "
printf 'current run stdout\n'
printf 'current run stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/failbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/cur_step.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/failbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "current run stdout"
  run cat "${TMP_DIR}/err"
  assert_output "current run stderr"
  _cur_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_cur_log}" ]
  run cat "${_cur_log}"
  assert_output --partial "current run stdout"
  assert_output --partial "current run stderr"
  assert_output --partial "transcript_complete exit_code=7"
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_cur_log}" ]
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

@test "transcript: 目前這次執行 mktemp 失敗時直接改名成 .log 並更新 latest.log，結束碼與 stderr 不變 (#2666)" {
  _assert_current_step_fail_falls_back mktemp "-22222222.log"
}

@test "transcript: 目前這次執行 touch 失敗時直接改名成 .log 並更新 latest.log，結束碼與 stderr 不變 (#2666)" {
  _assert_current_step_fail_falls_back touch "-22222222.log"
}

@test "transcript: 目前這次執行暫存檔 mv 失敗時直接改名成 .log 並更新 latest.log，結束碼與 stderr 不變 (#2666)" {
  _assert_current_step_fail_falls_back mv "-22222222.log.tmp."
}

@test "transcript: _transcript_detach 時本次轉換失敗也直接改名成 .log 並更新 latest.log，之後 stderr 與結束碼不變 (#2666)" {
  local _dir="${TMP_DIR}/log/exec" _prev_log _cur_log _rc=0
  _write_strict_wrapper "${TMP_DIR}/prev_exec.sh" exec "_transcript_detach"
  run env TRACEPARENT="00-11111111111111111111111111111111-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/prev_exec.sh"
  assert_success
  _prev_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-11111111.log')"
  assert [ -f "${_prev_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_prev_log}" ]
  _make_fail_cmd_bin "${TMP_DIR}/sedbin" sed "-22222222.log.raw" "printf 'partial'"
  _write_strict_wrapper "${TMP_DIR}/cur_exec.sh" exec "
printf 'before stdout\n'
printf 'before stderr\n' >&2
_transcript_detach
printf 'session stdout\n'
printf 'session stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/sedbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/cur_exec.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/sedbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "before stdout
session stdout"
  run cat "${TMP_DIR}/err"
  assert_output "before stderr
session stderr"
  _cur_log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_cur_log}" ]
  run cat "${_cur_log}"
  assert_output --partial "before stdout"
  assert_output --partial "before stderr"
  assert_output --partial "transcript_detached"
  refute_output --partial "session stdout"
  refute_output --partial "session stderr"
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_cur_log}" ]
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

_assert_flock_failure_records() {
  local _dir="${TMP_DIR}/log/build" _log _rc=0
  printf '#!/usr/bin/env bash\ntouch "%s/fired"\nexit %s\n' "${TMP_DIR}" "$1" > "${TMP_DIR}/flock"
  chmod +x "${TMP_DIR}/flock"
  _write_strict_wrapper "${TMP_DIR}/wrapper.sh" build "
printf 'wrapper stdout\n'
printf 'wrapper stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}:${PATH}" TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/wrapper.sh" > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -f "${TMP_DIR}/fired" ]
  _log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_log}" ]
  assert [ -L "${_dir}/latest.log" ]
  assert [ "${_dir}/latest.log" -ef "${_log}" ]
  assert_equal "$(_count_build_files '*.log.raw')" 0
  run head -n 1 "${_log}"
  assert_output --partial "transcript_started"
  refute_output --partial "owner_pid"
  run cat "${_log}"
  assert_output --partial "wrapper stdout"
  assert_output --partial "wrapper stderr"
  assert_output --partial "transcript_complete exit_code=7"
  run cat "${TMP_DIR}/err"
  assert_output "wrapper stderr"
}

@test "transcript: flock 回傳 71 仍記錄本次輸出且不寫 owner_pid (#2666)" {
  _assert_flock_failure_records 71
}

@test "transcript: flock 回傳 1 仍記錄本次輸出且不寫 owner_pid (#2666)" {
  _assert_flock_failure_records 1
}

@test "transcript: 未逾期的舊版 .log.raw 與同前綴八碼檔案都原樣保留 (#2666)" {
  local _dir="${TMP_DIR}/log/build"
  local _raw="${_dir}/20260618T101112Z-deadbeef.log.raw"
  local _neighbor="${_raw%.raw}.tmp.Ab12Cd34"
  mkdir -p "${_dir}"
  _write_legacy_raw "${_raw}"
  printf 'unrelated data\n' > "${_neighbor}"
  cp "${_raw}" "${TMP_DIR}/legacy.orig"
  cp "${_neighbor}" "${TMP_DIR}/neighbor.orig"
  _run_transcript_harness build
  assert_success
  assert [ -f "${_dir}/latest.log" ]
  assert cmp "${TMP_DIR}/legacy.orig" "${_raw}"
  assert cmp "${TMP_DIR}/neighbor.orig" "${_neighbor}"
}

@test "transcript: flock 失敗時關閉鎖的 fd，_transcript_detach 前後 stderr 與結束碼不變 (#2666)" {
  local _dir="${TMP_DIR}/log/exec" _log _rc=0
  mkdir -p "${TMP_DIR}/lockbin"
  cat > "${TMP_DIR}/lockbin/flock" <<STUB
#!/usr/bin/env bash
: > '${TMP_DIR}/lockbin/fired'
printf 'flock: No locks available\n' >&2
exit 71
STUB
  chmod +x "${TMP_DIR}/lockbin/flock"
  _write_strict_wrapper "${TMP_DIR}/nolock_exec.sh" exec "
for _fd in /proc/\$\$/fd/*; do
  case \"\$(readlink \"\${_fd}\" || true)\" in *.log.raw*) printf 'OPEN_LOCK_FD\n' ;; esac
done
printf 'before stdout\n'
printf 'before stderr\n' >&2
_transcript_detach
printf 'session stdout\n'
printf 'session stderr\n' >&2
exit 7"
  PATH="${TMP_DIR}/lockbin:${PATH}" \
    TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/nolock_exec.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${TMP_DIR}/lockbin/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "before stdout
session stdout"
  run cat "${TMP_DIR}/err"
  assert_output "before stderr
session stderr"
  _log="$(find "${_dir}" -maxdepth 1 -type f -name '*-22222222.log')"
  assert [ -f "${_log}" ]
  assert [ "${_dir}/latest.log" -ef "${_log}" ]
  run cat "${_log}"
  assert_output --partial "before stdout"
  assert_output --partial "before stderr"
  assert_output --partial "transcript_detached"
  refute_output --partial "owner_pid"
  refute_output --partial "session stdout"
  refute_output --partial "session stderr"
  assert_equal "$(find "${_dir}" -maxdepth 1 -type f ! -name '*.log' | wc -l)" 0
}

_assert_swapped_current_raw_untouched() {
  local _id="$1" _replace="$2" _dir="${TMP_DIR}/log/build" _raw _rc=0
  local _bin="${TMP_DIR}/swap-${_id}" _real_flock
  _real_flock="$(command -v flock)"
  mkdir -p "${_bin}"
  cat > "${_bin}/flock" <<STUB
#!/usr/bin/env bash
_raw="\$(readlink "/proc/self/fd/\${!#}")"
if [[ "\${_raw}" == *'-${_id}.log.raw' && ! -e '${_bin}/fired' ]]; then
  : > '${_bin}/fired'
  mv -- "\${_raw}" '${_bin}/moved'
  printf 'replacement\n' > '${_bin}/outside'
  ${_replace}
fi
exec '${_real_flock}' "\$@"
STUB
  chmod +x "${_bin}/flock"
  _write_strict_wrapper "${TMP_DIR}/swapped.sh" build "
printf 'wrapper stdout\n'
exit 7"
  PATH="${_bin}:${PATH}" LOG_FORMAT=text \
    TRACEPARENT="00-${_id}${_id}${_id}${_id}-aabbccddeeff0011-01" \
    bash "${TMP_DIR}/swapped.sh" \
    > "${TMP_DIR}/out" 2> "${TMP_DIR}/err" < /dev/null || _rc=$?
  assert_equal "${_rc}" 7
  assert [ -e "${_bin}/fired" ]
  run cat "${TMP_DIR}/out"
  assert_output "wrapper stdout"
  run cat "${TMP_DIR}/err"
  assert_output --partial "transcript_file_unwritable"
  _raw="$(find "${_dir}" -maxdepth 1 -name "*-${_id}.log.raw")"
  assert [ -e "${_raw}" ]
  run cat "${_raw}"
  assert_output "replacement"
  run cat "${_bin}/outside"
  assert_output "replacement"
  assert_equal "$(find "${_dir}" -maxdepth 1 -name '*.log' | wc -l)" 0
}

@test "transcript: 本次取得鎖後路徑已換成別的檔案或符號連結時停用記錄且不動該檔案 (#2666)" {
  _assert_swapped_current_raw_untouched 11111111 "cp -- '${TMP_DIR}/swap-11111111/outside' \"\${_raw}\""
  _assert_swapped_current_raw_untouched 22222222 "ln -s -- '${TMP_DIR}/swap-22222222/outside' \"\${_raw}\""
}

@test "transcript: 逾期的舊版 .log.raw 刪除時同前綴八碼檔案仍原樣保留 (#2666)" {
  local _dir="${TMP_DIR}/log/build"
  local _raw="${_dir}/20260518T101112Z-deadbeef.log.raw"
  local _neighbor="${_raw%.raw}.tmp.Ab12Cd34"
  mkdir -p "${_dir}"
  _write_legacy_raw "${_raw}"
  touch -d '30 days ago' "${_raw}"
  printf 'unrelated data\n' > "${_neighbor}"
  cp "${_neighbor}" "${TMP_DIR}/neighbor.orig"
  _run_transcript_harness build
  assert_success
  assert [ -f "${_dir}/latest.log" ]
  assert [ ! -e "${_raw}" ]
  assert [ ! -e "${_raw%.raw}" ]
  assert cmp "${TMP_DIR}/neighbor.orig" "${_neighbor}"
}
