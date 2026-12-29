#!/usr/bin/env bash
#
# release_notes.sh - assemble the curated release notes for one tag, and
# REFUSE when what it assembled is not release notes.
#
# Usage:
#   release_notes.sh <tag> [changelog-dir]
#
#   <tag>            v0.42.0 / v0.42.0-rc4, with or without the leading `v`
#   changelog-dir    default: <repo>/doc/changelog
#
# Writes the body to stdout. Exit 0 = assembled; 1 = refused, with the
# reason on stderr.
#
# Where this script lives; the default changelog directory is relative to it.
_RELEASE_NOTES_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" \
  &> /dev/null && pwd)"
readonly _RELEASE_NOTES_DIR

# A longer release body is rejected by the GitHub API with a 422.
readonly _RELEASE_NOTES_MAX=125000

err() { printf '[release-notes] %s\n' "$*" >&2; }

# Per-tag index of the changelog tree, filled by _index_sections:
# tag -> file, and the 0-based half-open body range within that file.
declare -A _RN_FILE=()
declare -A _RN_START=()
declare -A _RN_END=()

# The delimiter character of the fence _is_fence_delimiter last matched.
_RN_FENCE_CHAR=''

# _is_fence_delimiter <line> -- does the line open or close a fenced code
# block? Sets _RN_FENCE_CHAR to the delimiter's character when it does.
_is_fence_delimiter() {
  local _trimmed="${1#"${1%%[![:space:]]*}"}"
  if [[ "${_trimmed}" =~ ^(\`\`\`+|~~~+) ]]; then
    _RN_FENCE_CHAR="${BASH_REMATCH[1]:0:1}"
    return 0
  fi
  return 1
}

# _ends_section <line> -- the next level-2 heading, or a compare-link
# definition at column 0, ends a version section's body.
_ends_section() {
  [[ "${1}" == '## '* ]] && return 0
  [[ "${1}" =~ ^\[[^]]+\]:[[:space:]] ]] && return 0
  return 1
}

# _index_sections <dir> -- index every `## [<tag>]` section under
# <dir>/*.md. A tag found twice is fatal.
_index_sections() {
  local _dir="${1}" _file _tag _open='' _fence=''
  local -a _lines=()
  local _i
  for _file in "${_dir}"/*.md; do
    [[ -f "${_file}" ]] || continue
    mapfile -t _lines < "${_file}"
    _open=''
    _fence=''
    for (( _i = 0; _i < ${#_lines[@]}; _i++ )); do
      if _is_fence_delimiter "${_lines[_i]}"; then
        if [[ -z "${_fence}" ]]; then
          _fence="${_RN_FENCE_CHAR}"
        elif [[ "${_RN_FENCE_CHAR}" == "${_fence}" ]]; then
          _fence=''
        fi
        continue
      fi
      [[ -n "${_fence}" ]] && continue
      _ends_section "${_lines[_i]}" || continue
      if [[ -n "${_open}" ]]; then
        _RN_END["${_open}"]="${_i}"
        _open=''
      fi
      [[ "${_lines[_i]}" =~ ^##\ \[([^]]+)\] ]] || continue
      _tag="${BASH_REMATCH[1]}"
      if [[ -n "${_RN_FILE["${_tag}"]:-}" ]]; then
        err "REFUSING: '${_tag}' has a section in both" \
            "${_RN_FILE["${_tag}"]} and ${_file}. A section copied rather" \
            "than moved leaves two answers to what shipped in that tag."
        return 1
      fi
      _RN_FILE["${_tag}"]="${_file}"
      _RN_START["${_tag}"]=$(( _i + 1 ))
      _RN_END["${_tag}"]="${#_lines[@]}"
      _open="${_tag}"
    done
  done
  return 0
}

# _section_body <tag> -- the section's body lines on stdout.
_section_body() {
  local _tag="${1}" _i
  local -a _lines=()
  mapfile -t _lines < "${_RN_FILE["${_tag}"]}"
  for (( _i = _RN_START["${_tag}"]; _i < _RN_END["${_tag}"]; _i++ )); do
    printf '%s\n' "${_lines[_i]}"
  done
}

_section_entries() {
  local _tag="${1}" _file _start _end _other _next
  local -a _lines=()
  _file="${_RN_FILE["${_tag}"]}"
  _start="${_RN_START["${_tag}"]}"
  mapfile -t _lines < "${_file}"
  _end="${#_lines[@]}"
  for _other in "${!_RN_START[@]}"; do
    [[ "${_RN_FILE["${_other}"]}" == "${_file}" ]] || continue
    _next=$(( _RN_START["${_other}"] - 1 ))
    if (( _next >= _start && _next < _end )); then
      _end="${_next}"
    fi
  done
  printf '%s\n' "${_lines[@]:_start:_end - _start}" | _count_entries
}

# _trim_blank_edges -- drop leading and trailing blank lines from stdin.
_trim_blank_edges() {
  local -a _buf=()
  local _line _i _first=-1 _last=-1
  while IFS= read -r _line; do
    _buf+=("${_line}")
    if [[ -n "${_line// }" ]]; then
      [[ "${_first}" -lt 0 ]] && _first=$(( ${#_buf[@]} - 1 ))
      _last=$(( ${#_buf[@]} - 1 ))
    fi
  done
  if [[ "${_first}" -ge 0 ]]; then
    for (( _i = _first; _i <= _last; _i++ )); do
      printf '%s\n' "${_buf[_i]}"
    done
  fi
}

# _trim_trailing_blanks -- drop trailing blank lines from stdin.
_trim_trailing_blanks() {
  local -a _buf=()
  local _line _i _last=-1
  while IFS= read -r _line; do
    _buf+=("${_line}")
    [[ -n "${_line// }" ]] && _last=$(( ${#_buf[@]} - 1 ))
  done
  for (( _i = 0; _i <= _last; _i++ )); do
    printf '%s\n' "${_buf[_i]}"
  done
}

# _assemble <tag>... -- merge the given sections, first tag leading, into
# one lead paragraph plus one list per category, on stdout.
_assemble() {
  local -a _tags=("$@")
  local -A _bucket=()
  local -a _order=()
  local -a _lead=() _leads=()
  local _tag _line _current='' _first=1 _key _fence=''
  local _lead_entries=0 _lead_text=''
  local -a _body=()

  for _tag in "${_tags[@]}"; do
    mapfile -t _body < <(_section_body "${_tag}")
    _current=''
    _fence=''
    _lead=()
    _lead_entries=0
    for _line in "${_body[@]}"; do
      if _is_fence_delimiter "${_line}"; then
        if [[ -z "${_fence}" ]]; then
          _fence="${_RN_FENCE_CHAR}"
        elif [[ "${_RN_FENCE_CHAR}" == "${_fence}" ]]; then
          _fence=''
        fi
      fi
      if [[ -z "${_fence}" ]] && [[ "${_line}" == '### '* ]]; then
        _current="${_line#\#\#\# }"
        _current="${_current%"${_current##*[![:space:]]}"}"
        if [[ -z "${_bucket["${_current}"]+set}" ]]; then
          _bucket["${_current}"]=''
          _order+=("${_current}")
        fi
        continue
      fi
      if [[ -z "${_current}" ]]; then
        _lead+=("${_line}")
        # Fence state ignored, as in _count_entries.
        if [[ "${_line}" == '- '* ]]; then
          _lead_entries=$(( _lead_entries + 1 ))
        fi
        continue
      fi
      _bucket["${_current}"]+="${_line}"$'\n'
    done

    # The first section's lead is kept whatever it holds, a later one's only
    # with an entry. Tests the text: _lead is never empty, only blank lines.
    _lead_text=''
    if [[ "${#_lead[@]}" -gt 0 ]] \
      && { [[ "${_first}" -eq 1 ]] || [[ "${_lead_entries}" -gt 0 ]]; }; then
      _lead_text="$(printf '%s\n' "${_lead[@]}" | _trim_blank_edges)"
    fi
    [[ -n "${_lead_text}" ]] && _leads+=("${_lead_text}")
    _first=0
  done

  local _i
  for (( _i = 0; _i < ${#_leads[@]}; _i++ )); do
    printf '%s\n' "${_leads[_i]}"
    printf '\n'
  done

  # Roster order first, then other headings in first-seen order.
  local -a _emitted=()
  for _key in "${CHANGELOG_CATEGORIES[@]}"; do
    [[ -n "${_bucket["${_key}"]+set}" ]] || continue
    _emit_category "${_key}" "${_bucket["${_key}"]}"
    _emitted+=("${_key}")
  done
  for _key in "${_order[@]}"; do
    _in_list "${_key}" "${_emitted[@]}" && continue
    _emit_category "${_key}" "${_bucket["${_key}"]}"
    _emitted+=("${_key}")
  done
}

# _in_list <needle> <haystack>... -- is the needle in the list?
_in_list() {
  local _needle="${1}" _item
  shift
  for _item in "$@"; do
    [[ "${_item}" == "${_needle}" ]] && return 0
  done
  return 1
}

# _count_entries -- how many `- ` entries at column 0 stdin carries. Ignores
# fences, unlike the merge it checks; an over-count can only refuse early.
_count_entries() {
  local _line _n=0
  while IFS= read -r _line; do
    [[ "${_line}" == '- '* ]] && _n=$(( _n + 1 ))
  done
  printf '%s' "${_n}"
}

# _emit_category <name> <body> -- one heading and its merged list.
_emit_category() {
  printf '### %s\n' "${1}"
  printf '%s' "${2}" | _trim_trailing_blanks
  printf '\n'
}

_final_notes() {
  local _tag="$1" _file="${_RN_FILE[$1]}" _lead
  _lead="$(awk -v tag="${_tag}" -v start="${_RN_START[$1]}" -v categories="${CHANGELOG_CATEGORIES[*]}" '
    BEGIN {
      split(categories, names)
      for (i in names) category["### " names[i]] = 1
      rc = "v[0-9]+[.][0-9]+[.][0-9]+-rc[0-9]+"
      command = "(just[[:space:]]+base[[:space:]]+upgrade|upgrade[.]sh)[[:space:]]+"
      command = command "(--lang[[:space:]]+[^[:space:]]+[[:space:]]+)?"
      workflow = "/[.]github/workflows/[^[:space:]@]+@"
      image = "ghcr[.]io/[^[:space:]:]+:"
      target = "(" command "|" workflow "|" image ")[\"\047]?" rc
    }
    function refuse(message) {
      print "[release-notes] REFUSING: " FILENAME " under ## [" tag "]: " message > "/dev/stderr"
      bad = 1
    }
    function code_end(s, width,    pos) {
      pos = width
      while (match(substr(s, pos + 1), /`+/)) {
        pos += RSTART + RLENGTH - 1
        if (RLENGTH == width) return pos
      }
      return width
    }
    function visible(s,    result, opener, last) {
      while (comment || index(s, "<!--")) {
        if (!comment) {
          opener = index(s, "<!--")
          if (match(s, /`+/) && RSTART < opener) {
            result = result substr(s, 1, RSTART - 1)
            s = substr(s, RSTART)
            last = code_end(s, RLENGTH)
            result = result substr(s, 1, last)
            s = substr(s, last + 1)
            continue
          }
          result = result substr(s, 1, opener - 1)
          s = substr(s, opener + 4)
          comment = 1
        }
        if (!index(s, "-->")) return result
        s = substr(s, index(s, "-->") + 3)
        comment = 0
      }
      return result s
    }
    function check_targets(s,    hit) {
      while (match(s, target)) {
        hit = substr(s, RSTART, RLENGTH)
        s = substr(s, RSTART + RLENGTH)
        match(hit, rc "$")
        if (substr(hit, RSTART) != allowed[step]) {
          refuse("Replace the RC target with " tag " or declare the intermediate version in this step: " original)
          return
        }
      }
    }
    NR <= start { next }
    {
      if ($0 ~ /^## /) exit
      line = fence ? $0 : visible($0)
      heading = comment ? $0 : line
      sub(/[[:space:]]+$/, "", heading)
      if (!fence && heading in category) exit
      print
      if (match(line, /^[[:space:]]*(~~~+|```+)/)) {
        mark = substr(line, 1, RLENGTH)
        sub(/^[[:space:]]+/, "", mark)
        if (!fence) fence = mark
        else if (index(mark, fence) == 1 && substr(line, RLENGTH + 1) ~ /^[[:space:]]*$/) fence = ""
        blank = 0
        prefix = ""
        next
      }
      if (!fence && !upgrade && line ~ /^\*\*下游升級步驟\*\*/) upgrade = NR
      if (!upgrade) {
        if (line ~ /[^[:space:]]/) summary = 1
        next
      }
      if (NR > upgrade && !fence && heading ~ /^\*\*[^*]+\*\*$/) ended = 1
      if (NR > upgrade && !ended && line ~ /[^[:space:]]/) steps = 1
      if (!fence && line ~ /^[0-9]+[.)][[:space:]]/) step = NR
      else if (!fence && blank && line ~ /^[^[:space:]]/) step = 0
      blank = (line ~ /^[[:space:]]*$/)
      if (step && !fence && match(line, "中繼版本[[:space:]]+" rc)) {
        version = substr(line, RSTART, RLENGTH)
        sub(/^中繼版本[[:space:]]+/, "", version)
        allowed[step] = version
      }
      joined = prefix line
      if (line ~ /-rc[0-9]/) {
        raw[NR] = $0
        text[NR] = joined
        group[NR] = step
      }
      prefix = sub(/\\$/, "", joined) ? joined : ""
    }
    END {
      for (i = start + 1; i <= NR; i++) {
        if (!(i in text)) continue
        original = raw[i]
        step = group[i]
        check_targets(text[i])
      }
      if (comment) refuse("Close the HTML comment with --> before the end of the lead.")
      else if (fence) refuse("Close the code block with a matching fence before the next section.")
      else {
        if (!summary) refuse("Add a summary before **下游升級步驟**.")
        if (!steps) refuse("Add **下游升級步驟** followed by the upgrade steps before the first category.")
      }
      if (bad) exit 1
    }
  ' "${_file}" | _trim_blank_edges)" || return 1
  printf '%s\n\n[完整變更紀錄](https://github.com/ycpss91255-lab/base/blob/%s/doc/changelog/%s)\n' \
    "${_lead}" "${_tag}" "${_file##*/}"
}

_candidate_notes() {
  local _tag="$1"
  local _notes
  _notes="$(_assemble "${_tag}")"
  if ! grep -q '^- ' <<< "${_notes}"; then
    err "REFUSING: the assembled notes for ${_tag} carry no entry." \
        "Add an entry under ## [${_tag}] in ${_RN_FILE[${_tag}]}."
    return 1
  fi

  local _source_entries _emitted_entries
  _source_entries="$(_section_entries "${_tag}")"
  _emitted_entries="$(_count_entries <<< "${_notes}")"
  if (( _emitted_entries < _source_entries )); then
    err "REFUSING: the assembled notes for ${_tag} carry" \
        "${_emitted_entries} of the ${_source_entries} entry bullets their" \
        "sections hold. Sections read: ${_tag}. The merge files" \
        "entries under the category heading above them, so an entry it" \
        "could not place is an entry nobody is told is missing -- and the" \
        "release job publishes this body alone" \
        "(generate_release_notes: false), so there is no second source for" \
        "it. If a link definition sits above an entry in one of these" \
        "sections, move it to the end of the file: the merge stops reading" \
        "a section there. Otherwise fix the assembler, not the changelog."
    return 1
  fi
  printf '%s' "${_notes}"
}

main() {
  # Strict mode here, not at file scope: the file is sourceable.
  set -euo pipefail

  local _tag="${1:-}"
  if [[ -z "${_tag}" ]]; then
    err "usage: release_notes.sh <tag> [changelog-dir]"
    return 2
  fi
  [[ "${_tag}" == v* ]] || _tag="v${_tag}"
  local _dir="${2:-${_RELEASE_NOTES_DIR}/../../doc/changelog}"
  if [[ ! -d "${_dir}" ]]; then
    err "REFUSING: no changelog directory at ${_dir}."
    return 1
  fi

  # shellcheck source=script/release/changelog_categories.sh
  source "${_RELEASE_NOTES_DIR}/changelog_categories.sh"

  _index_sections "${_dir}" || return 1
  if [[ -z "${_RN_FILE["${_tag}"]:-}" ]]; then
    err "REFUSING: no '## [${_tag}]' section under ${_dir}." \
        "The tag's notes would have been empty, and an empty body ships a" \
        "release page carrying only GitHub's autogenerated PR titles."
    return 1
  fi

  local _notes
  if [[ "${_tag}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    _notes="$(_final_notes "${_tag}")" || return 1
  else
    _notes="$(_candidate_notes "${_tag}")" || return 1
  fi
  # Bytes, which is at least the character count GitHub caps.
  local _size
  _size="$(LC_ALL=C printf '%s' "${_notes}" | wc -c)"
  if (( _size > _RELEASE_NOTES_MAX )); then
    if [[ "${_tag}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      err "REFUSING: the assembled notes for ${_tag} are ${_size} bytes, over ${_RELEASE_NOTES_MAX}." \
          "Shorten the summary and upgrade steps before the first category in ${_RN_FILE[${_tag}]}."
      return 1
    fi
    err "REFUSING: the assembled notes for ${_tag} are ${_size} bytes," \
        "over GitHub's ${_RELEASE_NOTES_MAX}-character release body limit." \
        "Sections read: ${_tag}. action-gh-release would reject this" \
        "with a 422 at tag push, after every gate has passed. Truncating" \
        "silently is not the alternative: a release page missing entries" \
        "nobody was told were dropped is the failure this script exists to" \
        "stop. Shorten the entries -- the 700-character cap the changelog" \
        "lint applies to [Unreleased] keeps a release written under it well" \
        "clear of this."
    return 1
  fi
  printf '%s\n' "${_notes}"
}

if [[ "${BASH_SOURCE[0]:-}" == "${0:-}" ]]; then
  main "$@"
fi
