#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  DOC="/source/doc/guide/host-portability.md"
}

_call_sites() {
  awk '
    /^### `.*`$/ { call = $0; sub(/^### `/, "", call); sub(/`$/, "", call); next }
    /^#/ { call = "" }
    call != "" && /^\| `/ {
      split($0, cell, /[[:space:]]*\|[[:space:]]*/)
      path = cell[2]; where = cell[3]
      gsub(/`/, "", path); gsub(/`/, "", where)
      print call "\t" path "\t" where
    }
  ' "${DOC}"
}

_site_body() {
  local _file="${1:?}" _where="${2:?}"
  if [[ "${_where}" == "top level" ]]; then
    awk '/^[A-Za-z_][A-Za-z0-9_]*\(\) \{/ { inside = 1 } !inside && !/^[[:space:]]*#/ { print } /^\}/ { inside = 0 }' "${_file}"
  else
    awk -v head="${_where}() {" '/^[A-Za-z_][A-Za-z0-9_]*\(\) \{/ { inside = (index($0, head) == 1) } inside && !/^[[:space:]]*#/ { print }' "${_file}"
  fi
}

@test "host-portability.md: no call site is cited by line number (base#2128)" {
  run grep -nE '\.(sh|bats|py|go)`?:[0-9]+|`:[0-9]+`|justfile[A-Za-z.]*:[0-9]+' "${DOC}"
  assert_failure
  assert_output ""
}

@test "host-portability.md: every listed place still makes the call it is listed under (base#2128)" {
  local _call _path _where _body _bad="" _seen=0
  while IFS=$'\t' read -r _call _path _where; do
    _seen=$(( _seen + 1 ))
    if [ ! -f "/source/${_path}" ]; then
      _bad+="${_path}: no such file"$'\n'
      continue
    fi
    _body="$(_site_body "/source/${_path}" "${_where}")"
    [[ "${_body}" == *"${_call}"* ]] \
      || _bad+="${_path} (${_where}): does not call ${_call}"$'\n'
  done < <(_call_sites)
  [ "${_seen}" -gt 0 ] || fail "${DOC} lists no call site; the guard checked nothing"
  [ -z "${_bad}" ] || fail "${_bad}"
}
