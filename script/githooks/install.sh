#!/usr/bin/env bash
# install.sh - turn on the tracked git hooks in .githooks/ for this repo.
#
#   install.sh           activate .githooks, chaining another core.hooksPath
#   install.sh --force   same, even if .git/hooks has active hooks
#   install.sh --check   exit 0 when the tracked hooks are active, 1 if not
#
# Writes only the local config, never --global. Refuses while .git/hooks
# holds an active hook, because core.hooksPath stops git from running those.
set -euo pipefail

readonly _HOOKS_PATH='.githooks'
readonly _PRESENCE_HOOK='push-to-checkout'
readonly -a _CHAIN_HOOKS=(
  applypatch-msg pre-applypatch post-applypatch
  pre-commit pre-merge-commit prepare-commit-msg commit-msg post-commit
  pre-rebase post-checkout post-merge pre-push post-rewrite pre-auto-gc
  reference-transaction sendemail-validate fsmonitor-watchman
  p4-changelist p4-prepare-changelist p4-post-changelist p4-pre-submit
  post-index-change post-update pre-receive update proc-receive post-receive
)

_current_hooks_path() {
  git config --local --get core.hooksPath || true
}

_absolute_path() {
  local _root
  if [[ "${1}" == /* ]]; then
    printf '%s\n' "${1}"
    return 0
  fi
  _root="$(git rev-parse --show-toplevel 2>/dev/null || git rev-parse --absolute-git-dir)"
  printf '%s/%s\n' "${_root}" "${1}"
}

_chain_path() {
  local _common
  _common="$(git rev-parse --path-format=absolute --git-common-dir)"
  printf '%s/base-hooks-chain\n' "${_common}"
}

_points_at_chain() {
  local _path
  _path="$(_absolute_path "$(git config --local --type=path --get core.hooksPath)")"
  [[ "${_path}" == "${1}" || "${_path}" -ef "${1}" ]]
}

_dispatcher_ready() {
  [[ -x "${1}/.dispatch" && -f "${1}/.original-path" ]]
}

_chain_ready() {
  local _hook
  _dispatcher_ready "${1}" || return 1
  for _hook in "${_CHAIN_HOOKS[@]}"; do
    [[ -L "${1}/${_hook}" && "$(readlink -- "${1}/${_hook}")" == .dispatch ]] \
      || return 1
  done
}

_link_chain_hooks() {
  local _chain="${1}" _original _hook
  for _hook in "${_CHAIN_HOOKS[@]}"; do
    ln -sfn -- .dispatch "${_chain}/${_hook}"
  done
  IFS= read -r -d '' _original < "${_chain}/.original-path"
  _original="$(_absolute_path "${_original}")"
  if [[ -x "${_original}/${_PRESENCE_HOOK}" ]]; then
    ln -sfn -- .dispatch "${_chain}/${_PRESENCE_HOOK}"
  else
    rm -f -- "${_chain}/${_PRESENCE_HOOK}"
  fi
}

_write_dispatcher() {
  cat <<'DISPATCHER'
#!/usr/bin/env bash
set -euo pipefail

dir="${0%/*}"
hook="${0##*/}"
IFS= read -r -d '' original < "${dir}/.original-path"
root="$(git rev-parse --show-toplevel 2>/dev/null || git rev-parse --absolute-git-dir)"
[[ "${original}" == /* ]] || original="${root}/${original}"

tracked="${root}/.githooks/${hook}"
existing="${original}/${hook}"
hooks=()
[[ -f "${tracked}" && -x "${tracked}" && ! "${tracked}" -ef "$0" ]] && hooks+=("${tracked}")
[[ -f "${existing}" && -x "${existing}" && ! "${existing}" -ef "$0" && ! "${existing}" -ef "${tracked}" ]] && hooks+=("${existing}")

case "${#hooks[@]}" in
  0) exit 0 ;;
  1) exec "${hooks[0]}" "$@" ;;
esac

status=0
case "${hook}" in
  pre-push|pre-receive|post-receive|post-rewrite|reference-transaction)
    input="$(mktemp "${TMPDIR:-/tmp}/base-hook-stdin.XXXXXXXX")"
    trap 'rm -f -- "${input}"' EXIT
    cat > "${input}"
    for target in "${hooks[@]}"; do
      "${target}" "$@" < "${input}" || status=$?
    done
    ;;
  *)
    for target in "${hooks[@]}"; do
      "${target}" "$@" || status=$?
    done
    ;;
esac
exit "${status}"
DISPATCHER
}

_install_chain() (
  local _chain="${1}" _stage _state='already active'
  if _points_at_chain "${_chain}"; then
    if ! _dispatcher_ready "${_chain}"; then
      echo "git hooks: incomplete dispatcher at '${_chain}'; set core.hooksPath back to your hooks directory and re-run." >&2
      return 1
    fi
    _chain_ready "${_chain}" || _state='active, restored dispatcher links'
    _link_chain_hooks "${_chain}"
    echo "git hooks: ${_state} (core.hooksPath=${_chain})"
    return 0
  fi

  if [[ -L "${_chain}" ]]; then
    echo "git hooks: dispatcher path '${_chain}' is a symlink" >&2
    return 1
  fi
  mkdir -p -- "${_chain}"
  _stage="$(mktemp -d "${_chain}/.installing.XXXXXXXX")"
  trap 'rm -rf -- "${_stage}"' EXIT
  printf '%s\0' "$(git config --local --type=path --get core.hooksPath)" \
    > "${_stage}/.original-path"
  _write_dispatcher > "${_stage}/.dispatch"
  chmod +x "${_stage}/.dispatch"
  mv -f -- "${_stage}/.dispatch" "${_stage}/.original-path" "${_chain}/"
  _link_chain_hooks "${_chain}"
  git config --local core.hooksPath "${_chain}"
  echo "git hooks: active (core.hooksPath=${_chain})"
)

# Prints each executable, non-sample hook under the repo's .git/hooks.
_active_legacy_hooks() {
  local _dir _f
  _dir="$(git rev-parse --git-common-dir)/hooks"
  [[ -d "${_dir}" ]] || return 0
  for _f in "${_dir}"/*; do
    [[ -f "${_f}" && -x "${_f}" ]] || continue
    [[ "${_f}" != *.sample ]] || continue
    printf '%s\n' "${_f##*/}"
  done
}

_check() {
  local _cur _chain
  _cur="$(_current_hooks_path)"
  if [[ "${_cur}" == "${_HOOKS_PATH}" ]]; then
    echo "git hooks: active (core.hooksPath=${_HOOKS_PATH})"
    return 0
  fi
  if [[ -n "${_cur}" ]]; then
    _chain="$(_chain_path)"
    if _points_at_chain "${_chain}" && _chain_ready "${_chain}"; then
      echo "git hooks: active (core.hooksPath=${_cur})"
      return 0
    fi
  fi
  echo "git hooks: not active (core.hooksPath='${_cur}'); run: just githooks install"
  return 1
}

_install() {
  local _force="${1}" _cur
  _cur="$(_current_hooks_path)"
  if [[ "${_cur}" == "${_HOOKS_PATH}" ]]; then
    echo "git hooks: already active (core.hooksPath=${_HOOKS_PATH})"
    return 0
  fi
  if [[ -n "${_cur}" ]]; then
    _install_chain "$(_chain_path)"
    return
  fi
  local -a _legacy=()
  mapfile -t _legacy < <(_active_legacy_hooks)
  if (( ${#_legacy[@]} > 0 )) && [[ "${_force}" != 1 ]]; then
    echo "git hooks: .git/hooks has active hooks that would stop running: ${_legacy[*]}. Re-run with --force to accept that." >&2
    return 1
  fi
  git config --local core.hooksPath "${_HOOKS_PATH}"
  echo "git hooks: active (core.hooksPath=${_HOOKS_PATH})"
}

main() {
  case "${1:-}" in
    --check) _check ;;
    --force) _install 1 ;;
    '') _install 0 ;;
    *) echo "usage: install.sh [--force | --check]" >&2; return 2 ;;
  esac
}

main "$@"
