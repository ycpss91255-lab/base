#!/usr/bin/env bash
#
# logrotate.sh -- shared glog-style log-rotation primitives.
#
# Pure, side-effect-free functions (no strict-mode assumptions, no
# source-time actions) shared by the two log producers that both want
# "newest per-start real file + stable symlink + bounded history":
#
#   - the wrapper transcript (host-side lib/transcript.sh): real file
#     `log/<verb>/<ts>-<traceid8>.log`, stable symlink `latest.log`.
#   - the container-log tee (in-image runtime/logging.sh): real file
#     `log/<svc>/<svc>_<ts>.log`, stable symlink `log/<svc>/<svc>.log`.
#
# Both need to (a) repoint a stable symlink at the run's real file so
# `tail <symlink>` always shows the current run, and (b) prune old
# per-start real files by keep-count AND age (stricter wins) without
# ever touching the symlink. That logic used to live only inside
# transcript.sh (_transcript_prune + the latest.log ln); it is extracted
# here so the container-log tee reuses it verbatim instead of a second
# parallel implementation. The symlink NAME, dir, keep, and days are all
# parameters, so each producer keeps its own naming scheme.
#
# The file is COPY'd into every image at /usr/local/lib/base/logrotate.sh
# (alongside logging.sh) so the in-image container-log tee can source it;
# host-side, lib/transcript.sh sources it via ../runtime/logrotate.sh.
#
# Refs:    ADR-00000021, ADR-00000007.

# Guard against double-sourcing (transcript.sh and logging.sh may both be
# in the same source graph in a unit spec).
if [[ -n "${_DOCKER_RUNTIME_LOGROTATE_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_RUNTIME_LOGROTATE_SOURCED=1

# _logrotate_repoint <real_file> <symlink_name>
#   Point <dir>/<symlink_name> at <real_file>, where <dir> is the
#   directory holding <real_file>. The link target is the RELATIVE
#   basename (not an absolute path) so the symlink survives the whole
#   log dir being moved (e.g. a bind-mount remap). `ln -sfn` atomically
#   replaces any pre-existing file/symlink of that name. Repointing does
#   NOT delete the previously-linked file -- history is retained; the old
#   real files age out via _logrotate_prune. Best-effort: a failure
#   leaves the previous symlink untouched and never aborts the caller.
_logrotate_repoint() {
  local _real="${1:?_logrotate_repoint: missing real file}"
  local _link="${2:?_logrotate_repoint: missing symlink name}"
  local _dir
  _dir="$(dirname -- "${_real}")"
  ln -sfn "$(basename -- "${_real}")" "${_dir}/${_link}" 2>/dev/null || true
}

_logrotate_prune() {
  local _dir="${1:?_logrotate_prune: missing dir}"
  local _link="${2:?_logrotate_prune: missing symlink name}"
  local _keep="${3:-20}" _days="${4:-14}" _re="${5:-}"
  [[ -d "${_dir}" ]] || return 0
  local LC_ALL=C
  local _f _base

  while IFS= read -r -d '' _f; do
    _base="${_f##*/}"
    [[ "${_base}" == "${_link}" ]] && continue
    if [[ -n "${_re}" && ! "${_base}" =~ ${_re} ]]; then
      continue
    fi
    rm -f -- "${_f}" 2>/dev/null || true
  done < <(find "${_dir}" -maxdepth 1 -type f -name '*.log' -mtime "+${_days}" -print0 2>/dev/null)

  local -a _files=() _paths=()
  local _i _j
  while IFS= read -r -d '' _f; do
    _paths+=("${_f}")
  done < <(printf '%s\0' "${_dir}"/*.log)
  for (( _j=${#_paths[@]}-1; _j>=0; _j-- )); do
    _f="${_paths[_j]}"
    [[ -f "${_f}" && ! -h "${_f}" ]] || continue
    _base="${_f##*/}"
    [[ "${_base}" == "${_link}" || "${_base}" == *$'\n'* ]] && continue
    if [[ -n "${_re}" && ! "${_base}" =~ ${_re} ]]; then
      continue
    fi
    _i=${#_files[@]}
    if (( _i > _keep )); then
      _files+=("${_files[_keep]}")
      _i=${_keep}
    fi
    while (( _i > 0 )) && [[ ! "${_f}" -ot "${_files[_i-1]}" ]]; do
      _files[_i]="${_files[_i-1]}"
      _i=$((_i - 1))
    done
    _files[_i]="${_f}"
  done

  for (( _i=_keep; _i<${#_files[@]}; _i++ )); do
    rm -f -- "${_files[_i]}" 2>/dev/null || true
  done
  return 0
}
