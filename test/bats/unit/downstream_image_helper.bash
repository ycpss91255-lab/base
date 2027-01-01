#!/usr/bin/env bash

_downstream_setup() {
  TEMP_DIR="$(cd -- "$(mktemp -d)" && pwd -P)"
  BIN_DIR="${TEMP_DIR}/bin"
  WS="${TEMP_DIR}/ws"
  RUNNER="${WS}/runner"
  DOCKER_DB="${TEMP_DIR}/docker-db"
  XDG_STATE_HOME="${TEMP_DIR}/state"
  HOME="${TEMP_DIR}/home"
  FAKE_FSID=feed1234
  REAL_STAT="$(command -v stat)"
  export TEMP_DIR DOCKER_DB XDG_STATE_HOME HOME FAKE_FSID REAL_STAT
  unset FAKE_MOUNT DOCKER_FAIL DOCKER_REVIVE BASE_CHECKOUT_PATH PROJECT_NAME IMAGE_NAME DOCKER_HUB_USER
  mkdir -p "${BIN_DIR}" "${WS}" "${DOCKER_DB}" "${HOME}"
  : > "${DOCKER_DB}/images"
  : > "${DOCKER_DB}/containers"
  : > "${DOCKER_DB}/networks"
  : > "${DOCKER_DB}/calls"
  : > "${DOCKER_DB}/removed"
  : > "${DOCKER_DB}/compose"
  _install_fake_docker
  _install_fake_stat
  export PATH="${BIN_DIR}:${PATH}"
  _checkout "${RUNNER}" runner
}

_install_fake_stat() {
  cat > "${BIN_DIR}/stat" <<'EOS'
#!/usr/bin/env bash
set -u
_fs=0
for _a in "$@"; do
  [[ "${_a}" == --file-system || "${_a}" =~ ^-[a-zA-Z]*f ]] && _fs=1
done
_args=()
for _a in "$@"; do
  [[ -z "${FAKE_MOUNT:-}" ]] || _a="${_a//'%m'/"${FAKE_MOUNT}"}"
  if (( _fs )); then
    _a="${_a//'%i'/"${FAKE_FSID}"}"
  else
    _a="${_a//'%d'/"${FAKE_FSID}"}"
  fi
  _args+=("${_a}")
done
exec "${REAL_STAT}" "${_args[@]}"
EOS
  chmod +x "${BIN_DIR}/stat"
}

_install_fake_docker() {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
set -u

_die() {
  printf 'fake docker: unexpected %s\n' "$*" >&2
  exit 2
}

_fail_if() {
  [[ " ${DOCKER_FAIL:-} " != *" $1 "* ]] && return 0
  printf 'fake docker: %s failed\n' "$1" >&2
  exit 1
}

declare -A F=()

_field() {
  local _tok="$1"
  if [[ "${_tok}" == \"*\" ]]; then
    _tok="${_tok#\"}"
    printf -v _val '%b' "${_tok%\"}"
  elif [[ -v F["${_tok}"] ]]; then
    _val="${F["${_tok}"]}"
  elif [[ "${_tok}" == 'json '* && -v F["${_tok#json }"] ]]; then
    _val="$(jq -n --arg v "${F["${_tok#json }"]}" '$v')"
  else
    _die "template field ${_tok}"
  fi
}

_render() {
  local _rest="$1" _out="" _lit _tok _val
  [[ -n "${_rest}" ]] || _die 'call without --format'
  while [[ "${_rest}" == *'{{'* ]]; do
    printf -v _lit '%b' "${_rest%%'{{'*}"
    _rest="${_rest#*'{{'}"
    _tok="${_rest%%'}}'*}"
    _rest="${_rest#*'}}'}"
    _tok="${_tok#"${_tok%%[! ]*}"}"
    _tok="${_tok%"${_tok##*[! ]}"}"
    _field "${_tok}"
    _out+="${_lit}${_val}"
  done
  printf -v _lit '%b' "${_rest}"
  printf '%s\n' "${_out}${_lit}"
}

_image_fields() {
  local _labels='{}'
  F=()
  F[.Repository]="${i_ref%:*}"
  F[.Tag]="${i_ref##*:}"
  F[.Size]="${i_human}"
  F[.ID]="${i_id:0:12}"
  (( o_notrunc )) && F[.ID]="sha256:${i_id}"
  F['.Label "base.checkout.path"']=""
  if [[ "${i_path}" != - ]]; then
    i_path="${i_path//\\n/$'\n'}"
    F['.Label "base.checkout.path"']="${i_path}"
    _labels="$(jq -cn --arg v "${i_path}" '{"base.checkout.path": $v}')"
  fi
  F['json .Config.Labels']="${_labels}"
  F['index .Config.Labels "base.checkout.path"']="${F['.Label "base.checkout.path"']}"
}

_image_inspect_fields() {
  _image_fields
  F[.Id]="sha256:${i_id}"
  F[.ID]="sha256:${i_id}"
  F[.Size]="${i_bytes}"
  F['json .Size']="${i_bytes}"
  F[.Created]="$(date -u -d "@$(( $(date +%s) - i_age ))" +%Y-%m-%dT%H:%M:%SZ)"
}

_container_fields() {
  F=()
  F[.ID]="${c_id:0:12}"
  (( o_notrunc )) && F[.ID]="${c_id}"
  F[.Names]="name-${c_id:0:12}"
  F[.Image]="${c_ref}"
  F[.State]="${c_state}"
  F[.Status]="${c_state}"
  F['.Label "com.docker.compose.project"']="other"
  F['.Label "com.docker.compose.project.working_dir"']=""
}

_image_is() {
  local _t="${1#sha256:}"
  [[ "$1" == "${i_ref}" || "$1:latest" == "${i_ref}" ]] && return 0
  [[ "${_t}" =~ ^[0-9a-f]{12,64}$ && "${i_id}" == "${_t}"* ]]
}

_resolve_image() {
  local i_id i_ref i_age i_bytes i_human i_path
  while IFS='|' read -r i_id i_ref i_age i_bytes i_human i_path; do
    _image_is "$1" && { printf '%s' "${i_id}"; return 0; }
  done < "${DOCKER_DB}/images"
  return 1
}

_parse() {
  o_all=0 o_quiet=0 o_notrunc=0 o_format="" o_type=""
  o_filters=() o_args=()
  while (( $# )); do
    case "$1" in
      --filter) o_filters+=("$2"); shift ;;
      --filter=*) o_filters+=("${1#*=}") ;;
      --format) o_format="$2"; shift ;;
      --format=*) o_format="${1#*=}" ;;
      -f)
        if [[ "${verb}" == *inspect ]]; then
          o_format="$2"; shift
        elif [[ "${verb}" != rmi ]]; then
          o_filters+=("$2"); shift
        fi ;;
      --type) o_type="$2"; shift ;;
      --type=*) o_type="${1#*=}" ;;
      -a|--all) o_all=1 ;;
      -q|--quiet) o_quiet=1 ;;
      -aq|-qa) o_all=1; o_quiet=1 ;;
      --no-trunc) o_notrunc=1 ;;
      --force|--no-prune) ;;
      -*) _die "flag $1 in ${verb}" ;;
      *) o_args+=("$1") ;;
    esac
    shift
  done
}

_images() {
  local _f _skip i_id i_ref i_age i_bytes i_human i_path
  _fail_if images
  while IFS='|' read -r i_id i_ref i_age i_bytes i_human i_path; do
    _skip=0
    for _f in "${o_filters[@]}"; do
      case "${_f}" in
        label=base.checkout.path) [[ "${i_path}" != - ]] || _skip=1 ;;
        *) _die "images filter ${_f}" ;;
      esac
    done
    for _f in "${o_args[@]}"; do
      [[ "${i_ref}" == "${_f}" || "${i_ref%:*}" == "${_f}" ]] || _skip=1
    done
    (( _skip )) && continue
    _image_fields
    (( o_quiet )) && o_format='{{.ID}}'
    _render "${o_format}"
  done < "${DOCKER_DB}/images"
}

_ps() {
  local _f _skip _want c_id c_image c_ref c_state
  _fail_if ps
  if [[ "${o_format}" != '{{.Label "com.docker.compose.project"}}' \
      && "${o_format}" != *working_dir* ]]; then
    _fail_if ps-image
  fi
  while IFS='|' read -r c_id c_image c_ref c_state; do
    _skip=0
    (( o_all )) || [[ "${c_state}" == running ]] || _skip=1
    for _f in "${o_filters[@]}"; do
      case "${_f}" in
        ancestor=*)
          _want="$(_resolve_image "${_f#*=}")" || _want=none
          [[ "${c_image}" == "${_want}" ]] || _skip=1 ;;
        label=com.docker.compose.project=*) _skip=1 ;;
        *) _die "ps filter ${_f}" ;;
      esac
    done
    (( _skip )) && continue
    _container_fields
    (( o_quiet )) && o_format='{{.ID}}'
    _render "${o_format}"
  done < "${DOCKER_DB}/containers"
}

_inspect_image() {
  local i_id i_ref i_age i_bytes i_human i_path
  _fail_if image-inspect
  [[ "${o_format}" != *.Size* ]] || _fail_if image-size
  while IFS='|' read -r i_id i_ref i_age i_bytes i_human i_path; do
    _image_is "$1" || continue
    [[ "${i_ref}" != "${DOCKER_REVIVE:-}" ]] || mkdir -p "${i_path}"
    _image_inspect_fields
    _render "${o_format}"
    return 0
  done < "${DOCKER_DB}/images"
  return 1
}

_inspect_container() {
  local c_id c_image c_ref c_state
  _fail_if ps-image
  while IFS='|' read -r c_id c_image c_ref c_state; do
    [[ "${c_id}" == "$1"* ]] || continue
    F=()
    F[.Id]="${c_id}"
    F[.ID]="${c_id}"
    F[.Image]="sha256:${c_image}"
    F[.Config.Image]="${c_ref}"
    F[.State.Status]="${c_state}"
    _render "${o_format}"
    return 0
  done < "${DOCKER_DB}/containers"
  return 1
}

_inspect() {
  local _t _rc=0
  for _t in "${o_args[@]}"; do
    case "${o_type}" in
      image) _inspect_image "${_t}" || _rc=1 ;;
      container) _inspect_container "${_t}" || _rc=1 ;;
      *) _inspect_container "${_t}" || _inspect_image "${_t}" || _rc=1 ;;
    esac
  done
  return "${_rc}"
}

_rmi() {
  local _t _row _rest
  for _t in "${o_args[@]}"; do
    printf '%s\n' "${_t}" >> "${DOCKER_DB}/removed"
    _rest=""
    while IFS= read -r _row; do
      [[ "${_row}" == *"|${_t}|"* ]] || _rest+="${_row}"$'\n'
    done < "${DOCKER_DB}/images"
    printf '%s' "${_rest}" > "${DOCKER_DB}/images"
  done
}

_network_fields() {
  F=()
  F[.ID]="${n_id:0:12}"
  (( o_notrunc )) && F[.ID]="${n_id}"
  F[.Id]="${n_id}"
  F[.Name]="${n_name}"
  F[.Created]="$(date -u -d "@$(( $(date +%s) - n_age ))" +%Y-%m-%dT%H:%M:%SZ)"
  F['.Label "base.checkout.path"']="${n_path//\\n/$'\n'}"
  F['.Label "com.docker.compose.project"']="${n_name%_default}"
  F['index .Labels "base.checkout.path"']="${F['.Label "base.checkout.path"']}"
  F['index .Labels "com.docker.compose.project"']="${n_name%_default}"
}

_networks() {
  local _f n_id n_name n_age n_path
  for _f in "${o_filters[@]}"; do
    [[ "${_f}" == label=base.checkout.path ]] || _die "network filter ${_f}"
  done
  while IFS='|' read -r n_id n_name n_age n_path; do
    _network_fields
    (( o_quiet )) && o_format='{{.ID}}'
    _render "${o_format}"
  done < "${DOCKER_DB}/networks"
}

_inspect_network() {
  local _t _hit _rc=0 n_id n_name n_age n_path
  for _t in "${o_args[@]}"; do
    _hit=0
    while IFS='|' read -r n_id n_name n_age n_path; do
      [[ "${n_id}" == "${_t}"* || "${n_name}" == "${_t}" ]] || continue
      _hit=1
      _network_fields
      _render "${o_format}"
    done < "${DOCKER_DB}/networks"
    (( _hit )) || _rc=1
  done
  return "${_rc}"
}

_remove_network() {
  local _t _rest="" n_id n_name n_age n_path
  for _t in "${o_args[@]}"; do
    _rest=""
    while IFS='|' read -r n_id n_name n_age n_path; do
      if [[ "${n_id}" == "${_t}"* || "${n_name}" == "${_t}" ]]; then
        printf 'network:%s\n' "${n_name}" >> "${DOCKER_DB}/removed"
      else
        _rest+="${n_id}|${n_name}|${n_age}|${n_path}"$'\n'
      fi
    done < "${DOCKER_DB}/networks"
    printf '%s' "${_rest}" > "${DOCKER_DB}/networks"
  done
}

printf '%s %s\n' "${DOCKER_HOST:-unset}" "$*" >> "${DOCKER_DB}/calls"

case "${1-} ${2-}" in
  'image ls'|'image list') verb=images; shift 2 ;;
  'image rm'|'image remove') verb=rmi; shift 2 ;;
  'image inspect') verb=image-inspect; shift 2 ;;
  'container ls'|'container list'|'container ps') verb=ps; shift 2 ;;
  'container inspect') verb=container-inspect; shift 2 ;;
  'network ls'|'network list') verb=network-ls; shift 2 ;;
  'network inspect') verb=network-inspect; shift 2 ;;
  'network rm'|'network remove') verb=network-rm; shift 2 ;;
  'network prune'|'image prune'|'builder prune'|'volume prune') exit 0 ;;
  *) verb="${1-}"; shift ;;
esac

if [[ "${verb}" == compose ]]; then
  printf 'checkout=%s args=%s\n' "${BASE_CHECKOUT_PATH-unset}" "$*" >> "${DOCKER_DB}/compose"
  exit 0
fi

_parse "$@"
case "${verb}" in
  images) _images ;;
  ps) _ps ;;
  inspect) _inspect ;;
  image-inspect) o_type=image; _inspect ;;
  container-inspect) o_type=container; _inspect ;;
  rmi) _rmi ;;
  network-ls) _networks ;;
  network-inspect) _inspect_network ;;
  network-rm) _remove_network ;;
  *) _die "verb ${verb}" ;;
esac
EOS
  chmod +x "${BIN_DIR}/docker"
}

_sha() { sha256sum | cut -d' ' -f1; }

_hash8() { printf '%s' "$1" | _sha | cut -c1-8; }

_hash12_newline() { printf '%s\n' "$1" | _sha | cut -c1-12; }

_checkout() {
  local _path="$1" _image="$2" _w
  mkdir -p "${_path}"
  ln -s /source "${_path}/.base"
  for _w in stop prune; do
    ln -s "/source/dist/script/docker/wrapper/${_w}.sh" "${_path}/${_w}.sh"
  done
  {
    printf 'USER_NAME=alice\n'
    printf 'DOCKER_HUB_USER=alice\n'
    printf 'IMAGE_NAME=%s\n' "${_image}"
    printf 'PROJECT_NAME=alice-%s\n' "${_image}"
  } > "${_path}/.env.generated"
}

_build() {
  FILE_PATH="$1" bash -c '
    set -euo pipefail
    source /source/dist/script/docker/lib/_lib.sh
    _load_env_optional "${FILE_PATH}/.env.generated"
    _compute_project_name
    _compose_project build devel
  '
}

_image() {
  local _ref="$1" _path="$2" _age="${3:-86400}" _bytes="${4:-31000000000}" _human="${5:-31GB}"
  local _id="${6:-$(printf '%s' "${_ref}" | _sha)}"
  printf '%s|%s|%s|%s|%s|%s\n' \
    "${_id}" "${_ref}" "${_age}" "${_bytes}" "${_human}" "${_path}" >> "${DOCKER_DB}/images"
}

_network() {
  printf '%s|%s|%s|%s\n' "$(printf 'network %s' "$1" | _sha)" "$1" "${3:-86400}" "$2" \
    >> "${DOCKER_DB}/networks"
}

_container() {
  printf '%s|%s|%s|%s\n' \
    "$(printf 'container %s' "$1" | _sha)" "$(printf '%s' "$1" | _sha)" "$1" "$2" \
    >> "${DOCKER_DB}/containers"
}

_gone_image() {
  local _slug="$1" _path="${WS}/$1"
  local _name="${2:-isaac-${_slug##*/}-$(_hash8 "${_path}")}"
  _checkout "${_path}" "${_name}"
  _build "${_path}"
  rm -rf "${_path}"
  GONE="${_path}"
  REF="alice/${_name}:devel"
  _image "${REF}" "${GONE}" "${@:3}"
}

_prune() {
  run bash "${RUNNER}/prune.sh" --orphan-projects "$@"
}

_assert_removed() {
  local _want=""
  (( $# == 0 )) || _want="$(printf '%s\n' "$@" | sort)"
  assert_equal "$(sort "${DOCKER_DB}/removed")" "${_want}"
}

_assert_line_has() {
  local _line _part _hit
  for _line in "${lines[@]}"; do
    _hit=1
    for _part in "$@"; do
      [[ "${_line}" == *"${_part}"* ]] || _hit=0
    done
    (( _hit )) && return 0
  done
  printf 'no single line holds: %s\n' "$*" | fail
}
