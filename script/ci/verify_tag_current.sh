#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_REF:?GITHUB_REF is not set}"
: "${GITHUB_SHA:?GITHUB_SHA is not set}"

refuse() {
  printf '::error::verify_tag_current: %s. Publish from the run that the current tag started, not a re-run of this one.\n' "$1" >&2
  exit 1
}

[[ "${GITHUB_REF}" == refs/tags/* ]] || refuse "${GITHUB_REF} is not a tag"

# shellcheck disable=SC2016
refs="$("$(dirname "${BASH_SOURCE[0]:-$0}")/retry.sh" 3 5 -- \
  bash -c 'out="$("$@")" || exit; printf "%s\n" "${out}"' _ \
  git ls-remote origin "${GITHUB_REF}" "${GITHUB_REF}^{}")" \
  || refuse "the tags of origin could not be read"

commit="$(awk -F '\t' -v ref="${GITHUB_REF}" '
  $2 == ref { tag = $1 }
  $2 == ref "^{}" { peeled = $1 }
  END { print (peeled != "" ? peeled : tag) }' <<< "${refs}")"

[[ -n "${commit}" ]] || refuse "${GITHUB_REF} no longer exists on origin"
[[ "${commit}" == "${GITHUB_SHA}" ]] \
  || refuse "${GITHUB_REF} now points at ${commit}, but this run checked ${GITHUB_SHA}"
