#!/usr/bin/env bash

if [[ -n "${_DOCKER_LIB_UPGRADE_HANDOVER_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_UPGRADE_HANDOVER_SOURCED=1

_upgrade_head_is_merge() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}" _prefix="${2:?"${FUNCNAME[0]}: missing subtree prefix"}"
  local _dir _side
  git -C "${_root}" cat-file -e "HEAD^1:./${_prefix}" 2>/dev/null || return 1
  _dir="$(git -C "${_root}" rev-parse --show-prefix 2>/dev/null)${_prefix}"
  _side="$(git -C "${_root}" log -1 --format=%B "HEAD^2" -- 2>/dev/null)" || return 1
  [[ $'\n'"${_side}"$'\n' == *$'\n'"git-subtree-dir: ${_dir}"$'\n'* ]]
}

_upgrade_state() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}" _prefix="${2:?"${FUNCNAME[0]}: missing subtree prefix"}"
  if [[ "${_WRAPPER_VERB:-}" == upgrade ]]; then
    _upgrade_head_is_merge "${_root}" "${_prefix}" || return 2
    return 0
  fi
  ! _upgrade_head_is_merge "${_root}" "${_prefix}" || return 2
  return 1
}

_upgrade_is_running() {
  [[ -n "${_BASE_UPGRADE_RUNNING:-}" ]]
}

_upgrade_detect() {
  local _rc=0
  _upgrade_state "$@" || _rc=$?
  unset _BASE_UPGRADE_RUNNING
  case "${_rc}" in
    0) export _BASE_UPGRADE_RUNNING=upgrade ;;
    2) export _BASE_UPGRADE_RUNNING=unknown ;;
  esac
}

_upgrade_apply_moves_files() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}"
  [[ ! -f "${_root}/.env.generated" ]] && grep -q '^SETUP_CONF_HASH=' "${_root}/.env" 2>/dev/null
}

_upgrade_apply_deferred_notice() {
  local _message
  case "${_LANG:-en}" in
    zh-TW) _message="升級期間不執行 setup apply，因為它會搬移你自己的檔案，升級失敗時就無法還原。產生的檔案還沒更新；下一次 just docker build、run 或 setup apply 會處理" ;;
    zh-CN) _message="升级期间不执行 setup apply，因为它会移动你自己的文件，升级失败时就无法还原。生成的文件还没更新；下一次 just docker build、run 或 setup apply 会处理" ;;
    ja) _message="アップグレード中は setup apply を実行しません。あなた自身のファイルを移動するため、失敗時に元へ戻せなくなるからです。生成ファイルはまだ更新されていません。次の just docker build、run、setup apply が処理します" ;;
    *) _message="setup apply does not run during an upgrade, because it would move files of your own that a failed upgrade could not put back. The generated files are not updated yet; the next just docker build, run or setup apply does it" ;;
  esac
  _log_warn "${1:?"${FUNCNAME[0]}: missing service"}" setup_apply_deferred \
    "display=${_message}" "upgrade_state=${_BASE_UPGRADE_RUNNING:-}"
}

_upgrade_source_sum() {
  local _sum
  _sum="$(sha256sum < "${1:?"${FUNCNAME[0]}: missing file"}" 2>/dev/null)" || return 1
  printf '%s' "${_sum%% *}"
}

_upgrade_source_record() {
  local _path
  _path="$(git -C "${1:?"${FUNCNAME[0]}: missing repo root"}" rev-parse --git-path \
    "base-converted${2:?"${FUNCNAME[0]}: missing source"}" 2>/dev/null)" || return 1
  [[ "${_path}" == /* ]] || _path="${1%/}/${_path}"
  printf '%s' "${_path}"
}

_upgrade_keeps_source() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}" _src="${2:?"${FUNCNAME[0]}: missing source"}"
  _upgrade_is_running && ! git -C "${_root}" ls-files --error-unmatch -- "${_src}" > /dev/null 2>&1
}

_upgrade_source_keep() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}" _src="${2:?"${FUNCNAME[0]}: missing source"}" _record
  _record="$(_upgrade_source_record "${_root}" "${_src}")" || return 0
  { _upgrade_source_sum "${_root}/${_src}" > "${_record}"; } 2>/dev/null || rm -f -- "${_record}"
}

_upgrade_sources_notice() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}" _root="${2:?"${FUNCNAME[0]}: missing repo root"}"
  local _src _dst _message
  _upgrade_is_running || return 0
  while IFS=$'\t' read -r _src _dst; do
    [[ -f "${_root}/${_src}" && -f "${_root}/${_dst}" ]] || continue
    if ! _upgrade_source_is_converted "${_root}" "${_src}" "${_dst}"; then
      _upgrade_source_ignored_notice "${_service}" "${_root}/${_src}" "${_root}/${_dst}"
      continue
    fi
    case "${_LANG:-en}" in
      zh-TW) _message="${_src} 已轉換成 ${_dst}，之後以 ${_dst} 為準，要改設定請改它。升級期間不會動 ${_src}；下一次 just docker build、run 或 setup apply 會把它移成備份" ;;
      zh-CN) _message="${_src} 已转换成 ${_dst}，之后以 ${_dst} 为准，要改设置请改它。升级期间不会动 ${_src}；下一次 just docker build、run 或 setup apply 会把它移成备份" ;;
      ja) _message="${_src} を ${_dst} に変換しました。今後は ${_dst} が有効なので、設定はそちらを変更してください。アップグレード中は ${_src} に触れません。次の just docker build、run、setup apply がバックアップへ移します" ;;
      *) _message="MIGRATION: ${_src} was converted to ${_dst}, which is in effect from now on; change settings there. ${_src} is not touched during the upgrade; the next just docker build, run or setup apply moves it to a backup" ;;
    esac
    _log_warn "${_service}" upgrade_source_kept "display=${_message}" "path=${_root}/${_src}" \
      "target=${_root}/${_dst}" "upgrade_state=${_BASE_UPGRADE_RUNNING:-}"
  done < <(_ini_to_toml_conversions)
}

_upgrade_source_is_converted() {
  local _root="${1:?}" _src="${2:?}" _dst="${3:?}" _record _dir _rc=1
  if _record="$(_upgrade_source_record "${_root}" "${_src}")" && [[ -s "${_record}" ]]; then
    [[ "$(cat -- "${_record}")" == "$(_upgrade_source_sum "${_root}/${_src}")" ]]
    return
  fi
  _dir="$(mktemp -d)" || return 1
  if _ini_to_toml_convert "${_root}/${_src}" "${_dir}/toml" > /dev/null 2>&1 \
      && cmp -s -- "${_dir}/toml" "${_root}/${_dst}"; then
    _rc=0
  fi
  rm -rf -- "${_dir}"
  return "${_rc}"
}

_upgrade_source_ignored_notice() {
  local _service="${1:?}" _src="${2:?}" _dst="${3:?}" _message
  case "${_LANG:-en}" in
    zh-TW) _message="目前生效的是 ${_dst##*/}，${_src} 不會被讀取，內容也和轉換時不同。請把需要的設定寫到 ${_dst##*/}，再刪除 ${_src##*/}" ;;
    zh-CN) _message="目前生效的是 ${_dst##*/}，${_src} 不会被读取，内容也和转换时不同。请把需要的设置写到 ${_dst##*/}，再删除 ${_src##*/}" ;;
    ja) _message="有効なのは ${_dst##*/} です。${_src} は読み込まれず、内容も変換時と異なります。必要な設定を ${_dst##*/} に書いてから ${_src##*/} を削除してください" ;;
    *) _message="${_dst##*/} is in effect; ${_src} is not read and differs from what was converted. Put the settings you need in ${_dst##*/}, then delete ${_src##*/}" ;;
  esac
  _log_warn "${_service}" upgrade_source_ignored "display=${_message}" "path=${_src}" "target=${_dst}"
}

_upgrade_source_retire() {
  local _service="${1:?}" _file="${2:?}" _target="${3:?}" _message
  if _config_backup_remove "${_service}" "${_file}" >&2; then
    return 0
  fi
  case "${_LANG:-en}" in
    zh-TW) _message="${_file} 還留在原處。這次的指令照常繼續，使用 ${_target##*/} 的設定；排除上面的問題後，下一次 build、run 或 setup apply 會再試一次" ;;
    zh-CN) _message="${_file} 还留在原处。这次的命令照常继续，使用 ${_target##*/} 的设置；排除上面的问题后，下一次 build、run 或 setup apply 会再试一次" ;;
    ja) _message="${_file} は元の場所に残っています。このコマンドは ${_target##*/} の設定で続行します。上の問題を解決すると、次の build、run、setup apply がもう一度試します" ;;
    *) _message="${_file} stays where it is. This command goes on with the settings in ${_target##*/}; once the problem above is fixed, the next build, run or setup apply tries again" ;;
  esac
  _log_warn "${_service}" upgrade_source_not_moved "display=${_message}" "path=${_file}"
}

_upgrade_sources_pending() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo root"}" _src _dst
  while IFS=$'\t' read -r _src _dst; do
    [[ -f "${_root}/${_src}" && -f "${_root}/${_dst}" ]] || continue
    ! _upgrade_source_is_converted "${_root}" "${_src}" "${_dst}" || return 0
  done < <(_ini_to_toml_conversions)
  return 1
}

_upgrade_sources_finish() {
  local _service="${1:?"${FUNCNAME[0]}: missing service"}" _root="${2:?"${FUNCNAME[0]}: missing repo root"}"
  local _retire="${3:-1}" _src _dst
  _root="${_root%/}"
  ! _upgrade_is_running || return 0
  while IFS=$'\t' read -r _src _dst; do
    [[ -f "${_root}/${_src}" && -f "${_root}/${_dst}" ]] || continue
    if ! _upgrade_source_is_converted "${_root}" "${_src}" "${_dst}"; then
      _upgrade_source_ignored_notice "${_service}" "${_root}/${_src}" "${_root}/${_dst}"
    elif (( _retire )); then
      _upgrade_source_retire "${_service}" "${_root}/${_src}" "${_dst}"
    fi
  done < <(_ini_to_toml_conversions)
}
