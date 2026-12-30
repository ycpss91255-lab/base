#!/usr/bin/env bash

_WORKER_REFS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" \
  &> /dev/null && pwd)"
readonly _WORKER_REFS_DIR

err() { printf '[worker-refs] %s\n' "$*" >&2; }

usage() {
  cat <<'EOF'
Usage: just release worker-refs [<repo-root>]

Move every ref in .github/workflows/ that calls a base workflow at a version
tag to the version in .version. GitHub takes no expression there, so the tag
is a literal that each release has to move.

Run it after .version is bumped and commit both in the release commit.
Nothing is written when .version or any of those refs is not a version tag.

Exit 0 = every ref names .version; 1 = refused; 2 = usage error.
EOF
}

_worker_refs_check() {
  local _file="$1" _hits="$2" _line _ref _bad=0
  while IFS= read -r _line; do
    _ref="${_line#*@}"
    _ref="${_ref%%[\"\'[:space:]]*}"
    if ! "${_WORKER_REFS_DIR}/tag_format.sh" "${_ref}" 2> /dev/null; then
      err "not a version tag: ${_file}:${_line}"
      _bad=1
    fi
  done <<< "${_hits}"
  return "${_bad}"
}

_worker_refs_rewrite() {
  local _root="$1" _slug="$2" _version _file _head _hits _rc _total=0 _bad=0
  local -a _files=()

  _version="$(< "${_root}/.version")" || return 1
  if ! "${_WORKER_REFS_DIR}/tag_format.sh" "${_version}"; then
    err "REFUSING: ${_root}/.version does not hold a version tag."
    return 1
  fi

  _head="^[[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*[\"']?${_slug}/\\.github/workflows/[^@\"'[:space:]]+"
  for _file in "${_root}"/.github/workflows/*.yaml "${_root}"/.github/workflows/*.yml; do
    _rc=0
    _hits="$(grep -nE "${_head}" "${_file}")" || _rc=$?
    (( _rc <= 1 )) || return 1
    (( _rc == 0 )) || continue
    _files+=("${_file}")
    _total=$(( _total + $(grep -c '' <<< "${_hits}") ))
    _worker_refs_check "${_file#"${_root}/"}" "${_hits}" || _bad=1
  done

  if (( _bad != 0 )); then
    err "REFUSING: nothing was written."
    return 1
  fi
  if (( _total == 0 )); then
    err "REFUSING: no ref to ${_slug}/.github/workflows/ under ${_root}/.github/workflows."
    return 1
  fi
  sed -i -E "s%(${_head})@[^\"'[:space:]]+%\\1@${_version}%" "${_files[@]}" || return 1
  printf 'worker refs: %d at %s\n' "${_total}" "${_version}"
}

main() {
  set -euo pipefail
  shopt -s nullglob

  case "${1:-}" in
    -h|--help)
      usage
      return 0
      ;;
    -*)
      err "unknown option: $1"
      return 2
      ;;
  esac
  if (( $# > 1 )); then
    err "expected at most one argument, the repository root."
    return 2
  fi

  # shellcheck source=dist/script/base/upstream.sh
  source "${_WORKER_REFS_DIR}/../../dist/script/base/upstream.sh"
  _worker_refs_rewrite "${1:-${_WORKER_REFS_DIR}/../..}" "${BASE_UPSTREAM_SLUG}"
}

if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then
  main "$@"
fi
