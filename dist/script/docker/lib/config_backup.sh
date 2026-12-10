#!/usr/bin/env bash

if [[ -n "${_DOCKER_LIB_CONFIG_BACKUP_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_CONFIG_BACKUP_SOURCED=1

_config_backup_is_copy() {
  [[ -f "${2:?}" && ! -L "$2" && ! "$2" -ef "${1:?}" ]] || return 1
  [[ "$(stat -c %h -- "$2" 2>/dev/null)" == 1 ]] && cmp -s -- "$1" "$2"
}

_config_backup_path() {
  local _src="${1:?"${FUNCNAME[0]}: missing file"}"
  local _dst="${_src}.bak" _n=0
  while [[ -L "${_dst}" || -f "${_dst}" ]] && ! _config_backup_is_copy "${_src}" "${_dst}"; do
    _n=$(( _n + 1 ))
    _dst="${_src}.bak.${_n}"
  done
  printf '%s\n' "${_dst}"
}

_config_backup_free_path() {
  local _src="${1:?"${FUNCNAME[0]}: missing file"}"
  local _dst="${_src}.bak" _n=0
  while [[ -e "${_dst}" || -L "${_dst}" ]]; do
    _n=$(( _n + 1 ))
    _dst="${_src}.bak.${_n}"
  done
  printf '%s\n' "${_dst}"
}

_config_backup_notice() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _dst="${3:?"${FUNCNAME[0]}: missing backup"}"
  local _restore _message
  printf -v _restore 'cp -- %q %q' "${_dst}" "${_src}"
  case "${_LANG:-en}" in
    zh-TW) _message="${_src##*/} 的備份在 ${_dst}；還原指令：${_restore}" ;;
    zh-CN) _message="${_src##*/} 的备份在 ${_dst}；还原命令：${_restore}" ;;
    ja) _message="${_src##*/} のバックアップは ${_dst} です。復元コマンド: ${_restore}" ;;
    *) _message="${_src##*/} is backed up at ${_dst}; to restore it: ${_restore}" ;;
  esac
  _log_info "${_service}" conf_backed_up \
    "display=${_message}" "path=${_src}" "backup=${_dst}"
}

_config_backup_failed() {
  _log_err "${1:?"${FUNCNAME[0]}: missing service"}" conf_backup_failed \
    "display=could not back up ${2} to ${3}; ${2} was not changed" \
    "path=${2}" "backup=${3}"
}

_config_backup() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _quiet="${3:-0}" _dst
  _dst="$(_config_backup_path "${_src}")" || return 1
  if [[ ! -f "${_dst}" ]]; then
    if [[ -e "${_dst}" || -L "${_dst}" ]]; then
      _config_backup_failed "${_service}" "${_src}" "${_dst}"
      return 1
    fi
    if ! cp -- "${_src}" "${_dst}"; then
      rm -f -- "${_dst}"
      _config_backup_failed "${_service}" "${_src}" "${_dst}"
      return 1
    fi
  fi
  (( _quiet )) || _config_backup_notice "${_service}" "${_src}" "${_dst}"
}

_reset_conf_backup_targets() {
  local _root="${1%/}"
  local _target
  for _target in "${_root}/setup.toml" "${_root}/.env" "${_root}/.env.generated"; do
    if [[ -f "${_target}" ]]; then
      printf '%s\n' "${_target}"
    fi
  done
}

_reset_conf_backup_plan() {
  local _target
  while IFS= read -r _target; do
    printf '  %s (backup → %s)\n' "${_target}" "$(_config_backup_path "${_target}")"
  done < <(_reset_conf_backup_targets "$1")
}

_reset_conf_backup() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _root="${2:?"${FUNCNAME[0]}: missing repo root"}"
  local _quiet="${3:-0}" _target
  while IFS= read -r _target; do
    _config_backup "${_service}" "${_target}" "${_quiet}" || return 1
  done < <(_reset_conf_backup_targets "${_root}")
}
