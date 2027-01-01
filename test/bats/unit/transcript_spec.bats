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
  unset WRAPPER_TRANSCRIPT_DIR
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
    printf 'x\n' > "${_d}/20260101T0000${_i}Z-000000${_i}.log"
    touch -d "2026-01-01 00:00:${_i}" "${_d}/20260101T0000${_i}Z-000000${_i}.log" 2>/dev/null || true
  done
  _transcript_prune "${_d}" 20 3650
  run bash -c "ls ${_d}/*.log | wc -l"
  assert_output "20"
}

@test "_transcript_prune: keep=0 would delete every transcript (#691)" {
  local _d="${TMP_DIR}/log/build"
  mkdir -p "${_d}"
  printf 'a\n' > "${_d}/20260101T000001Z-aaaaaaaa.log"
  printf 'b\n' > "${_d}/20260101T000002Z-bbbbbbbb.log"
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
  printf 'old\n' > "${_d}/20260101T000001Z-11111111.log"; touch -d "60 days ago" "${_d}/20260101T000001Z-11111111.log"
  printf 'new\n' > "${_d}/20260102T000001Z-22222222.log"; touch -d "1 day ago" "${_d}/20260102T000001Z-22222222.log"
  _transcript_prune "${_d}" 20 14
  assert [ ! -f "${_d}/20260101T000001Z-11111111.log" ]
  assert [ -f "${_d}/20260102T000001Z-22222222.log" ]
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

_run_transcript_script() {
  local _repo="$1" _verb="$2" _rc="${3:-0}"
  local _script="${TMP_DIR}/run_verb.sh"
  cat > "${_script}" <<'EOF'
#!/usr/bin/env bash
export _WRAPPER_VERB="$2"
export FILE_PATH="$1"
# shellcheck disable=SC1090
source "$4"
# shellcheck disable=SC1090
source "$5"
_transcript_begin
printf 'verb=%s line\n' "$2"
exit "$3"
EOF
  chmod +x "${_script}"
  run bash "${_script}" "${_repo}" "${_verb}" "${_rc}" "${LOG_SH}" "${TRANSCRIPT_SH}"
}

_run_setup_help_in() {
  local _repo="$1"
  local _script="${TMP_DIR}/run_setup_help.sh"
  cat > "${_script}" <<'EOF'
#!/usr/bin/env bash
cd "$1" || exit 99
export FILE_PATH="$1"
exec bash /source/dist/script/docker/wrapper/setup.sh --help
EOF
  chmod +x "${_script}"
  run bash "${_script}" "${_repo}"
}

@test "transcript: WRAPPER_TRANSCRIPT_DIR redirects setup/build/run/exec/stop and latest.log outside repo (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/ext_logs" _v _f
  mkdir -p "${_repo}"
  for _v in setup build run exec stop; do
    WRAPPER_TRANSCRIPT_DIR="${_ext}" _run_transcript_script "${_repo}" "${_v}" 0
    assert_success
    assert [ -L "${_ext}/${_v}/latest.log" ]
    _f="$(find "${_ext}/${_v}" -maxdepth 1 -type f -name '*.log' | head -n1)"
    assert [ -n "${_f}" ]
    run cat "${_ext}/${_v}/latest.log"
    assert_output --partial "verb=${_v} line"
    assert_output --partial "transcript_complete exit_code=0"
  done
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.toml wrapper_transcript_dir redirects setup/build/run/exec/stop without creating repo log/ (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/conf_logs" _v _f
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_ext}" > "${_repo}/setup.toml"
  for _v in setup build run exec stop; do
    _run_transcript_script "${_repo}" "${_v}" 0
    assert_success
    assert [ -L "${_ext}/${_v}/latest.log" ]
    _f="$(find "${_ext}/${_v}" -maxdepth 1 -type f -name '*.log' | head -n1)"
    assert [ -n "${_f}" ]
    run cat "${_ext}/${_v}/latest.log"
    assert_output --partial "verb=${_v} line"
  done
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.sh honors WRAPPER_TRANSCRIPT_DIR and keeps repo clean (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/setup_ext"
  mkdir -p "${_repo}"
  WRAPPER_TRANSCRIPT_DIR="${_ext}" _run_setup_help_in "${_repo}"
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert [ -L "${_ext}/setup/latest.log" ]
  run cat "${_ext}/setup/latest.log"
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "transcript_complete exit_code=0"
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: empty wrapper_transcript_dir keeps default repo/log/ behavior (#3031)" {
  local _repo="${TMP_DIR}/repo_empty"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = ""\n' > "${_repo}/setup.toml"
  WRAPPER_TRANSCRIPT_DIR="" _run_setup_help_in "${_repo}"
  assert_success
  assert [ -L "${_repo}/log/setup/latest.log" ]
  run cat "${_repo}/log/setup/latest.log"
  assert_output --partial "Usage: ./setup.sh"
}

@test "transcript: setup.sh resolves relative wrapper_transcript_dir against repo root and creates missing parents (#3031)" {
  local _repo="${TMP_DIR}/ws/myrepo"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "../shared_logs/nested"\n' > "${_repo}/setup.toml"
  _run_setup_help_in "${_repo}"
  assert_success
  assert [ -L "${TMP_DIR}/ws/shared_logs/nested/setup/latest.log" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.sh expands leading ~/ without eval and creates missing parents (#3031)" {
  local _repo="${TMP_DIR}/repo" _home="${TMP_DIR}/fake home"
  mkdir -p "${_repo}" "${_home}"
  # shellcheck disable=SC2016
  HOME="${_home}" WRAPPER_TRANSCRIPT_DIR='~/nested/$(touch pwned)' _run_setup_help_in "${_repo}"
  assert_success
  assert [ ! -e "${_repo}/pwned" ]
  assert [ -L "${_home}/nested/\$(touch pwned)/setup/latest.log" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.sh handles wrapper_transcript_dir with spaces (#3031)" {
  local _repo="${TMP_DIR}/repo" _spaced="${TMP_DIR}/dir with spaces/sub dir"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_spaced}" > "${_repo}/setup.toml"
  _run_setup_help_in "${_repo}"
  assert_success
  assert [ -L "${_spaced}/setup/latest.log" ]
  run cat "${_spaced}/setup/latest.log"
  assert_output --partial "Usage: ./setup.sh"
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: two repos sharing one wrapper_transcript_dir keep both transcripts and repoint latest.log (#3031)" {
  local _repo_a="${TMP_DIR}/repo_a" _repo_b="${TMP_DIR}/repo_b" _shared="${TMP_DIR}/shared_logs" _fa _fb
  mkdir -p "${_repo_a}" "${_repo_b}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_shared}" > "${_repo_a}/setup.toml"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_shared}" > "${_repo_b}/setup.toml"
  TRACEPARENT="00-11111111111111111111111111111111-aabbccddeeff0011-01" _run_setup_help_in "${_repo_a}"
  assert_success
  TRACEPARENT="00-22222222222222222222222222222222-aabbccddeeff0011-01" _run_setup_help_in "${_repo_b}"
  assert_success
  _fa="$(find "${_shared}/setup" -maxdepth 1 -type f -name '*-11111111.log' | head -n1)"
  _fb="$(find "${_shared}/setup" -maxdepth 1 -type f -name '*-22222222.log' | head -n1)"
  assert [ -n "${_fa}" ]
  assert [ -n "${_fb}" ]
  run readlink "${_shared}/setup/latest.log"
  assert_output --partial "22222222.log"
  assert [ ! -e "${_repo_a}/log" ]
  assert [ ! -e "${_repo_b}/log" ]
}

@test "transcript: setup.local.toml overrides setup.toml wrapper_transcript_dir while unrelated local keys inherit (#3031)" {
  local _repo="${TMP_DIR}/repo" _shared="${TMP_DIR}/shared_dir" _local="${TMP_DIR}/local_dir"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "%s" # shared\n' "${_shared}" > "${_repo}/setup.toml"
  printf '[project]\nname = "wt1"\n' > "${_repo}/setup.local.toml"
  _run_transcript_script "${_repo}" build 0
  assert_success
  assert [ -L "${_shared}/build/latest.log" ]
  assert [ ! -e "${_repo}/log" ]
  printf '[logging]\nwrapper_transcript_dir = "%s" # local\n' "${_local}" > "${_repo}/setup.local.toml"
  _run_transcript_script "${_repo}" stop 0
  assert_success
  assert [ -L "${_local}/stop/latest.log" ]
  assert [ ! -e "${_shared}/stop" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.local.toml empty wrapper_transcript_dir resets to default repo/log/ (#3031)" {
  local _repo="${TMP_DIR}/repo" _shared="${TMP_DIR}/shared_dir"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_shared}" > "${_repo}/setup.toml"
  printf '[logging]\nwrapper_transcript_dir = ""\n' > "${_repo}/setup.local.toml"
  _run_transcript_script "${_repo}" build 0
  assert_success
  assert [ -L "${_repo}/log/build/latest.log" ]
  assert [ ! -e "${_shared}/build" ]
}

@test "transcript: WRAPPER_TRANSCRIPT_DIR overrides setup.local.toml and setup.toml, while empty env defers to config (#3031)" {
  local _repo="${TMP_DIR}/repo" _shared="${TMP_DIR}/shared_dir" _local="${TMP_DIR}/local_dir" _env="${TMP_DIR}/env_dir"
  mkdir -p "${_repo}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_shared}" > "${_repo}/setup.toml"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_local}" > "${_repo}/setup.local.toml"
  WRAPPER_TRANSCRIPT_DIR="${_env}" _run_transcript_script "${_repo}" build 0
  assert_success
  assert [ -L "${_env}/build/latest.log" ]
  assert [ ! -e "${_local}/build" ]
  assert [ ! -e "${_shared}/build" ]
  WRAPPER_TRANSCRIPT_DIR="" _run_transcript_script "${_repo}" stop 0
  assert_success
  assert [ -L "${_local}/stop/latest.log" ]
  assert [ ! -e "${_env}/stop" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "_transcript_prune: keeps user files and non-transcript .log files in the same verb dir (#3031)" {
  local _d="${TMP_DIR}/custom/build" _d2="${TMP_DIR}/custom/count_only" _i
  mkdir -p "${_d}" "${_d2}"
  for _i in 01 02 03 04 05; do
    printf 'old\n' > "${_d}/20250101T0000${_i}Z-000000${_i}.log"
    touch -d "60 days ago" "${_d}/20250101T0000${_i}Z-000000${_i}.log"
  done
  printf 'fresh\n' > "${_d}/20260601T000001Z-00000006.log"
  ln -sfn "20260601T000001Z-00000006.log" "${_d}/latest.log"
  printf 'user\n' > "${_d}/notes.log"; touch -d "60 days ago" "${_d}/notes.log"
  printf 'user\n' > "${_d}/my-build.log"; touch -d "60 days ago" "${_d}/my-build.log"
  printf 'user\n' > "${_d}/README.txt"; touch -d "60 days ago" "${_d}/README.txt"
  assert [ -f "${_d}/20250101T000001Z-00000001.log" ]
  assert [ -f "${_d}/20250101T000005Z-00000005.log" ]
  _transcript_prune "${_d}" 1 14
  assert [ ! -e "${_d}/20250101T000001Z-00000001.log" ]
  assert [ ! -e "${_d}/20250101T000005Z-00000005.log" ]
  assert [ -f "${_d}/20260601T000001Z-00000006.log" ]
  assert [ -L "${_d}/latest.log" ]
  assert [ -f "${_d}/notes.log" ]
  assert [ -f "${_d}/my-build.log" ]
  assert [ -f "${_d}/README.txt" ]
  printf 'user\n' > "${_d2}/user-keep.log"; touch -d "2026-01-01 00:00:01" "${_d2}/user-keep.log"
  printf 't1\n' > "${_d2}/20260601T000001Z-aaaaaaaa.log"; touch -d "2026-01-01 00:00:02" "${_d2}/20260601T000001Z-aaaaaaaa.log"
  printf 't2\n' > "${_d2}/20260601T000002Z-bbbbbbbb.log"; touch -d "2026-01-01 00:00:03" "${_d2}/20260601T000002Z-bbbbbbbb.log"
  _transcript_prune "${_d2}" 1 3650
  assert [ ! -e "${_d2}/20260601T000001Z-aaaaaaaa.log" ]
  assert [ -f "${_d2}/20260601T000002Z-bbbbbbbb.log" ]
  assert [ -f "${_d2}/user-keep.log" ]
}

@test "transcript: pruning in custom wrapper_transcript_dir spares sibling verb dir and user files (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/shared_logs"
  mkdir -p "${_repo}" "${_ext}/build" "${_ext}/setup"
  printf '[logging]\nwrapper_transcript_dir = "%s"\nwrapper_transcript_keep = 1\nwrapper_transcript_days = 14\n' "${_ext}" > "${_repo}/setup.toml"
  printf 'old\n' > "${_ext}/build/20250101T000001Z-aaaaaaaa.log"; touch -d "60 days ago" "${_ext}/build/20250101T000001Z-aaaaaaaa.log"
  printf 'user\n' > "${_ext}/build/custom.log"; touch -d "60 days ago" "${_ext}/build/custom.log"
  printf 'other\n' > "${_ext}/setup/20250101T000001Z-bbbbbbbb.log"; touch -d "60 days ago" "${_ext}/setup/20250101T000001Z-bbbbbbbb.log"
  printf 'top\n' > "${_ext}/top.log"; touch -d "60 days ago" "${_ext}/top.log"
  _run_transcript_script "${_repo}" build 0
  assert_success
  assert [ ! -e "${_ext}/build/20250101T000001Z-aaaaaaaa.log" ]
  assert [ -L "${_ext}/build/latest.log" ]
  assert [ -f "${_ext}/build/custom.log" ]
  assert [ -f "${_ext}/setup/20250101T000001Z-bbbbbbbb.log" ]
  assert [ -f "${_ext}/top.log" ]
}

@test "transcript: setup.sh keeps exit code and warns with actual path when target dir cannot be created (#3031)" {
  local _repo="${TMP_DIR}/repo" _blocked="${TMP_DIR}/blocked_file" _bad_script="${TMP_DIR}/run_setup_bad.sh"
  mkdir -p "${_repo}"
  printf '' > "${_blocked}"
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="${_blocked}" _run_setup_help_in "${_repo}"
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "WARN"
  assert_output --partial "${_blocked}/setup"
  cat > "${_bad_script}" <<'EOF'
#!/usr/bin/env bash
cd "$1" || exit 99
export FILE_PATH="$1"
exec bash /source/dist/script/docker/wrapper/setup.sh nonexistent-subcmd
EOF
  chmod +x "${_bad_script}"
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="${_blocked}" run bash "${_bad_script}" "${_repo}"
  assert_failure 1
  assert_output --partial "WARN"
  assert_output --partial "${_blocked}/setup"
}

@test "transcript: file-unwritable in custom dir keeps non-zero exit code and warns with actual path (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/custom_logs" _bin="${TMP_DIR}/datestub" _real_date
  local _tid="0123456789abcdef0123456789abcdef"
  mkdir -p "${_repo}" "${_bin}"
  _real_date="$(command -v date)"
  cat > "${_bin}/date" <<STUB
#!/usr/bin/env bash
if [[ "\$*" == *"%Y%m%dT%H%M%SZ"* ]]; then
  printf '20260625T000000Z\n'
  exit 0
fi
exec "${_real_date}" "\$@"
STUB
  chmod +x "${_bin}/date"
  mkdir -p "${_ext}/build/20260625T000000Z-01234567.log.raw"
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="${_ext}" \
    TRACEPARENT="00-${_tid}-aabbccddeeff0011-01" \
    PATH="${_bin}:${PATH}" \
    _run_transcript_script "${_repo}" build 7
  assert_failure 7
  assert_output --partial "verb=build line"
  assert_output --partial "WARN"
  assert_output --partial "${_ext}/build/20260625T000000Z-01234567.log"
}

_run_setup_help_from() {
  local _cwd="$1" _repo="$2"
  local _script="${TMP_DIR}/run_setup_help_from.sh"
  cat > "${_script}" <<'EOF'
#!/usr/bin/env bash
cd "$1" || exit 99
export FILE_PATH="$2"
exec bash /source/dist/script/docker/wrapper/setup.sh --help
EOF
  run bash "${_script}" "${_cwd}" "${_repo}"
}

@test "transcript: setup.sh run outside the repo resolves relative config and env dirs against the repo root (#3031)" {
  local _repo="${TMP_DIR}/ws/myrepo" _else="${TMP_DIR}/else/where"
  mkdir -p "${_repo}" "${_else}"
  printf '[logging]\nwrapper_transcript_dir = "../conf_logs"\n' > "${_repo}/setup.toml"
  _run_setup_help_from "${_else}" "${_repo}"
  assert_success
  assert [ -L "${TMP_DIR}/ws/conf_logs/setup/latest.log" ]
  WRAPPER_TRANSCRIPT_DIR="env_logs/nested" _run_setup_help_from "${_else}" "${_repo}"
  assert_success
  assert [ -L "${_repo}/env_logs/nested/setup/latest.log" ]
  assert [ ! -e "${TMP_DIR}/else/conf_logs" ]
  assert [ ! -e "${_else}/env_logs" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: setup.sh expands a leading ~/ read from setup.toml and setup.local.toml (#3031)" {
  local _repo="${TMP_DIR}/repo" _home="${TMP_DIR}/home"
  mkdir -p "${_repo}" "${_home}"
  printf '[logging]\nwrapper_transcript_dir = "~/shared"\n' > "${_repo}/setup.toml"
  HOME="${_home}" _run_setup_help_from "${TMP_DIR}" "${_repo}"
  assert_success
  assert [ -L "${_home}/shared/setup/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = "~/personal"\n' > "${_repo}/setup.local.toml"
  HOME="${_home}" _run_setup_help_from "${TMP_DIR}" "${_repo}"
  assert_success
  assert [ -L "${_home}/personal/setup/latest.log" ]
  assert [ ! -e "${_repo}/~" ]
  assert [ ! -e "${_repo}/log" ]
}

@test "transcript: run and exec detach into wrapper_transcript_dir without the interactive session (#3031)" {
  local _repo="${TMP_DIR}/repo" _ext="${TMP_DIR}/detached" _script="${TMP_DIR}/run_detach.sh" _v
  mkdir -p "${_repo}"
  cat > "${_script}" <<'EOF'
#!/usr/bin/env bash
export _WRAPPER_VERB="$2"
export FILE_PATH="$1"
# shellcheck disable=SC1090
source "$3"
# shellcheck disable=SC1090
source "$4"
_transcript_begin
printf 'before detach\n'
_transcript_detach
printf 'container shell line\n'
EOF
  for _v in run exec; do
    WRAPPER_TRANSCRIPT_DIR="${_ext}" run bash "${_script}" "${_repo}" "${_v}" "${LOG_SH}" "${TRANSCRIPT_SH}"
    assert_success
    assert_output --partial "container shell line"
    assert [ -L "${_ext}/${_v}/latest.log" ]
    run cat "${_ext}/${_v}/latest.log"
    assert_output --partial "before detach"
    assert_output --partial "transcript_detached"
    refute_output --partial "container shell line"
  done
  assert [ ! -e "${_repo}/log" ]
}

@test "_transcript_prune: deletes real transcripts but keeps .log files whose names only resemble one (#3031)" {
  local _age="${TMP_DIR}/shared/build" _count="${TMP_DIR}/shared/stop" _d _n
  local -a _near=(
    20250101T000001Z-1234567.log
    20250101T000001Z-123456789.log
    20250101T000001Z-nothexok.log
    20250101T000001-aaaaaaaa.log
    2025010T000001Z-aaaaaaaa.log
    report-20250101T000001Z-aaaaaaaa.log
    20250101T000001Z-aaaaaaaa.notes.log
  )
  mkdir -p "${_age}" "${_count}"
  for _d in "${_age}" "${_count}"; do
    for _n in "${_near[@]}"; do
      printf 'user\n' > "${_d}/${_n}"
      touch -d "60 days ago" "${_d}/${_n}"
    done
    printf 'old\n' > "${_d}/20250101T000001Z-0123abcd.log"
    touch -d "50 days ago" "${_d}/20250101T000001Z-0123abcd.log"
    printf 'new\n' > "${_d}/20250102T000001Z-4567cdef.log"
    touch -d "1 day ago" "${_d}/20250102T000001Z-4567cdef.log"
  done
  _transcript_prune "${_age}" 20 14
  _transcript_prune "${_count}" 1 3650
  for _d in "${_age}" "${_count}"; do
    assert [ ! -e "${_d}/20250101T000001Z-0123abcd.log" ]
    assert [ -f "${_d}/20250102T000001Z-4567cdef.log" ]
    for _n in "${_near[@]}"; do
      assert [ -f "${_d}/${_n}" ]
    done
  done
}

@test "transcript: the warning for an uncreatable or unwritable wrapper_transcript_dir states the reason (#3031)" {
  local _repo="${TMP_DIR}/repo" _file="${TMP_DIR}/a_file" _ext="${TMP_DIR}/reason_logs" _bin="${TMP_DIR}/datestub"
  local _real_date
  mkdir -p "${_repo}" "${_bin}"
  printf '' > "${_file}"
  LC_ALL=C LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="${_file}" _run_setup_help_from "${TMP_DIR}" "${_repo}"
  assert_success
  assert_line --regexp "WARN.*Not a directory"
  _real_date="$(command -v date)"
  cat > "${_bin}/date" <<STUB
#!/usr/bin/env bash
if [[ "\$*" == *"%Y%m%dT%H%M%SZ"* ]]; then
  printf '20260625T000000Z\n'
  exit 0
fi
exec "${_real_date}" "\$@"
STUB
  chmod +x "${_bin}/date"
  mkdir -p "${_ext}/setup/20260625T000000Z-01234567.log.raw"
  LC_ALL=C LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="${_ext}" \
    TRACEPARENT="00-0123456789abcdef0123456789abcdef-aabbccddeeff0011-01" \
    PATH="${_bin}:${PATH}" \
    _run_setup_help_from "${TMP_DIR}" "${_repo}"
  assert_success
  assert_line --regexp "WARN.*Is a directory"
}

@test "transcript: only wrapper_transcript_dir reads setup.local.toml while existing keys read only setup.toml (#3031)" {
  local _repo="${TMP_DIR}/repo_scope" _shared="${TMP_DIR}/shared_scope" _local="${TMP_DIR}/local_scope"
  local _repo2="${TMP_DIR}/repo_scope2" _repo3="${TMP_DIR}/repo_scope3" _local3="${TMP_DIR}/local_scope3"
  mkdir -p "${_repo}" "${_local}/build" "${_repo2}" "${_repo3}"
  printf '[logging]\nwrapper_transcript = true\nwrapper_transcript_keep = 20\nwrapper_transcript_days = 14\nwrapper_transcript_dir = "%s"\n' \
    "${_shared}" > "${_repo}/setup.toml"
  printf '[logging]\nwrapper_transcript = false\nwrapper_transcript_keep = 1\nwrapper_transcript_days = 1\nwrapper_transcript_dir = "%s"\n' \
    "${_local}" > "${_repo}/setup.local.toml"
  FILE_PATH="${_repo}" run _transcript_enabled
  assert_success
  FILE_PATH="${_repo}" run _transcript_conf wrapper_transcript_keep 20
  assert_success
  assert_output "20"
  FILE_PATH="${_repo}" run _transcript_conf wrapper_transcript_days 14
  assert_success
  assert_output "14"
  printf 'old1\n' > "${_local}/build/20260601T000001Z-aaaaaaaa.log"
  touch -d "5 days ago" "${_local}/build/20260601T000001Z-aaaaaaaa.log"
  printf 'old2\n' > "${_local}/build/20260601T000002Z-bbbbbbbb.log"
  touch -d "5 days ago" "${_local}/build/20260601T000002Z-bbbbbbbb.log"
  _run_transcript_script "${_repo}" build 0
  assert_success
  assert [ -L "${_local}/build/latest.log" ]
  assert [ ! -e "${_shared}/build" ]
  assert [ -f "${_local}/build/20260601T000001Z-aaaaaaaa.log" ]
  assert [ -f "${_local}/build/20260601T000002Z-bbbbbbbb.log" ]
  printf '[logging]\nwrapper_transcript = false\n' > "${_repo2}/setup.toml"
  printf '[logging]\nwrapper_transcript = true\nwrapper_transcript_keep = 5\nwrapper_transcript_days = 3\n' \
    > "${_repo2}/setup.local.toml"
  FILE_PATH="${_repo2}" run _transcript_enabled
  assert_failure
  FILE_PATH="${_repo2}" run _transcript_conf wrapper_transcript_keep 20
  assert_success
  assert_output "20"
  FILE_PATH="${_repo2}" run _transcript_conf wrapper_transcript_days 14
  assert_success
  assert_output "14"
  printf '[logging]\nwrapper_transcript = false\nwrapper_transcript_keep = 1\nwrapper_transcript_days = 1\nwrapper_transcript_dir = "%s"\n' \
    "${_local3}" > "${_repo3}/setup.local.toml"
  FILE_PATH="${_repo3}" run _transcript_enabled
  assert_success
  _run_transcript_script "${_repo3}" stop 0
  assert_success
  assert [ -L "${_local3}/stop/latest.log" ]
}

@test "transcript: ~/ wrapper_transcript_dir with empty or unset HOME warns, falls back to default dir, and preserves exit code (#3031)" {
  local _repo1="${TMP_DIR}/repo_empty_home" _repo2="${TMP_DIR}/repo_unset_home"
  local _probe1="i3031-empty-home-$$" _probe2="i3031-unset-home-$$"
  local _created1=0 _created2=0 _script="${TMP_DIR}/run_unset_home.sh"
  mkdir -p "${_repo1}" "${_repo2}"
  LOG_FORMAT=text HOME="" WRAPPER_TRANSCRIPT_DIR="~/${_probe1}" _run_setup_help_in "${_repo1}"
  if [[ -e "/${_probe1}" ]]; then
    _created1=1
    rm -rf -- "/${_probe1}"
  fi
  assert_equal "${_created1}" 0
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "WARN"
  assert [ -L "${_repo1}/log/setup/latest.log" ]
  run cat "${_repo1}/log/setup/latest.log"
  assert_output --partial "Usage: ./setup.sh"
  printf '[logging]\nwrapper_transcript_dir = "~/%s"\n' "${_probe2}" > "${_repo2}/setup.toml"
  cat > "${_script}" <<'EOF'
#!/usr/bin/env bash
export _WRAPPER_VERB="$2"
export FILE_PATH="$1"
# shellcheck disable=SC1090
source "$4"
# shellcheck disable=SC1090
source "$5"
_transcript_begin
printf 'verb=%s line\n' "$2"
exit "$3"
EOF
  chmod +x "${_script}"
  run env -u HOME LOG_FORMAT=text bash "${_script}" "${_repo2}" build 7 "${LOG_SH}" "${TRANSCRIPT_SH}"
  if [[ -e "/${_probe2}" ]]; then
    _created2=1
    rm -rf -- "/${_probe2}"
  fi
  assert_equal "${_created2}" 0
  assert_failure 7
  assert_output --partial "verb=build line"
  assert_output --partial "WARN"
  assert [ -L "${_repo2}/log/build/latest.log" ]
  run cat "${_repo2}/log/build/latest.log"
  assert_output --partial "transcript_complete exit_code=7"
}

@test "transcript: non-string wrapper_transcript_dir warns, falls back to default dir, and preserves exit code (#3031)" {
  local _r1="${TMP_DIR}/non_str_int" _r2="${TMP_DIR}/non_str_bool"
  local _r3="${TMP_DIR}/non_str_arr" _r4="${TMP_DIR}/non_str_local"
  mkdir -p "${_r1}" "${_r2}" "${_r3}" "${_r4}"
  printf '[logging]\nwrapper_transcript_dir = 123\n' > "${_r1}/setup.toml"
  LOG_FORMAT=text _run_transcript_script "${_r1}" build 0
  assert_success
  assert_output --partial "WARN"
  assert [ ! -e "${_r1}/123" ]
  assert [ -L "${_r1}/log/build/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = true\n' > "${_r2}/setup.toml"
  LOG_FORMAT=text _run_transcript_script "${_r2}" build 7
  assert_failure 7
  assert_output --partial "verb=build line"
  assert_output --partial "WARN"
  assert [ ! -e "${_r2}/true" ]
  assert [ -L "${_r2}/log/build/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = ["logs"]\n' > "${_r3}/setup.toml"
  LOG_FORMAT=text _run_setup_help_in "${_r3}"
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "WARN"
  assert [ ! -e "${_r3}/[\"logs\"]" ]
  assert [ -L "${_r3}/log/setup/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = 456\n' > "${_r4}/setup.local.toml"
  LOG_FORMAT=text _run_transcript_script "${_r4}" stop 0
  assert_success
  assert_output --partial "WARN"
  assert [ ! -e "${_r4}/456" ]
  assert [ -L "${_r4}/log/stop/latest.log" ]
}

@test "transcript: whitespace-only or newline-only wrapper_transcript_dir warns and falls back while empty does not warn (#3031)" {
  local _r1="${TMP_DIR}/ws_conf" _r2="${TMP_DIR}/ws_env"
  local _r3="${TMP_DIR}/nl_env" _r4="${TMP_DIR}/ws_nl_env" _r5="${TMP_DIR}/empty_ctrl"
  mkdir -p "${_r1}" "${_r2}" "${_r3}" "${_r4}" "${_r5}"
  printf '[logging]\nwrapper_transcript_dir = "   "\n' > "${_r1}/setup.toml"
  LOG_FORMAT=text _run_transcript_script "${_r1}" build 0
  assert_success
  assert_output --partial "WARN"
  assert [ ! -e "${_r1}/   " ]
  assert [ -L "${_r1}/log/build/latest.log" ]
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="   " _run_transcript_script "${_r2}" build 7
  assert_failure 7
  assert_output --partial "verb=build line"
  assert_output --partial "WARN"
  assert [ ! -e "${_r2}/   " ]
  assert [ -L "${_r2}/log/build/latest.log" ]
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR=$'\n' _run_setup_help_in "${_r3}"
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "WARN"
  assert [ ! -e "${_r3}/"$'\n' ]
  assert [ ! -e "${_r3}/setup" ]
  assert [ -L "${_r3}/log/setup/latest.log" ]
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR=$' \t\n ' _run_transcript_script "${_r4}" stop 0
  assert_success
  assert_output --partial "WARN"
  assert [ ! -e "${_r4}/"$' \t\n ' ]
  assert [ ! -e "${_r4}/stop" ]
  assert [ -L "${_r4}/log/stop/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = ""\n' > "${_r5}/setup.toml"
  LOG_FORMAT=text _run_setup_help_in "${_r5}"
  assert_success
  refute_output --partial "WARN"
  assert [ -L "${_r5}/log/setup/latest.log" ]
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="" _run_transcript_script "${_r5}" build 0
  assert_success
  refute_output --partial "WARN"
  assert [ -L "${_r5}/log/build/latest.log" ]
}

@test "transcript: an invalid higher-priority wrapper_transcript_dir falls back to the default dir, not to a lower-priority value (#3031)" {
  local _r1="${TMP_DIR}/inv_local" _r2="${TMP_DIR}/inv_env"
  local _s1="${TMP_DIR}/inv_local_shared" _s2="${TMP_DIR}/inv_env_shared"
  mkdir -p "${_r1}" "${_r2}"
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_s1}" > "${_r1}/setup.toml"
  printf '[logging]\nwrapper_transcript_dir = 456\n' > "${_r1}/setup.local.toml"
  LOG_FORMAT=text _run_transcript_script "${_r1}" build 7
  assert_failure 7
  assert_output --partial "verb=build line"
  assert_output --partial "WARN"
  assert [ ! -e "${_r1}/456" ]
  assert [ ! -e "${_s1}" ]
  assert [ -L "${_r1}/log/build/latest.log" ]
  printf '[logging]\nwrapper_transcript_dir = "%s"\n' "${_s2}" > "${_r2}/setup.toml"
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR="   " _run_setup_help_in "${_r2}"
  assert_success
  assert_output --partial "Usage: ./setup.sh"
  assert_output --partial "WARN"
  assert [ ! -e "${_r2}/   " ]
  assert [ ! -e "${_s2}" ]
  assert [ -L "${_r2}/log/setup/latest.log" ]
}

@test "transcript: a wrapper_transcript_dir line inside another key's multi-line string is not the setting (#3031)" {
  local _r1="${TMP_DIR}/ml_shared" _r2="${TMP_DIR}/ml_local" _r3="${TMP_DIR}/ml_real"
  mkdir -p "${_r1}" "${_r2}" "${_r3}"
  printf '%s\n' '[lifecycle]' 'watchdog_check = """' 'true' \
    'wrapper_transcript_dir = "elsewhere"' '"""' > "${_r1}/setup.toml"
  LOG_FORMAT=text _run_transcript_script "${_r1}" build 0
  assert_success
  refute_output --partial "WARN"
  assert [ ! -e "${_r1}/elsewhere" ]
  assert [ -L "${_r1}/log/build/latest.log" ]
  printf '%s\n' '[lifecycle]' "watchdog_check = '''" 'true' \
    'wrapper_transcript_dir = "elsewhere"' "'''" > "${_r2}/setup.local.toml"
  LOG_FORMAT=text _run_setup_help_in "${_r2}"
  assert_success
  refute_output --partial "WARN"
  assert [ ! -e "${_r2}/elsewhere" ]
  assert [ -L "${_r2}/log/setup/latest.log" ]
  printf '%s\n' '[logging]' 'wrapper_transcript_dir = "real_logs"' \
    '[lifecycle]' 'watchdog_check = """' 'true' \
    'wrapper_transcript_dir = "elsewhere"' '"""' > "${_r3}/setup.toml"
  LOG_FORMAT=text _run_transcript_script "${_r3}" build 0
  assert_success
  refute_output --partial "WARN"
  assert [ ! -e "${_r3}/elsewhere" ]
  assert [ -L "${_r3}/real_logs/build/latest.log" ]
}

@test "_transcript_begin: empty random output still records the verb and preserves its exit code (#3031)" {
  unset TRACEPARENT
  head() {
    if [[ "${3:-}" == /dev/urandom ]]; then return 0; fi
    command head "$@"
  }
  export -f head
  _run_transcript_script "${TMP_DIR}" build 7
  assert_failure 7
  assert_output --partial "verb=build line"
  [[ "$(readlink "${TMP_DIR}/log/build/latest.log")" == *Z-.log ]]
  grep -Fq "verb=build line" "${TMP_DIR}/log/build/latest.log"
}

@test "_transcript_prune: expired fallback logs are removed while user files survive (#3031)" {
  cd "${TMP_DIR}"
  touch -d '30 days ago' unknown-abcdef12.log 20260101T010203Z-.log unknown-nothex12.log notes.log
  _transcript_prune "${TMP_DIR}" 20 14
  assert [ -f unknown-nothex12.log ]
  assert [ -f notes.log ]
  assert [ ! -e unknown-abcdef12.log ]
  assert [ ! -e 20260101T010203Z-.log ]
}

@test "_transcript_begin: custom latest.log file survives with a path warning and the verb result (#3031)" {
  local dir="$TMP_DIR/custom/build"
  mkdir -p "$dir"
  printf 'mine\000\n\n' > "$TMP_DIR/original"
  cp "$TMP_DIR/original" "$dir/latest.log"
  LOG_FORMAT=text WRAPPER_TRANSCRIPT_DIR=custom _run_transcript_script "$TMP_DIR" build 7
  assert_failure 7
  grep -Fq 'verb=build line' "$dir"/*Z-*.log
  assert [ ! -L "$dir/latest.log" ]
  cmp "$TMP_DIR/original" "$dir/latest.log"
  assert_line --regexp "WARN.*$dir/latest.log"
}

@test "_transcript_begin: default latest.log preserves both regular files and directories (#3031)" {
  local file="$TMP_DIR/log/build/latest.log" dir="$TMP_DIR/log/stop/latest.log"
  mkdir -p "$TMP_DIR/log/build" "$dir"
  printf 'mine\n' > "$TMP_DIR/original"
  cp "$TMP_DIR/original" "$file"
  cp "$TMP_DIR/original" "$dir/keep"
  LOG_FORMAT=text _run_transcript_script "$TMP_DIR" build 7
  assert_failure 7
  local warning="$output"
  LOG_FORMAT=text _run_transcript_script "$TMP_DIR" stop 7
  assert_failure 7
  assert [ ! -L "$file" ]
  cmp "$TMP_DIR/original" "$file"
  assert [ -d "$dir" ]
  assert [ ! -L "$dir" ]
  cmp "$TMP_DIR/original" "$dir/keep"
  assert_equal "$(ls -A "$dir")" keep
  [[ "$warning" == *WARN*"$file"* ]]
  assert_line --regexp "WARN.*$dir"
}

@test "_transcript_prune: unknown-.log expires and counts toward retention while user files survive (#3031)" {
  cd "$TMP_DIR"
  touch -d '30 days ago' unknown-.log unknown-x.log
  _transcript_prune "$TMP_DIR" 20 14
  assert [ -f unknown-x.log ]
  assert [ ! -e unknown-.log ]
  touch -d '1 day ago' unknown-.log
  touch 20260101T010203Z-abcdef12.log
  _transcript_prune "$TMP_DIR" 1 14
  assert [ -f unknown-x.log ]
  assert [ -f 20260101T010203Z-abcdef12.log ]
  assert [ ! -e unknown-.log ]
}
