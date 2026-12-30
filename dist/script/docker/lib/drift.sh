#!/usr/bin/env bash
#
# drift.sh - setup drift detection (system+conf vs generated .env metadata).
#
# Compares current host state + setup.toml hash against the SETUP_* metadata
# baked into .env.generated, so build.sh / run.sh can auto-regenerate the
# derived artifacts when they drift: _check_setup_drift (the comparator),
# _setup_check_drift (the subcommand wrapper), and
# _announce_template_default_fallback (the template-default notice).
#
# Extracted from setup.sh (ADR-00000014, epic decompose-setup-sh). Calls into
# the conf accessors / resolvers / _setup_msg + globals in setup.sh; all
# resolve at call-time via the _lib.sh load order.

# Guard against double-sourcing.
if [[ -n "${_DOCKER_LIB_DRIFT_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_DRIFT_SOURCED=1

# ════════════════════════════════════════════════════════════════════
# _check_setup_drift <base_path>
#
# Compares current system state + setup.toml hash against .env's SETUP_*
# metadata. Prints drift descriptions to stderr when drift detected and
# returns 1 so the caller (build.sh / run.sh) can auto-regenerate the
# derived artifacts. Returns 0 (silent) when in sync.
#
# Requires .env to exist (caller checks first).
# ════════════════════════════════════════════════════════════════════
_check_setup_drift() {
  local _base="${1:?}"
  local _env_file="${_base}/.env.generated"
  [[ -f "${_env_file}" ]] || return 0

  # The reads below use `grep -P`, which only GNU grep built with PCRE has.
  # Each read ends in `|| true`, so a grep without it would leave every
  # stored value empty and the comparisons would all be skipped: no drift,
  # no output. Say so, and report drift so the caller regenerates instead of
  # trusting a comparison that never ran (base#1644).
  if [[ "$(printf 'K=v\n' | grep -oP '^K=\Kv' 2>/dev/null || true)" != "v" ]]; then
    _log_warn setup drift_grep_p_unsupported \
      "display=drift check skipped: this host's grep does not support grep -P (PCRE); the host tooling needs GNU grep, so the generated files are treated as drifted"
    return 1
  fi

  # Read stored values from .env.generated without polluting caller's env
  local _stored_hash="" _stored_df_hash="" _stored_gui="" _stored_gpu="" _stored_uid=""
  _stored_hash="$(   grep -oP '^SETUP_CONF_HASH=\K.*'       "${_env_file}" 2>/dev/null || true)"
  _stored_df_hash="$(grep -oP '^SETUP_DOCKERFILE_HASH=\K.*' "${_env_file}" 2>/dev/null || true)"
  _stored_gui="$(    grep -oP '^SETUP_GUI_DETECTED=\K.*'    "${_env_file}" 2>/dev/null || true)"
  _stored_gpu="$(    grep -oP '^GPU_ENABLED=\K.*'           "${_env_file}" 2>/dev/null || true)"
  _stored_uid="$(    grep -oP '^USER_UID=\K.*'              "${_env_file}" 2>/dev/null || true)"

  local _now_hash="" _now_df_hash="" _now_gui="" _now_gpu=""
  _compute_conf_hash       "${_base}" _now_hash
  _compute_dockerfile_hash "${_base}" _now_df_hash
  detect_gui _now_gui
  detect_gpu _now_gpu
  local _now_uid=""
  _now_uid="$(id -u)"

  local -a _drift=()
  [[ -n "${_stored_hash}"    && "${_now_hash}"    != "${_stored_hash}"    ]] \
    && _drift+=("setup.toml modified since last setup")
  [[ -n "${_stored_df_hash}" && "${_now_df_hash}" != "${_stored_df_hash}" ]] \
    && _drift+=("Dockerfile stage list changed since last setup (added/removed FROM ... AS <stage>)")
  [[ -n "${_stored_gpu}"     && "${_now_gpu}"     != "${_stored_gpu}"     ]] \
    && _drift+=("GPU detection changed: ${_stored_gpu} → ${_now_gpu}")
  [[ -n "${_stored_gui}"     && "${_now_gui}"     != "${_stored_gui}"     ]] \
    && _drift+=("GUI detection changed: ${_stored_gui} → ${_now_gui}")
  [[ -n "${_stored_uid}"     && "${_now_uid}"     != "${_stored_uid}"     ]] \
    && _drift+=("USER_UID changed: ${_stored_uid} → ${_now_uid}")

  if (( ${#_drift[@]} > 0 )); then
    local _d
    _log_warn setup env_drift_detected "display=drift detected since last setup.sh run:"
    for _d in "${_drift[@]}"; do
      _log_warn setup env_drift_detail "display=  - ${_d}" "detail=${_d}"
    done
    return 1
  fi
  return 0
}

# ════════════════════════════════════════════════════════════════════
# _setup_check_drift
#
# Build.sh / run.sh invoke this as a subprocess (instead of sourcing
# setup.sh) so internal helpers like _setup_msg can never shadow
# caller-side _msg keys ('s class of bug).
#
# Usage: _setup_check_drift [--base-path <path>] [--lang <code>]
# ════════════════════════════════════════════════════════════════════
_setup_check_drift() {
  local _base_path=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h|--help)
        usage
        ;;
      --base-path)
        _require_option_value setup "$1" "${2:-}"
        _base_path="$2"
        shift 2
        ;;
      --lang)
        _require_option_value setup "$1" "${2:-}"
        _LANG="$2"
        _sanitize_lang _LANG "setup"
        shift 2
        ;;
      *)
        _log_err setup conf_unknown_arg "display=$(_setup_msg errors unknown_arg): $1" "arg=$1"
        return 1
        ;;
    esac
  done

  if [[ -z "${_base_path}" ]]; then
    _base_path="$(cd -- "${_SETUP_SCRIPT_DIR}/../../../../.." && pwd -P)"
  fi

  _announce_template_default_fallback "${_base_path}"
  local _pending=0
  _setup_finish_ini "${_base_path}" check || _pending=1
  _check_setup_drift "${_base_path}"
  return "$(( $? || _pending ))"
}

# ════════════════════════════════════════════════════════════════════
_announce_unconverted_setup_conf() {
  local _root="$1" _source=template_defaults _record _message
  [[ -n "${_SETUP_LIB_DIR:-}" ]] || return 0
  # shellcheck source=dist/script/docker/lib/ini_to_toml_migrate.sh
  source "${_SETUP_LIB_DIR}/ini_to_toml_migrate.sh"
  local _ini="${_INI_TEAM_SOURCE}"
  [[ -f "${_root}/${_ini}" ]] || return 0
  if [[ -f "${_root}/setup.toml" ]]; then
    _record="$(_ini_conversion_path "${_root}" "${_ini}" existing)" || return 0
    [[ -z "${_record}" ]] || return 0
    _source=setup.toml
  fi
  local _active="${_source}"
  case "${_LANG:-en}" in
    zh-TW)
      [[ ${_source} == setup.toml ]] || _active=範本預設值
      _message="${_ini} 尚未轉換，沒有生效。目前使用的是 ${_active}。若要轉換，請先將 setup.toml（若存在）改名保留，再執行 ./.base/dist/script/base/init.sh。若要繼續使用 setup.toml，請移走 ${_ini}。" ;;
    zh-CN)
      [[ ${_source} == setup.toml ]] || _active=模板默认值
      _message="${_ini} 尚未转换，没有生效。当前使用的是 ${_active}。如需转换，请先将 setup.toml（如果存在）重命名保留，再执行 ./.base/dist/script/base/init.sh。如需继续使用 setup.toml，请移走 ${_ini}。" ;;
    ja)
      [[ ${_source} == setup.toml ]] || _active=テンプレートのデフォルト値
      _message="${_ini} は未変換のため適用されていません。現在は ${_active} が有効です。変換するには、setup.toml があれば別名で保存してから ./.base/dist/script/base/init.sh を実行してください。setup.toml を使い続ける場合は ${_ini} を別の場所に移してください。" ;;
    *)
      [[ ${_source} == setup.toml ]] || _active='template defaults'
      _message="${_ini} has not been converted and is not active. Currently using ${_active}. To convert, if setup.toml exists, rename it first, then run ./.base/dist/script/base/init.sh. To keep using setup.toml, move ${_ini} elsewhere." ;;
  esac
  _log_warn setup setup_conf_unconverted "display=${_message}" "path=${_ini}" "source=${_source}"
}

# _announce_template_default_fallback <base_path>
#
# Surface a one-shot WARN when the per-repo setup.toml provides no
# overrides — either missing entirely or present but containing no
# [section] headers. Called from both `_setup_apply` and
# `_setup_check_drift` so build.sh / run.sh's drift-check rebuild path
# also surfaces the heads-up (follow-up to).
# Emitted to stderr to keep stdout machine-parseable. promoted
# the level from INFO to WARN so the notice doesn't scroll past
# unnoticed in normal build.sh / run.sh output.
# ════════════════════════════════════════════════════════════════════
_announce_template_default_fallback() {
  local _base="${1:?"${FUNCNAME[0]}: missing base_path"}"
  # Existence check tracks the per-repo override file (setup.toml), the
  # source of truth
  local _repo_conf="${_base}/setup.toml"
  _announce_unconverted_setup_conf "${_base}"
  if [[ ! -f "${_repo_conf}" ]]; then
    _log_warn setup conf_no_repo_conf "display=$(_setup_msg warnings no_repo_conf)"
  elif ! grep -qE '^[[:space:]]*\[[^]]+\]' "${_repo_conf}"; then
    _log_warn setup conf_empty_repo_conf "display=$(_setup_msg warnings empty_repo_conf)"
  fi
}
