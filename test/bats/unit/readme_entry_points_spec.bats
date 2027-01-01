#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

README="/source/README.md"
CONTRIBUTING="/source/doc/guide/contributing.md"

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  assert_spec_subject "${README}" "English README"
}

_pre_toc_h2_section() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^## Table of Contents[[:space:]]*$/ { exit }
    /^## / { in_sec = 1 }
    in_sec { print }
  ' "${README}"
}

_dev_section() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^## Development and tests[[:space:]]*$/ { in_sec = 1; print; next }
    in_sec && /^## / { exit }
    in_sec { print }
  ' "${README}"
}

_markdown_link_targets() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    fence { next }
    {
      line = $0
      while (match(line, /\[[^][]+\]\([^)[:space:]]+/)) {
        prev = (RSTART > 1) ? substr(line, RSTART - 1, 1) : ""
        tok = substr(line, RSTART, RLENGTH)
        line = substr(line, RSTART + RLENGTH)
        if (prev == "!") continue
        sub(/^\[[^][]+\]\(/, "", tok)
        print tok
      }
    }
  '
}

_file_heading_slugs() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    fence { next }
    /^#{1,6}[[:space:]]+/ {
      s = tolower($0)
      sub(/^#+[[:space:]]+/, "", s)
      gsub(/`/, "", s)
      gsub(/[^a-z0-9 _-]/, "", s)
      gsub(/ /, "-", s)
      sub(/^-+/, "", s)
      sub(/-+$/, "", s)
      print s
    }
  ' "${1}"
}

_has_slug() {
  local _slugs
  _slugs="$(_file_heading_slugs "${1}")"
  grep -qxF -- "${2}" <<< "${_slugs}"
}

_unresolved_links() {
  local _base_dir="${1:?}" _self="${2:?}" _t _path _frag _dest
  while IFS= read -r _t; do
    [[ -n "${_t}" ]] || continue
    case "${_t}" in
      http://*|https://*|mailto:*) continue ;;
    esac
    if [[ "${_t}" == \#* ]]; then
      _frag="${_t#\#}"
      if _has_slug "${_self}" "${_frag}"; then
        continue
      fi
      printf '%s: unresolved anchor %s\n' "${_self}" "${_t}"
      continue
    fi
    _path="${_t%%#*}"
    _frag=""
    [[ "${_t}" == *#* ]] && _frag="${_t#*#}"
    _dest="${_base_dir}/${_path}"
    if [[ ! -e "${_dest}" ]]; then
      printf '%s: missing target %s\n' "${_self}" "${_t}"
      continue
    fi
    if [[ -n "${_frag}" && -f "${_dest}" ]]; then
      if _has_slug "${_dest}" "${_frag}"; then
        continue
      fi
      printf '%s: unresolved anchor %s\n' "${_self}" "${_t}"
    fi
  done
}

_check_pre_toc_links() {
  local _links
  _links="$(_pre_toc_h2_section | _markdown_link_targets)"
  [[ -n "${_links}" ]] || {
    printf 'README.md has no entry links before Table of Contents\n'
    return 1
  }
  _unresolved_links "/source" "${README}" <<< "${_links}"
}

@test "README.md has a level-2 entry section before Table of Contents linking to TL;DR and doc/guide/contributing.md (base#2236)" {
  local _pre _links
  _pre="$(_pre_toc_h2_section)"
  [[ -n "${_pre}" ]] || fail "README.md has no level-2 section before Table of Contents"
  _links="$(printf '%s\n' "${_pre}" | _markdown_link_targets)"
  grep -qE '^#tldr(-|$)' <<< "${_links}" \
    || fail "pre-TOC entry section does not link to #tldr"
  grep -qE '^(\./)?doc/guide/contributing\.md$' <<< "${_links}" \
    || fail "pre-TOC entry section does not link to doc/guide/contributing.md"
}

@test "README.md pre-TOC entry links resolve to existing headings or files (base#2236)" {
  run _check_pre_toc_links
  assert_success
  assert_output ""
}

@test "README.md keeps Development and tests heading and links to doc/guide/contributing.md (base#2236)" {
  local _sec _links
  _sec="$(_dev_section)"
  [[ -n "${_sec}" ]] || fail "README.md is missing '## Development and tests'"
  _links="$(printf '%s\n' "${_sec}" | _markdown_link_targets)"
  grep -qE '^(\./)?doc/guide/contributing\.md$' <<< "${_links}" \
    || fail "Development and tests does not link to doc/guide/contributing.md"
}

_fenced_just_commands() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    !fence { next }
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]*#.*$/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line ~ /^just([[:space:]]|$)/) {
        printf "%d\t%s\n", NR, line
      }
    }
  ' "${1}"
}

_check_contributing_links() {
  local _links
  _links="$(_markdown_link_targets < "${CONTRIBUTING}")"
  [[ -n "${_links}" ]] || {
    printf 'doc/guide/contributing.md has no markdown links\n'
    return 1
  }
  _unresolved_links "/source/doc/guide" "${CONTRIBUTING}" <<< "${_links}"
}

@test "doc/guide/contributing.md puts just githooks install first before just test (base#2236)" {
  assert_spec_subject "${CONTRIBUTING}" "base developer guide"
  local -a _cmds=()
  mapfile -t _cmds < <(_fenced_just_commands "${CONTRIBUTING}")
  [[ "${#_cmds[@]}" -gt 0 ]] || fail "doc/guide/contributing.md lists no fenced just commands"
  local _first="${_cmds[0]#*$'\t'}"
  [[ "${_first}" == "just githooks install" ]] \
    || fail "first fenced just command is '${_first}', expected 'just githooks install'"
  local _install_line="${_cmds[0]%%$'\t'*}" _test_line="" _entry _cmd
  for _entry in "${_cmds[@]}"; do
    _cmd="${_entry#*$'\t'}"
    if [[ "${_cmd}" == "just test" || "${_cmd}" == "just test "* ]]; then
      _test_line="${_entry%%$'\t'*}"
      break
    fi
  done
  [[ -n "${_test_line}" ]] || fail "doc/guide/contributing.md lists no 'just test' command"
  (( _install_line < _test_line )) \
    || fail "'just githooks install' (line ${_install_line}) must appear before 'just test' (line ${_test_line})"
}

_first_fenced_command() {
  awk '
    /^(```|~~~)/ { fence = !fence; next }
    !fence { next }
    {
      line = $0
      sub(/^[[:space:]]+/, "", line)
      sub(/[[:space:]]*#.*$/, "", line)
      sub(/[[:space:]]+$/, "", line)
      if (line != "") { print line; exit }
    }
  ' "${1}"
}

@test "doc/guide/contributing.md lists no command of any kind before just githooks install (base#2236)" {
  assert_spec_subject "${CONTRIBUTING}" "base developer guide"
  run _first_fenced_command "${CONTRIBUTING}"
  assert_success
  assert_output "just githooks install"
}

@test "doc/guide/contributing.md documents just githooks check (base#2236)" {
  assert_spec_subject "${CONTRIBUTING}" "base developer guide"
  local _cmds
  _cmds="$(_fenced_just_commands "${CONTRIBUTING}")"
  grep -qE $'\tjust githooks check$' <<< "${_cmds}" \
    || fail "doc/guide/contributing.md does not document 'just githooks check'"
}

@test "doc/guide/contributing.md keeps the lint filter, both hook names and every test catalogue link (base#2236)" {
  assert_spec_subject "${CONTRIBUTING}" "base developer guide"
  local _cmds _links _hook _level
  _cmds="$(_fenced_just_commands "${CONTRIBUTING}")"
  grep -qE $'\tjust test lint --shellcheck$' <<< "${_cmds}" \
    || fail "doc/guide/contributing.md is missing command 'just test lint --shellcheck'"
  for _hook in pre-push commit-msg; do
    grep -qF -- "${_hook}" "${CONTRIBUTING}" \
      || fail "doc/guide/contributing.md does not mention the ${_hook} hook"
  done
  _links="$(_markdown_link_targets < "${CONTRIBUTING}")"
  for _level in unit integration system acceptance smoke; do
    grep -qE "^\.\./test/${_level}\.md(#|$)" <<< "${_links}" \
      || fail "doc/guide/contributing.md does not link to ../test/${_level}.md"
  done
}

@test "doc/guide/contributing.md preserves Development and tests commands and resolving links (base#2236)" {
  assert_spec_subject "${CONTRIBUTING}" "base developer guide"
  local _cmds _cmd _links
  _cmds="$(_fenced_just_commands "${CONTRIBUTING}")"
  for _cmd in \
    "just test" \
    "just test lint" \
    "just test coverage" \
    "just test coverage-local" \
    "just test go" \
    "just test system" \
    "just test acceptance" \
    "just test smoke" \
    "just release coverage-badge"; do
    grep -qE $'\t'"${_cmd}"'$' <<< "${_cmds}" \
      || fail "doc/guide/contributing.md is missing command '${_cmd}'"
  done
  _links="$(_markdown_link_targets < "${CONTRIBUTING}")"
  grep -qE '^\.\./test/TEST\.md(#|$)' <<< "${_links}" \
    || fail "doc/guide/contributing.md does not link to ../test/TEST.md"
  grep -qE '^\.\./adr/00000008-coverage-sharded-pr-gate\.md(#|$)' <<< "${_links}" \
    || fail "doc/guide/contributing.md does not link to ../adr/00000008-coverage-sharded-pr-gate.md"
  grep -qE '^\.\./agents/commit-and-pr-sizing\.md(#|$)' <<< "${_links}" \
    || fail "doc/guide/contributing.md does not link to ../agents/commit-and-pr-sizing.md"
  run _check_contributing_links
  assert_success
  assert_output ""
}
