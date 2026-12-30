#!/usr/bin/env bash
set -euo pipefail

: "${GITHUB_REF:?GITHUB_REF is not set}"
: "${GITHUB_SHA:?GITHUB_SHA is not set}"

refuse() {
  printf '::error::verify_tag_current: %s. %s\n' "$1" \
    "${2:-Publish from the run that the current tag started, not a re-run of this one.}" >&2
  exit 1
}

ref="${GITHUB_REF}"
if [[ -n "${RELEASE_TAG:-}" ]]; then
  ref="refs/tags/${RELEASE_TAG}"
fi
[[ "${ref}" == refs/tags/* ]] || refuse "${ref} is not a tag"

# shellcheck disable=SC2016
refs="$("$(dirname "${BASH_SOURCE[0]:-$0}")/retry.sh" 3 5 -- \
  bash -c 'out="$("$@")" || exit; printf "%s\n" "${out}"' _ \
  git ls-remote origin "${ref}" "${ref}^{}")" \
  || refuse "the tags of origin could not be read" "Check the connection to GitHub, then re-run this run."

commit="$(awk -F '\t' -v ref="${ref}" '
  $2 == ref { tag = $1 }
  $2 == ref "^{}" { peeled = $1 }
  END { print (peeled != "" ? peeled : tag) }' <<< "${refs}")"

if [[ "${ref}" != "${GITHUB_REF}" ]]; then
  [[ -z "${commit}" || "${commit}" == "${GITHUB_SHA}" ]] \
    || refuse "${ref} points at ${commit}, but this run checked ${GITHUB_SHA}" \
      "Use an unused version or publish from the commit the tag points to."
  exit 0
fi

[[ -n "${commit}" ]] || refuse "${GITHUB_REF} no longer exists on origin"
[[ "${commit}" == "${GITHUB_SHA}" ]] \
  || refuse "${GITHUB_REF} now points at ${commit}, but this run checked ${GITHUB_SHA}"
