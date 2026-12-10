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
