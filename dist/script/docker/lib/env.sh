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

_env_value_next() {
  local _evn_text="${1}" _evn_quoted="${2}"
  local -n _evn_match="${3:?}" _evn_value="${4:?}"
  if [[ -z "${_evn_quoted}" && "${_evn_text}" =~ ^[[:space:]]+(\#.*)?$ ]]; then
    _evn_match="${_evn_text}"
    _evn_value=""
  elif [[ "${_evn_text}" =~ ^[^\\\$[:space:]]+ ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${_evn_match}"
  elif [[ "${_evn_text}" =~ ^\\([\\\"\$\`]) || ( -z "${_evn_quoted}" && "${_evn_text}" =~ ^\\(.) ) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${BASH_REMATCH[1]}"
  elif [[ "${_evn_text}" =~ ^\$\{([A-Za-z_][A-Za-z0-9_]*)\} || "${_evn_text}" =~ ^\$([A-Za-z_][A-Za-z0-9_]*) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    if [[ "${BASH_REMATCH[1]}" == LC_ALL ]]; then
      _evn_value="${5}"
    else
      _evn_value="${!BASH_REMATCH[1]-}"
    fi
  else
    _evn_match="${_evn_text:0:1}"
    _evn_value="${_evn_match}"
  fi
}

_env_value_decode() {
  local _evd_text="${1-}" _evd_quoted="" _evd_acc="" _evd_hit="" _evd_part=""
  local -n _evd_out="${2:?_env_value_decode requires an outvar}"
  if [[ "${_evd_text}" =~ ^\'([^\']*)\'[[:space:]]*(\#.*)?$ ]]; then
    _evd_out="${BASH_REMATCH[1]}"
    return 0
  elif [[ "${_evd_text}" =~ ^\$\'(.*)\'$ ]]; then
    _evd_text="${BASH_REMATCH[1]}"
    _evd_text="${_evd_text//\\\'/\'}"
    # shellcheck disable=SC2059
    printf -v _evd_out -- "${_evd_text//\%/%%}"
    return 0
  elif [[ "${_evd_text}" =~ ^\"(([^\"\\]|\\.)*)\"[[:space:]]*(\#.*)?$ ]]; then
    _evd_text="${BASH_REMATCH[1]}"
    _evd_quoted=1
  else
    if [[ "${_evd_text}" =~ ^\~(/|$) ]]; then
      _evd_acc="${HOME}"
      _evd_text="${_evd_text#\~}"
    fi
  fi
  while [[ -n "${_evd_text}" ]]; do
    _env_value_next "${_evd_text}" "${_evd_quoted}" _evd_hit _evd_part "${3}"
    _evd_acc+="${_evd_part}"
    _evd_text="${_evd_text:${#_evd_hit}}"
  done
  _evd_out="${_evd_acc}"
}

_env_parse_line() {
  local LC_ALL=C
  local -n _epl_key="${2}" _epl_value="${3}"
  _epl_key=""
  [[ "${1}" =~ ^[[:space:]]*(\#.*)?$ ]] && return 0
  [[ "${1}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]] || return 1
  _epl_key="${BASH_REMATCH[2]}"
  _env_value_decode "${BASH_REMATCH[3]}" _epl_value "${4}"
}

_load_env() {
  local _le_file="${1:?_load_env requires an env file path}" _le_line _le_key="" _le_value=""
  while LC_ALL=C IFS= read -r _le_line || [[ -n "${_le_line}" ]]; do
    if ! _env_parse_line "${_le_line}" _le_key _le_value "${LC_ALL-}"; then
      _log_err compose env_line_invalid \
        "display=${_le_file}: not a KEY=VALUE line: ${_le_line}" "file=${_le_file}"
      return 1
    fi
    [[ -n "${_le_key}" ]] || continue
    export "${_le_key}=${_le_value}"
  done < "${_le_file}"
}

_load_env_optional() {
  local _env_file="${1:?_load_env_optional requires an env file path}"
  [[ -f "${_env_file}" ]] || return 0
  _load_env "${_env_file}"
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
    [[ "${_line}" == "${_key}="* ]] && _efv_out="${_line#*=}"
  done < "${_file}"
  return 0
}
