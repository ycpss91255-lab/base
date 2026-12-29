#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C GIT_NO_LAZY_FETCH=1

# shellcheck source=script/release/tag_format.sh
source "$(dirname -- "${BASH_SOURCE[0]:-$0}")/tag_format.sh"

older_than() {
  local left="${1#v}" right="${2#v}" i
  local -a a b
  IFS=. read -ra a <<< "${left/-rc/.}"
  IFS=. read -ra b <<< "${right/-rc/.}"
  for i in 0 1 2 3; do
    [[ -n "${a[i]-}" ]] || return 1
    [[ -n "${b[i]-}" ]] || return 0
    if (( ${#a[i]} != ${#b[i]} )); then
      (( ${#a[i]} < ${#b[i]} ))
      return
    fi
    if [[ "${a[i]}" != "${b[i]}" ]]; then
      [[ "${a[i]}" < "${b[i]}" ]]
      return
    fi
  done
  return 1
}

check_tag() {
  local old="$1" new="$2" path body cmp status=0
  for path in dist/script/base/upgrade.sh downstream/script/base/upgrade.sh upgrade.sh; do
    body="$(git cat-file blob "refs/tags/${old}:${path}" 2>/dev/null)" || continue
    cmp="$(sed -n '/^_semver_cmp() {$/,/^}$/p' <<< "$body")"
    if [[ "$cmp" != *$'\n}' ]]; then
      printf '%s: missing _semver_cmp in %s\n' "$old" "$path" >&2
      return 1
    fi
    bash -s -- "$old" "$new" <<EOF || status=$?
$cmp
_semver_cmp "\$1" "\$2"
EOF
    if (( status != 1 )); then
      printf '%s: _semver_cmp rejected %s (exit %s)\n' "$old" "$new" "$status" >&2
      return 1
    fi
    return 0
  done
  printf '%s: cannot read upgrade.sh\n' "$old" >&2
  return 1
}

main() {
  local tags old new found=0 failed=0
  _tf_main "$@"
  new="${1#refs/tags/}"
  tags="$(git tag --list 'v*')"
  while IFS= read -r old; do
    [[ "$old" =~ ${_TF_TAG_RE} ]] || continue
    older_than "$old" v0.41.0 && continue
    older_than "$old" "$new" || continue
    found=1
    check_tag "$old" "$new" || failed=1
  done <<< "$tags"
  if (( ! found )); then
    printf 'No tags from v0.41.0 up to but excluding %s\n' "$new" >&2
    return 1
  fi
  return "$failed"
}

main "$@"
