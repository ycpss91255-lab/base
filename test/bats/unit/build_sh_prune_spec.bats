#!/usr/bin/env bats
#
# Unit tests for build.sh's post-build prune-predecessor logic.
# Separate spec so the docker stub can be tailored to image-inspect /
# images-filter / rmi semantics without bloating build_sh_spec.bats's
# default stub (which only logs args).
#
# Stub control env vars (read per-invocation by the smart docker stub):
#   DOCKER_INSPECT_PRE_ID    image ID the rebuilt tag points at BEFORE the
#                            build (empty → `docker image inspect <tag>`
#                            exits 1, simulating "no prior image")
#   DOCKER_INSPECT_POST_ID   image ID the rebuilt tag points at AFTER
#                            `_compose_project build` finishes. Defaults to
#                            DOCKER_INSPECT_PRE_ID if unset (cache-hit no-op).
#   DOCKER_PRE_ID_OTHER_TAGS newline-delimited tags that still point at the
#                            pre-build ID once the rebuilt tag has moved
#                            (e.g. a `bl-devel` alias). Empty → the old
#                            image is left untagged (`<none>:<none>`).
#   DOCKER_REBUILT_TAG       the tag build.sh rebuilds; defaults to
#                            mockuser/mockimg:devel (mock .env + TARGET).
#   DOCKER_RMI_LOG           file that captures every `docker rmi <id>`
#                            call so tests can assert the rmi did (or
#                            did not) fire.
#
# why: Unit tests for `build.sh`'s #387 post-build prune-predecessor logic.
# Separate spec so the docker stub can be tailored to image-inspect /
# images / rmi semantics without bloating the default build_sh_spec
# stub (which only logs argv). The smart docker stub models a small image
# store (rebuilt tag → pre/post ID, pre ID → its other tags) and answers
# `image inspect`, `images` and `rmi` from it, so a lookup that asks the
# wrong question -- e.g. `--filter reference=<image-id>`, which matches no
# repo:tag -- gets the empty answer a real daemon gives (base#1338).
#
# Covers: first-build path (`docker image inspect` exits 1 → no
# `_pre_build_id` → prune skipped, no rmi), cache-hit rebuild (`pre == post`
# → cache-hit guard returns early), successful displaced rebuild (`pre !=
# post`, old id has no other tag → `docker rmi <old-id>` fires), tagged
# guard (old id still carries one alias, or several → "skip prune:
# predecessor still tagged" log + no rmi, base#1338), `--no-prune` opt-out
# (no rmi even when ids would have moved), `--dry-run`
# (planned-action line `[dry-run] docker rmi <old-id-of ... if displaced>`
# visible + zero real rmi), and `--help` mentions the `--no-prune` flag.

bats_require_minimum_version 1.5.0

_owner_id() {
  [[ -f /source/dist/script/docker/lib/image_owner.sh ]] || return 0
  cat > "${TEMP_DIR}/get_owner_id.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/image_owner.sh
_checkout_id
EOS
  FILE_PATH="${1}" bash "${TEMP_DIR}/get_owner_id.sh"
}

_know_checkout() {
  local _dir="${1}" _id _real
  _id="$(_owner_id "${_dir}")"
  [[ -n "${_id}" ]] || return 0
  _real="$(cd -- "${_dir}" && pwd -P)"
  mkdir -p "${XDG_STATE_HOME}/base-docker/checkouts"
  printf '%s\n' "${_real}" > "${XDG_STATE_HOME}/base-docker/checkouts/${_id}"
}

_build_kept_files() {
  local _dir="${XDG_STATE_HOME}/base-docker/kept"
  [[ -d "${_dir}" ]] || return 0
  find "${_dir}" -maxdepth 1 -type f | LC_ALL=C sort
}

_seed_kept_in_store() {
  local _keeper="$1" _base_tag="$2" _id="$3" _lbl="$4" _tmp _before _after
  cat > "${TEMP_DIR}/seed_kept.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_image "$@"
EOS
  _before="$(_build_kept_files)"
  : > "${DOCKER_STORE_SEEDED}"
  _tmp="${DOCKER_STORE_FILE}.seed"
  awk -F'\t' -v t="${_base_tag}" '$1 != t' "${DOCKER_STORE_FILE}" > "${_tmp}"
  printf '%s\t%s\t%s\n' "${_base_tag}" "${_id}" "${_lbl}" >> "${_tmp}"
  mv -f "${_tmp}" "${DOCKER_STORE_FILE}"
  FILE_PATH="${_keeper}" bash "${TEMP_DIR}/seed_kept.sh" "${_base_tag}" "${_id}"
  awk -F'\t' -v t="${_base_tag}" '$1 != t' "${DOCKER_STORE_FILE}" > "${_tmp}"
  mv -f "${_tmp}" "${DOCKER_STORE_FILE}"
  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_CALL_LOG}"
  _after="$(_build_kept_files)"
  comm -13 <(printf '%s\n' "${_before}") <(printf '%s\n' "${_after}") | sed '/^$/d' | head -n 1
}

_setup_checkout_dir() {
  local _dir="${1}" _img="${2:-mockimg}"
  mkdir -p "${_dir}/.base/dist/script/docker/lib" \
           "${_dir}/.base/dist/script/docker/wrapper" \
           "${_dir}/config/docker"
  cp /source/dist/script/docker/lib/* "${_dir}/.base/dist/script/docker/lib/"
  cp /source/dist/setup.toml "${_dir}/.base/dist/setup.toml"
  ln -s /source/dist/script/docker/wrapper/setup.sh "${_dir}/.base/dist/script/docker/wrapper/setup.sh"
  ln -s /source/dist/script/docker/wrapper/build.sh "${_dir}/build.sh"
  cat > "${_dir}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel-base
FROM devel-base AS devel
FROM devel AS runtime
DOCK
  cat > "${_dir}/setup.toml" <<TOML
[[image.rules]]
rule = "string:${_img}"

[deploy]
gpu_mode = "off"
dri_groups = "off"

[gui]
mode = "off"
TOML
  "${_dir}/.base/dist/script/docker/wrapper/setup.sh" apply --base-path "${_dir}" >/dev/null 2>&1
}

setup() {
  export LOG_FORMAT=text
  export QUIET=1
  export CONFIG_GEN_IMAGE="config-gen:prune-spec"
  load "${BATS_TEST_DIRNAME}/test_helper"

  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
  export XDG_STATE_HOME="${TEMP_DIR}/state"
  mkdir -p "${XDG_STATE_HOME}"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"
  DOCKER_RMI_LOG="${TEMP_DIR}/rmi.log"
  DOCKER_TAG_LOG="${TEMP_DIR}/tag.log"
  DOCKER_CALL_LOG="${TEMP_DIR}/calls.log"
  DOCKER_FAIL_LOG="${TEMP_DIR}/fail.log"
  DOCKER_BUILD_RAN="${TEMP_DIR}/build.ran"
  DOCKER_STORE_FILE="${TEMP_DIR}/store.tsv"
  DOCKER_STORE_SEEDED="${TEMP_DIR}/store.seeded"
  export DOCKER_RMI_LOG DOCKER_TAG_LOG DOCKER_CALL_LOG DOCKER_FAIL_LOG DOCKER_BUILD_RAN DOCKER_STORE_FILE DOCKER_STORE_SEEDED
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_CALL_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  : > "${DOCKER_STORE_FILE}"
  rm -f "${DOCKER_STORE_SEEDED}" "${DOCKER_BUILD_RAN}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
_store="${DOCKER_STORE_FILE}"
_seeded="${DOCKER_STORE_SEEDED}"
_rebuilt="${DOCKER_REBUILT_TAG:-mockuser/mockimg:devel}"

if [[ "${1:-}" == "info" ]]; then
  printf ' Username: mockuser\n'
  exit 0
fi

if [[ "${1:-}" == "run" ]]; then
  for _a in "$@"; do
    if [[ "${_a}" == "tables" ]]; then
      exec /usr/local/bin/toml-bridge --tables
    fi
  done
  exit 0
fi

_ensure_seeded() {
  [[ -f "${_seeded}" ]] && return 0
  : > "${_seeded}"
  [[ -s "${_store}" ]] && return 0
  local _pre="${DOCKER_INSPECT_PRE_ID:-}"
  local _lbl="${DOCKER_PRE_CHECKOUT_LABEL-${OWN_CHECKOUT_ID:-}}"
  local _t
  if [[ -n "${_pre}" ]]; then
    printf '%s\t%s\t%s\n' "${_rebuilt}" "${_pre}" "${_lbl}" >> "${_store}"
    while IFS= read -r _t; do
      [[ -z "${_t}" ]] && continue
      printf '%s\t%s\t%s\n' "${_t}" "${_pre}" "${_lbl}" >> "${_store}"
    done <<< "${DOCKER_PRE_ID_OTHER_TAGS:-}"
  fi
}

_resolve_entry() {
  local _target="$1" _ref _id _lbl
  while IFS=$'\t' read -r _ref _id _lbl; do
    [[ -n "${_id}" ]] || continue
    if [[ "${_ref}" == "${_target}" ]]; then
      printf '%s\t%s\n' "${_id}" "${_lbl}"
      return 0
    fi
  done < "${_store}"
  while IFS=$'\t' read -r _ref _id _lbl; do
    [[ -n "${_id}" ]] || continue
    if [[ "${_target}" == "${_id}" || "sha256:${_target}" == "${_id}" \
        || ( ${#_target} -ge 12 && "${_id#sha256:}" == "${_target#sha256:}"* ) ]]; then
      printf '%s\t%s\n' "${_id}" "${_lbl}"
      return 0
    fi
  done < "${_store}"
  return 1
}

_tags_of() {
  local _want="$1" _ref _id _lbl
  while IFS=$'\t' read -r _ref _id _lbl; do
    [[ "${_id}" == "${_want}" && "${_ref}" != "<none>:<none>" ]] && printf '%s\n' "${_ref}"
  done < "${_store}"
  return 0
}

_format_inspect() {
  local _fmt="$1" _id="$2" _lbl="$3"
  shift 3
  local -a _tags=("$@")
  local _json='[' _t
  for _t in "${_tags[@]}"; do
    [[ "${_json}" != '[' ]] && _json+=','
    _json+="\"${_t}\""
  done
  _json+=']'
  if [[ -z "${_fmt}" ]]; then
    if [[ -n "${_lbl}" ]]; then
      printf '[{"Id":"%s","RepoTags":%s,"Config":{"Labels":{"base.image.checkout":"%s"}}}]\n' \
        "${_id}" "${_json}" "${_lbl}"
    else
      printf '[{"Id":"%s","RepoTags":%s,"Config":{"Labels":{}}}]\n' "${_id}" "${_json}"
    fi
    return 0
  fi
  if [[ "${_fmt}" == *RepoTags* ]]; then
    if [[ "${_fmt}" == *json* ]]; then
      printf '%s\n' "${_json}"
    elif [[ "${_fmt}" == *range* ]]; then
      for _t in "${_tags[@]}"; do printf '%s\n' "${_t}"; done
    else
      printf '[%s]\n' "${_tags[*]}"
    fi
    return 0
  fi
  local _out="${_fmt}"
  _out="${_out//'{{.Id}}'/${_id}}"
  _out="${_out//'{{.ID}}'/${_id}}"
  _out="${_out//'{{index .Config.Labels "base.image.checkout"}}'/${_lbl}}"
  _out="${_out//'{{index .Config.Labels '\''base.image.checkout'\''}}'/${_lbl}}"
  _out="${_out//'{{with .Config.Labels}}{{index . "base.image.checkout"}}{{end}}'/${_lbl}}"
  _out="${_out//'{{if .Config.Labels}}{{index .Config.Labels "base.image.checkout"}}{{end}}'/${_lbl}}"
  _out="${_out//'{{.Config.Labels}}'/${_lbl:+map[base.image.checkout:${_lbl}]}}"
  _out="${_out//'{{println}}'/}"
  _out="${_out//'{{"\t"}}'/$'\t'}"
  _out="${_out//'\t'/$'\t'}"
  printf '%s\n' "${_out}"
}

if [[ "${1:-}" == "image" && "${2:-}" == "inspect" ]] || [[ "${1:-}" == "inspect" ]]; then
  [[ "${1}" == "image" ]] && shift 2 || shift
  _ensure_seeded
  _fmt=""
  _targets=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --format|-f) _fmt="$2"; shift 2 ;;
      --format=*)  _fmt="${1#--format=}"; shift ;;
      --type|--type=*) [[ "$1" == "--type" ]] && shift 2 || shift ;;
      -*)          shift ;;
      *)           _targets+=("$1"); shift ;;
    esac
  done
  if [[ ( -n "${DOCKER_FAIL_INSPECT_TARGET:-}" || -n "${DOCKER_FAIL_INSPECT_FMT:-}" ) \
      && ( "${DOCKER_FAIL_AFTER_BUILD:-0}" != "1" || -e "${DOCKER_BUILD_RAN}" ) ]]; then
    _lower="${_fmt,,}"
    if [[ ( -z "${DOCKER_FAIL_INSPECT_TARGET:-}" || " ${_targets[*]} " == *"${DOCKER_FAIL_INSPECT_TARGET}"* ) \
        && ( -z "${DOCKER_FAIL_INSPECT_FMT:-}" || "${_lower}" == *"${DOCKER_FAIL_INSPECT_FMT,,}"* ) ]]; then
      printf 'inspect %s %s\n' "${_fmt}" "${_targets[*]}" >> "${DOCKER_FAIL_LOG}"
      printf 'Error response from daemon: temporary failure\n' >&2
      exit 1
    fi
  fi
  _rc=0
  for _target in "${_targets[@]}"; do
    if _entry="$(_resolve_entry "${_target}")"; then
      _id="${_entry%%$'\t'*}"
      _lbl="${_entry#*$'\t'}"
      _tags=()
      while IFS= read -r _t; do
        [[ -n "${_t}" ]] && _tags+=("${_t}")
      done < <(_tags_of "${_id}")
      _format_inspect "${_fmt}" "${_id}" "${_lbl}" "${_tags[@]+"${_tags[@]}"}"
    else
      printf '\n'
      printf 'Error response from daemon: No such image: %s\n' "${_target}" >&2
      _rc=1
    fi
  done
  exit "${_rc}"
fi

if [[ "${1:-}" == "images" || ( "${1:-}" == "image" && ( "${2:-}" == "ls" || "${2:-}" == "list" ) ) ]]; then
  [[ "${1}" == "image" ]] && shift
  shift
  _ensure_seeded
  if [[ "${DOCKER_FAIL_LS:-0}" == "1" ]]; then
    printf 'ls %s\n' "$*" >> "${DOCKER_FAIL_LOG}"
    printf 'Error response from daemon: temporary failure\n' >&2
    exit 1
  fi
  _fmt=""
  _filters=()
  _pos_ref=""
  _notrunc=false
  _quiet=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --format)    _fmt="$2"; shift 2 ;;
      --format=*)  _fmt="${1#--format=}"; shift ;;
      --filter|-f) _filters+=("$2"); shift 2 ;;
      --filter=*)  _filters+=("${1#--filter=}"); shift ;;
      --no-trunc)  _notrunc=true; shift ;;
      -q|--quiet)  _quiet=true; shift ;;
      -a|--all)    shift ;;
      -*)          shift ;;
      *)           _pos_ref="$1"; shift ;;
    esac
  done
  [[ -n "${_pos_ref}" ]] && _filters+=("reference=${_pos_ref}")
  [[ -z "${_fmt}" && "${_quiet}" == false ]] \
    && printf 'REPOSITORY\tTAG\tIMAGE ID\tCREATED\tSIZE\n'
  while IFS=$'\t' read -r _ref _id _lbl; do
    [[ -n "${_id}" ]] || continue
    _keep=true
    for _f in "${_filters[@]}"; do
      if [[ "${_f}" == reference=* ]]; then
        _pat="${_f#reference=}"
        # shellcheck disable=SC2053
        [[ "${_ref}" == ${_pat} || "${_ref%:*}" == ${_pat} ]] || _keep=false
      elif [[ "${_f}" == label=base.image.checkout=* ]]; then
        [[ "${_lbl}" == "${_f#label=base.image.checkout=}" ]] || _keep=false
      elif [[ "${_f}" == label=base.image.checkout ]]; then
        [[ -n "${_lbl}" ]] || _keep=false
      fi
    done
    [[ "${_keep}" == true ]] || continue
    _repo="${_ref%:*}"
    _tag="${_ref##*:}"
    if [[ "${_notrunc}" == true ]]; then
      _shown="${_id}"
    else
      _shown="${_id#sha256:}"
      _shown="${_shown:0:12}"
    fi
    if [[ "${_quiet}" == true ]]; then
      printf '%s\n' "${_shown}"
    elif [[ -z "${_fmt}" ]]; then
      printf '%s\t%s\t%s\t1 minute ago\t1GB\n' "${_repo}" "${_tag}" "${_shown}"
    else
      _line="${_fmt#table }"
      _line="${_line//'{{.Repository}}'/${_repo}}"
      _line="${_line//'{{.Tag}}'/${_tag}}"
      _line="${_line//'{{.ID}}'/${_shown}}"
      _line="${_line//'{{.Id}}'/${_shown}}"
      _line="${_line//'{{.Label "base.image.checkout"}}'/${_lbl}}"
      _line="${_line//'{{"\t"}}'/$'\t'}"
      _line="${_line//'\t'/$'\t'}"
      printf '%s\n' "${_line}"
    fi
  done < "${_store}"
  exit 0
fi

if [[ "${1:-}" == "tag" ]]; then
  _ensure_seeded
  [[ -z "${DOCKER_TAG_FAILS:-}" ]] || exit 1
  _src="${2:-}"
  _dst="${3:-}"
  printf '%s %s\n' "${_src}" "${_dst}" >> "${DOCKER_TAG_LOG}"
  printf 'tag %s %s\n' "${_src}" "${_dst}" >> "${DOCKER_CALL_LOG}"
  if _entry="$(_resolve_entry "${_src}")"; then
    _id="${_entry%%$'\t'*}"
    _lbl="${_entry#*$'\t'}"
    _tmp="${_store}.tmp"
    awk -F'\t' -v d="${_dst}" '$1 != d' "${_store}" > "${_tmp}"
    printf '%s\t%s\t%s\n' "${_dst}" "${_id}" "${_lbl}" >> "${_tmp}"
    mv -f "${_tmp}" "${_store}"
    exit 0
  fi
  exit 1
fi

if [[ "${1:-}" == "rmi" ]]; then
  _ensure_seeded
  shift
  printf '%s\n' "$*" >> "${DOCKER_RMI_LOG}"
  printf 'rmi %s\n' "$*" >> "${DOCKER_CALL_LOG}"
  for _arg in "$@"; do
    [[ "${_arg}" == -* ]] && continue
    _tmp="${_store}.tmp"
    awk -F'\t' -v t="${_arg}" '
      $1 == t { next }
      $2 == t || ("sha256:" t) == $2 { next }
      { print }
    ' "${_store}" > "${_tmp}"
    mv -f "${_tmp}" "${_store}"
  done
  exit 0
fi

if [[ "${1:-}" == "compose" ]]; then
  _ensure_seeded
  printf 'compose %s\n' "$*" >> "${DOCKER_CALL_LOG}"
  printf '%s\n' "${BASE_CHECKOUT_ID:-}" > "${TEMP_DIR}/compose_checkout_id"
  if [[ " $* " == *" build "* ]]; then
    if [[ "${DOCKER_BUILD_RC:-0}" != "0" ]]; then
      exit "${DOCKER_BUILD_RC}"
    fi
    _post="${DOCKER_INSPECT_POST_ID:-${DOCKER_INSPECT_PRE_ID:-}}"
    _post_lbl="${DOCKER_POST_CHECKOUT_LABEL-${OWN_CHECKOUT_ID:-}}"
    if [[ -n "${_post}" ]]; then
      _old_entry="$(_resolve_entry "${_rebuilt}" || true)"
      _tmp="${_store}.tmp"
      awk -F'\t' -v r="${_rebuilt}" '$1 != r' "${_store}" > "${_tmp}"
      printf '%s\t%s\t%s\n' "${_rebuilt}" "${_post}" "${_post_lbl}" >> "${_tmp}"
      if [[ -n "${_old_entry}" ]]; then
        _old_id="${_old_entry%%$'\t'*}"
        _old_lbl="${_old_entry#*$'\t'}"
        if [[ "${_old_id}" != "${_post}" && "${DOCKER_DROP_UNTAGGED:-0}" != "1" ]]; then
          if ! awk -F'\t' -v id="${_old_id}" '$2 == id && $1 != "<none>:<none>" { f=1 } END { exit !f }' "${_tmp}"; then
            printf '<none>:<none>\t%s\t%s\n' "${_old_id}" "${_old_lbl}" >> "${_tmp}"
          fi
        fi
      fi
      mv -f "${_tmp}" "${_store}"
    fi
    : > "${DOCKER_BUILD_RAN}"
  fi
  exit 0
fi

exit 0
EOS
  chmod +x "${BIN_DIR}/docker"

  export PATH="${BIN_DIR}:${PATH}"

  SANDBOX="${TEMP_DIR}/repo"
  _setup_checkout_dir "${SANDBOX}" "mockimg"
  OWN_CHECKOUT_ID="$(_owner_id "${SANDBOX}")"
  export OWN_CHECKOUT_ID
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# ── prune-predecessor cases ──────────────────────────────────────────

@test "build.sh first build (no prior image) skips prune" {
  # Pre-build inspect returns exit 1 (tag absent) → _pre_build_id empty
  # → prune branch never enters _prune_predecessor.
  unset DOCKER_INSPECT_PRE_ID DOCKER_INSPECT_POST_ID DOCKER_PRE_ID_OTHER_TAGS
  run bash "${SANDBOX}/build.sh"
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh cache-hit rebuild (same id) skips prune" {
  # Pre and post inspect return the SAME id → _prune_predecessor early
  # returns at the cache-hit guard.
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  # POST defaults to PRE when unset
  run bash "${SANDBOX}/build.sh"
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh successful rebuild with displaced id rmi's old id" {
  # Pre = old id, post = new id, no other tag points at old → rmi fires.
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_ID_OTHER_TAGS=""  # old image left as <none>:<none>
  run bash "${SANDBOX}/build.sh"
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "sha256:aaaa"
}

@test "build.sh skips prune when old id keeps its one other tag (base#1338)" {
  # The rebuilt devel tag moves to the new id; the old id is still tagged
  # bl-devel. Removing it would untag bl-devel and delete the image → no rmi.
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_ID_OTHER_TAGS="mockuser/mockimg:bl-devel"
  run bash "${SANDBOX}/build.sh"
  assert_success
  assert_output --partial "skip prune: predecessor still tagged"
  assert_output --partial "mockuser/mockimg:bl-devel"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh skips prune when old id still carries several other tags (base#1338)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_ID_OTHER_TAGS=$'mockuser/mockimg:legacy\nmockuser/mockimg:bl-devel'
  run bash "${SANDBOX}/build.sh"
  assert_success
  assert_output --partial "skip prune: predecessor still tagged"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh --no-prune skips prune even when id displaced" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  run bash "${SANDBOX}/build.sh" --no-prune
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh --dry-run prints planned prune step + does not rmi" {
  # Dry-run surfaces the planned prune line for visibility but does
  # not invoke docker rmi.
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  run bash "${SANDBOX}/build.sh" --dry-run
  assert_success
  assert_output --partial "[dry-run] docker rmi <old-id-of"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh --help mentions --no-prune (#387)" {
  run bash "${SANDBOX}/build.sh" --help
  assert_success
  assert_output --partial "--no-prune"
}

@test "build.sh keeps all stages of another checkout before build and prints one summary with docker rmi (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id _other_real _devel_id _rt_id _kept_id _unrelated_id
  _setup_checkout_dir "${_other}" "mockimg"
  _other_real="$(cd -- "${_other}" && pwd -P)"
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  _other_id="${_other_id:-11111111111111111111111111111111}"

  _devel_id="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  _rt_id="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  _kept_id="sha256:cccc333333330000000000000000000000000000000000000000000000000000"
  _unrelated_id="sha256:dddd444444440000000000000000000000000000000000000000000000000000"

  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_devel_id}" "${_other_id}"
    printf 'mockuser/mockimg:runtime\t%s\t%s\n' "${_rt_id}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-cccc33333333\t%s\t%s\n' "${_kept_id}" "${_other_id}"
    printf 'otheruser/otherimg:devel\t%s\t%s\n' "${_unrelated_id}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"

  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000000"
  export DOCKER_DROP_UNTAGGED=1

  run bash "${SANDBOX}/build.sh" devel
  assert_success

  local _tags _calls _rmi_lines _tag_d_ln _tag_r_ln _build_ln
  _tags="$(< "${DOCKER_TAG_LOG}")"
  _calls="$(< "${DOCKER_CALL_LOG}")"

  [[ "${_tags}" == *"mockuser/mockimg:devel-kept-aaaa11111111"* ]]
  [[ "${_tags}" == *"mockuser/mockimg:runtime-kept-bbbb22222222"* ]]
  [[ "${_tags}" != *"-kept-cccc33333333-kept-"* ]]
  [[ "${_tags}" != *"otheruser/otherimg"* ]]

  _tag_d_ln="$(grep -n 'tag .*mockuser/mockimg:devel-kept-aaaa11111111' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _tag_r_ln="$(grep -n 'tag .*mockuser/mockimg:runtime-kept-bbbb22222222' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _build_ln="$(grep -n 'compose .* build ' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  assert [ -n "${_tag_d_ln}" ]
  assert [ -n "${_tag_r_ln}" ]
  assert [ -n "${_build_ln}" ]
  (( _tag_d_ln < _build_ln ))
  (( _tag_r_ln < _build_ln ))

  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  assert_output --partial "aaaa11111111"
  assert_output --partial "bbbb22222222"
  assert_output --partial "${_other_real}"

  _rmi_lines="$(grep 'docker rmi ' <<< "${output}" || true)"
  [ "$(wc -l <<< "${_rmi_lines}")" -eq 1 ]
  [[ "${_rmi_lines}" == *"mockuser/mockimg:devel-kept-aaaa11111111"* ]]
  [[ "${_rmi_lines}" == *"mockuser/mockimg:runtime-kept-bbbb22222222"* ]]

  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "aaaa11111111"
  refute_output --partial "bbbb22222222"
}

@test "build.sh keeps unlabeled legacy images before build and does not rmi them (base#1551)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL=""
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "docker rmi "
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh keeps a foreign image whose checkout id is missing from XDG_STATE_HOME (base#1551)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL="99999999999999999999999999999999"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh still keeps another checkout image with --no-prune and does not tag under --dry-run (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id
  _setup_checkout_dir "${_other}" "mockimg"
  _other_id="$(_owner_id "${_other}")"
  _other_id="${_other_id:-11111111111111111111111111111111}"

  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL="${_other_id}"

  run bash "${SANDBOX}/build.sh" --dry-run devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert [ ! -e "${XDG_STATE_HOME}/base-docker" ]

  rm -f "${DOCKER_STORE_SEEDED}"
  : > "${DOCKER_STORE_FILE}"
  run bash "${SANDBOX}/build.sh" --no-prune devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh prunes a displaced image whose recorded checkout directory is gone while keeping a live checkout (base#1551)" {
  local _live="${TEMP_DIR}/live_co" _gone="${TEMP_DIR}/gone_co" _live_id _gone_id
  _setup_checkout_dir "${_live}" "mockimg"
  _setup_checkout_dir "${_gone}" "mockimg"
  _know_checkout "${_live}"
  _know_checkout "${_gone}"
  _live_id="$(_owner_id "${_live}")"
  _gone_id="$(_owner_id "${_gone}")"
  [[ "${_live_id}" =~ ^[0-9a-f]{32}$ ]]
  [[ "${_gone_id}" =~ ^[0-9a-f]{32}$ ]]

  rm -rf "${_gone}"

  {
    printf 'mockuser/mockimg:devel\tsha256:aaaa111111110000000000000000000000000000000000000000000000000000\t%s\n' "${_gone_id}"
    printf 'mockuser/mockimg:runtime\tsha256:bbbb222222220000000000000000000000000000000000000000000000000000\t%s\n' "${_live_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000000"

  run bash "${SANDBOX}/build.sh" devel
  assert_success

  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  refute_output --partial "devel-kept-aaaa11111111"

  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "sha256:aaaa11111111"
  refute_output --partial "bbbb22222222"
}

@test "build.sh treats a symlink to this checkout as the same owner and prunes its own displaced predecessor (base#1551)" {
  [[ "${OWN_CHECKOUT_ID}" =~ ^[0-9a-f]{32}$ ]]
  local _link="${TEMP_DIR}/repo_link"
  ln -s "${SANDBOX}" "${_link}"

  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL="${OWN_CHECKOUT_ID}"

  run bash "${_link}/build.sh" devel
  assert_success

  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "sha256:aaaa11111111"
}

@test "build.sh removes kept tags belonging to this checkout for the built stage after a successful build (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id _own_id
  _setup_checkout_dir "${_other}" "mockimg"
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  _other_id="${_other_id:-11111111111111111111111111111111}"
  _own_id="${OWN_CHECKOUT_ID:-22222222222222222222222222222222}"

  _seed_kept_in_store "${_other}" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${_own_id}" >/dev/null
  _seed_kept_in_store "${SANDBOX}" mockuser/mockimg:devel "sha256:cccc333333330000000000000000000000000000000000000000000000000000" "${_other_id}" >/dev/null
  _seed_kept_in_store "${_other}" mockuser/mockimg:runtime "sha256:dddd444444440000000000000000000000000000000000000000000000000000" "${_own_id}" >/dev/null
  printf 'mockuser/mockimg:devel\tsha256:bbbb222222220000000000000000000000000000000000000000000000000000\t%s\n' "${_other_id}" >> "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000000"

  run bash "${SANDBOX}/build.sh" devel
  assert_success

  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-bbbb22222222"

  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  refute_output --partial "cccc33333333"
  refute_output --partial "bbbb22222222"
  refute_output --partial "dddd44444444"
}

@test "build.sh keeps this checkout's kept tag when the rebuild fails (base#1551)" {
  local _own_id="${OWN_CHECKOUT_ID:-22222222222222222222222222222222}"
  _seed_kept_in_store "${TEMP_DIR}/other_keeper" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${_own_id}" >/dev/null
  : > "${DOCKER_STORE_SEEDED}"
  export DOCKER_BUILD_RC=1

  run bash "${SANDBOX}/build.sh" devel
  assert_failure

  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "devel-kept-aaaa11111111"
}

@test "build.sh hands compose a checkout id that does not reveal the path (base#1551)" {
  BASE_CHECKOUT_ID=inherited run bash "${SANDBOX}/build.sh" devel
  assert_success
  local _got _want
  _got="$(cat "${TEMP_DIR}/compose_checkout_id")"
  _want="$(_owner_id "${SANDBOX}")"
  assert_regex "${_got}" '^[0-9a-f]{32}$'
  assert_equal "${_got}" "${_want}"
  [[ "${_got}" != *"${SANDBOX}"* ]]
}

@test "build.sh regenerates a compose.yaml that predates the checkout label and leaves a current one alone (base#1551)" {
  local _regen_log="${TEMP_DIR}/regen.log"
  rm -f "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"
  cat > "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" <<EOS
#!/usr/bin/env bash
case "\${1:-}" in
  check-drift) exit 0 ;;
  *) printf 'apply\n' >> "${_regen_log}" ;;
esac
EOS
  chmod +x "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"
  printf '%s\n' 'services:' '  devel:' '    build:' '      context: .' > "${SANDBOX}/compose.yaml"
  : > "${_regen_log}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${_regen_log}" ]

  printf '%s\n' 'services:' '  devel:' '    build:' '      labels:' \
    '        base.image.checkout: "${BASE_CHECKOUT_ID:-}"' > "${SANDBOX}/compose.yaml"
  : > "${_regen_log}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ ! -s "${_regen_log}" ]
}

@test "build.sh explains the kept image and prints the docker rmi command on its own line in all four languages (base#1551)" {
  local _lang _line _seen=""
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL=""
  for _lang in en zh-TW zh-CN ja; do
    rm -f "${DOCKER_STORE_SEEDED}"
    : > "${DOCKER_STORE_FILE}"
    run bash "${SANDBOX}/build.sh" --lang "${_lang}" devel
    assert_success
    assert_line --regexp '^  docker rmi mockuser/mockimg:devel-kept-aaaa11111111$'
    _line="$(grep -F 'devel-kept-aaaa11111111 (' <<< "${output}")"
    [[ "${_seen}" != *"${_line}"* ]]
    _seen+="${_line}"
  done
}

@test "build.sh does not prune a foreign predecessor it failed to keep (base#1551)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL=""
  DOCKER_TAG_FAILS=1 run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "Could not keep image aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh records this directory for the images it builds and for the ones it keeps (base#1551)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL=""
  local _real _state="${XDG_STATE_HOME}/base-docker" _id _rec
  _real="$(cd -- "${SANDBOX}" && pwd -P)"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  _rec="$(_build_kept_files | head -n 1)"
  assert [ -f "${_rec}" ]
  grep -qF "mockuser/mockimg:devel-kept-aaaa11111111" "${_rec}"
  grep -qF "${DOCKER_INSPECT_PRE_ID}" "${_rec}"
  grep -qF "${_real}" "${_rec}"
  _id="$(cat "${TEMP_DIR}/compose_checkout_id")"
  assert_regex "${_id}" '^[0-9a-f]{32}$'
  assert_equal "$(cat "${_state}/checkouts/${_id}")" "${_real}"
}

@test "run.sh hands compose the same checkout id as build.sh when it builds the image itself (base#1551)" {
  local _from_build
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  _from_build="$(cat "${TEMP_DIR}/compose_checkout_id")"

  ln -s /source/dist/script/docker/wrapper/run.sh "${SANDBOX}/run.sh"
  rm "${SANDBOX}/build.sh" "${TEMP_DIR}/compose_checkout_id"
  : > "${DOCKER_CALL_LOG}"
  BASE_CHECKOUT_ID=inherited run bash "${SANDBOX}/run.sh" -d -t devel
  assert_success
  run cat "${DOCKER_CALL_LOG}"
  assert_output --regexp 'compose .* build devel'
  run cat "${TEMP_DIR}/compose_checkout_id"
  assert_output --regexp '^[0-9a-f]{32}$'
  assert_output "${_from_build}"
}

_run_without_build_wrapper() {
  ln -s /source/dist/script/docker/wrapper/run.sh "${SANDBOX}/run.sh"
  rm "${SANDBOX}/build.sh"
  : > "${DOCKER_STORE_SEEDED}"
  run bash "${SANDBOX}/run.sh" -d -t devel
  assert_success
  run cat "${DOCKER_CALL_LOG}"
  assert_output --regexp 'compose .* build devel'
}

@test "run.sh keeps another checkout's runtime image before building devel itself (base#1551)" {
  local _other="${TEMP_DIR}/other_repo"
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  printf 'mockuser/mockimg:runtime\tsha256:bbbb222222220000000000000000000000000000000000000000000000000000\t%s\n' \
    "$(_owner_id "${_other}")" > "${DOCKER_STORE_FILE}"
  _run_without_build_wrapper
  assert_output --regexp 'tag [^ ]+ mockuser/mockimg:runtime-kept-bbbb22222222.*compose .* build devel'
}

@test "run.sh removes its own kept devel tag after building devel itself (base#1551)" {
  _seed_kept_in_store "${TEMP_DIR}/other_keeper" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${OWN_CHECKOUT_ID}" >/dev/null
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"
  _run_without_build_wrapper
  assert_output --regexp 'compose .* build devel.*rmi mockuser/mockimg:devel-kept-aaaa11111111'
}

_assert_no_prune_help() {
  local _section="${output#*  --no-prune }"
  _section="${_section%%  --clean-tools *}"
  _section="$(printf '%s' "${_section}" | tr -s '[:space:]' ' ')"
  [[ "${_section}" =~ $1 ]]
  [[ "${_section}" =~ $2 ]]
}

@test "build.sh --no-prune keeps another checkout image before build and leaves own kept tags untouched after build (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id _rec
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  _rec="$(_seed_kept_in_store "${_other}" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${OWN_CHECKOUT_ID}")"
  printf 'mockuser/mockimg:runtime\tsha256:bbbb222222220000000000000000000000000000000000000000000000000000\t%s\n' "${_other_id}" >> "${DOCKER_STORE_FILE}"
  printf 'mockuser/mockimg:devel\tsha256:cccc333333330000000000000000000000000000000000000000000000000000\t%s\n' "${OWN_CHECKOUT_ID}" >> "${DOCKER_STORE_FILE}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000000"

  run bash "${SANDBOX}/build.sh" --no-prune devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert [ -f "${_rec}" ]

  export DOCKER_INSPECT_POST_ID="sha256:ffff666666660000000000000000000000000000000000000000000000000000"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "sha256:eeee55555555"
}

@test "build.sh --help explains --no-prune keeps foreign images and skips removing kept tags in all four languages (base#1551)" {
  run bash "${SANDBOX}/build.sh" --help
  assert_success
  _assert_no_prune_help '(kept|-kept-)' '(other|another|foreign).*(checkout|director)'

  run bash "${SANDBOX}/build.sh" --lang zh-TW --help
  assert_success
  _assert_no_prune_help '(保留.*tag|-kept-|保留標籤)' '(其他|別的|另一個).*(目錄|checkout).*保留'

  run bash "${SANDBOX}/build.sh" --lang zh-CN --help
  assert_success
  _assert_no_prune_help '(保留.*tag|-kept-|保留标签)' '(其他|别的|另一个).*(目录|checkout).*保留'

  run bash "${SANDBOX}/build.sh" --lang ja --help
  assert_success
  _assert_no_prune_help '(保持.*(タグ|tag)|-kept-|残.*(タグ|tag))' '(他|別).*(ディレクトリ|checkout).*(保持|残)'
}

@test "build.sh does not remove a kept-shaped tag whose suffix or kept record does not match (base#1551)" {
  local _rec_ok _id_suf _key_suf _rec_suf
  _id_suf="sha256:0000111122220000000000000000000000000000000000000000000000000010"
  _rec_ok="$(_seed_kept_in_store "${TEMP_DIR}/other_keeper" mockuser/mockimg:devel "sha256:3333333333330000000000000000000000000000000000000000000000000003" "${OWN_CHECKOUT_ID}")"
  _key_suf="$(printf '%s' "mockuser/mockimg:devel-kept-abcdef123456" | sha256sum | cut -d' ' -f1)"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  _rec_suf="${XDG_STATE_HOME}/base-docker/kept/${_key_suf}"
  printf '%s\n' "mockuser/mockimg:devel-kept-abcdef123456" "${_id_suf}" "${TEMP_DIR}/other_keeper" > "${_rec_suf}"
  {
    printf 'mockuser/mockimg:devel-kept-123456789abc\tsha256:1111111111110000000000000000000000000000000000000000000000000001\t%s\n' "${OWN_CHECKOUT_ID}"
    printf 'mockuser/mockimg:devel-kept-abcdef123456\t%s\t%s\n' "${_id_suf}" "${OWN_CHECKOUT_ID}"
    printf 'mockuser/mockimg:devel-kept-222222222222\tsha256:2222222222220000000000000000000000000000000000000000000000000002\t%s\n' "${OWN_CHECKOUT_ID}"
  } >> "${DOCKER_STORE_FILE}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000000"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-333333333333"
  refute_output --partial "devel-kept-123456789abc"
  refute_output --partial "devel-kept-abcdef123456"
  refute_output --partial "devel-kept-222222222222"
  assert [ ! -e "${_rec_ok}" ]
  assert [ -f "${_rec_suf}" ]
}

@test "build.sh succeeds without deleting the foreign image when writing the kept record fails (base#1551)" {
  mkdir -p "${XDG_STATE_HOME}/base-docker"
  : > "${XDG_STATE_HOME}/base-docker/kept"
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL=""

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh falls back to full id when short kept tag is occupied, warns when both are occupied, and releases 64-hex kept tags (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id
  local _id_a="sha256:aaaa111111110000000000000000000000000000000000000000000000000001"
  local _hex_a="aaaa111111110000000000000000000000000000000000000000000000000001"
  local _id_c="sha256:cccc333333330000000000000000000000000000000000000000000000000003"
  local _id_d="sha256:dddd444444440000000000000000000000000000000000000000000000000004"
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\n' "${_id_c}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "mockuser/mockimg:devel-kept-${_hex_a}"
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-${_hex_a}"
  refute_line --regexp 'mockuser/mockimg:devel-kept-aaaa11111111$'
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_RMI_LOG}"
  export DOCKER_INSPECT_POST_ID="sha256:ffff666666660000000000000000000000000000000000000000000000000006"
  run bash "${_other}/build.sh" devel
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-${_hex_a}"
  refute_line --regexp 'mockuser/mockimg:devel-kept-aaaa11111111$'

  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_RMI_LOG}"
  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\n' "${_id_c}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-%s\t%s\t%s\n' "${_hex_a}" "${_id_d}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "Could not keep image aaaa11111111"
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh warns without overwriting occupied kept tags when pre-build or kept-tag lookups fail (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id
  local _id_a="sha256:aaaa111111110000000000000000000000000000000000000000000000000001"
  local _hex_a="aaaa111111110000000000000000000000000000000000000000000000000001"
  local _id_c="sha256:cccc333333330000000000000000000000000000000000000000000000000003"
  local _id_d="sha256:dddd444444440000000000000000000000000000000000000000000000000004"
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"

  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\n' "${_id_c}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  DOCKER_FAIL_INSPECT_TARGET="devel-kept-aaaa11111111" run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_output --partial "Could not keep image aaaa11111111"
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  grep -qF $'mockuser/mockimg:devel-kept-aaaa11111111\t'"${_id_c}" "${DOCKER_STORE_FILE}"

  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\n' "${_id_c}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-%s\t%s\t%s\n' "${_hex_a}" "${_id_d}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  DOCKER_FAIL_INSPECT_TARGET="devel-kept-${_hex_a}" run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_output --partial "Could not keep image aaaa11111111"
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  grep -qF $'mockuser/mockimg:devel-kept-'"${_hex_a}"$'\t'"${_id_d}" "${DOCKER_STORE_FILE}"

  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}" > "${DOCKER_STORE_FILE}"
  DOCKER_FAIL_INSPECT_TARGET="mockuser/mockimg:devel" DOCKER_FAIL_INSPECT_FMT=".Id" run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_output --partial "mockuser/mockimg:devel"
  [[ "${output,,}" =~ (query|lookup|inspect|read|check|could\ not|failed|unable) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_TAG_LOG}"
  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}"
    printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\n' "${_id_c}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-${_hex_a}"
  refute_line --regexp 'mockuser/mockimg:devel-kept-aaaa11111111$'
}

@test "build.sh skips pruning displaced predecessor and explains when post-build or RepoTags lookup fails (base#1551)" {
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb000000000000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_ID_OTHER_TAGS="mockuser/mockimg:bl-devel"

  DOCKER_FAIL_INSPECT_FMT="RepoTags" run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_output --partial "aaaa00000000"
  [[ "${output,,}" =~ (query|lookup|inspect|read|check|could\ not|failed|unable) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  rm -f "${DOCKER_STORE_SEEDED}" "${DOCKER_BUILD_RAN}"
  : > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  export DOCKER_PRE_ID_OTHER_TAGS=""
  DOCKER_FAIL_AFTER_BUILD=1 DOCKER_FAIL_INSPECT_TARGET="mockuser/mockimg:devel" DOCKER_FAIL_INSPECT_FMT=".Id" \
    run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_output --partial "mockuser/mockimg:devel"
  [[ "${output,,}" =~ (query|lookup|inspect|read|check|could\ not|failed|unable) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  rm -f "${DOCKER_STORE_SEEDED}" "${DOCKER_BUILD_RAN}"
  : > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "sha256:aaaa00000000"
}

@test "build.sh leaves no kept tag or record when pre-build hook refuses and holds foreign images only after hook succeeds (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id _calls _hook_ln _tag_ln _build_ln
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  {
    printf 'mockuser/mockimg:devel\tsha256:aaaa111111110000000000000000000000000000000000000000000000000001\t%s\n' "${_other_id}"
    printf 'mockuser/mockimg:runtime\tsha256:bbbb222222220000000000000000000000000000000000000000000000000002\t%s\n' "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  mkdir -p "${SANDBOX}/script/hooks/pre"
  printf '#!/usr/bin/env bash\nexit 42\n' > "${SANDBOX}/script/hooks/pre/build.sh"
  chmod +x "${SANDBOX}/script/hooks/pre/build.sh"

  run bash "${SANDBOX}/build.sh" devel
  assert_equal "${status}" 42
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  assert_equal "$(_build_kept_files)" ""

  printf '#!/usr/bin/env bash\nprintf "pre-build-hook\\n" >> "%s"\n' "${DOCKER_CALL_LOG}" > "${SANDBOX}/script/hooks/pre/build.sh"
  chmod +x "${SANDBOX}/script/hooks/pre/build.sh"
  : > "${DOCKER_CALL_LOG}"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  _calls="$(< "${DOCKER_CALL_LOG}")"
  _hook_ln="$(grep -n '^pre-build-hook$' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _tag_ln="$(grep -n 'tag .*mockuser/mockimg:devel-kept-aaaa11111111' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _build_ln="$(grep -n 'compose .* build ' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  assert [ -n "${_hook_ln}" ]
  assert [ -n "${_tag_ln}" ]
  assert [ -n "${_build_ln}" ]
  (( _hook_ln < _tag_ln && _tag_ln < _build_ln ))
  assert [ -n "$(_build_kept_files)" ]
}

@test "run.sh leaves no kept tag or record when pre-run hook refuses and holds foreign images only after hook succeeds when building itself (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id _calls _hook_ln _tag_ln _build_ln
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  ln -s /source/dist/script/docker/wrapper/run.sh "${SANDBOX}/run.sh"
  rm "${SANDBOX}/build.sh"
  printf 'mockuser/mockimg:runtime\tsha256:bbbb222222220000000000000000000000000000000000000000000000000002\t%s\n' "${_other_id}" > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  mkdir -p "${SANDBOX}/script/hooks/pre"
  printf '#!/usr/bin/env bash\nexit 42\n' > "${SANDBOX}/script/hooks/pre/run.sh"
  chmod +x "${SANDBOX}/script/hooks/pre/run.sh"

  run bash "${SANDBOX}/run.sh" -d -t devel
  assert_equal "${status}" 42
  run cat "${DOCKER_TAG_LOG}"
  assert_output ""
  assert_equal "$(_build_kept_files)" ""

  printf '#!/usr/bin/env bash\nprintf "pre-run-hook\\n" >> "%s"\n' "${DOCKER_CALL_LOG}" > "${SANDBOX}/script/hooks/pre/run.sh"
  chmod +x "${SANDBOX}/script/hooks/pre/run.sh"
  : > "${DOCKER_CALL_LOG}"
  run bash "${SANDBOX}/run.sh" -d -t devel
  assert_success
  _calls="$(< "${DOCKER_CALL_LOG}")"
  _hook_ln="$(grep -n '^pre-run-hook$' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _tag_ln="$(grep -n 'tag .*mockuser/mockimg:runtime-kept-bbbb22222222' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  _build_ln="$(grep -n 'compose .* build devel' <<< "${_calls}" | head -n 1 | cut -d: -f1)"
  assert [ -n "${_hook_ln}" ]
  assert [ -n "${_tag_ln}" ]
  assert [ -n "${_build_ln}" ]
  (( _hook_ln < _tag_ln && _tag_ln < _build_ln ))
  assert [ -n "$(_build_kept_files)" ]
}

_fail_first_devel_lookups() {
  local _real="${BIN_DIR}/docker"
  mkdir -p "${TEMP_DIR}/flaky"
  : > "${TEMP_DIR}/flaky/count"
  cat > "${TEMP_DIR}/flaky/docker" <<EOS
#!/usr/bin/env bash
if [[ "\${1:-} \${2:-}" == "image inspect" && " \$* " == *" mockuser/mockimg:devel "* \\
    && "\$(wc -l < "${TEMP_DIR}/flaky/count")" -lt "$1" ]]; then
  printf 'failed\n' >> "${TEMP_DIR}/flaky/count"
  printf 'Error response from daemon: temporary failure\n' >&2
  exit 1
fi
exec "${_real}" "\$@"
EOS
  chmod +x "${TEMP_DIR}/flaky/docker"
  export PATH="${TEMP_DIR}/flaky:${PATH}"
}

@test "build.sh and run.sh still keep a foreign image when only the first lookups of its tag fail (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id
  local _id_a="sha256:aaaa111111110000000000000000000000000000000000000000000000000001"
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"
  printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}" > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  _fail_first_devel_lookups 1
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_equal "$(wc -l < "${TEMP_DIR}/flaky/count")" 1
  grep -qF $'mockuser/mockimg:devel-kept-aaaa11111111\t'"${_id_a}" "${DOCKER_STORE_FILE}"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  ln -s /source/dist/script/docker/wrapper/run.sh "${SANDBOX}/run.sh"
  rm "${SANDBOX}/build.sh"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_id_a}" "${_other_id}" > "${DOCKER_STORE_FILE}"
  : > "${TEMP_DIR}/flaky/count"
  _fail_first_devel_lookups 2
  run bash "${SANDBOX}/run.sh" -d -t devel
  assert_success
  assert_equal "$(wc -l < "${TEMP_DIR}/flaky/count")" 2
  grep -qF $'mockuser/mockimg:devel-kept-aaaa11111111\t'"${_id_a}" "${DOCKER_STORE_FILE}"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "build.sh keeps the foreign image that the pre-build hook left on the tag, not the one it replaced (base#1551)" {
  local _other="${TEMP_DIR}/other_repo" _other_id
  local _own="sha256:aaaa111111110000000000000000000000000000000000000000000000000001"
  local _foreign="sha256:ffff666666660000000000000000000000000000000000000000000000000006"
  _setup_checkout_dir "${_other}" mockimg
  _know_checkout "${_other}"
  _other_id="$(_owner_id "${_other}")"
  {
    printf 'mockuser/mockimg:devel\t%s\t%s\n' "${_own}" "${OWN_CHECKOUT_ID}"
    printf 'mockuser/incoming:devel\t%s\t%s\n' "${_foreign}" "${_other_id}"
  } > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_STORE_SEEDED}"
  mkdir -p "${SANDBOX}/script/hooks/pre"
  cat > "${SANDBOX}/script/hooks/pre/build.sh" <<'EOS'
#!/usr/bin/env bash
docker tag mockuser/incoming:devel mockuser/mockimg:devel
docker rmi mockuser/incoming:devel
EOS
  chmod +x "${SANDBOX}/script/hooks/pre/build.sh"
  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "mockuser/mockimg:devel-kept-ffff66666666"
  grep -qF $'mockuser/mockimg:devel-kept-ffff66666666\t'"${_foreign}" "${DOCKER_STORE_FILE}"
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "ffff66666666"
}

@test "build.sh keeps own kept tags with a reason when a successful build produces no target tag and releases them when it does (base#1551)" {
  local _rec
  _rec="$(_seed_kept_in_store "${TEMP_DIR}/other_keeper" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${OWN_CHECKOUT_ID}")"
  unset DOCKER_INSPECT_PRE_ID DOCKER_INSPECT_POST_ID
  : > "${DOCKER_STORE_SEEDED}"
  : > "${DOCKER_RMI_LOG}"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  assert_output --partial "mockuser/mockimg:devel"
  [[ "${output,,}" =~ (not\ found|no\ such|missing|absent|does\ not\ exist|not\ present|unconfirmed|cannot\ confirm|could\ not|skip|leave|keep|query|lookup|failed|unable) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert [ -f "${_rec}" ]

  export DOCKER_INSPECT_POST_ID="sha256:eeee555555550000000000000000000000000000000000000000000000000005"
  : > "${DOCKER_RMI_LOG}"
  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert [ ! -e "${_rec}" ]
}

@test "build.sh keeps a foreign image and completes when its checkout state record is unreadable or missing (base#1551)" {
  local _foreign_id="0123456789abcdef0123456789abcdef"
  export DOCKER_INSPECT_PRE_ID="sha256:aaaa111111110000000000000000000000000000000000000000000000000000"
  export DOCKER_INSPECT_POST_ID="sha256:bbbb222222220000000000000000000000000000000000000000000000000000"
  export DOCKER_PRE_CHECKOUT_LABEL="${_foreign_id}"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  rm -f "${DOCKER_STORE_SEEDED}" "${DOCKER_BUILD_RAN}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  : > "${DOCKER_STORE_FILE}"
  : > "${DOCKER_TAG_LOG}"
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_CALL_LOG}"
  mkdir -p "${XDG_STATE_HOME}/base-docker/checkouts/${_foreign_id}"

  run bash "${SANDBOX}/build.sh" devel
  assert_success
  run cat "${DOCKER_CALL_LOG}"
  assert_output --regexp 'compose .* build '
  run cat "${DOCKER_TAG_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}
