#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  DOC="/source/doc/deprecations.md"
  ALIAS_PATTERN='deploy\.runtime\b|\{"deploy", "gpu_runtime", "runtime"\}|r\.Key == "runtime"|_conf_get_into [^ ]+ deploy runtime'
}

_runtime_removal_list() {
  awk '
    /^## / { inside = ($0 == "## `[deploy] runtime` -> `[deploy] gpu_runtime`"); list = 0 }
    inside && /^- \*\*/ { list = /^- \*\*Action at removal/ }
    inside && list { print }
  ' "${DOC}"
}

_runtime_alias_files() {
  cd /source || return 1
  grep -rlE "${ALIAS_PATTERN}" dist dockerfile \
    --exclude='*_test.go' --exclude-dir=testdata | sort
}

_code_has_name() {
  local _name="$1" _escaped
  _escaped="$(printf '%s' "${_name}" | sed 's/[][\.^$*+?(){}|]/\\&/g')"
  LC_ALL=C grep -qE -- '(^|[^A-Za-z0-9_.])'"${_escaped}"'($|[^A-Za-z0-9_.])'
}

@test "doc/deprecations.md: the [deploy] runtime removal list names every file that reads the alias (base#2564)" {
  local _list _files _file _missing=""
  _list="$(_runtime_removal_list)"
  [ -n "${_list}" ] || fail "${DOC} has no Action at removal entry for [deploy] runtime"
  _files="$(_runtime_alias_files)"
  [ -n "${_files}" ] || fail "no file matches the alias pattern; the guard checked nothing"
  while IFS= read -r _file; do
    [[ "${_list}" == *"\`${_file}\`"* ]] || _missing+=" ${_file}"
  done <<< "${_files}"
  [ -z "${_missing}" ] || fail "reads the [deploy] runtime alias but is not in the removal list:${_missing}"
}

@test "doc/deprecations.md: every file in the [deploy] runtime removal list exists (base#2564)" {
  local _path _seen=0
  while IFS= read -r _path; do
    _seen=$(( _seen + 1 ))
    [ -f "/source/${_path}" ] || fail "the removal list names ${_path}, which does not exist"
  done < <(_runtime_removal_list | grep -oE '`(dist|dockerfile)/[^`]+`' | tr -d '`' | sort -u)
  assert [ "${_seen}" -gt 0 ]
}

@test "doc/deprecations.md: every name in the [deploy] runtime removal list is in the code of its file (base#2564)" {
  local _line _path _name _code="" _seen=0 _missing=""
  local _re='^  - `((dist|dockerfile)/[^`]+)`:(.*)$'
  while IFS= read -r _line; do
    if [[ "${_line}" =~ ${_re} ]]; then
      _path="${BASH_REMATCH[1]}"
      _line="${BASH_REMATCH[3]}"
      _code="$(grep -vE '^[[:space:]]*(#|//)' "/source/${_path}")"
    elif [[ "${_line}" == "- **"* ]]; then
      _code=""
    fi
    [ -n "${_code}" ] || continue
    while IFS= read -r _name; do
      [ -n "${_name}" ] || continue
      _seen=$(( _seen + 1 ))
      _code_has_name "${_name}" <<< "${_code}" || _missing+=" ${_path}:${_name}"
    done < <(grep -oE '`[^`]+`' <<< "${_line}" | tr -d '`')
  done < <(_runtime_removal_list)
  [ "${_seen}" -gt 0 ] || fail "the removal list names nothing; the guard checked nothing"
  [ -z "${_missing}" ] || fail "named in the removal list but not in the file:${_missing}"
}
