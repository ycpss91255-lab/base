#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  ROOT="/source"
  PORTABILITY="${ROOT}/doc/guide/host-portability.md"
  OVERVIEW="${ROOT}/doc/arch/overview.html"
}

_function_body() {
  awk -v name="${2}" '
    index($0, name "()") == 1 { on = 1 }
    on { print }
    on && /^}/ { on = 0 }
  ' "${1}"
}

_portability_sites() {
  awk -F' [|] ' '
    /^\| `/ {
      split($1, c, "`")
      n = split($2, s, "`")
      for (i = 2; i <= n; i += 2) print c[2] "\t" s[i]
    }
  ' "${PORTABILITY}"
}

_check_site() {
  local _command="${1}" _site="${2}" _path _function _text _found=0
  local -a _paths
  _path="${_site%%:*}"
  if [[ "${_path}" == *'{'* ]]; then
    local _tail="${_path#*\}}" _names="${_path#*\{}" _name
    local -a _split
    IFS=',' read -r -a _split <<< "${_names%%\}*}"
    for _name in "${_split[@]}"; do
      _paths+=("${_path%%\{*}${_name}${_tail}")
    done
  else
    _paths=("${_path}")
  fi
  for _path in "${_paths[@]}"; do
    [[ -f "${ROOT}/${_path}" ]] || { echo "${_site}: no such file ${_path}"; return 1; }
    if [[ "${_site}" == *:* ]]; then
      _function="${_site#*:}"
      _text="$(_function_body "${ROOT}/${_path}" "${_function}")"
      [[ -n "${_text}" ]] || { echo "${_site}: no function ${_function}"; return 1; }
    else
      _text="$(< "${ROOT}/${_path}")"
    fi
    [[ "$(grep -v '^[[:space:]]*#' <<< "${_text}")" == *"${_command}"* ]] \
      || { echo "${_site}: does not call ${_command}"; return 1; }
  done
}

@test "doc/guide and doc/arch cite code by function name, never by line number (base#2128)" {
  run grep -rnoE '[A-Za-z0-9_}-]+\.(sh|bash|bats|yaml|yml|go|py):[0-9]+' \
    --exclude=bridge-call-sites.md "${ROOT}/doc/guide" "${ROOT}/doc/arch"
  assert_output ''
  assert_failure 1
}

@test "host-portability.md: every listed site exists and calls the command of its row (base#2128)" {
  local _command _site _count=0 _bad=''
  while IFS=$'\t' read -r _command _site; do
    _count=$((_count + 1))
    _bad+="$(_check_site "${_command}" "${_site}" || true)"$'\n'
  done < <(_portability_sites)
  [[ "${_count}" -ge 15 ]] || fail "read ${_count} sites from the table"
  [[ -z "${_bad//$'\n'/}" ]] || fail "${_bad}"
}

@test "_check_site: refuses a missing file, a missing function and a command only a comment names (base#2128)" {
  ROOT="${BATS_TEST_TMPDIR}"
  printf '%s\n' 'f() {' '  # sort -V' '  true' '}' 'g() {' '  sort -V' '}' > "${ROOT}/a.sh"
  printf 'true\n' > "${ROOT}/b.sh"

  run _check_site 'sort -V' 'a.sh:g'
  assert_success
  run _check_site 'sort -V' 'a.sh:f'
  assert_failure
  run _check_site 'sort -V' 'a.sh:absent'
  assert_failure
  assert_output 'a.sh:absent: no function absent'
  run _check_site 'sort -V' 'absent.sh'
  assert_failure
  assert_output 'absent.sh: no such file absent.sh'
  run _check_site 'sort -V' '{a,b}.sh'
  assert_failure
  assert_output --partial 'does not call sort -V'
}

@test "overview.html: every cited script defines the function it names (base#2128)" {
  local _ref _path _count=0
  while IFS= read -r _ref; do
    _count=$((_count + 1))
    _path="$(find "${ROOT}/dist" -path "*/${_ref%%:*}" -type f)"
    [[ -f "${_path}" ]] || fail "${_ref}: not exactly one file: ${_path}"
    [[ -n "$(_function_body "${_path}" "${_ref#*:}")" ]] \
      || fail "${_ref}: ${_path} does not define it"
  done < <(grep -oE '[A-Za-z0-9_./-]+\.sh:[A-Za-z_][A-Za-z0-9_]*' "${OVERVIEW}")
  [[ "${_count}" -ge 4 ]] || fail "read ${_count} references from overview.html"
}
