#!/usr/bin/env bash

readonly _EXEC_STDERR_NULL_ROOTS=('dist' 'script')

# shellcheck disable=SC2016
readonly _EXEC_STDERR_NULL_AWK='
BEGIN {
  word = "(\"[^\"]*\"|\047[^\047]*\047|[^ \t;&|<>()\"\047`])+"
  redir = "(\\{[A-Za-z_][A-Za-z0-9_]*\\}|[0-9]+)?(<>|>>|>\\||<&|>&|<|>)[ \t]*([<>]\\([^)]*\\)|" word ")"
  bare = "(^|[;&|{(!]|(^|[ \t;])(if|elif|then|else|while|until|do)[ \t])[ \t]*exec([ \t]+" redir ")+[ \t]*($|[;&|)}#])"
  null = "[ \t]2(>>|>\\||>)[ \t]*[\"\047]?/dev/null[\"\047]?([ \t;&|)}#]|$)"
}
function judge(text, name, line,   rest, stmt) {
  if (text ~ /^[ \t]*#/) return
  rest = text
  while (match(rest, bare)) {
    stmt = substr(rest, RSTART, RLENGTH)
    rest = substr(rest, RSTART + RLENGTH)
    if (!sub(null, " ", stmt)) continue
    if (stmt !~ /[<>]/ || stmt ~ />&2([^0-9]|$)/) continue
    printf "%s:%d: %s\n", name, line, text
    return
  }
}
FNR == 1 { if (held != "") judge(held, prev, start); held = "" }
{
  if (held == "") start = FNR
  prev = substr(FILENAME, length(root) + 2)
  if ($0 ~ /\\$/ && held $0 !~ /^[ \t]*#/) { held = held substr($0, 1, length($0) - 1); next }
  judge(held $0, prev, start)
  held = ""
}
END { if (held != "") judge(held, prev, start) }
'

_run_exec_stderr_null() {
  echo "--- Running bare exec stderr lint ---"
  local _root _hits _count
  local -a _files=()
  for _root in "${_EXEC_STDERR_NULL_ROOTS[@]}"; do
    if [[ ! -d "${REPO_ROOT}/${_root}" ]]; then
      _die ci_exec_stderr_null "scan root '${_root}/' not found under ${REPO_ROOT}"
      return 1
    fi
    while IFS= read -r -d '' _hits; do
      _files+=("${_hits}")
    done < <(find "${REPO_ROOT}/${_root}" -name '*.sh' -type f -print0 | sort -z)
  done
  if (( ${#_files[@]} == 0 )); then
    _die ci_exec_stderr_null "no *.sh file under ${_EXEC_STDERR_NULL_ROOTS[*]}, nothing was checked"
    return 1
  fi
  if ! _hits="$(awk -v root="${REPO_ROOT}" "${_EXEC_STDERR_NULL_AWK}" "${_files[@]}")"; then
    _die ci_exec_stderr_null "awk failed while scanning ${_EXEC_STDERR_NULL_ROOTS[*]}"
    return 1
  fi
  if [[ -n "${_hits}" ]]; then
    printf '%s\n' "${_hits}"
    _count="$(grep -c '' <<< "${_hits}")"
    _die ci_exec_stderr_null \
      "${_count} exec statement(s) without a command also send stderr to /dev/null, which silences every later line of the shell (base#2751). Limit it to the one step: { exec {fd}>&-; } 2>/dev/null"
    return 1
  fi
  echo "bare exec stderr lint: clean"
}
