#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

README="/source/README.md"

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
