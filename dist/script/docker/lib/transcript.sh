#!/usr/bin/env bash
#
# transcript.sh - wrapper transcript capture.
#
# EXIT ownership (decision A): transcript.sh installs the single
# process EXIT trap and exposes `_atexit <fn>` for wrappers to register
# cleanups, instead of each wrapper calling `trap ... EXIT` (which would
# clobber the transcript finalize). The handler runs registered cleanups
# (LIFO) then finalizes the transcript.
#
# Failure-safe: if the log dir cannot be created or `tee` is unavailable,
# it WARNs and no-ops without blocking the wrapper.
#
# Refs:    ADR-00000007.

if [[ -n "${_DOCKER_LIB_TRANSCRIPT_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_TRANSCRIPT_SOURCED=1

_transcript_lib_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd -P)"
if [[ -r "${_transcript_lib_dir}/../runtime/logrotate.sh" ]]; then
  # shellcheck source=dist/script/docker/runtime/logrotate.sh
  source "${_transcript_lib_dir}/../runtime/logrotate.sh"
fi
unset _transcript_lib_dir

# Non-interactive verbs: full output captured end-to-end (no detach).
_TRANSCRIPT_FULL_VERBS=" build setup stop prune upgrade "

# Interactive verbs: capture the orchestration phase, then the
# wrapper calls _transcript_detach before handing the terminal to the
# interactive docker/TUI process so the session itself is not captured.
# (run -d is non-interactive and never detaches -> full capture.)
_TRANSCRIPT_INTERACTIVE_VERBS=" run exec setup_tui "

# ── atexit registry (decision A) ───────────────────────────────

# _transcript_install_trap
#   Install the single process EXIT trap once. Called on demand -- by
#   _transcript_setup when it activates, or by _atexit on first use --
#   never unconditionally, so merely sourcing _lib.sh (a unit spec) does
#   not replace bats' own EXIT trap.
_transcript_install_trap() {
  [[ -n "${_TRANSCRIPT_TRAP_INSTALLED:-}" ]] && return 0
  trap '_transcript_exit_handler' EXIT
  _TRANSCRIPT_TRAP_INSTALLED=1
}

# _atexit <fn>
#   Register a cleanup function to run on process exit. transcript.sh
#   owns the single EXIT trap; wrappers register here instead of calling
#   `trap ... EXIT` so the transcript finalize is never clobbered.
#   Callbacks run in LIFO order; each is best-effort (errors ignored).
#   A callback reads the process exit status from _ATEXIT_STATUS (its own
#   `$?` is not that status) and must not call `exit` -- see
#   _atexit_set_exit_code.
_atexit() {
  local _fn="${1:?_atexit requires a function name}"
  _ATEXIT_FNS+=("${_fn}")
  _transcript_install_trap
}
# Guard: declare once (re-source returns early above, but be explicit).
if ! declare -p _ATEXIT_FNS >/dev/null 2>&1; then
  _ATEXIT_FNS=()
fi

# _atexit_set_exit_code <rc>
#   Ask for the process to exit with <rc>. The ONLY way an atexit callback
#   may override the exit status: a bare `exit` from inside a callback
#   terminates the shell there and then -- mid atexit loop, before
#   _transcript_exit_handler reaches _transcript_finalize -- which leaves
#   the raw capture unstripped as <file>.log.raw, with no
#   transcript_complete line, latest.log still pointing at the previous
#   run and no prune. The callback that most wants a non-zero code is a
#   failing post-verb hook, i.e. exactly the run whose transcript matters
#   most (ADR-00000007). Recorded here, applied by the handler after
#   finalize. Last writer wins; 0 is a no-op, so a callback cannot mask a
#   failure that is already on its way out.
_atexit_set_exit_code() {
  local _rc="${1:?_atexit_set_exit_code requires an exit code}"
  (( _rc == 0 )) && return 0
  _ATEXIT_EXIT_CODE="${_rc}"
  return 0
}

# ── Pure helpers (unit-tested) ──────────────────────────────────────

# _transcript_repo_root
#   The repo root the `log/` tree lives under: FILE_PATH (wrappers via
#   bootstrap), else REPO_ROOT (upgrade.sh), else cwd.
_transcript_repo_root() {
  printf '%s' "${FILE_PATH:-${REPO_ROOT:-${PWD}}}"
}

# _transcript_is_full_verb <verb>
#   True when <verb> is a full-capture non-interactive verb.
_transcript_is_full_verb() {
  local _verb="${1:-}"
  [[ -n "${_verb}" ]] || return 1
  [[ "${_TRANSCRIPT_FULL_VERBS}" == *" ${_verb} "* ]]
}

# _transcript_is_interactive_verb <verb>
#   True when <verb> captures orchestration then detaches.
_transcript_is_interactive_verb() {
  local _verb="${1:-}"
  [[ -n "${_verb}" ]] || return 1
  [[ "${_TRANSCRIPT_INTERACTIVE_VERBS}" == *" ${_verb} "* ]]
}

# _transcript_is_capture_verb <verb>
#   True when <verb> is captured at all (full or interactive). Gates
#   activation in _transcript_begin; the wrapper decides whether/when to
#   _transcript_detach.
_transcript_is_capture_verb() {
  _transcript_is_full_verb "${1:-}" || _transcript_is_interactive_verb "${1:-}"
}

_transcript_conf_from_file() {
  local _conf="${1:?}" _key="${2:?}"
  [[ -f "${_conf}" ]] || return 1
  local _line
  _line="$(grep -E "^[[:space:]]*(\"${_key}\"|'${_key}'|${_key})[[:space:]]*=" \
    "${_conf}" 2>/dev/null | tail -n1)"
  [[ -n "${_line}" ]] || return 1
  local _val="${_line#*=}"
  _val="${_val#"${_val%%[![:space:]]*}"}"
  _val="${_val%"${_val##*[![:space:]]}"}"
  case "${_val}" in
    \"*)
      _val="${_val#\"}"
      _val="${_val%%\"*}"
      ;;
    \'*)
      _val="${_val#\'}"
      _val="${_val%%\'*}"
      ;;
    *)
      _val="${_val%%\#*}"
      _val="${_val%"${_val##*[![:space:]]}"}"
      ;;
  esac
  printf '%s' "${_val}"
}

_transcript_conf() {
  local _key="${1:?}" _default="${2:-}" _root _val
  _root="$(_transcript_repo_root)"
  if _val="$(_transcript_conf_from_file "${_root}/setup.toml" "${_key}")"; then
    printf '%s' "${_val}"
    return 0
  fi
  printf '%s' "${_default}"
}

_transcript_dir_from_file() {
  local _conf="${1:?}"
  local -n _tdf_out="${2:?}"
  _tdf_out=""
  [[ -f "${_conf}" ]] || return 1
  local _line
  _line="$(grep -E "^[[:space:]]*(\"wrapper_transcript_dir\"|'wrapper_transcript_dir'|wrapper_transcript_dir)[[:space:]]*=" \
    "${_conf}" 2>/dev/null | tail -n1)"
  [[ -n "${_line}" ]] || return 1
  local _rhs="${_line#*=}" _rest _after
  _rhs="${_rhs#"${_rhs%%[![:space:]]*}"}"
  _rhs="${_rhs%"${_rhs##*[![:space:]]}"}"
  case "${_rhs}" in
    \"\"\"*|\'\'\'*)
      return 2
      ;;
    \"*)
      _rest="${_rhs#\"}"
      [[ "${_rest}" == *\"* ]] || return 2
      _tdf_out="${_rest%%\"*}"
      _after="${_rest#*\"}"
      ;;
    \'*)
      _rest="${_rhs#\'}"
      [[ "${_rest}" == *\'* ]] || return 2
      _tdf_out="${_rest%%\'*}"
      _after="${_rest#*\'}"
      ;;
    *)
      return 2
      ;;
  esac
  _after="${_after#"${_after%%[![:space:]]*}"}"
  [[ -z "${_after}" || "${_after}" == \#* ]] || return 2
  return 0
}

_transcript_warn_dir_invalid() {
  local _verb="${1:-wrapper}" _root="${2:?}" _reason="${3:?}"
  _log_warn "${_verb}" transcript_dir_invalid "reason=${_reason}" \
    "display=transcript_dir_invalid: ${_reason}; falling back to ${_root%/}/log" || true
}

_transcript_normalize_dir() {
  local _root="${1:?}" _verb="${2:?}" _raw="${3:-}" _home="${HOME:-}"
  if [[ -z "${_raw}" ]]; then
    printf '%s/log' "${_root%/}"
    return 0
  fi
  if [[ "${_raw}" == *$'\n'* || "${_raw}" == *$'\r'* || -z "${_raw//[[:space:]]/}" ]]; then
    _transcript_warn_dir_invalid "${_verb}" "${_root}" "wrapper_transcript_dir must not be blank or contain newlines"
    printf '%s/log' "${_root%/}"
    return 0
  fi
  case "${_raw}" in
    \~/*|\~)
      if [[ -z "${_home}" ]]; then
        _transcript_warn_dir_invalid "${_verb}" "${_root}" "HOME is unset or empty for ~ expansion"
        printf '%s/log' "${_root%/}"
        return 0
      fi
      if [[ "${_raw}" == \~ ]]; then
        _raw="${_home}"
      else
        _raw="${_home%/}/${_raw#\~/}"
      fi
      ;;
  esac
  while [[ "${_raw}" == */ && "${_raw}" != "/" ]]; do
    _raw="${_raw%/}"
  done
  [[ "${_raw}" == /* ]] || _raw="${_root%/}/${_raw}"
  printf '%s' "${_raw}"
}

_transcript_base_dir() {
  local _root="${1:?}" _verb="${2:-${_WRAPPER_VERB:-wrapper}}"
  local _raw="" _rc=0
  if [[ -n "${WRAPPER_TRANSCRIPT_DIR:-}" ]]; then
    _raw="${WRAPPER_TRANSCRIPT_DIR}"
  else
    _transcript_dir_from_file "${_root}/setup.local.toml" _raw || _rc=$?
    if (( _rc == 1 )); then
      _rc=0
      _transcript_dir_from_file "${_root}/setup.toml" _raw || _rc=$?
    fi
    if (( _rc == 2 )); then
      _transcript_warn_dir_invalid "${_verb}" "${_root}" "wrapper_transcript_dir must be a quoted string"
      printf '%s/log' "${_root%/}"
      return 0
    fi
  fi
  _transcript_normalize_dir "${_root}" "${_verb}" "${_raw}"
}

# _transcript_enabled
#   True when the wrapper transcript is not switched off. The WRAPPER_TRANSCRIPT
#   env var wins when set (true/false) -- it lets CI / the self-test suite
#   disable transcripts without a setup.toml (so wrapper specs never write a
#   log/ tree into the checkout,) and lets a user toggle it ad-hoc without
#   editing a file that is committed and shared. Empty means unset (the way a
#   caller clears an inherited value). Otherwise falls back to
#   `[logging] wrapper_transcript` (default true).
#
#   This override outranks a key the user configured and can read back in
#   `setup.sh show`, so anything that is neither true nor false is FATAL
#   rather than a quiet fall-through to that key: a typo'd kill switch that
#   silently leaves capture on is exactly the outcome the override exists to
#   prevent. The precedence is documented next to the conf key (README
#   "Wrapper transcripts", dist/setup.toml [logging]).
_transcript_enabled() {
  case "${WRAPPER_TRANSCRIPT:-}" in
    false) return 1 ;;
    true)  return 0 ;;
    "")    ;;
    *)
      _log_fatal "${_WRAPPER_VERB:-wrapper}" transcript_env_invalid \
        "display=WRAPPER_TRANSCRIPT must be true or false (got '${WRAPPER_TRANSCRIPT}'); it overrides [logging] wrapper_transcript, so a value it cannot read is refused rather than ignored" \
        "value=${WRAPPER_TRANSCRIPT}"
      exit 1
      ;;
  esac
  [[ "$(_transcript_conf wrapper_transcript true)" != false ]]
}

# _transcript_resolve_traceid <outvar>
#   Resolve the 32-hex run trace id: reuse an inherited TRACEPARENT
#   trace_id (parent/child share one trace) when present and well-formed,
#   otherwise mint one. Sets <outvar> to the trace id and exports
#   _TRANSCRIPT_TRACE_SOURCE=inherited|generated for event logging.
_transcript_resolve_traceid() {
  # Internal var name must NOT collide with the caller's outvar (a nameref
  # to a same-named variable is circular under set -u); use _rid.
  local -n _out="${1:?}"
  local _rid=""
  if [[ -n "${TRACEPARENT:-}" ]]; then
    IFS=- read -r _ _rid _ _ <<< "${TRACEPARENT}"
  fi
  if [[ "${_rid}" =~ ^[0-9a-f]{32}$ ]]; then
    _TRANSCRIPT_TRACE_SOURCE=inherited
  else
    _rid="$(head -c 16 /dev/urandom 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    _TRANSCRIPT_TRACE_SOURCE=generated
  fi
  _out="${_rid}"
}

_transcript_filename() {
  local _base="${5:-${1}/log}"
  printf '%s/%s/%s-%s.log' "${_base%/}" "${2}" "${3}" "${4}"
}

# _transcript_meta_line <level> <msg>
#   Format a transcript meta line as `<ISO ts> [<verb>] <LEVEL>: <msg>`
#   so's lnav format parses it like a real log line. Meta lines are
#   written to the transcript FILE only -- never the terminal -- so a run
#   produces no extra on-screen output and existing wrapper output stays
#   byte-identical. (Genuine setup FAILURES still WARN to stderr.)
_transcript_meta_line() {
  local _level="${1}" _msg="${2}"
  local _ts
  _ts="$(date -u '+%Y-%m-%dT%H:%M:%S.%6NZ' 2>/dev/null || printf 'unknown')"
  printf '%s [%s] %-5s: %s\n' "${_ts}" "${_WRAPPER_VERB:-?}" "${_level}" "${_msg}"
}

# _transcript_strip_ansi <src> <dst>
#   Copy <src> to <dst> with ANSI SGR / CSI escape sequences removed.
_transcript_strip_ansi() {
  sed -E $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' "${1}" > "${2}"
}

_transcript_prune() {
  local _dir="${1:?}" _keep="${2:-20}" _days="${3:-14}"
  declare -F _logrotate_prune >/dev/null 2>&1 || return 0
  _logrotate_prune "${_dir}" "latest.log" "${_keep}" "${_days}" \
    '^[0-9]{8}T[0-9]{6}Z-[0-9a-f]{8}\.log$'
}

# ── EXIT handler ────────────────────────────────────────────────────

# _transcript_exit_handler
#   The single EXIT trap. Runs registered _atexit callbacks (LIFO), then
#   finalizes an active transcript: append the exit-code + duration line,
#   restore the original fds (closing the tee pipe -> EOF), wait on the
#   tee so the file is flushed (not truncated), strip ANSI into the final
#   file, point latest.log at it, and prune.
_transcript_exit_handler() {
  local _rc=$?
  local _i
  # The status the shell is exiting with, for callbacks: inside the loop
  # below `$?` is the loop test's, not the process's, so a callback that
  # acts only on failure (upgrade.sh's rollback, base#1371) reads it here.
  _ATEXIT_STATUS="${_rc}"
  for (( _i=${#_ATEXIT_FNS[@]}-1; _i>=0; _i-- )); do
    "${_ATEXIT_FNS[_i]}" || true
  done

  # A callback that asked for its own exit code (a failing post-verb hook)
  # takes over BEFORE finalize, so the closing line records the code the
  # caller actually sees rather than the one the callback overrode.
  if [[ -n "${_ATEXIT_EXIT_CODE:-}" ]]; then
    _rc="${_ATEXIT_EXIT_CODE}"
  fi

  if [[ -n "${_TRANSCRIPT_ACTIVE:-}" ]]; then
    local _dur=0
    if [[ -n "${_TRANSCRIPT_START:-}" ]]; then
      local _end
      _end="$(date +%s 2>/dev/null || printf '0')"
      (( _end > 0 )) && _dur=$(( _end - _TRANSCRIPT_START ))
    fi
    _transcript_finalize "transcript_complete exit_code=${_rc} duration=${_dur}s"
  fi
  # `exit` only for the override: a bare `return` from an EXIT trap keeps
  # the status the shell was already exiting with, which would silently
  # drop a callback's code. Exiting from the EXIT trap does not re-enter
  # it, and finalize has already run by here.
  if [[ -n "${_ATEXIT_EXIT_CODE:-}" ]]; then
    exit "${_rc}"
  fi
  return "${_rc}"
}

# _transcript_finalize <closing_msg>
#   Shared teardown for both the EXIT handler and _transcript_detach:
#   restore the original fds (closing each tee's input -> EOF), wait both
#   tees so the raw capture is flushed (not truncated), append <closing_msg>
#   to the file (file-only, ordered last), strip ANSI into the final
#   transcript, repoint latest.log, prune, and mark inactive. Best-effort.
_transcript_finalize() {
  local _closing="${1:-}"
  exec 1>&"${_TRANSCRIPT_ORIG_OUT}" 2>&"${_TRANSCRIPT_ORIG_ERR}"
  { exec {_TRANSCRIPT_ORIG_OUT}>&-; } 2>/dev/null || true
  { exec {_TRANSCRIPT_ORIG_ERR}>&-; } 2>/dev/null || true
  if [[ -n "${_TRANSCRIPT_TEE_OUT_PID:-}" ]]; then
    wait "${_TRANSCRIPT_TEE_OUT_PID}" 2>/dev/null || true
  fi
  if [[ -n "${_TRANSCRIPT_TEE_ERR_PID:-}" ]]; then
    wait "${_TRANSCRIPT_TEE_ERR_PID}" 2>/dev/null || true
  fi
  if [[ -n "${_closing}" ]]; then
    _transcript_meta_line "INFO" "${_closing}" >> "${_TRANSCRIPT_RAW}" 2>/dev/null || true
  fi
  if [[ -f "${_TRANSCRIPT_RAW:-}" ]]; then
    if _transcript_strip_ansi "${_TRANSCRIPT_RAW}" "${_TRANSCRIPT_FILE}" 2>/dev/null; then
      rm -f -- "${_TRANSCRIPT_RAW}" 2>/dev/null
    else
      mv -f -- "${_TRANSCRIPT_RAW}" "${_TRANSCRIPT_FILE}" 2>/dev/null || true
    fi
    if declare -F _logrotate_repoint >/dev/null 2>&1; then
      _logrotate_repoint "${_TRANSCRIPT_FILE}" "latest.log"
    fi
  fi
  _transcript_prune "$(dirname -- "${_TRANSCRIPT_FILE}")" \
    "${_TRANSCRIPT_KEEP:-20}" "${_TRANSCRIPT_DAYS:-14}"
  _TRANSCRIPT_ACTIVE=""
}

# _transcript_detach
#   Stop capturing BEFORE an interactive verb (run attached / exec /
#   setup_tui) hands the terminal to the interactive docker/TUI process,
#   so the orchestration phase up to this point IS captured but the
#   interactive session is NOT. Finalizes the transcript early (the run's
#   exit code is not yet known) with a transcript_detached closing line.
#   No-op when the transcript is not active (e.g. run -d full-captures and
#   never detaches, or the feature is disabled).
_transcript_detach() {
  [[ -n "${_TRANSCRIPT_ACTIVE:-}" ]] || return 0
  local _dur=0
  if [[ -n "${_TRANSCRIPT_START:-}" ]]; then
    local _end
    _end="$(date +%s 2>/dev/null || printf '0')"
    (( _end > 0 )) && _dur=$(( _end - _TRANSCRIPT_START ))
  fi
  _transcript_finalize \
    "transcript_detached duration=${_dur}s (interactive session not captured)"
}

# ── Source-time setup ───────────────────────────────────────────────

# _transcript_begin
#   Activate the tee when the verb is a full-capture verb and the feature
#   is enabled. Caches _LOG_IS_TTY before rewrapping fd1, opens the
#   raw capture, and redirects fd1+fd2 through a single `tee`. Any failure
#   leaves the transcript inactive (WARN + no-op); the wrapper runs on.
#
#   Called EXPLICITLY as the first line of each non-interactive verb's
#   main -- NOT at _lib.sh source time -- so a unit spec that merely
#   sources a wrapper (to test its functions, without calling main) never
#   activates the tee in the bats shell.
_transcript_begin() {
  local _verb="${_WRAPPER_VERB:-}"

  # Freeze the real TTY-ness now, before any tee rewraps fd1, so log.sh's
  # auto format/colour follows the terminal, not the pipe. Use an
  # `if` so the non-TTY `test -t` (exit 1) does not trip the caller's
  # `set -e` at source time.
  if test -t 1; then _LOG_IS_TTY=0; else _LOG_IS_TTY=1; fi
  export _LOG_IS_TTY

  _transcript_is_capture_verb "${_verb}" || return 0
  # Kill switch: complete no-op (no file, no terminal output).
  _transcript_enabled || return 0
  command -v tee >/dev/null 2>&1 || {
    _log_warn "${_verb}" transcript_tee_missing || true
    return 0
  }

  local _root _base_dir _dir _ts _tid _err=""
  _root="$(_transcript_repo_root)"
  _base_dir="$(_transcript_base_dir "${_root}" "${_verb}")"
  _dir="${_base_dir%/}/${_verb}"
  if ! _err="$(mkdir -p -- "${_dir}" 2>&1)"; then
    _err="${_err//$'\n'/ }"
    _log_warn "${_verb}" transcript_dir_create_failed "path=${_dir}" "reason=${_err}" \
      "display=transcript_dir_create_failed path=${_dir}${_err:+ (${_err})}" || true
    return 0
  fi

  _transcript_resolve_traceid _tid
  _ts="$(date -u '+%Y%m%dT%H%M%SZ' 2>/dev/null || printf 'unknown')"
  _TRANSCRIPT_FILE="$(_transcript_filename "${_root}" "${_verb}" "${_ts}" "${_tid:0:8}" "${_base_dir}")"
  _TRANSCRIPT_RAW="${_TRANSCRIPT_FILE}.raw"

  if ! _err="$({ : > "${_TRANSCRIPT_RAW}"; } 2>&1)"; then
    _err="${_err//$'\n'/ }"
    _log_warn "${_verb}" transcript_file_unwritable "path=${_TRANSCRIPT_RAW}" "reason=${_err}" \
      "display=transcript_file_unwritable path=${_TRANSCRIPT_RAW}${_err:+ (${_err})}" || true
    return 0
  fi

  _TRANSCRIPT_KEEP="$(_transcript_conf wrapper_transcript_keep 20)"
  _TRANSCRIPT_DAYS="$(_transcript_conf wrapper_transcript_days 14)"
  # Positive integers only (>= 1): mirror the validator's ^[1-9][0-9]*$
  # so a hand-edited setup.toml that the Apply/read path never revalidates
  # cannot reach prune with keep=0 (which would wipe every transcript) or
  # days=0 (drop everything by age). Out-of-range -> documented default.
  [[ "${_TRANSCRIPT_KEEP}" =~ ^[1-9][0-9]*$ ]] || _TRANSCRIPT_KEEP=20
  [[ "${_TRANSCRIPT_DAYS}" =~ ^[1-9][0-9]*$ ]] || _TRANSCRIPT_DAYS=14
  _TRANSCRIPT_START="$(date +%s 2>/dev/null || printf '0')"

  # Header meta lines: written directly to the capture (file only).
  {
    _transcript_meta_line "INFO" "transcript_started verb=${_verb} trace_id=${_tid}"
    _transcript_meta_line "DEBUG" "transcript_trace_${_TRANSCRIPT_TRACE_SOURCE:-generated}"
  } >> "${_TRANSCRIPT_RAW}" 2>/dev/null || true

  # Own the EXIT trap now that we are activating (so finalize runs).
  _transcript_install_trap

  # Save the original fds, then give fd1 and fd2 each their OWN tee that
  # copies to the raw capture AND back to the matching original fd. Two
  # tees (not `>(tee) 2>&1`) so the terminal keeps stdout/stderr SEPARATE
  # and a caller's stream redirection (e.g. `just build 2>err`) is not
  # collapsed; both streams still land in the one transcript file.
  exec {_TRANSCRIPT_ORIG_OUT}>&1 {_TRANSCRIPT_ORIG_ERR}>&2
  exec 1> >(tee -a -- "${_TRANSCRIPT_RAW}" >&"${_TRANSCRIPT_ORIG_OUT}")
  _TRANSCRIPT_TEE_OUT_PID=$!
  exec 2> >(tee -a -- "${_TRANSCRIPT_RAW}" >&"${_TRANSCRIPT_ORIG_ERR}")
  _TRANSCRIPT_TEE_ERR_PID=$!
  _TRANSCRIPT_ACTIVE=1
}

# Activation is NOT done at source time. Each non-interactive verb's
# main calls `_transcript_begin` as its first statement; the EXIT trap
# is installed on demand from there (or by _atexit). This keeps merely
# sourcing _lib.sh (a unit spec, or a wrapper sourced to test its
# functions) free of any tee redirect or EXIT-trap clobbering.
