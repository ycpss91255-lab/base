#!/usr/bin/env bash
#
# Opt-in shell tab-completion installer for `just` (ADR-00000011).
#
# Reached as `just base completions install|uninstall [--shell ...]` via the
# consumer symlink script/base/completions.sh. It writes the DYNAMIC clap
# completion loader for the requested shell(s) into that shell's standard
# auto-load directory -- it never edits a shell rc. Because the loader is
# dynamic (`eval "$(JUST_COMPLETE=<shell> just)"` for bash, the generated
# completer for fish/zsh) the completions always reflect the live justfile,
# including the layered `docker::` / `base::` namespaces.
#
#   bash: ${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion/completions/just
#   fish: ${XDG_CONFIG_HOME:-$HOME/.config}/fish/completions/just.fish
#   zsh:  ${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions/_just
#
# For zsh the site-functions dir is only consulted if it is on $fpath; when it
# is not, a one-line hint is printed (stdout) -- but ~/.zshrc is never touched.

set -euo pipefail

_completions_self="$(readlink -f -- "${BASH_SOURCE[0]:-$0}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]:-$0}")"
# shellcheck source=dist/script/docker/lib/i18n.sh
source "$(dirname -- "${_completions_self}")/../docker/lib/i18n.sh"
# shellcheck source=dist/script/docker/lib/log.sh
source "$(dirname -- "${_completions_self}")/../docker/lib/log.sh"
# shellcheck source=dist/script/docker/lib/config_backup.sh
source "$(dirname -- "${_completions_self}")/../docker/lib/config_backup.sh"
unset _completions_self

# ── messaging ───────────────────────────────────────────────────────────────
# Diagnostics go to stderr; the zsh fpath hint (something the user may want to
# capture/eval) goes to stdout.

_msg() {
  printf '%s\n' "$*" >&2
}

_err() {
  printf 'completions.sh: %s\n' "$*" >&2
}

_usage() {
  cat <<'EOF'
Usage: completions.sh <install|uninstall> [--shell bash|zsh|fish|all]

Opt-in shell tab-completion for `just`. Writes the dynamic completion loader
into the shell's standard auto-load directory; never edits a shell rc.

  install     back up different content or a symbolic link's contents to
              .bak, .bak.1, ... before replacing it. Refuse broken links
              and directories. Leave identical regular files unchanged.
              For zsh, back up _just as just.bak, just.bak.1, ...
              A failed generator leaves the file intact and returns its status.
  uninstall   remove only a regular file matching the current loader.
              A modified file or symbolic link is kept.
              A read error keeps the file and returns a nonzero status.

  --shell     bash | zsh | fish | all  (default: detect from $SHELL)
  --lang      en | zh-TW | zh-CN | ja  (default: auto-detect from
              SETUP_LANG / $LANG)
  -h, --help  show this help
EOF
}

# ── target paths ────────────────────────────────────────────────────────────

_bash_target() {
  printf '%s/bash-completion/completions/just' \
    "${XDG_DATA_HOME:-${HOME}/.local/share}"
}

_fish_target() {
  printf '%s/fish/completions/just.fish' \
    "${XDG_CONFIG_HOME:-${HOME}/.config}"
}

_zsh_target() {
  printf '%s/zsh/site-functions/_just' "${XDG_DATA_HOME:-${HOME}/.local/share}"
}

# ── shell detection ─────────────────────────────────────────────────────────

_detect_shell() {
  local shell_name
  shell_name="$(basename "${SHELL:-}")"
  case "${shell_name}" in
    bash | zsh | fish)
      printf '%s' "${shell_name}"
      ;;
    *)
      _err "could not detect a supported shell from \$SHELL (${SHELL:-unset}); pass --shell bash|zsh|fish|all"
      return 1
      ;;
  esac
}

# ── install ─────────────────────────────────────────────────────────────────

_loader() {
  if [[ "$1" == bash ]]; then
    # shellcheck disable=SC2016
    printf 'eval "$(JUST_COMPLETE=bash just)"\n'
  else
    JUST_COMPLETE="$1" just
  fi
}

_replace_loader() {
  (
    local shell="$1" target="$2" dir="$3" tmp status backup_base="$2"
    mkdir -p -- "${dir}"
    tmp="$(mktemp -d -- "${dir}/.completions.XXXXXXXX")"
    trap 'rm -f -- "${tmp}/loader"; rmdir -- "${tmp}"' EXIT
    _loader "${shell}" > "${tmp}/loader" || {
      status=$?
      _err "could not generate completions for ${target}"
      return "${status}"
    }
    if [[ -f "${target}" ]]; then
      if [[ "${shell}" == zsh ]]; then
        backup_base="${dir}/just"
      fi
      _config_backup completions "${target}" 0 "${backup_base}" >&2 || return 1
    fi
    mv -fT -- "${tmp}/loader" "${target}"
  )
}

_install_one() {
  local shell="$1" target="$2" dir
  local -a statuses
  dir="$(dirname -- "${target}")"
  if [[ ( -e "${target}" || -L "${target}" ) && ! -f "${target}" ]]; then
    _err "cannot install over ${target}"
    return 1
  fi
  if [[ -f "${target}" && ! -L "${target}" ]]; then
    if ! _loader "${shell}" | _compare_loader "${target}"; then
      statuses=("${PIPESTATUS[@]}")
      if (( statuses[0] != 0 )); then
        _err "could not generate completions for ${target}"
        return "${statuses[0]}"
      elif (( statuses[1] > 1 )); then
        _err "kept ${target} (could not read file)"
        return "${statuses[1]}"
      fi
      _replace_loader "${shell}" "${target}" "${dir}"
    fi
  else
    _replace_loader "${shell}" "${target}" "${dir}"
  fi
  _msg "installed ${shell} completions -> ${target}"
  if [[ "${shell}" == zsh ]]; then
    _zsh_fpath_hint "${dir}"
  fi
}

# Print a one-line hint (stdout) telling the user how to put the zsh
# site-functions dir on $fpath -- only when it is not already there. Never
# edits ~/.zshrc. If zsh is not installed we cannot inspect the live $fpath, so
# we always print the hint.
_zsh_fpath_hint() {
  local dir="$1"
  if command -v zsh > /dev/null 2>&1; then
    # Read the whole $fpath listing and compare in-shell. Piping into
    # `grep -qxF` handed the answer to a reader that stops reading: grep
    # leaves on its match, the zsh still printing the rest of $fpath takes
    # SIGPIPE and exits 141, and this file's `pipefail` makes 141 the
    # PIPELINE's status -- so a directory that IS on $fpath read as absent
    # and the hint was printed anyway.
    local _entry
    local _on_fpath=1
    while IFS= read -r _entry || [[ -n "${_entry}" ]]; do
      if [[ "${_entry}" == "${dir}" ]]; then
        _on_fpath=0
      fi
    done < <(zsh -c 'print -l $fpath' 2> /dev/null)
    if (( _on_fpath == 0 )); then
      return 0
    fi
  fi
  printf 'fpath+=(%s); autoload -U compinit; compinit\n' "${dir}"
}

# ── uninstall ───────────────────────────────────────────────────────────────

_compare_loader() {
  local status=0
  cmp -s -- - "$1" || status=$?
  cat > /dev/null || return 2
  return "${status}"
}

_uninstall_one() {
  (
    local shell="$1" target="$2" reason remove
    local -a statuses
    if [[ -L "${target}" ]]; then
      reason="symbolic link"
    elif [[ ! -e "${target}" ]]; then
      _msg "nothing to remove at ${target}"
      return 0
    elif [[ ! -f "${target}" ]]; then
      _msg "kept ${target} (not a regular file)"
      return 0
    else
      if _loader "${shell}" | _compare_loader "${target}"; then
        rm -f -- "${target}"
        _msg "removed ${target}"
        return 0
      else
        statuses=("${PIPESTATUS[@]}")
      fi
      if (( statuses[1] > 1 )); then
        _err "kept ${target} (could not read file)"
        return "${statuses[1]}"
      elif (( statuses[0] != 0 )); then
        reason="could not generate the current loader"
      else
        reason="content differs, possibly generated by an older just"
      fi
    fi
    printf -v remove 'rm -- %q' "${target}"
    _msg "kept ${target} (${reason}). To remove it: ${remove}"
  )
}

_do() {
  local action="$1" shell="$2" target
  case "${shell}" in
    bash) target="$(_bash_target)" ;;
    zsh) target="$(_zsh_target)" ;;
    fish) target="$(_fish_target)" ;;
  esac
  case "${action}" in
    install) _install_one "${shell}" "${target}" ;;
    uninstall) _uninstall_one "${shell}" "${target}" ;;
  esac
}

main() {
  local action="" shell=""
  local _LANG
  _resolve_lang _LANG

  while [[ $# -gt 0 ]]; do
    case "$1" in
      install | uninstall)
        action="$1"
        shift
        ;;
      --shell)
        _require_option_value completions "$@"
        shell="$2"
        shift 2
        ;;
      --lang)
        _require_option_value completions "$@"
        _LANG="$2"
        _sanitize_lang _LANG "completions"
        shift 2
        ;;
      -h | --help)
        _usage
        return 0
        ;;
      *)
        _err "unknown argument: $1"
        _usage >&2
        return 2
        ;;
    esac
  done

  if [[ -z "${action}" ]]; then
    _err "missing action (install|uninstall)"
    _usage >&2
    return 2
  fi

  if [[ -z "${shell}" ]]; then
    shell="$(_detect_shell)" || return 1
  fi

  case "${shell}" in
    bash | zsh | fish)
      _do "${action}" "${shell}"
      ;;
    all)
      _do "${action}" bash
      _do "${action}" zsh
      _do "${action}" fish
      ;;
    *)
      _err "unknown --shell '${shell}' (want bash|zsh|fish|all)"
      return 2
      ;;
  esac
}

main "$@"
