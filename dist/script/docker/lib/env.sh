#!/usr/bin/env bash
#
# env.sh - .env file loader.
#
# Split out from _lib.sh in

# Guard against double-sourcing.
if [[ -n "${_DOCKER_LIB_ENV_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_ENV_SOURCED=1

_has_wrapper_env() {
  [[ -n "${_wrapper_child_env[*]+x}" && "${_wrapper_child_env[*]@a}" == *A* ]]
}

_with_wrapper_env() {
  if ! _has_wrapper_env; then
    "$@"
    return
  fi
  (
    local _le_key
    local -a _le_line=()
    for _le_key in "${!_wrapper_child_env[@]}"; do
      [[ "${_le_key}" == FILE_PATH ]] && continue
      _le_line+=("${_le_key}=${_wrapper_child_env[${_le_key}]}")
    done
    if [[ -n "${_wrapper_child_env[FILE_PATH]+x}" ]]; then
      set -- env "FILE_PATH=${_wrapper_child_env[FILE_PATH]}" bash -o pipefail -c '"$@"' bash "$@"
    fi
    if (( ${#_le_line[@]} )); then
      local -x "${_le_line[@]}" || exit 1
    fi
    "$@"
  )
}

_env_scan_word() {
  local _esw_text="${1}" _esw_outer="${2}" _esw_nested="${5}"
  local -n _esw_match="${3}" _esw_value="${4}"
  local _esw_double="" _esw_single="" _esw_hit="" _esw_part="" _esw_tilde=1
  _esw_value=""
  while [[ -n "${_esw_text}" ]]; do
    if [[ -n "${_esw_nested}" && -z "${_esw_double}${_esw_single}" && "${_esw_text}" == '}'* ]]; then
      _esw_match="${1:0:${#1}-${#_esw_text}+1}"
      return 0
    fi
    _esw_part=""
    if [[ "${_esw_text}" == \"* || ( -z "${_esw_outer}${_esw_double}" && "${_esw_text}" == \$\"* ) ]]; then
      _esw_hit="${_esw_text:0:1}"
      [[ "${_esw_hit}" == '$' ]] && _esw_hit+='"'
      if [[ -n "${_esw_double}" ]]; then
        _esw_double=""
      else
        _esw_double=1
      fi
    elif [[ -z "${_esw_double}" && "${_esw_text}" == \'* ]]; then
      if [[ -n "${_esw_outer}" ]]; then
        _esw_hit="'"
        _esw_part="'"
        if [[ -n "${_esw_single}" ]]; then
          _esw_single=""
        else
          _esw_single=1
        fi
      else
        [[ "${_esw_text}" =~ ^\'([^\']*)\' ]] || return 1
        _esw_hit="${BASH_REMATCH[0]}"
        _esw_part="${BASH_REMATCH[1]}"
      fi
    else
      _env_value_next "${_esw_text}" "${_esw_outer}${_esw_double}" _esw_hit _esw_part \
        "${_esw_nested}" "${_esw_tilde}" "${_esw_outer}" || return 1
    fi
    _esw_tilde=""
    [[ "${_esw_hit}" == : && -z "${_esw_double}" ]] && _esw_tilde=1
    _esw_value+="${_esw_part}"
    _esw_text="${_esw_text:${#_esw_hit}}"
  done
  [[ -z "${_esw_nested}${_esw_double}" ]]
}

_env_expansion() {
  local _ee_name="${1}" _ee_op="${2}" _ee_set _ee_tail="" _ee_word=""
  local -n _ee_match="${3}" _ee_value="${4}"
  if _has_wrapper_env && [[ -n "${_wrapper_child_env[${_ee_name}]+x}" ]]; then
    _ee_value="${_wrapper_child_env[${_ee_name}]}"
    _ee_set=x
  elif [[ "${_ee_name}" == LC_ALL ]]; then
    _ee_value="${_epl_locale}"
    _ee_set="${_epl_locale_set}"
  else
    _ee_value="${!_ee_name-}"
    _ee_set="${!_ee_name+x}"
  fi
  if [[ "${_ee_op}" == *[+-] ]]; then
    _env_scan_word "${5}" "${6}" _ee_tail _ee_word word || return 1
    _ee_match+="${_ee_tail}"
    if [[ "${_ee_op}" == :* && -z "${_ee_value}" ]]; then
      _ee_set=""
    fi
    if [[ "${_ee_op}" == *+ ]]; then
      _ee_value="${_ee_set:+${_ee_word}}"
    elif [[ -z "${_ee_set}" ]]; then
      _ee_value="${_ee_word}"
    fi
  fi
}

_env_value_next() {
  local _evn_text="${1}" _evn_quoted="${2}" _evn_nested="${5}" _evn_tilde="${6}" _evn_outer="${7}"
  local -n _evn_match="${3:?}" _evn_value="${4:?}"
  if [[ -z "${_evn_quoted}${_evn_nested}" && "${_evn_text}" =~ ^[[:space:]]+(\#.*)?$ ]]; then
    _evn_match="${_evn_text}"
    _evn_value=""
  elif [[ -n "${_evn_tilde}" && -z "${_evn_quoted}" && "${_evn_text}" == '~'* ]]; then
    _evn_match='~'
    if [[ "${_evn_text}" =~ ^\~(/|:|$) || ( -n "${_evn_nested}" && "${_evn_text}" == '~}'* ) ]]; then
      _evn_value="${HOME}"
    elif [[ "${_evn_text}" =~ ^\~[[:alnum:]_.+-] ]]; then
      return 1
    else
      _evn_value='~'
    fi
  elif [[ -z "${_evn_quoted}" && "${_evn_text}" == \$\'* ]]; then
    [[ "${_evn_text}" =~ ^\$\'(([^\'\\]|\\.)*)\' ]] || return 1
    _evn_match="${BASH_REMATCH[0]}"
    local _evn_fmt="${BASH_REMATCH[1]//\\\'/\'}"
    # shellcheck disable=SC2059
    printf -v _evn_value -- "${_evn_fmt//\%/%%}"
  elif [[ "${_evn_text}" =~ ^[^\\\$\"\'\}:[:space:]]+ ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${_evn_match}"
  elif [[ "${_evn_text}" =~ ^\\([\\\"\$\`]) || ( -z "${_evn_quoted}" && "${_evn_text}" =~ ^\\(.) ) \
      || ( -n "${_evn_nested}" && -n "${_evn_outer}" && "${_evn_text}" =~ ^\\(\}) ) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${BASH_REMATCH[1]}"
  elif [[ "${_evn_text}" =~ ^\$\{([A-Za-z_][A-Za-z0-9_]*)(\}|:?[+-]) || "${_evn_text}" =~ ^\$([A-Za-z_][A-Za-z0-9_]*) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _env_expansion "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]-}" _evn_match _evn_value \
      "${_evn_text:${#_evn_match}}" "${_evn_quoted}"
  elif [[ "${_evn_text}" == \$\{* || "${_evn_text}" == \$\(\(* || "${_evn_text}" =~ ^\$[0-9#@*?!\$-] || "${_evn_text}" == \\ ]]; then
    return 1
  else
    _evn_match="${_evn_text:0:1}"
    _evn_value="${_evn_match}"
  fi
}

_env_parse_line() {
  local _epl_locale="${LC_ALL-}" _epl_locale_set="${LC_ALL+x}" _epl_match=""
  local LC_ALL=C
  local -n _epl_key="${2}" _epl_value="${3}"
  _epl_key=""
  [[ "${1}" =~ ^[[:space:]]*(\#.*)?$ ]] && return 0
  [[ "${1}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || return 1
  _epl_key="${BASH_REMATCH[2]}"
  _env_scan_word "${BASH_REMATCH[3]}" "" _epl_match _epl_value ""
}

_env_checked_line() {
  if ! _env_parse_line "${2}" "${3}" "${4}"; then
    _log_err compose env_line_invalid \
      "display=${1}: invalid KEY=VALUE line: ${2}. Supported expansions: \${X}, \$X, \${X:-word}, \${X-word}, \${X:+word}, \${X+word}" \
      "file=${1}"
    return 1
  fi
}

_load_env() {
  local _le_file="${1:?_load_env requires an env file path}" _le_line _le_key="" _le_value=""
  set -- "${1}" "${2-}" 0 "" "${3-}"
  # shellcheck disable=SC2094
  while LC_ALL=C IFS= read -r _le_line || [[ -n "${_le_line}" ]]; do
    if [[ -n "${2}" ]]; then
      set -- "${1}" "${2}" "$((${3} + 1))" "${4}"
      if ! _env_parse_line "${_le_line}" _le_key _le_value; then
        if [[ -z "${_le_key}" ]]; then
          _log_err compose env_line_invalid "display=${_le_file}:${3}: expected KEY=VALUE"
          return 1
        fi
        set -- "${1}" "${2}" "${3}" "${4}${4:+, }${3}"
        continue
      fi
    else
      _env_checked_line "${_le_file}" "${_le_line}" _le_key _le_value || return 1
    fi
    [[ -n "${_le_key}" ]] || continue
    if [[ -n "${5-}" && ( "${_le_key}" =~ ^(DRY_RUN|FILE_PATH|_LANG|PASSTHROUGH|ORIG_ARGV|_wrapper_child_env)$ ||
        "${5}" =~ (^|$'\n')declare\ -[^[:space:]]+\ ${_le_key}(=|$|$'\n') ) ]]; then
      _wrapper_child_env["${_le_key}"]="${_le_value}"
      continue
    fi
    export "${_le_key}=${_le_value}" || return 1
  done < "${_le_file}" || return 1
  if [[ -n "${2}" ]]; then
    printf -v "${2}" '%s' "${4}"
  fi
}

_load_env_optional() {
  local _env_file="${1:?_load_env_optional requires an env file path}"
  [[ -f "${_env_file}" ]] || return 0
  declare -gA _wrapper_child_env=()
  _load_env "${_env_file}" "" "${2-}"
}

# _env_file_value <env_file> <key> <outvar>
#
# The LAST `<key>=<value>` assignment in a generated env file, empty when
# the file or the key is absent.
#
# Deliberately not `source`: this answers a question ABOUT the file (what
# does it currently record?) rather than importing it. Sourcing would
# answer with whatever the caller's environment already exports when the
# key is absent, which is the opposite of what a "what is recorded here"
# question means -- and it would import a whole file's worth of exports to
# read one key.
_env_file_value() {
  local _file="${1:?_env_file_value requires a file}"
  local _key="${2:?_env_file_value requires a key}"
  local -n _efv_out="${3:?_env_file_value requires an outvar}"
  _efv_out=""
  [[ -f "${_file}" ]] || return 0
  local _line
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    [[ "${_line}" == "${_key}="* ]] || continue
    _env_parse_line "${_line}" _key _efv_out || _efv_out=""
  done < "${_file}"
  return 0
}
