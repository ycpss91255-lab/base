#!/usr/bin/env bash
# commit-msg.sh - body of .githooks/commit-msg.
#
# Reads the message file Git passes to the hook and refuses AI attribution
# markers. Pure Bash, no Docker.
set -euo pipefail
shopt -s nocasematch

# Assemble the marker patterns from fragments so tree scans skip this script.
_tool="Cl""aude"
_vendor_address="noreply@""anthropic"'.com'
_generated="Generated"" with "
_co_author="Co-Authored""-By:"
_name_boundary='([[:space:][:punct:]]|$)'
_generated_marker="${_generated}(\[${_tool}${_name_boundary}|${_tool}${_name_boundary})"
_co_author_marker="^${_co_author}[[:blank:]]*${_tool}${_name_boundary}"
_co_author_address="^${_co_author}.*<${_vendor_address}>[[:space:]]*$"

while IFS= read -r _line || [[ -n "${_line}" ]]; do
  if [[ "${_line}" =~ ${_generated_marker} ||
        "${_line}" =~ ${_co_author_marker} ||
        "${_line}" =~ ${_co_author_address} ]]; then
    printf 'commit-msg: %s\n請移除 AI 歸屬標記後再 commit。\n' "${_line}" >&2
    exit 1
  fi
done < "$1"
