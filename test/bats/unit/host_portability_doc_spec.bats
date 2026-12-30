#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  DOC="/source/doc/guide/host-portability.md"
  OVERVIEW="/source/doc/arch/overview.html"
}

_unreadable_rows() {
  awk '
    function finish() { if (heading != "" && rows == 0) print heading ": no row" }
    /^#/ { finish(); heading = "" }
    /^## / { listing = /^## Call sites/; next }
    listing && /^### / {
      heading = $0; rows = 0
      if ($0 !~ /^### `[^`]+`$/) print $0 ": not a call in backquotes"
      next
    }
    listing && /^\|/ && !/^\| File \|/ && !/^\|-/ {
      rows++
      if ($0 !~ /^\| `[^`]+` \| (`[A-Za-z_][A-Za-z0-9_]*`|top level) \|/) print $0 ": not a file and a function"
    }
    END { finish() }
  ' "${DOC}"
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
    awk -v head="${_where}() {" 'index($0, head) == 1 { inside = 1 } inside && !/^[[:space:]]*#/ { print } /^\}/ { inside = 0 }' "${_file}"
  fi
}

@test "host-portability.md and overview.html: no code is cited by line number (base#2128)" {
  run grep -nE '\.(sh|bats|py|go|yaml)`?:[0-9]+|`:[0-9]+`|justfile[A-Za-z.]*:[0-9]+' "${DOC}" "${OVERVIEW}"
  assert_failure 1
  assert_output ""
}

@test "overview.html: every function named after a script is defined in that script (base#2128)" {
  local _path _name _file _seen=0
  while read -r _path _name; do
    _seen=$(( _seen + 1 ))
    _file="$(find /source/dist/script -path "*/${_path#dist/script/}" -type f)"
    [ -n "${_file}" ] || fail "${_path}: no such file"
    [ "$(wc -l <<< "${_file}")" -eq 1 ] || fail "${_path}: names more than one file"
    grep -qE "^${_name%??}\\(\\) \\{" "${_file}" || fail "${_path}: does not define ${_name}"
  done < <(grep -oE '[A-Za-z0-9_/.-]+\.sh [A-Za-z_][A-Za-z0-9_]*\(\)' "${OVERVIEW}")
  [ "${_seen}" -gt 0 ] || fail "${OVERVIEW} names no function; the guard checked nothing"
}

@test "host-portability.md: every call has a row and every row names a file and a function (base#2128)" {
  run _unreadable_rows
  assert_success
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

_md_section_text() {
  local _file="${1:?}" _heading="${2:?}"
  [ -f "${_file}" ] || return 1
  awk -v heading="${_heading}" '
    BEGIN {
      if (!match(heading, /^#+/)) exit 2
      level = RLENGTH
      in_sec = 0; found = 0; fence = 0; buf = ""
    }
    /^[[:space:]]*```/ {
      fence = !fence
      if (in_sec) buf = (buf == "" ? $0 : buf " " $0)
      next
    }
    !fence {
      line = $0
      sub(/[[:space:]]+$/, "", line)
      if (!in_sec && line == heading) {
        in_sec = 1; found = 1; next
      }
      if (in_sec && line ~ /^#+[[:space:]]/) {
        match(line, /^#+/)
        if (RLENGTH <= level) exit
      }
    }
    in_sec { buf = (buf == "" ? $0 : buf " " $0) }
    END {
      if (!found) exit 1
      gsub(/[[:space:]]+/, " ", buf)
      sub(/^ /, "", buf)
      sub(/ $/, "", buf)
      print tolower(buf)
    }
  ' "${_file}"
}

@test "README.md: Prerequisites states Linux-only host support and cross-platform host support as a later goal (base#1644)" {
  run _md_section_text "/source/README.md" "## Prerequisites"
  assert_success
  assert_output --partial "host tooling supports linux only"
  assert_output --partial "cross-platform host support is a later goal"
}

@test "doc/PRD.md: Deliberately out of scope states Linux-only host support and cross-platform host support as a later goal (base#1644)" {
  run _md_section_text "/source/doc/PRD.md" "### Deliberately out of scope"
  assert_success
  assert_output --partial "host tooling supports linux only"
  assert_output --partial "cross-platform host support is a later goal"
}
