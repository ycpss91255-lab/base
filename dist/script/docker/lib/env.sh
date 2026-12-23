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
  elif [[ "${_evn_text}" =~ ^\\([\\\"\$\`]) || ( -z "${_evn_quoted}" && "${_evn_text}" =~ ^\\([^A-Za-z0-9_]) ) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${BASH_REMATCH[1]}"
  elif [[ "${_evn_text}" =~ ^\$\{([A-Za-z_][A-Za-z0-9_]*)\} || "${_evn_text}" =~ ^\$([A-Za-z_][A-Za-z0-9_]*) ]]; then
    _evn_match="${BASH_REMATCH[0]}"
    _evn_value="${!BASH_REMATCH[1]-}"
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
    _env_value_next "${_evd_text}" "${_evd_quoted}" _evd_hit _evd_part
    _evd_acc+="${_evd_part}"
    _evd_text="${_evd_text:${#_evd_hit}}"
  done
  _evd_out="${_evd_acc}"
}

_load_env() {
  local _le_file="${1:?_load_env requires an env file path}" _le_line _le_key _le_value
  while IFS= read -r _le_line || [[ -n "${_le_line}" ]]; do
    [[ "${_le_line}" =~ ^[[:space:]]*(\#.*)?$ ]] && continue
    if [[ ! "${_le_line}" =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      _log_err compose env_line_invalid \
        "display=${_le_file}: not a KEY=VALUE line: ${_le_line}" "file=${_le_file}"
      return 1
    fi
    _le_key="${BASH_REMATCH[2]}"
    _env_value_decode "${BASH_REMATCH[3]}" _le_value
    export "${_le_key}=${_le_value}"
  done < "${_le_file}"
}

# _load_env_optional sources the given env file when it is there, and does
# nothing at all when it is not.
#
# The distinction it draws is between a file that is MISSING and a file
# that is BROKEN. `.env.generated` is a configured consumer's
# interpolation cache: a self-managed checkout (base itself -- no
# `setup.toml`, no `.base/` subtree, a hand-authored compose.yaml) never
# writes one and never will, so its absence is that checkout's normal
# state and not an error to report. A file that EXISTS and fails to source
# still aborts the caller, exactly as _load_env does.
#
# One rule, not five. Every wrapper faces the same question, and the
# wrappers that answered it inline are the reason three of them answered
# it differently: build.sh and prune.sh guarded the source, stop / run /
# exec did not, so `just docker build` in a base checkout minted a project
# that `just docker stop` could not end.
#
# Tolerating the absence here is not deciding that the absence is fine.
# This function loads a file or does not; whether a checkout was entitled
# to that file is a question about the checkout, and it is asked where the
# missing values are actually consumed -- `_compute_project_name`
# (compose.sh) refuses to derive a project name for a CONFIGURED checkout
# whose cache is gone. Answering it here instead would refuse the
# best-effort readers too: prune.sh loads the cache for a WS_PATH it
# already has a fallback for.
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
