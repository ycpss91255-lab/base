#!/usr/bin/env bash

_CG_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" &> /dev/null && pwd)"
readonly _CG_DIR
readonly _CG_MAX=700
readonly _CG_WIDTH=79
readonly _CG_RULE_RE='^[[:space:]]*(-+|=+)[[:space:]]*$'
readonly _CG_CATEGORY_RE='^[[:space:]*_]*category[[:space:]*_]*(:|：)'
readonly _CG_SUBJECT_RE='^(.*) \(#([0-9]+)\)$'
readonly _CG_GLUE_RE='^([-+*]|[>|].*|::.*|#{1,6}|[0-9]+[.)])$'
readonly _CG_ENTRY_END_RE='^[[:space:]]*($|[-+*][[:space:]]|#{1,6}[[:space:]]|[0-9]+[.)][[:space:]])'
readonly _CG_HASH_LENGTH=10
readonly _CG_NUMBERS_RE='\((#[0-9]+|[0-9a-f]{10})(, *(#[0-9]+|[0-9a-f]{10}))*\)$'
readonly _CG_BLOCK_RE='^[[:space:]]*(#{1,6}[[:space:]]|\||[-+*][[:space:]]|[0-9]+[.)][[:space:]])'
readonly _CG_MERGED_PRS='repos/{owner}/{repo}/pulls?state=closed&per_page=100'
readonly _CG_MERGED_ROWS='.[] | select(.merged_at != null)
  | "\(.number) \(.head.sha) \(.title | @base64) \(.body // "" | @base64)"'

# shellcheck source=script/release/changelog_categories.sh
source "${_CG_DIR}/changelog_categories.sh"
# shellcheck source=script/release/tag_format.sh
source "${_CG_DIR}/tag_format.sh"

_CG_STATE=''
_CG_REASON=''
_CG_CATEGORY=''
_CG_TEXT=''
_CG_SECTION=''
_CG_LINES=()
_CG_NUMS=()
_CG_TITLES=()
_CG_BODIES=()
_CG_START=0
_CG_END=0

_cg_err() { printf '[changelog-generate] %s\n' "$*" >&2; }

_cg_usage() {
  cat >&2 <<'USAGE'
Usage:
  changelog_generate.sh print  <version> [base-ref]
  changelog_generate.sh write  <version> [base-ref]
  changelog_generate.sh verify <version> [commit]
  changelog_generate.sh pretag [commit]
  changelog_generate.sh check  <title> <body-file> [changed-files-file]

  print   the entries of the PRs merged after the previous tag, on stdout
  write   merge them into the '## [<version>]' section under doc/changelog
  verify  refuse when a PR with a '## Changelog' section has no entry there
  pretag  verify the version in .version, unless it is already tagged
  check   refuse a PR whose '## Changelog' section cannot become an entry

base-ref defaults to origin/main, commit to the tag <version>, or to HEAD
for pretag. All but check call 'gh api' to find the PRs that were merged
inside another PR.
USAGE
}

_cg_collapse() {
  local -a _words=()
  read -r -d '' -a _words <<< "${1}" || true
  _CG_TEXT="${_words[*]}"
}

_cg_in_roster() {
  local _category
  for _category in "${CHANGELOG_CATEGORIES[@]}"; do
    [[ "${_category}" == "${1}" ]] && return 0
  done
  return 1
}

_cg_bad() {
  _CG_STATE=bad
  _CG_REASON="${1}"
}

_cg_fence_step() {
  [[ "${1}" =~ ^[[:space:]]*(\`\`\`+|~~~+)(.*)$ ]] || return 1
  local _mark="${BASH_REMATCH[1]}" _rest="${BASH_REMATCH[2]}"
  if [[ -z "${_CG_FENCE}" ]]; then
    [[ "${_mark}" == '`'* && "${_rest}" == *'`'* ]] && return 1
    _CG_FENCE="${_mark}"
    return 0
  fi
  [[ "${_mark}" == "${_CG_FENCE}"* && -z "${_rest//[[:space:]]/}" ]] \
    && _CG_FENCE=''
  return 0
}

_cg_looks_like_heading() {
  local _line="${1,,}" _next="${2}" _blank _word
  for _blank in $'\xc2\xa0' $'\xe3\x80\x80' $'\xe2\x80\x8b' $'\xef\xbb\xbf' '：'; do
    _line="${_line//"${_blank}"/ }"
  done
  _word="${_line//[[:space:][:punct:]]/}"
  [[ "${_word}" == changelog ]] || return 1
  _line="${_line#"${_line%%[![:space:]]*}"}"
  [[ "${_line}" == '#'* || "${_line}" == '**'* || "${_line}" == '__'* ]] \
    || [[ "${_next}" =~ ${_CG_RULE_RE} ]]
}

_cg_extract_section() {
  local _line _i _inside=0 _seen=0 _CG_FENCE=''
  local -a _lines=()
  _CG_SECTION=''
  mapfile -t _lines <<< "${1}"
  for _i in "${!_lines[@]}"; do
    _line="${_lines[_i]%"${_lines[_i]##*[![:space:]]}"}"
    [[ "${_inside}" -eq 1 && "${_line}" == '## '* ]] && _inside=0
    if [[ "${_inside}" -eq 1 ]]; then
      _CG_SECTION+="${_line}"$'\n'
      continue
    fi
    _cg_fence_step "${_line}" && continue
    _cg_looks_like_heading "${_line}" "${_lines[_i + 1]:-}" || continue
    if [[ -n "${_CG_FENCE}" ]]; then
      [[ "${_line}" == '## Changelog' ]] || continue
      _cg_bad "'## Changelog' sits inside a code fence, so it is not a section"
      return 0
    fi
    if [[ "${_line}" != '## Changelog' ]]; then
      _cg_bad "'${_line}' is not the section heading; write '## Changelog'"
      return 0
    fi
    _seen=$(( _seen + 1 ))
    _inside=1
  done
  (( _seen > 1 )) && _cg_bad "'## Changelog' appears ${_seen} times"
  return 0
}

_cg_strip_comments() {
  local _text="${_CG_SECTION}" _rest
  while [[ "${_text}" == *'<!--'*'-->'* ]]; do
    _rest="${_text#*'<!--'}"
    _text="${_text%%'<!--'*}${_rest#*'-->'}"
  done
  _CG_SECTION="${_text}"
  [[ "${_text}" == *'<!--'* || "${_text}" == *'-->'* ]] \
    && _cg_bad "the section holds an unpaired HTML comment marker"
  return 0
}

_cg_take_category() {
  local _text="${_CG_SECTION#"${_CG_SECTION%%[![:space:]]*}"}" _first _value
  _first="${_text%%$'\n'*}"
  [[ "${_first,,}" =~ ${_CG_CATEGORY_RE} ]] || return 0
  _value="${_first#*:}"
  _value="${_value#"${_value%%[![:space:]]*}"}"
  if [[ "${_first}" != 'Category:'* ]] || ! _cg_in_roster "${_value}"; then
    _cg_bad "'${_first}' is not a category line; write 'Category: X' alone on the line, X one of: ${CHANGELOG_CATEGORIES[*]}"
    return 0
  fi
  _CG_CATEGORY="${_value}"
  _CG_SECTION="${_text#"${_first}"}"
}

_cg_judge_text() {
  local _title="${1}" _chars
  if [[ -z "${_CG_TEXT}" ]]; then
    _cg_bad "the section names a category and holds no text"
    return 0
  fi
  if [[ "${_CG_TEXT}" == *'## '* ]]; then
    _cg_bad "the text holds '## '; an entry is one plain paragraph"
    return 0
  fi
  if [[ "${_CG_TEXT}" == *'```'* || "${_CG_TEXT}" == *'~~~'* ]]; then
    _cg_bad "the text holds a code fence; an entry is one plain paragraph"
    return 0
  fi
  _chars="${_CG_TEXT//[$'\x80'-$'\xbf']/}"
  if (( ${#_chars} > _CG_MAX )); then
    _cg_bad "the text is ${#_chars} characters, over ${_CG_MAX}"
    return 0
  fi
  [[ -n "${_CG_CATEGORY}" ]] && return 0
  _CG_CATEGORY="$(changelog_category_for_title "${_title}")" \
    || _cg_bad "the title '${_title}' maps to no category; use a type such as 'fix: ...' or put 'Category: X' first in the section"
}

_cg_parse() {
  local _title="${1}" _body="${2}"
  _CG_STATE=none
  _CG_REASON=''
  _CG_CATEGORY=''
  _CG_TEXT=''
  _cg_extract_section "${_body}"
  [[ "${_CG_STATE}" == bad ]] && return 0
  _cg_strip_comments
  [[ "${_CG_STATE}" == bad ]] && return 0
  [[ -n "${_CG_SECTION//[[:space:]]/}" ]] || return 0
  _cg_take_category
  [[ "${_CG_STATE}" == bad ]] && return 0
  _cg_collapse "${_CG_SECTION}"
  _CG_STATE=entry
  _cg_judge_text "${_title}"
}

_cg_rank() {
  [[ "${1}" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)(-rc([0-9]+))?$ ]] || return 1
  printf '%06d%06d%06d%06d' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" \
    "${BASH_REMATCH[3]}" "${BASH_REMATCH[5]:-999999}"
}

_cg_previous_tag() {
  local _version="${1}" _from="${2}" _tag _old _new
  if [[ "$(git rev-parse --is-shallow-repository)" != false ]]; then
    _cg_err "REFUSING: the clone is shallow, so the PRs since the previous" \
      "tag cannot all be read. Run: git fetch --unshallow --tags"
    return 1
  fi
  if ! _tag="$(git describe --tags --abbrev=0 --first-parent \
      --match 'v[0-9]*' "${_from}" 2> /dev/null)"; then
    _cg_err "REFUSING: no version tag is reachable from ${_from}," \
      "so the range of ${_version} is unknown. Run: git fetch --tags"
    return 1
  fi
  _new="$(_cg_rank "${_version}")"
  if ! _old="$(_cg_rank "${_tag}")" || [[ ! "${_old}" < "${_new}" ]]; then
    _cg_err "REFUSING: the previous tag ${_tag} is not older than ${_version}."
    return 1
  fi
  printf '%s' "${_tag}"
}

_cg_collect() {
  local _record _subject _log
  _CG_NUMS=()
  _CG_TITLES=()
  _CG_BODIES=()
  _log="$(mktemp)"
  if ! git log -z --first-parent --reverse --format='%H%n%B' "${1}" \
      > "${_log}"; then
    rm -f -- "${_log}"
    _cg_err "REFUSING: git could not read ${1}."
    return 1
  fi
  while IFS= read -r -d '' _record; do
    _CG_NUMS+=("${_record%%$'\n'*}")
    _record="${_record#*$'\n'}"
    _subject="${_record%%$'\n'*}"
    _CG_BODIES+=("${_record#"${_subject}"}")
    if [[ "${_subject}" =~ ${_CG_SUBJECT_RE} ]]; then
      _CG_NUMS[-1]="${BASH_REMATCH[2]}"
      _subject="${BASH_REMATCH[1]}"
    else
      _CG_NUMS[-1]="${_CG_NUMS[-1]:0:_CG_HASH_LENGTH}"
    fi
    _CG_TITLES+=("${_subject}")
  done < "${_log}"
  rm -f -- "${_log}"
}

_cg_list_merged() {
  gh api --paginate "${_CG_MERGED_PRS}" --jq "${_CG_MERGED_ROWS}" | sort -n
}

_cg_collect_carried() {
  local _list _num _head _title _body _listed=1
  local -A _commits=() _own=()
  if ! _list="$(_cg_list_merged)"; then
    _cg_err "REFUSING: cannot list the merged PRs with 'gh api', so a PR" \
      "that entered inside another one would go unseen."
    return 1
  fi
  if [[ -z "${_list}" ]]; then
    _cg_err "REFUSING: GitHub's list of merged PRs is empty."
    return 1
  fi
  while read -r _head; do _commits["${_head}"]=1; done < <(git rev-list "${1}")
  for _num in "${_CG_NUMS[@]}"; do
    _own["${_num}"]=1
    (( ${#_num} == _CG_HASH_LENGTH )) || _listed=0
  done
  while read -r _num _head _title _body; do
    [[ -n "${_num}" && -n "${_commits["${_head}"]:-}${_own["${_num}"]:-}" ]] \
      || continue
    _listed=1
    [[ -z "${_own["${_num}"]:-}" ]] || continue
    _own["${_num}"]=1
    _CG_NUMS+=("${_num}")
    _CG_TITLES+=("$(base64 -d <<< "${_title}")")
    _CG_BODIES+=("$(base64 -d <<< "${_body}")")
  done <<< "${_list}"
  (( _listed )) && return 0
  _cg_err "REFUSING: GitHub's list of merged PRs holds none of the PRs in ${1}."
  return 1
}

_cg_wrap() {
  local _word _line='-' _chars
  local -a _words=()
  read -r -d '' -a _words <<< "${1}" || true
  for _word in "${_words[@]}"; do
    _chars="${_line} ${_word}"
    _chars="${_chars//[$'\x80'-$'\xbf']/}"
    if [[ "${_line}" == '-' ]] || (( ${#_chars} <= _CG_WIDTH )) \
      || [[ "${_word}" =~ ${_CG_GLUE_RE} ]]; then
      _line+=" ${_word}"
      continue
    fi
    printf '%s\n' "${_line}"
    _line="  ${_word}"
  done
  printf '%s\n' "${_line}"
}

_cg_locate() {
  local _version="${1}" _i _CG_FENCE=''
  _CG_START=-1
  _CG_END="${#_CG_LINES[@]}"
  for (( _i = 0; _i < ${#_CG_LINES[@]}; _i++ )); do
    _cg_fence_step "${_CG_LINES[_i]}" && continue
    [[ -n "${_CG_FENCE}" ]] && continue
    if (( _CG_START >= 0 )) && { [[ "${_CG_LINES[_i]}" == '## '* ]] \
        || [[ "${_CG_LINES[_i]}" =~ ^\[[^]]+\]:[[:space:]] ]]; }; then
      _CG_END="${_i}"
      return 0
    fi
    [[ "${_CG_LINES[_i]}" == "## [${_version}]"* ]] && _CG_START=$(( _i + 1 ))
  done
  (( _CG_START >= 0 ))
}

_cg_entry_numbers() {
  local _line _entry=''
  local -a _body=()
  mapfile -t _body
  for _line in "${_body[@]}" ''; do
    if [[ -n "${_entry}" && "${_line}" =~ ${_CG_ENTRY_END_RE} ]]; then
      [[ "${_entry}" =~ ${_CG_NUMBERS_RE} \
        && "${_entry%"${BASH_REMATCH[0]}"}" == *[![:space:]-]* ]] \
        && grep -oE '[0-9a-f]+' <<< "${BASH_REMATCH[0]}"
      _entry=''
    fi
    _line="${_line%"${_line##*[![:space:]]}"}"
    if [[ "${_line}" == '- '* ]]; then
      _entry="${_line}"
    elif [[ -n "${_entry}" ]]; then
      _entry+=" ${_line#"${_line%%[![:space:]]*}"}"
    fi
  done
  return 0
}

_cg_report() {
  local _heading="${1}" _item
  shift
  _cg_err "${_heading}: $#"
  for _item in "$@"; do
    _cg_err "  ${_item}"
  done
}

_cg_reference() {
  (( ${#1} == _CG_HASH_LENGTH )) || printf '#'
  printf '%s' "${1}"
}

_cg_bucket_prs() {
  local _known="${1}" _i _num _name
  local -a _none=() _bad=()
  for (( _i = 0; _i < ${#_CG_NUMS[@]}; _i++ )); do
    _num="${_CG_NUMS[_i]}"
    _name="$(_cg_reference "${_num}") ${_CG_TITLES[_i]}"
    _cg_parse "${_CG_TITLES[_i]}" "${_CG_BODIES[_i]}"
    case "${_CG_STATE}" in
      none) _none+=("${_name}") ;;
      bad) _bad+=("${_name} -- ${_CG_REASON}") ;;
      *)
        [[ " ${_known} " == *" ${_num} "* ]] && continue
        _bucket["${_CG_CATEGORY}"]+="$(_cg_wrap "${_CG_TEXT} ($(_cg_reference "${_num}"))")"$'\n'
        ;;
    esac
  done
  _cg_report 'no changelog entry' "${_none[@]}"
  _cg_report 'needs an entry written by hand' "${_bad[@]}"
}

_cg_emit() {
  local _key _text
  for _key in "${CHANGELOG_CATEGORIES[@]}" "${_order[@]}"; do
    _text="${_bucket["${_key}"]:-}"
    _bucket["${_key}"]=''
    [[ -n "${_text//[[:space:]]/}" ]] || continue
    while [[ "${_text}" == *$'\n' ]]; do _text="${_text%$'\n'}"; done
    while [[ "${_text}" == $'\n'* ]]; do _text="${_text#$'\n'}"; done
    printf '### %s\n\n%s\n\n' "${_key}" "${_text}"
  done
}

_cg_range() {
  local _version="${1}" _from="${2}" _to="${3}" _tag
  _tag="$(_cg_previous_tag "${_version}" "${_from}")" || return 1
  _cg_collect "${_tag}..${_to}" || return 1
  _cg_collect_carried "${_tag}..${_to}" || return 1
  _CG_PREVIOUS="${_tag}"
  _cg_err "${#_CG_NUMS[@]} PRs in ${_tag}..${_to}"
}

_cg_print() {
  local _version="${1}" _base="${2:-origin/main}" _CG_PREVIOUS=''
  local -A _bucket=()
  local -a _order=()
  _cg_range "${_version}" "${_base}" "${_base}" || return 1
  _cg_bucket_prs ''
  _cg_emit
}

_cg_find_file() {
  local _version="${1}" _file
  for _file in "${_CG_ROOT}"/doc/changelog/*.md; do
    mapfile -t _CG_LINES < "${_file}"
    _cg_locate "${_version}" || continue
    printf '%s' "${_file}"
    return 0
  done
  _cg_err "REFUSING: no '## [${_version}]' section under doc/changelog." \
    "Promote [Unreleased] to it first (release-bump.sh ${_version})."
  return 1
}

_cg_read_section() {
  local _line _key='' _CG_FENCE=''
  for _line in "${_CG_LINES[@]:_CG_START:_CG_END - _CG_START}"; do
    _cg_fence_step "${_line}" || true
    if [[ -z "${_CG_FENCE}" && "${_line}" == '### '* ]]; then
      _key="${_line#'### '}"
      _key="${_key%"${_key##*[![:space:]]}"}"
      _order+=("${_key}")
      continue
    fi
    if [[ -n "${_key}" ]]; then
      _bucket["${_key}"]+="${_line}"$'\n'
    else
      _lead+="${_line}"$'\n'
    fi
  done
  for _key in "${!_bucket[@]}"; do
    while [[ "${_bucket["${_key}"]}" == *$'\n\n' ]]; do
      _bucket["${_key}"]="${_bucket["${_key}"]%$'\n'}"
    done
  done
}

_cg_lead() {
  local _version="${1}" _text="${2}" _entries="${3}"
  while [[ "${_text}" == *$'\n' ]]; do _text="${_text%$'\n'}"; done
  while [[ "${_text}" == $'\n'* ]]; do _text="${_text#$'\n'}"; done
  if [[ -z "${_text}${_entries}" ]]; then
    if [[ "${_CG_PREVIOUS}" != "${_version}"-rc* ]]; then
      _cg_err "REFUSING: ${_version} would hold no entry. No PR since" \
        "${_CG_PREVIOUS} has a '## Changelog' section."
      return 1
    fi
    _text="\`${_CG_PREVIOUS}\` 原樣升為正式版。"
  fi
  [[ -z "${_text}" ]] || printf '%s\n\n' "${_text}"
}

_cg_write() {
  local _version="${1}" _base="${2:-origin/main}" _CG_PREVIOUS=''
  local _file _known _lead='' _entries _tmp
  local -A _bucket=()
  local -a _order=()
  _file="$(_cg_find_file "${_version}")" || return 1
  mapfile -t _CG_LINES < "${_file}"
  _cg_locate "${_version}"
  _cg_range "${_version}" "${_base}" "${_base}" || return 1
  _cg_read_section
  _known="$(printf '%s\n' "${_CG_LINES[@]:_CG_START:_CG_END - _CG_START}" \
    | _cg_entry_numbers)"
  _cg_bucket_prs "${_known//$'\n'/ }"
  _entries="$(_cg_emit)"
  _lead="$(_cg_lead "${_version}" "${_lead}" "${_entries}")" || return 1
  _tmp="$(mktemp)"
  {
    printf '%s\n' "${_CG_LINES[@]:0:_CG_START}"
    [[ -z "${_lead}" ]] || printf '\n%s\n' "${_lead}"
    [[ -z "${_entries}" ]] || printf '\n%s\n' "${_entries}"
    (( _CG_END == ${#_CG_LINES[@]} )) \
      || printf '%s\n' '' "${_CG_LINES[@]:_CG_END}"
  } > "${_tmp}"
  cat -- "${_tmp}" > "${_file}"
  rm -f -- "${_tmp}"
  _cg_err "wrote ${_version} in ${_file#"${_CG_ROOT}"/}"
}

_cg_committed_section() {
  local _version="${1}" _commit="${2}" _path _found=0
  local -a _paths=()
  mapfile -t _paths < <(git ls-tree --name-only "${_commit}" doc/changelog/)
  for _path in "${_paths[@]}"; do
    [[ "${_path}" == *.md ]] || continue
    mapfile -t _CG_LINES < <(git show "${_commit}:${_path}")
    _cg_locate "${_version}" || continue
    _found=1
    printf '%s\n' "${_CG_LINES[@]:_CG_START:_CG_END - _CG_START}"
  done
  (( _found )) && return 0
  _cg_err "REFUSING: no '## [${_version}]' section at ${_commit}."
  return 1
}

_cg_check_released() {
  local _tag="${1}" _commit="${2}" _then _now
  local -a _added=()
  _then="$(_cg_committed_section "${_tag}" "refs/tags/${_tag}")" || return 1
  _now="$(_cg_committed_section "${_tag}" "${_commit}")" || return 1
  mapfile -t _added < <(comm -13 \
    <(grep '^- ' <<< "${_then}" | sort -u) \
    <(grep '^- ' <<< "${_now}" | sort -u))
  (( ${#_added[@]} == 0 )) && return 0
  _cg_report "REFUSING: ${_tag} is released, yet its section gained entries. Move them to the section of the version being released" \
    "${_added[@]}"
  return 1
}

_cg_verify() {
  local _version="${1}" _commit="${2:-refs/tags/${1}}" _CG_PREVIOUS=''
  local _known _i _needed=0
  local -a _missing=()
  _cg_range "${_version}" "${_commit}^1" "${_commit}" || return 1
  _cg_check_released "${_CG_PREVIOUS}" "${_commit}" || return 1
  _known="$(_cg_committed_section "${_version}" "${_commit}")" || return 1
  _known="$(_cg_entry_numbers <<< "${_known}")"
  _known=" ${_known//$'\n'/ } "
  for (( _i = 0; _i < ${#_CG_NUMS[@]}; _i++ )); do
    _cg_parse "${_CG_TITLES[_i]}" "${_CG_BODIES[_i]}"
    [[ "${_CG_STATE}" == none ]] && continue
    _needed=$(( _needed + 1 ))
    [[ "${_known}" == *" ${_CG_NUMS[_i]} "* ]] && continue
    _missing+=("$(_cg_reference "${_CG_NUMS[_i]}") ${_CG_TITLES[_i]}${_CG_REASON:+ -- ${_CG_REASON}}")
  done
  if (( ${#_missing[@]} == 0 )); then
    _cg_err "${_version}: every one of the ${_needed} PRs with a" \
      "'## Changelog' section has its entry"
    return 0
  fi
  _cg_report "REFUSING: ${_version} has no entry ending in (#N) for these PRs" \
    "${_missing[@]}"
  return 1
}

_cg_pretag() {
  local _commit _version _tagged
  _commit="$(git rev-parse --verify "${1:-HEAD}^{commit}")" || return 1
  _version="$(git show "${_commit}:.version")" || return 1
  _tf_main "${_version}" || return 1
  _tagged="$(git rev-parse --quiet --verify \
    "refs/tags/${_version}^{commit}" || true)"
  if [[ -n "${_tagged}" && "${_tagged}" != "${_commit}" ]]; then
    _cg_err "${_version} is already tagged, so this commit releases nothing"
    return 0
  fi
  _cg_verify "${_version}" "${_commit}"
}

_cg_check_lines() {
  local _line
  while IFS= read -r _line; do
    if [[ "${_line,,}" =~ ${_CG_CATEGORY_RE} ]]; then
      _cg_bad "the category line '${_line}' is not the first line of the section"
      return 0
    fi
    [[ "${_line}" =~ ${_CG_BLOCK_RE} ]] \
      || continue
    _cg_bad "the line '${_line}' starts like a heading, list or table; an entry is one plain paragraph"
    return 0
  done <<< "${_CG_SECTION}"
}

_cg_check() {
  local _title="${1}" _body _edited=''
  if [[ -n "${3:-}" && ! -r "${3}" ]]; then
    _cg_err "cannot read ${3}"
    return 1
  fi
  _body="$(cat -- "${2}")"
  _cg_parse "${_title}" "${_body}"
  if [[ "${_CG_STATE}" == none ]]; then
    printf 'changelog: no %s text, so this PR adds no changelog entry\n' \
      "'## Changelog'"
    return 0
  fi
  [[ "${_CG_STATE}" == bad ]] || _cg_check_lines
  [[ -z "${3:-}" ]] \
    || _edited="$(grep -E '^doc/changelog/(CHANGELOG|v[0-9][^/]*)\.md$' "${3}" || true)"
  [[ "${_CG_STATE}" == bad || -z "${_edited}" ]] \
    || _cg_bad "the PR also edits ${_edited//$'\n'/, }; write the section or the file, not both"
  if [[ "${_CG_STATE}" == bad ]]; then
    _cg_err "${_CG_REASON}"
    return 1
  fi
  printf 'changelog: this PR adds one entry under %s:\n' "${_CG_CATEGORY}"
  _cg_wrap "${_CG_TEXT}"
}

main() {
  set -euo pipefail
  local LC_ALL=C _mode="${1:-}" _CG_ROOT=''
  if [[ "${_mode}" == pretag ]]; then
    _cg_pretag "${2:-HEAD}"
    return
  fi
  if (( $# < 2 )); then
    _cg_usage
    return 2
  fi
  shift
  if [[ "${_mode}" == check ]]; then
    (( $# >= 2 )) || { _cg_usage; return 2; }
    _cg_check "$@"
    return
  fi
  case "${_mode}" in
    print | write | verify) ;;
    *) _cg_usage; return 2 ;;
  esac
  _tf_main "${1}" || return 1
  set -- "${1#refs/tags/}" "${@:2}"
  _CG_ROOT="$(git rev-parse --show-toplevel)"
  cd -- "${_CG_ROOT}"
  "_cg_${_mode}" "$@"
}

if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then
  main "$@"
fi
