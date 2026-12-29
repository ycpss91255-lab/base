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
    zh-TW:left) echo "以下映像可能還有其他目錄需要，沒有刪除（要刪除請執行 docker rmi <tag>）：" ;;
    zh-CN:left) echo "以下镜像可能还有其他目录需要，没有删除（要删除请运行 docker rmi <tag>）：" ;;
    ja:left) echo "次のイメージは別のディレクトリが必要としている可能性があるため残しました（削除するには docker rmi <tag>）：" ;;
    *:left) echo "Left alone, because another directory may still need them (remove one with docker rmi <tag>):" ;;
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
  [[ ! -r "${_file}" ]] || cat -- "${_file}"
}

_image_owner() {
  local _ref="${1:?_image_owner requires an image}"
  local -n _io_kind="${2:?_image_owner requires a kind outvar}"
  local -n _io_path="${3:?_image_owner requires a path outvar}"
  local _io_id
  _io_path=""
  _io_id="$(docker image inspect \
    --format '{{index .Config.Labels "base.image.checkout"}}' "${_ref}" 2>/dev/null || true)"
  if [[ ! "${_io_id}" =~ ^[0-9a-f]{32}$ ]]; then
    _io_kind=unrecorded
  elif [[ "${_io_id}" == "$(_checkout_id)" ]]; then
    _io_kind=own
  else
    _io_path="$(_read_checkout_state "checkouts/${_io_id}")"
    if [[ "${_io_path}" != /* ]]; then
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
  if [[ -z "${_path}" ]]; then
    _image_owner_msg "${_kind}"
    return
  fi
  # shellcheck disable=SC2059
  printf "$(_image_owner_msg from)" "${_path}"
}

_image_id() {
  docker image inspect --format '{{.Id}}' "${1:?_image_id requires an image}" 2>/dev/null || true
}

_other_tags_of() {
  docker image inspect --format '{{range .RepoTags}}{{println .}}{{end}}' \
    "${2:?_other_tags_of requires an image ID}" 2>/dev/null \
    | grep -vxF -e '' -e "${1:?_other_tags_of requires a tag}" || true
}

_compose_image_tags() {
  local _repo="${1:?_compose_image_tags requires a repository}"
  printf '%s\n' "${2:?_compose_image_tags requires a tag}"
  sed -n 's/^    image: .*:\([^:]*\)$/\1/p' "${FILE_PATH}/compose.yaml" 2>/dev/null \
    | while IFS= read -r _tag; do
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
  local _file _suffix="${1##*-kept-}" _actual
  local -a _fields=()
  _file="$(_held_record "$1")" || return 1
  [[ -f "${_file}" && ! -L "${_file}" && -r "${_file}" ]] || return 1
  mapfile -t _fields < "${_file}" || return 1
  [[ ${#_fields[@]} == 3 && "${_fields[0]}" == "$1" && "${_fields[2]}" == /* ]] || return 1
  printf '%s\n' "${_fields[@]}" | cmp -s - "${_file}" || return 1
  _actual="$(_image_id "$1")"
  [[ "${_actual}" =~ ^sha256:[0-9a-f]{64}$ && "${_actual}" == "${_fields[1]}" \
      && "${_actual}" == "sha256:${_suffix}"* ]] || return 1
  printf '%s\n' "${_fields[2]}"
}

_hold_image() {
  local _ref="${1:?_hold_image requires a tag}"
  local _id="${2:?_hold_image requires an image ID}"
  local _held="${_ref}-kept-${_id:7:12}"
  [[ -z "$(_other_tags_of "${_ref}" "${_id}")" ]] || return 0
  local _occupied
  _occupied="$(_image_id "${_held}")"
  if [[ -n "${_occupied}" ]]; then
    _held="${_ref}-kept-${_id#sha256:}"
    _occupied="$(_image_id "${_held}")"
  fi
  if [[ -n "${_occupied}" ]] || ! docker tag "${_id}" "${_held}"; then
    # shellcheck disable=SC2059
    _log_warn build build_keep_image_failed \
      "display=$(printf "$(_image_owner_msg keep_failed)" "${_id:7:12}" "${_ref}")" \
      "image_id=${_id:7:12}"
    return 0
  fi
  _save_held_image "${_held}" "${_id}"
  _HELD_REFS+=("${_held}")
  _HELD_IMAGES+=("${_held} (image ${_id:7:12}, $(_owner_text "${_id}"))")
}

_hold_foreign_images() {
  local _full_tag="${1:?_hold_foreign_images requires a tag}"
  local _known_id="${2-}"
  local _ref _id
  while IFS= read -r _ref; do
    _id=""
    [[ "${_ref}" != "${_full_tag}" ]] || _id="${_known_id}"
    [[ -n "${_id}" ]] || _id="$(_image_id "${_ref}")"
    [[ -n "${_id}" ]] || continue
    _built_here "${_id}" || _hold_image "${_ref}" "${_id}"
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
  docker image ls --filter "reference=${1:?_held_tags requires a pattern}-kept-*" \
    --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
    | grep -E -- '-kept-([0-9a-f]{12}|[0-9a-f]{64})$' || true
}

_forget_held_image() {
  local _file
  _file="$(_held_record "$1")" || return 0
  rm -f -- "${_file}" || true
}

_release_held_images() {
  local _full_tag="${1:?_release_held_images requires a tag}"
  local _now _held
  _now="$(_image_id "${_full_tag}")"
  while IFS= read -r _held; do
    [[ -n "${_held}" ]] || continue
    _held_keeper "${_held}" >/dev/null || continue
    if [[ -n "${_now}" && "$(_image_id "${_held}")" == "${_now}" ]] || _built_here "${_held}"; then
      docker rmi "${_held}" >/dev/null 2>&1 && _forget_held_image "${_held}"
    fi
  done < <(_held_tags "${_full_tag}")
  return 0
}

_held_cutoff() {
  local _value="$1" _part _seconds _total=0
  if [[ "${_value}" =~ ^[0-9]{1,11}([.][0-9]+)?$ ]]; then
    printf '%s\n' "${_value%%.*}"
    return
  fi
  if [[ "${_value}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}(T[0-9:.+-]+Z?)?$ ]]; then
    _reclaim_epoch "${_value}"
    return
  fi
  while [[ -n "${_value}" ]]; do
    [[ "${_value}" =~ ^([0-9]{1,10})([smhd]) ]] || return 1
    _part="${BASH_REMATCH[0]}"
    _seconds="$(_reclaim_duration_seconds "$((10#${BASH_REMATCH[1]}))${BASH_REMATCH[2]}")" || return 1
    _total=$(( _total + _seconds ))
    _value="${_value#"${_part}"}"
  done
  local _now
  _now="$(date +%s)" || return 1
  printf '%s\n' "$(( _now - _total ))"
}

_held_old_enough() {
  local _epoch
  [[ "$2" =~ ^[0-9]+$ ]] || return 1
  _epoch="$(_reclaim_created_epoch image "$1")"
  [[ "${_epoch}" =~ ^[0-9]+$ ]] && (( _epoch < $2 ))
}

_prune_held_images() {
  local _repo="${1:?_prune_held_images requires a repository}"
  local _held _kind="" _path="" _keeper _cutoff
  _cutoff="$(_held_cutoff "${2:-24h}")" || _cutoff=""
  local -a _left=()
  while IFS= read -r _held; do
    [[ -n "${_held}" ]] || continue
    _image_owner "${_held}" _kind _path
    if ! _keeper="$(_held_keeper "${_held}")" || ! _held_old_enough "${_held}" "${_cutoff}" \
        || [[ "${_kind}" == elsewhere ]] \
        || [[ "${_kind}" == unrecorded && "${_keeper}" != "$(_checkout_path)" ]]; then
      _left+=("${_held} ($(_owner_text "${_held}"))")
      continue
    fi
    if _dry_run_cmd docker rmi "${_held}" && [[ "${DRY_RUN:-false}" != true ]]; then
      _forget_held_image "${_held}"
    fi
  done < <(_held_tags "${_repo}:*")
  (( ${#_left[@]} > 0 )) || return 0
  local _list
  printf -v _list '\n  %s' "${_left[@]}"
  _log_info prune prune_kept_images_left \
    "display=$(_image_owner_msg left)${_list}" \
    "count=${#_left[@]}"
}
