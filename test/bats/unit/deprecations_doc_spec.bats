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

_runtime_after_removal() {
  awk '
    /^## / { inside = ($0 == "## `[deploy] runtime` -> `[deploy] gpu_runtime`"); sec = 0 }
    inside && /^- \*\*/ { sec = /^- \*\*After removal/ }
    inside && sec { print }
  ' "${DOC}"
}

_runtime_stage_after_removal() {
  _runtime_after_removal | awk '
    /^  - / { item = ($0 ~ /`deploy\.runtime`/ && $0 ~ /`\[stage:/) }
    item { print }
  ' | tr '\n' ' ' | tr -s ' '
}

_clauses_naming() {
  sed -E 's/([.;]|,? (but|while|whereas)) /\n/g' | grep -iE -- "\\b$1\\b" || true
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

@test "doc/deprecations.md: After removal explains stage deploy.runtime falls back to [deploy] (base#3006)" {
  local _item _fallback
  local _verb='\b(fall(s|ing)? back|inherit(s|ed|ing)?|use[sd]?|take[sn]?|keeps?|reverts?|resolv(e[sd]?|ing)|defaults? to)\b'
  local _negative="\b(no|not|never|without|cannot|[a-z]+n['’]t)\b"
  _item="$(_runtime_stage_after_removal)"
  [ -n "${_item}" ] || fail "${DOC} has no After removal entry for [stage:<name>] deploy.runtime"
  ! grep -qiE 'stops working' <<< "${_item}" || fail "After removal still claims the stage GPU setting stops working"
  _fallback="$(_clauses_naming deploy <<< "${_item}" | grep -F '[deploy]' | grep -viE "${_negative}" || true)"
  grep -qiE "${_verb}" <<< "${_fallback}" || fail "After removal does not state that the stage uses the [deploy] value"
}

@test "doc/deprecations.md: After removal explains deploy bundle skips stage deploy.runtime without warning (base#3006)" {
  local _item
  _item="$(_runtime_stage_after_removal)"
  [ -n "${_item}" ] || fail "${DOC} has no After removal entry for [stage:<name>] deploy.runtime"
  grep -qiE 'apply.*warn|warn.*apply' <<< "${_item}" || fail "After removal does not state that apply prints a warning"
  grep -qiE '\bbundle\b' <<< "${_item}" || fail "After removal does not mention generating a deploy bundle"
  grep -qiE 'bundle.*(no ([a-z]+ )?warn|without ([a-z]+ )?warn|(does not|doesn'\''t|never) ([a-z]+ ){0,3}warn|silent)|(no ([a-z]+ )?warn|without ([a-z]+ )?warn|(does not|doesn'\''t|never) ([a-z]+ ){0,3}warn|silent).*bundle|warn.*\bnone\b.*bundle' <<< "${_item}" || fail "After removal does not explain that deploy bundle generation emits no warning"
}

@test "doc/deprecations.md: After removal gives the warning to apply and none to the deploy bundle (base#3006)" {
  local _item _apply _bundle
  local _quiet='\b(no|without|never|do(es)? not|doesn'\''t)( [a-z]+){0,3} warn|\bsilent'
  _item="$(_runtime_stage_after_removal)"
  _apply="$(_clauses_naming apply <<< "${_item}" | grep -iE 'warn' | grep -viE "${_quiet}" || true)"
  _bundle="$(_clauses_naming bundle <<< "${_item}")"
  [ -n "${_apply}" ] || fail "no After removal clause says that apply prints a warning"
  [ -n "${_bundle}" ] || fail "no After removal clause names the deploy bundle"
  grep -qiE "${_quiet}" <<< "${_bundle}" || fail "the After removal clause on the deploy bundle does not say there is no warning: ${_bundle}"
}
