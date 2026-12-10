#!/usr/bin/env bash
# check_commit_attribution.sh - Fail when a commit in the pull request range
# carries AI attribution, base#1989.
#
# Usage: EVENT_NAME=<event> BASE_SHA=<oid> HEAD_SHA=<oid> check_commit_attribution.sh
#
# Walks `git rev-list BASE_SHA..HEAD_SHA` and matches each commit's message
# against the marker list of the local attribution hook, the addresses in
# its trailers against the model vendor's noreply address, and its author
# and committer emails against that address. The list is copied here
# because the hook lives outside the repository and CI cannot read it.
# Prints `::error::commit <sha>: <marker>` for each hit and exits 1 when any
# commit hits.
set -euo pipefail

# Only a pull request or a merge group has a range to walk; push and tag runs
# pass with a notice instead of failing on the missing shas, base#1989.
case "${EVENT_NAME:-}" in
  pull_request | merge_group) ;;
  *)
    printf '::notice::no range to check for event %s\n' "${EVENT_NAME:-unset}"
    exit 0
    ;;
esac

: "${BASE_SHA:?BASE_SHA is not set}"
: "${HEAD_SHA:?HEAD_SHA is not set}"

# A sha that does not resolve would leave the walk empty and pass silently,
# so both ends must name a commit before the walk, base#1989.
for end in BASE_SHA HEAD_SHA; do
  if ! git rev-parse --quiet --verify "${!end}^{commit}" >/dev/null; then
    printf '::error::%s %s does not resolve to a commit\n' "${end}" "${!end}"
    exit 1
  fi
done

# The hook's marker list, one pattern per alternative so each hit names the
# marker it found, built from parts so the repository's own attribution
# guards do not fire on this file, base#1989.
model="Cla""ude"
footer="Generated with (\\[)?${model} Code"
coauthor="Co-Authored-By:[[:space:]]*[\"']?${model}"
# The model vendor's noreply address. A trailer under any key that uses it
# fails; prose that names it, or an address that only contains it, does
# not, base#1989.
addr="noreply@""anthropic.com"
bot_addr="([0-9]+\\+)?cla""ude\\[bot\\]@users\\.noreply\\.github\\.com"
# One email-shaped token: the run around an @ up to white space, an angle
# bracket, a comma, a semicolon, a colon, a quote or a parenthesis, so the
# address is read whole wherever a trailer value puts it, base#1989.
sep='<>[:space:],;:"()'
email_token="[^${sep}]+@[^${sep}]+"

hits=0
count=0
# _hit <where> <marker>: report one hit and count it.
_hit() {
  printf '::error::%s: %s\n' "$1" "$2"
  hits=$((hits + 1))
}
_match() {
  local text="$1" rc=0
  shift
  grep "$@" <<<"${text}" || rc=$?
  if [[ "${rc}" -gt 1 ]]; then
    printf '::error::grep failed with status %d\n' "${rc}" >&2
    exit 2
  fi
  return "${rc}"
}
# _is_noreply <text>: true when a line of <text> is the noreply address,
# compared whole and without regard to case, base#1989.
_is_noreply() {
  _match "$1" -qixF "${addr}"
}

_scan_addresses() {
  if _is_noreply "$2"; then
    _hit "$1" "noreply address $3"
  fi
  if _match "$2" -qixE "${bot_addr}"; then
    _hit "$1" "tool bot address $3"
  fi
}

_scan_text() {
  local where="$1" text="$2" trailers msg emails
  trailers="$(git interpret-trailers --parse --no-divider <<<"${text}")"
  msg="${text}"$'\n'"${trailers}"
  if _match "${msg}" -qiE "${footer}"; then
    _hit "${where}" "generated-with footer in message"
  fi
  if _match "${msg}" -qiE "${coauthor}"; then
    _hit "${where}" "co-author trailer naming the model in message"
  fi
  emails="$(_match "${trailers}" -oE "${email_token}")" || [[ $? -eq 1 ]] || exit 2
  _scan_addresses "${where}" "${emails}" "in message"
}

if [[ "${EVENT_NAME}" == pull_request && -n "${GITHUB_EVENT_PATH:-}" ]]; then
  if ! pr_text="$(jq -er '.pull_request | select(.title)
      | .title + "\n\n" + (.body // "") | gsub("\r"; "")' "${GITHUB_EVENT_PATH}")"; then
    printf '::error::cannot read the pull request title and body from the event payload\n'
    exit 1
  fi
  _scan_text "pull request text" "${pr_text}"
fi

range=("${BASE_SHA}..${HEAD_SHA}")
if [[ "${EVENT_NAME}" == pull_request && -n "${GITHUB_BASE_REF:-}" ]]; then
  if git rev-parse --quiet --verify "refs/remotes/origin/${GITHUB_BASE_REF}^{commit}" >/dev/null; then
    range+=("^refs/remotes/origin/${GITHUB_BASE_REF}")
  else
    printf '::notice::origin/%s is not fetched, the range starts at BASE_SHA\n' "${GITHUB_BASE_REF}"
  fi
fi
shas="$(git rev-list "${range[@]}")"
while IFS= read -r sha; do
  [[ -n "${sha}" ]] || continue
  count=$((count + 1))
  _scan_text "commit ${sha}" "$(git log -1 --format='%B' "${sha}")"
  # The address as the author identity is attribution even when the message
  # is clean, base#1989.
  _scan_addresses "commit ${sha}" "$(git log -1 --format='%ae' "${sha}")" "as author email"
  # The committer identity is read on its own: a commit can keep a human
  # author while the address commits it, base#1989.
  _scan_addresses "commit ${sha}" "$(git log -1 --format='%ce' "${sha}")" "as committer email"
done <<<"${shas}"

if [[ "${hits}" -gt 0 ]]; then
  exit 1
fi
printf 'no AI attribution in %d commit(s)\n' "${count}"
