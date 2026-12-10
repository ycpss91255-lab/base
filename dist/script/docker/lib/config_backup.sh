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

_config_backup_place() {
  local _src="${1:?}" _dst="${2:?}" _tmp _rc=0
  _tmp="$(mktemp "${_src}.bak.0.XXXXXX" 2>/dev/null)" || return 1
  if ! cp --preserve=mode -- "${_src}" "${_tmp}" || ! cmp -s -- "${_src}" "${_tmp}"; then
    rm -f -- "${_tmp}"
    return 1
  fi
  if ! ln -T -- "${_tmp}" "${_dst}" 2>/dev/null; then
    _config_backup_create "${_tmp}" "${_dst}" || _rc=$?
  fi
  rm -f -- "${_tmp}"
  return "${_rc}"
}

_config_backup_create() {
  local _from="${1:?}" _dst="${2:?}"
  ( umask 077; set -C; : > "${_dst}" ) 2>/dev/null || { [[ -e "${_dst}" || -L "${_dst}" ]] && return 2; return 1; }
  if ! cat -- "${_from}" > "${_dst}" || ! cmp -s -- "${_from}" "${_dst}" \
      || ! chmod --reference="${_from}" -- "${_dst}"; then
    rm -f -- "${_dst}"
    return 1
  fi
}

_config_backup_remove() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}" _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _dst
  _config_backup "${_service}" "${_src}" "${3:-0}" || return 1
  _dst="$(_config_backup_path "${_src}")"
  if ! _config_backup_is_copy "${_src}" "${_dst}" || ! rm -f -- "${_src}"; then
    _config_backup_failed "${_service}" "${_src}" "${_dst}"
    return 1
  fi
}

_config_backup() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _src="${2:?"${FUNCNAME[0]}: missing file"}"
  local _quiet="${3:-0}" _dst _rc=2
  while (( _rc == 2 )); do
    _dst="$(_config_backup_path "${_src}")" || return 1
    ! _config_backup_is_copy "${_src}" "${_dst}" || break
    _rc=2
    if [[ -e "${_dst}" && ! -f "${_dst}" ]]; then
      _rc=1
    elif [[ ! -e "${_dst}" && ! -L "${_dst}" ]]; then
      _rc=0
      _config_backup_place "${_src}" "${_dst}" || _rc=$?
    fi
    if (( _rc == 1 )); then
      _config_backup_failed "${_service}" "${_src}" "${_dst}"
      return 1
    fi
  done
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

_SETUP_LOCK_FD=""

_setup_unlock() {
  [[ -n "${_SETUP_LOCK_FD}" ]] || return 0
  exec {_SETUP_LOCK_FD}<&-
  _SETUP_LOCK_FD=""
}

_setup_lock_message() {
  case "${_LANG:-en}:${1:?}" in
    zh-TW:busy) printf '另一個 setup 正在寫入 %s，等了 %s 秒仍沒有完成，所以這次沒有寫入任何檔案。等它完成後再重新執行' "$2" "$3" ;;
    zh-CN:busy) printf '另一个 setup 正在写入 %s，等了 %s 秒仍没有完成，所以这次没有写入任何文件。等它完成后再重新执行' "$2" "$3" ;;
    ja:busy) printf '別の setup が %s に書き込み中で、%s 秒待っても終わらないため、何も書き込みませんでした。完了してから、もう一度実行してください' "$2" "$3" ;;
    *:busy) printf 'another setup is still writing %s after %s seconds; nothing was written. Wait for it to finish and re-run' "$2" "$3" ;;
    zh-TW:*) printf '無法鎖住 %s（沒有 flock，或檔案系統不支援）。指令照常繼續，請不要同時執行兩個 setup' "$2" ;;
    zh-CN:*) printf '无法锁住 %s（没有 flock，或文件系统不支持）。命令照常继续，请不要同时执行两个 setup' "$2" ;;
    ja:*) printf '%s をロックできません（flock がないか、ファイルシステムが対応していません）。処理は続けますが、setup を同時に 2 つ実行しないでください' "$2" ;;
    *) printf '%s cannot be locked (no flock, or the filesystem does not support it). This command goes on; do not run two setups at the same time' "$2" ;;
  esac
}

_setup_lock() {
  local _dir="${1:?"${FUNCNAME[0]}: missing dir"}" _wait="${_SETUP_LOCK_WAIT:-60}" _end _rc=1
  _end=$(( SECONDS + _wait ))
  if { exec {_SETUP_LOCK_FD}< "${_dir}"; } 2>/dev/null; then
    while (( _rc == 1 )); do
      _rc=0
      flock -n "${_SETUP_LOCK_FD}" 2>/dev/null || _rc=$?
      (( _rc != 0 )) || return 0
      (( _rc == 1 && SECONDS < _end )) || break
      sleep 0.2
    done
    _setup_unlock
  else
    _SETUP_LOCK_FD="" _rc=71
  fi
  if (( _rc == 1 )); then
    _log_err setup setup_locked "display=$(_setup_lock_message busy "${_dir}" "${_wait}")" "path=${_dir}"
    return 1
  fi
  _log_warn setup setup_lock_unavailable "display=$(_setup_lock_message none "${_dir}")" "path=${_dir}"
}

_reset_conf_backup() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}"
  local _root="${2:?"${FUNCNAME[0]}: missing repo root"}"
  local _quiet="${3:-0}" _target
  while IFS= read -r _target; do
    _config_backup "${_service}" "${_target}" "${_quiet}" || return 1
  done < <(_reset_conf_backup_targets "${_root}")
}
