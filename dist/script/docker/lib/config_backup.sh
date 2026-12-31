#!/usr/bin/env bash

if [[ -n "${_DOCKER_LIB_CONFIG_BACKUP_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_CONFIG_BACKUP_SOURCED=1

_config_backup_is_copy() {
  [[ -f "${2:?}" && ! -L "$2" && ! "$2" -ef "${1:?}" ]] && cmp -s -- "$1" "$2"
}

_config_backup_existing() {
  local _src="${1:?"${FUNCNAME[0]}: missing file"}" _f _suffix
  local _base="${2:-${_src}}"
  for _f in "${_base}.bak" "${_base}".bak.[0-9]*; do
    _suffix="${_f#"${_base}.bak."}"
    if [[ "${_f}" != "${_base}.bak" && ! "${_suffix}" =~ ^[0-9]+$ ]]; then
      continue
    fi
    if _config_backup_is_copy "${_src}" "${_f}"; then
      printf '%s\n' "${_f}"
      return 0
    fi
  done
  return 1
}

_config_backup_path() {
  local _src="${1:?"${FUNCNAME[0]}: missing file"}"
  local _base="${2:-${_src}}" _dst _n=0
  if _dst="$(_config_backup_existing "${_src}" "${_base}")"; then
    printf '%s\n' "${_dst}"
    return 0
  fi
  _dst="${_base}.bak"
  while [[ -f "${_dst}" || -L "${_dst}" ]]; do
    _n=$(( _n + 1 ))
    _dst="${_base}.bak.${_n}"
  done
  printf '%s\n' "${_dst}"
}

_config_backup_message() {
  local _src="${1:?"${FUNCNAME[0]}: missing file"}"
  local _dst="${2:?"${FUNCNAME[0]}: missing backup"}"
  local _restore
  printf -v _restore 'cp -- %q %q' "${_dst}" "${_src}"
  case "${_LANG:-en}" in
    zh-TW) printf '%s 的備份在 %s；還原指令：%s\n' "${_src##*/}" "${_dst}" "${_restore}" ;;
    zh-CN) printf '%s 的备份在 %s；还原命令：%s\n' "${_src##*/}" "${_dst}" "${_restore}" ;;
    ja) printf '%s のバックアップは %s です。復元コマンド: %s\n' "${_src##*/}" "${_dst}" "${_restore}" ;;
    *) printf '%s is backed up at %s; to restore it: %s\n' "${_src##*/}" "${_dst}" "${_restore}" ;;
  esac
}

_config_backup_notice() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _dst="${3:?"${FUNCNAME[0]}: missing backup"}"
  _log_info "${_service}" conf_backed_up \
    "display=$(_config_backup_message "${_src}" "${_dst}")" \
    "path=${_src}" "backup=${_dst}"
}

_config_backup_failed() {
  local _message
  case "${_LANG:-en}" in
    zh-TW) _message="無法把 ${2} 備份到 ${3}；${2} 沒有變更" ;;
    zh-CN) _message="无法把 ${2} 备份到 ${3}；${2} 没有更改" ;;
    ja) _message="${2} を ${3} にバックアップできませんでした。${2} は変更していません" ;;
    *) _message="could not back up ${2} to ${3}; ${2} was not changed" ;;
  esac
  _log_err "${1:?"${FUNCNAME[0]}: missing service"}" conf_backup_failed \
    "display=${_message}" "path=${2}" "backup=${3}"
}

_config_backup() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _quiet="${3:-0}" _dst
  _dst="$(_config_backup_path "${_src}" "${4:-${_src}}")" || return 1
  if ! _config_backup_is_copy "${_src}" "${_dst}"; then
    if [[ -e "${_dst}" || -L "${_dst}" ]]; then
      _config_backup_failed "${_service}" "${_src}" "${_dst}"
      return 1
    fi
    if ! cp --preserve=mode -- "${_src}" "${_dst}" \
        || ! cmp -s -- "${_src}" "${_dst}"; then
      rm -f -- "${_dst}" 2>/dev/null || true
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

_reset_conf_backup_notices() {
  local _target
  while IFS= read -r _target; do
    _config_backup_message "${_target}" "$(_config_backup_path "${_target}")"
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
