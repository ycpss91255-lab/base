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
  awk -v where="${2:?}" '
    {
      if (!inside && match($0, /^[A-Za-z_][A-Za-z0-9_]*\(\) \{/)) {
        inside = 1
        name = substr($0, 1, index($0, "(") - 1)
        oneline = ($0 ~ /\}[[:space:]]*$/)
      }
      if ((inside ? name : "top level") == where && $0 !~ /^[[:space:]]*#/) print
      if (heredoc != "") {
        text = $0
        sub(/^[[:space:]]+/, "", text)
        if (text == heredoc) heredoc = ""
        next
      }
      if (inside && (oneline || $0 ~ /^\}/)) inside = 0
      text = $0
      gsub(/<<</, "", text)
      if (text !~ /^[[:space:]]*#/ && text !~ /\(\(/ && match(text, /<<-?[[:space:]]*["\047\\]?[A-Za-z_][A-Za-z0-9_]*/)) {
        heredoc = substr(text, RSTART, RLENGTH)
        sub(/^<<-?[[:space:]]*["\047\\]?/, "", heredoc)
      }
    }
    END { if (heredoc != "") { print FILENAME ": unterminated heredoc " heredoc > "/dev/stderr"; exit 1 } }
  ' "${1:?}"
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

@test "_site_body: a function ends at its own closing brace and the rest is top level (base#1665)" {
  local _file="${BATS_TEST_TMPDIR}/sample.sh"
  cat > "${_file}" <<'SAMPLE'
first() {
  cat <<'EOF'
}
EOF
  in_first
  # commented
}
after_first
short() { in_short; }
after_short
words() {
  read -r x <<<word
}
after_words
shift_bits() {
  (( y = x << bits ))
}
after_shift
SAMPLE
  run _site_body "${_file}" first
  assert_success
  assert_output "$(printf '%s\n' 'first() {' "  cat <<'EOF'" '}' 'EOF' '  in_first' '}')"
  run _site_body "${_file}" short
  assert_success
  assert_output "short() { in_short; }"
  run _site_body "${_file}" "top level"
  assert_success
  assert_output "$(printf '%s\n' after_first after_short after_words after_shift)"
}

@test "_site_body: a heredoc with no end is an error (base#1665)" {
  printf 'cat <<EOF\n' > "${BATS_TEST_TMPDIR}/open.sh"
  run _site_body "${BATS_TEST_TMPDIR}/open.sh" "top level"
  assert_failure 1
  assert_output --partial "unterminated heredoc EOF"
}
