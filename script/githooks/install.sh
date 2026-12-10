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
readonly -a _CHAIN_HOOKS=(
  applypatch-msg pre-applypatch post-applypatch
  pre-commit pre-merge-commit prepare-commit-msg commit-msg post-commit
  pre-rebase post-checkout post-merge pre-push post-rewrite pre-auto-gc
  reference-transaction sendemail-validate fsmonitor-watchman
  p4-changelist p4-prepare-changelist p4-post-changelist p4-pre-submit
  post-index-change post-update pre-receive update proc-receive post-receive
  push-to-checkout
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

_original_path_ready() {
  local _original
  [[ -f "${1}/.original-path" ]] || return 1
  IFS= read -r -d '' _original < "${1}/.original-path" || return 1
  [[ -n "${_original}" ]]
}

_is_current_dispatcher() {
  [[ -f "${1}" && ! -L "${1}" && -x "${1}" ]] \
    && cmp -s -- "${1}" <(_write_dispatcher)
}

_changed_chain_files() {
  local _chain="${1}" _name
  for _name in "${_CHAIN_HOOKS[@]}" .dispatch; do
    _is_current_dispatcher "${_chain}/${_name}" || printf '%s\n' "${_name}"
  done
  _original_path_ready "${_chain}" || printf '%s\n' .original-path
}

_keep_replaced_file() {
  local _file="${1}" _original="${2}" _kept
  _kept="$(mktemp -u -- "${_file}.replaced.XXXXXXXX")"
  mv -T -- "${_file}" "${_kept}"
  if [[ "${_file##*/}" == .dispatch ]]; then
    echo "git hooks: replaced a different dispatcher, kept as '${_kept}'. If it is your own hook, add it to your hooks directory '${_original}'." >&2
  else
    echo "git hooks: '${_file}' was not written by install and no longer runs, kept as '${_kept}'. To run it, add it to your hooks directory '${_original}'." >&2
  fi
}

_place_dispatcher() {
  local _stage="${1}" _chain="${2}" _name="${3}" _original
  local _file="${_chain}/${_name}"
  _is_current_dispatcher "${_file}" && return 0
  if [[ -e "${_file}" || -L "${_file}" ]] \
    && [[ "$(readlink -- "${_file}")" != .dispatch ]] \
    && ! cmp -s -- "${_file}" "${_stage}/.dispatch" \
    && { [[ "${_name}" == .dispatch ]] || ! cmp -s -- "${_file}" "${_chain}/.dispatch"; }; then
    IFS= read -r -d '' _original < "${_chain}/.original-path"
    _keep_replaced_file "${_file}" "${_original}"
  fi
  cp -p -- "${_stage}/.dispatch" "${_stage}/next"
  mv -fT -- "${_stage}/next" "${_file}"
}

_write_chain_hooks() {
  local _stage="${1}" _chain="${2}" _name
  for _name in "${_CHAIN_HOOKS[@]}"; do
    _place_dispatcher "${_stage}" "${_chain}" "${_name}"
  done
  _place_dispatcher "${_stage}" "${_chain}" .dispatch
}

_write_dispatcher() {
  cat <<'DISPATCHER'
#!/usr/bin/env bash
set -euo pipefail

dir="${0%/*}"
hook="${0##*/}"
IFS= read -r -d '' original < "${dir}/.original-path"

repo_root() {
  git rev-parse --show-toplevel 2>/dev/null || git rev-parse --absolute-git-dir
}

if [[ "${original}" != /* ]]; then
  base=''
  caller="$(cat -- "/proc/${PPID}/comm" 2>/dev/null || true)"
  case "${caller}" in
    git|git-*) base="$(readlink -- "/proc/${PPID}/cwd" || true)" ;;
  esac
  original="${base:-$(repo_root)}/${original}"
fi

tracked=''
case "${hook}" in
  pre-receive|update|proc-receive|post-receive|post-update|push-to-checkout|reference-transaction|pre-auto-gc|post-index-change)
    export BASE_HOOKS_RECEIVING=1
    ;;
  commit-msg|pre-push)
    [[ -n "${BASE_HOOKS_RECEIVING:-}" ]] || tracked="$(repo_root)/.githooks/${hook}"
    ;;
esac
existing="${original}/${hook}"
hooks=()
[[ -f "${tracked}" && -x "${tracked}" && ! "${tracked}" -ef "$0" ]] && hooks+=("${tracked}")
[[ -f "${existing}" && -x "${existing}" && ! "${existing}" -ef "$0" && ! "${existing}" -ef "${tracked}" ]] && hooks+=("${existing}")

update_worktree() {
  local head=HEAD
  cd -- "${GIT_WORK_TREE}"
  unset GIT_WORK_TREE
  if ! git update-index -q --ignore-submodules --refresh; then
    echo "Up-to-date check failed"
    return 1
  fi
  if ! git diff-files --quiet --ignore-submodules --; then
    echo "Working directory has unstaged changes"
    return 1
  fi
  git rev-parse --quiet --verify HEAD > /dev/null || head="$(git hash-object -t tree /dev/null)"
  if ! git diff-index --quiet --cached --ignore-submodules "${head}" --; then
    echo "Working directory has staged changes"
    return 1
  fi
  if ! git read-tree -u -m "${1}"; then
    echo "Could not update working tree to new HEAD"
    return 1
  fi
}

case "${#hooks[@]}" in
  0)
    [[ "${hook}" == push-to-checkout ]] || exit 0
    update_worktree "$@" >&2
    exit
    ;;
  1) exec "${hooks[0]}" "$@" ;;
esac

input=/dev/null
if [[ "${hook}" == pre-push ]]; then
  input="$(mktemp "${TMPDIR:-/tmp}/base-hook-stdin.XXXXXXXX")"
  trap 'rm -f -- "${input}"' EXIT
  cat > "${input}"
fi
status=0
for target in "${hooks[@]}"; do
  "${target}" "$@" < "${input}" || status=$?
done
exit "${status}"
DISPATCHER
}

_install_chain() (
  local _chain="${1}" _stage _state='active' _chained=0
  if _points_at_chain "${_chain}"; then
    _chained=1
    if ! _original_path_ready "${_chain}"; then
      echo "git hooks: incomplete dispatcher at '${_chain}'; set core.hooksPath back to your hooks directory and re-run." >&2
      return 1
    fi
    _state='already active'
    [[ -z "$(_changed_chain_files "${_chain}")" ]] || _state='active, repaired the dispatcher'
  elif [[ -L "${_chain}" ]]; then
    echo "git hooks: dispatcher path '${_chain}' is a symlink" >&2
    return 1
  fi

  mkdir -p -- "${_chain}"
  _stage="$(mktemp -d "${_chain}/.installing.XXXXXXXX")"
  trap 'rm -rf -- "${_stage}"' EXIT
  _write_dispatcher > "${_stage}/.dispatch"
  chmod +x "${_stage}/.dispatch"
  if (( ! _chained )); then
    printf '%s\0' "$(git config --local --type=path --get core.hooksPath)" \
      > "${_stage}/.original-path"
    mv -f -- "${_stage}/.original-path" "${_chain}/"
  fi
  _write_chain_hooks "${_stage}" "${_chain}"
  (( _chained )) || git config --local core.hooksPath "${_chain}"
  echo "git hooks: ${_state} (core.hooksPath=${_chain})"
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
  local -a _changed=()
  _cur="$(_current_hooks_path)"
  if [[ "${_cur}" == "${_HOOKS_PATH}" ]]; then
    echo "git hooks: active (core.hooksPath=${_HOOKS_PATH})"
    return 0
  fi
  if [[ -n "${_cur}" ]]; then
    _chain="$(_chain_path)"
    if _points_at_chain "${_chain}"; then
      mapfile -t _changed < <(_changed_chain_files "${_chain}")
      if (( ${#_changed[@]} == 0 )); then
        echo "git hooks: active (core.hooksPath=${_cur})"
        return 0
      fi
      echo "git hooks: not active, missing or changed in '${_chain}': ${_changed[*]}; run: just githooks install"
      return 1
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
