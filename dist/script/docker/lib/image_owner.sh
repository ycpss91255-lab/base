#!/usr/bin/env bash

if [[ -n "${_DOCKER_LIB_IMAGE_OWNER_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_IMAGE_OWNER_SOURCED=1

_image_owner_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd -P)"
# shellcheck source=dist/script/docker/lib/log.sh
source "${_image_owner_dir}/log.sh"
unset _image_owner_dir

_HELD_IMAGES=()
_HELD_REFS=()

_compose_lacks_image_owner() {
  [[ -f "$1" ]] && grep -q '^    build:$' "$1" && ! grep -qF 'base.image.checkout:' "$1"
}

_prepare_image_build() {
  BASE_CHECKOUT_ID="$(_checkout_id)"
  export BASE_CHECKOUT_ID
  _write_checkout_state "checkouts/${BASE_CHECKOUT_ID}"
  _atexit _report_held_images
  _hold_foreign_images "$@"
}

_image_owner_msg() {
  local _key="${1:?_image_owner_msg requires key}"
  case "${_LANG:-en}:${_key}" in
    zh-TW:kept) echo "以下映像不是這個 checkout build 的，但這裡的 build 會使用同樣的 tag，因此改用另一個 tag 保留：" ;;
    zh-CN:kept) echo "以下镜像不是这个 checkout build 的，但这里的 build 会使用同样的 tag，因此改用另一个 tag 保留：" ;;
    ja:kept) echo "次のイメージはこの checkout が build したものではありませんが、ここでの build が同じ tag を使うため、別の tag で残しました：" ;;
    *:kept) echo "This checkout did not build these images, and its builds reuse their tags, so they were kept under another tag:" ;;
    zh-TW:cleanup) echo "確定沒有人需要時，執行：" ;;
    zh-CN:cleanup) echo "确定没有人需要时，运行：" ;;
    ja:cleanup) echo "不要であれば次を実行してください：" ;;
    *:cleanup) echo "If nothing needs them, run:" ;;
    zh-TW:keep_failed) echo "無法保留這個 checkout 沒有 build 的映像 %s；%s 移走後 docker 可能會刪除它。" ;;
    zh-CN:keep_failed) echo "无法保留这个 checkout 没有 build 的镜像 %s；%s 移走后 docker 可能会删除它。" ;;
    ja:keep_failed) echo "この checkout が build していないイメージ %s を残せませんでした。%s が移ると docker が削除する可能性があります。" ;;
    *:keep_failed) echo "Could not keep image %s, which this checkout did not build; docker may drop it once %s moves." ;;
    zh-TW:left) echo "以下映像未刪除（手動刪除請用 docker rmi <tag>）：" ;;
    zh-CN:left) echo "以下镜像未删除（手动删除请用 docker rmi <tag>）：" ;;
    ja:left) echo "次のイメージは削除しませんでした（手動削除は docker rmi <tag>）：" ;;
    *:left) echo "Images not removed (remove manually with docker rmi <tag>):" ;;
    zh-TW:unrecorded) echo "沒有記錄由哪個目錄 build" ;;
    zh-CN:unrecorded) echo "没有记录由哪个目录 build" ;;
    ja:unrecorded) echo "build したディレクトリの記録なし" ;;
    *:unrecorded) echo "does not record which directory built it" ;;
    zh-TW:elsewhere) echo "由另一個目錄 build" ;;
    zh-CN:elsewhere) echo "由另一个目录 build" ;;
    ja:elsewhere) echo "別のディレクトリが build" ;;
    *:elsewhere) echo "built by another directory" ;;
    zh-TW:from) echo "由 %s build" ;;
    zh-CN:from) echo "由 %s build" ;;
    ja:from) echo "%s が build" ;;
    *:from) echo "built by %s" ;;
  esac
}

_image_reason() {
  case "${_LANG:-en}:$1" in
    zh-TW:unknown) echo "Docker 查詢失敗" ;;
    zh-CN:unknown) echo "Docker 查询失败" ;;
    ja:unknown) echo "Docker への照会に失敗しました" ;;
    *:unknown) echo "Docker query failed" ;;
    zh-TW:missing) echo "tag 不存在" ;;
    zh-CN:missing) echo "tag 不存在" ;;
    ja:missing) echo "tag が存在しません" ;;
    *:missing) echo "tag not found" ;;
    zh-TW:changed) echo "tag 指向的映像已改變" ;;
    zh-CN:changed) echo "tag 指向的镜像已改变" ;;
    ja:changed) echo "tag が指すイメージが変わりました" ;;
    *:changed) echo "tag now points to a different image" ;;
    zh-TW:unreadable) echo "無法讀取來源紀錄" ;;
    zh-CN:unreadable) echo "无法读取来源记录" ;;
    ja:unreadable) echo "ビルド元の記録を読み取れません" ;;
    *:unreadable) echo "could not read checkout record" ;;
    zh-TW:recent) echo "建立時間未達清理門檻" ;;
    zh-CN:recent) echo "创建时间未达到清理条件" ;;
    ja:recent) echo "作成から指定時間が経過していません" ;;
    *:recent) echo "image too recent for the cutoff" ;;
    zh-TW:record) echo "無相符的保留紀錄" ;;
    zh-CN:record) echo "无匹配的保留记录" ;;
    ja:record) echo "一致する保持記録がありません" ;;
    *:record) echo "no matching local record" ;;
    zh-TW:invalid) echo "無法換算 --until" ;;
    zh-CN:invalid) echo "无法换算 --until" ;;
    ja:invalid) echo "--until を解釈できません" ;;
    *:invalid) echo "could not parse --until" ;;
    zh-TW:hold) echo "無法確認是否已保留映像" ;;
    zh-CN:hold) echo "无法确认是否已保留镜像" ;;
    ja:hold) echo "イメージの保持を確認できません" ;;
    *:hold) echo "could not confirm image preservation" ;;
    zh-TW:skip) echo "略過清理" ;;
    zh-CN:skip) echo "跳过清理" ;;
    ja:skip) echo "削除をスキップしました" ;;
    *:skip) echo "skipping cleanup" ;;
    *) _image_owner_msg "$1" ;;
  esac
}

_image_query_warning() {
  _log_warn "$1" image_query_failed \
    "display=$(_image_reason unknown): $2 ($(_image_reason "${3:-skip}"))" "ref=$2"
}

_checkout_path() {
  (cd -- "${FILE_PATH:-.}" 2>/dev/null && pwd -P) || printf '%s\n' "${FILE_PATH:-}"
}

_checkout_id() {
  local _host=""
  [[ -r /etc/machine-id ]] && _host="$(< /etc/machine-id)"
  [[ -n "${_host}" ]] || _host="$(uname -n)"
  printf '%s\n%s\n' "${_host}" "$(_checkout_path)" | sha256sum | cut -c1-32
}

_checkout_state_file() {
  local _root="${XDG_STATE_HOME:-${HOME:+${HOME}/.local/state}}"
  [[ "${_root}" == /* ]] || return 1
  printf '%s/base-docker/%s\n' "${_root}" "${1:?_checkout_state_file requires a name}"
}

_write_checkout_state() {
  local _file
  _file="$(_checkout_state_file "${1:?_write_checkout_state requires a name}")" || return 0
  mkdir -p -- "${_file%/*}" 2>/dev/null || return 0
  { _checkout_path > "${_file}"; } 2>/dev/null || true
}

_read_checkout_state() {
  local _file
  _file="$(_checkout_state_file "${1:?_read_checkout_state requires a name}")" || return 0
  [[ -e "${_file}" || -L "${_file}" ]] || return 0
  [[ -f "${_file}" && -r "${_file}" ]] && cat -- "${_file}" 2>/dev/null
}

_image_owner() {
  local _ref="${1:?_image_owner requires an image}"
  local -n _io_kind="${2:?_image_owner requires a kind outvar}"
  local -n _io_path="${3:?_image_owner requires a path outvar}"
  local _io_id
  _io_path=""
  if ! _io_id="$(docker image inspect \
    --format '{{index .Config.Labels "base.image.checkout"}}' "${_ref}" 2>/dev/null)"; then
    _io_kind=unknown
  elif [[ ! "${_io_id}" =~ ^[0-9a-f]{32}$ ]]; then
    _io_kind=unrecorded
  elif [[ "${_io_id}" == "$(_checkout_id)" ]]; then
    _io_kind=own
  else
    if ! _io_path="$(_read_checkout_state "checkouts/${_io_id}")"; then
      _io_kind=unreadable
      _io_path=""
    elif [[ "${_io_path}" != /* ]]; then
      _io_kind=elsewhere
    elif _wrapper_is_other_checkout "${_io_path}"; then
      _io_kind=elsewhere
    else
      _io_kind=own
      _io_path=""
    fi
  fi
}

_built_here() {
  local _kind="" _path=""
  _image_owner "${1:?_built_here requires an image}" _kind _path
  [[ "${_kind}" == own ]]
}

_owner_text() {
  local _kind="" _path=""
  _image_owner "${1:?_owner_text requires an image}" _kind _path
  _owner_description "${_kind}" "${_path}"
}

_owner_description() {
  if [[ -z "$2" ]]; then
    _image_reason "$1"
    return
  fi
  # shellcheck disable=SC2059
  printf "$(_image_owner_msg from)" "$2"
}

_image_id() {
  local _result _err _line
  _err="$(mktemp)" || return 1
  if _result="$(docker image inspect --format '{{.Id}}' "${1:?}" 2>"${_err}")"; then
    rm -f -- "${_err}"
    [[ "${_result}" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "${_result}"
  else
    _result="$(< "${_err}")"
    rm -f -- "${_err}"
    while IFS= read -r _line; do
      [[ "${_line}" != *"No such image: $1" ]] || return 0
    done <<< "${_result}"
    return 1
  fi
}

_other_tags_of() {
  local _tags _tag
  _tags="$(docker image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' \
    "${2:?}" 2>/dev/null)" || return 1
  while IFS= read -r _tag; do
    if [[ -n "${_tag}" && "${_tag}" != "$1" ]]; then
      printf '%s\n' "${_tag}"
    fi
  done <<< "${_tags}"
}

_compose_image_tags() {
  local _repo="${1:?_compose_image_tags requires a repository}"
  printf '%s\n' "${2:?_compose_image_tags requires a tag}"
  sed -n 's/^    image: .*:\([^:]*\)$/\1/p' "${FILE_PATH}/compose.yaml" 2>/dev/null \
    | while IFS= read -r _tag; do
      [[ "${_tag}" =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$ ]] || continue
      [[ "${_repo}:${_tag}" == "$2" ]] || printf '%s:%s\n' "${_repo}" "${_tag}"
    done
}

_held_record() {
  local _key
  _key="$(printf '%s' "$1" | sha256sum | cut -d' ' -f1)" || return 1
  [[ "${_key}" =~ ^[0-9a-f]{64}$ ]] || return 1
  _checkout_state_file "kept/${_key}"
}

_save_held_image() {
  local _file _tmp _path
  _file="$(_held_record "$1")" || return 0
  _path="$(_checkout_path)"
  [[ "${_path}" == /* && "${_path}" != *$'\n'* ]] || return 0
  mkdir -p -- "${_file%/*}" 2>/dev/null || return 0
  _tmp="$(mktemp "${_file}.XXXXXXXX" 2>/dev/null)" || return 0
  if ! { printf '%s\n' "$1" "$2" "${_path}" > "${_tmp}" && mv -fT -- "${_tmp}" "${_file}"; } 2>/dev/null; then
    rm -f -- "${_tmp}" || true
  fi
}

_held_keeper() {
  local _file _suffix="${1##*-kept-}" _actual="$2"
  local -a _fields=()
  _file="$(_held_record "$1")" || return 1
  [[ -f "${_file}" && ! -L "${_file}" && -r "${_file}" ]] || return 1
  mapfile -t _fields < "${_file}" || return 1
  [[ ${#_fields[@]} == 3 && "${_fields[0]}" == "$1" && "${_fields[2]}" == /* ]] || return 1
  printf '%s\n' "${_fields[@]}" | cmp -s - "${_file}" || return 1
  [[ "${_actual}" =~ ^sha256:[0-9a-f]{64}$ && "${_actual}" == "${_fields[1]}" \
      && "${_actual}" == "sha256:${_suffix}"* ]] || return 1
  printf '%s\n' "${_fields[2]}"
}

_hold_image() {
  local _ref="${1:?_hold_image requires a tag}"
  local _id="${2:?_hold_image requires an image ID}"
  local _held="${_ref}-kept-${_id:7:12}"
  local _occupied _others _failure=""
  if ! _others="$(_other_tags_of "${_ref}" "${_id}")"; then
    _image_query_warning build "${_ref}" hold
  elif [[ -n "${_others}" ]]; then
    return 0
  fi
  _occupied="$(_image_id "${_held}")" || _failure="$(_image_reason unknown)"
  if [[ -n "${_occupied}" ]]; then
    _held="${_ref}-kept-${_id#sha256:}"
    _occupied="$(_image_id "${_held}")" || _failure="$(_image_reason unknown)"
  fi
  if [[ -n "${_failure}" || -n "${_occupied}" ]] || ! docker tag "${_id}" "${_held}"; then
    # shellcheck disable=SC2059
    _log_warn build build_keep_image_failed \
      "display=$(printf "$(_image_owner_msg keep_failed)" "${_id:7:12}" "${_ref}")${_failure:+ ${_failure}}" \
      "image_id=${_id:7:12}"
    return 0
  fi
  _save_held_image "${_held}" "${_id}"
  _HELD_REFS+=("${_held}")
  _HELD_IMAGES+=("${_held} (image ${_id:7:12}, ${3:-$(_owner_text "${_id}")})")
}

_hold_foreign_images() {
  local _full_tag="${1:?_hold_foreign_images requires a tag}"
  local _known_id="${2-}"
  local _ref _id _kind _path
  while IFS= read -r _ref; do
    _id=""
    [[ "${_ref}" != "${_full_tag}" ]] || _id="${_known_id}"
    if [[ -z "${_id}" ]] && ! _id="$(_image_id "${_ref}")"; then
      _image_query_warning build "${_ref}" hold
      continue
    fi
    [[ -n "${_id}" ]] || continue
    _image_owner "${_id}" _kind _path
    [[ "${_kind}" == own ]] || _hold_image "${_ref}" "${_id}" "$(_owner_description "${_kind}" "${_path}")"
  done < <(_compose_image_tags "${_full_tag%:*}" "${_full_tag}")
}

_report_held_images() {
  (( ${#_HELD_REFS[@]} > 0 )) || return 0
  local _list
  printf -v _list '\n  %s' "${_HELD_IMAGES[@]}"
  _log_warn build build_kept_images \
    "display=$(_image_owner_msg kept)${_list}
$(_image_owner_msg cleanup)
  docker rmi ${_HELD_REFS[*]}" \
    "count=${#_HELD_REFS[@]}" "tags=${_HELD_REFS[*]}"
}

_held_tags() {
  local _tags
  _tags="$(docker image ls --filter "reference=${1:?}-kept-*" \
    --format '{{.Repository}}:{{.Tag}}' 2>/dev/null)" || return 1
  grep -E -- '-kept-([0-9a-f]{12}|[0-9a-f]{64})$' <<< "${_tags}" || true
}

_forget_held_image() {
  local _file
  _file="$(_held_record "$1")" || return 0
  rm -f -- "${_file}" || true
}

_release_held_images() {
  local _full_tag="${1:?_release_held_images requires a tag}"
  local _now _held _tags _actual _kind _path
  if ! _tags="$(_held_tags "${_full_tag}")"; then
    _image_query_warning build "${_full_tag}"
    return 0
  fi
  [[ -n "${_tags}" ]] || return 0
  if ! _now="$(_image_id "${_full_tag}")"; then
    _image_query_warning build "${_full_tag}"
    return 0
  elif [[ -z "${_now}" ]]; then
    _image_cleanup_warning build "${_full_tag}" missing
    return 0
  fi
  while IFS= read -r _held; do
    _image_owner "${_held}" _kind _path
    if [[ "${_kind}" == unreadable ]]; then
      _image_cleanup_warning build "${_held}" unreadable
      continue
    fi
    if [[ "${_kind}" == unknown ]] || ! _actual="$(_image_id "${_held}")" || [[ -z "${_actual}" ]]; then
      _image_query_warning build "${_held}"
      continue
    fi
    [[ "${_kind}" == own || "${_actual}" == "${_now}" ]] || continue
    _held_keeper "${_held}" "${_actual}" >/dev/null || continue
    _remove_held_image build "${_held}" "${_actual}"
  done <<< "${_tags}"
  return 0
}

_image_cleanup_warning() {
  _log_warn "$1" image_cleanup_skipped \
    "display=$(_image_reason "$3"): $2 ($(_image_reason skip))" "ref=$2" "reason=$3"
}

_remove_held_image() {
  local _current
  if ! _current="$(_image_id "$2")"; then
    _image_query_warning "$1" "$2"
    return 0
  elif [[ -z "${_current}" ]]; then
    _image_cleanup_warning "$1" "$2" missing
    return 0
  elif [[ "${_current}" != "$3" ]]; then
    _image_cleanup_warning "$1" "$2" changed
    return 0
  fi
  if [[ "$1" == prune ]]; then
    _dry_run_cmd docker rmi "$2" || return 0
    [[ "${DRY_RUN:-false}" != true ]] || return 0
  else
    docker rmi "$2" >/dev/null 2>&1 || return 0
  fi
  _forget_held_image "$2"
}

_held_cutoff() {
  local _value="$1" _now _duration
  if [[ "${_value}" =~ ^[0-9]{1,10}([.][0-9]{1,9})?$ ]]; then
    date -d "@${_value}" +%s%N 2>/dev/null
    return
  fi
  if [[ "${_value}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.+-]+Z?)?$ ]]; then
    date -d "${_value}" +%s%N 2>/dev/null
    return
  fi
  [[ "${_value}" =~ ^[0-9.smuhdn]+$ ]] || return 1
  _duration="$(LC_ALL=C awk -v value="${_value}" '
    BEGIN {
      scale["d"]=86400; scale["h"]=3600; scale["m"]=60; scale["s"]=1
      scale["ms"]=0.001; scale["us"]=0.000001; scale["ns"]=0.000000001
      while (match(value, /^([0-9]+([.][0-9]*)?|[.][0-9]+)(ms|us|ns|[smhd])/)) {
        part = substr(value, 1, RLENGTH)
        value = substr(value, RLENGTH + 1)
        unit = part
        sub(/^[0-9.]+/, "", unit)
        total += (part + 0) * scale[unit]
      }
      if (value != "" || total > 9223372036) exit 1
      printf "%.0f", total * 1000000000
    }')" || return 1
  _now="$(date +%s%N)" || return 1
  [[ "${_now}" =~ ^[0-9]{19}$ ]] || return 1
  printf '%s\n' "$(( _now - _duration ))"
}

_held_old_enough() {
  local _created _epoch
  _created="$(docker image inspect --format '{{.Created}}' "$1" 2>/dev/null)" || return 2
  [[ "${_created}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]] || return 2
  _epoch="$(date -d "${_created}" +%s%N 2>/dev/null)" || return 2
  [[ "${_epoch}" =~ ^[0-9]{1,19}$ ]] || return 2
  LC_ALL=C awk -v created="${_epoch}" -v cutoff="$2" 'BEGIN { exit !(created < cutoff) }'
}

_held_reason() {
  local _held="$1" _cutoff="$2" _actual="$3" _keeper _kind _path
  _image_owner "${_held}" _kind _path
  if [[ ! "${_cutoff}" =~ ^-?[0-9]{1,19}$ ]]; then
    _image_reason invalid
  elif [[ -z "${_actual}" || "${_kind}" == unknown ]]; then
    _image_reason unknown
  elif [[ "${_kind}" == unreadable ]]; then
    _image_reason unreadable
  elif ! _keeper="$(_held_keeper "${_held}" "${_actual}")"; then
    _image_reason record
  elif [[ "${_kind}" == elsewhere || ( "${_kind}" == unrecorded && "${_keeper}" != "$(_checkout_path)" ) ]]; then
    _owner_description "${_kind}" "${_path}"
  elif _held_old_enough "${_held}" "${_cutoff}"; then
    return 0
  elif [[ $? == 2 ]]; then
    _image_reason unknown
  else
    _image_reason recent
  fi
}

_prune_held_images() {
  local _repo="${1:?_prune_held_images requires a repository}"
  local _held _tags _actual _reason _cutoff
  local -a _left=()
  if ! _tags="$(_held_tags "${_repo}:*")"; then
    _image_query_warning prune "${_repo}"
    return 0
  fi
  _cutoff="$(_held_cutoff "${2:-24h}")" || _cutoff=""
  while IFS= read -r _held; do
    [[ -n "${_held}" ]] || continue
    _actual="$(_image_id "${_held}")" || _actual=""
    _reason="$(_held_reason "${_held}" "${_cutoff}" "${_actual}")" || _reason="$(_image_reason unknown)"
    if [[ -n "${_reason}" ]]; then
      _left+=("${_held} (${_reason})")
    else
      _remove_held_image prune "${_held}" "${_actual}"
    fi
  done <<< "${_tags}"
  (( ${#_left[@]} > 0 )) || return 0
  local _list
  printf -v _list '\n  %s' "${_left[@]}"
  _log_info prune prune_kept_images_left \
    "display=$(_image_owner_msg left)${_list}" \
    "count=${#_left[@]}"
}
