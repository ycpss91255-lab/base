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
  if [[ "${_kind}" == unrecorded ]]; then
    printf 'does not record which directory built it'
  else
    printf 'built by %s' "${_path:-another directory}"
  fi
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

_hold_image() {
  local _ref="${1:?_hold_image requires a tag}"
  local _id="${2:?_hold_image requires an image ID}"
  local _held="${_ref}-kept-${_id:7:12}"
  [[ -z "$(_other_tags_of "${_ref}" "${_id}")" ]] || return 0
  if ! docker tag "${_id}" "${_held}"; then
    _log_warn build build_keep_image_failed \
      "display=could not keep image ${_id:7:12}, which ${_ref} points at and this checkout did not build; docker may drop it once a build moves the tag." \
      "image_id=${_id:7:12}"
    return 0
  fi
  _write_checkout_state "kept/${_id:7:12}"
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
    "display=This checkout did not build these images, and its builds reuse their tags, so they were kept under another tag:${_list}
If nothing needs them: docker rmi ${_HELD_REFS[*]}" \
    "count=${#_HELD_REFS[@]}" "tags=${_HELD_REFS[*]}"
}

_held_tags() {
  docker image ls --filter "reference=${1:?_held_tags requires a pattern}-kept-*" \
    --format '{{.Repository}}:{{.Tag}}' 2>/dev/null \
    | grep -E -- '-kept-[0-9a-f]{12}$' || true
}

_forget_held_image() {
  local _file
  _file="$(_checkout_state_file "kept/${1##*-kept-}")" || return 0
  rm -f -- "${_file}"
}

_release_held_images() {
  local _full_tag="${1:?_release_held_images requires a tag}"
  local _now _held
  _now="$(_image_id "${_full_tag}")"
  while IFS= read -r _held; do
    [[ -n "${_held}" ]] || continue
    if [[ "$(_image_id "${_held}")" == "${_now}" ]] || _built_here "${_held}"; then
      docker rmi "${_held}" >/dev/null 2>&1 && _forget_held_image "${_held}"
    fi
  done < <(_held_tags "${_full_tag}")
  return 0
}

_prune_held_images() {
  local _repo="${1:?_prune_held_images requires a repository}"
  local _held _kind="" _path="" _keeper
  local -a _left=()
  while IFS= read -r _held; do
    [[ -n "${_held}" ]] || continue
    _image_owner "${_held}" _kind _path
    _keeper="$(_read_checkout_state "kept/${_held##*-kept-}")"
    if [[ "${_kind}" != own ]] \
        && { [[ "${_kind}" == elsewhere ]] || [[ "${_keeper}" != "$(_checkout_path)" ]]; }; then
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
    "display=Left alone, because another directory may still need them (remove one with 'docker rmi <tag>'):${_list}" \
    "count=${#_left[@]}"
}
