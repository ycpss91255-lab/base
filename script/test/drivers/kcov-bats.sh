#!/usr/bin/env bash

_stop_orphan_timers() {
  local _fd="${BASH_XTRACEFD:-}" _proc
  local -a _argv
  [[ "${_fd}" =~ ^[0-9]+$ && -n "${BATS_TEST_TIMEOUT:-}" ]] || return 0
  local _trace="/proc/$$/fd/${_fd}"
  [[ -p "${_trace}" ]] || return 0
  for _proc in /proc/[0-9]*; do
    [[ "${_proc}/fd/${_fd}" -ef "${_trace}" ]] || continue
    mapfile -d '' -t _argv 2>/dev/null < "${_proc}/cmdline" || continue
    [[ ${#_argv[@]} == 2 && "${_argv[0]}" == sleep && "${_argv[1]}" == "${BATS_TEST_TIMEOUT}" ]] || continue
    grep -qzxF "_KCOV_BATS_PID=$$" "${_proc}/environ" 2>/dev/null || continue
    kill -TERM "${_proc##*/}" 2>/dev/null || true
  done
}

_rc=0
_KCOV_BATS_PID=$$ bats "$@" || _rc=$?
_stop_orphan_timers
exit "${_rc}"
