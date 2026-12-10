#!/usr/bin/env bash
set -euo pipefail

case "${EVENT_NAME:-}" in
  pull_request | merge_group) ;;
  *)
    printf '::notice::no range to check for event %s\n' "${EVENT_NAME:-unset}"
    exit 0
    ;;
esac

: "${BASE_SHA:?BASE_SHA is not set}"
: "${HEAD_SHA:?HEAD_SHA is not set}"

for end in BASE_SHA HEAD_SHA; do
  if ! git rev-parse --quiet --verify "${!end}^{commit}" >/dev/null; then
    printf '::error::%s %s does not resolve to a commit\n' "${end}" "${!end}"
    exit 1
  fi
done

if ! fork="$(git merge-base "${BASE_SHA}" "${HEAD_SHA}")"; then
  printf '::error::%s and %s share no commit to compare from\n' "${BASE_SHA}" "${HEAD_SHA}"
  exit 1
fi

_tests_at() {
  local rc=0
  git grep --full-name --text -E '^@test[[:space:]]' "$1" -- ':(top,glob)**/*.bats' \
    | sed -E "s/^$1:([^:]+):/\\1\\t/; s/[[:space:]]*\\{?[[:space:]]*\$//" || rc=$?
  ((rc <= 1))
}

before="$(_tests_at "${fork}")"
after="$(_tests_at "${HEAD_SHA}")"
declared="$(git log --format='%B' "${BASE_SHA}..${HEAD_SHA}" \
  | sed -nE 's/^Removed-tests:[[:space:]]+([^[:space:]]+\.bats)[[:space:]]+([0-9]+)[[:space:]]*$/\1\t\2/p')"

awk -F '\t' '
  FILENAME == ARGV[1] { if (NF) declared[$1] += $2; next }
  FILENAME == ARGV[2] { if (NF) { head[$0]++; pool[$2]++ } next }
  NF { total++; if (head[$0] > 0) { head[$0]--; pool[$2]-- } else lost[++n] = $0 }
  END {
    for (i = 1; i <= n; i++) {
      split(lost[i], part, "\t")
      if (pool[part[2]] > 0) { pool[part[2]]--; continue }
      if (!(part[1] in count)) files[++m] = part[1]
      count[part[1]]++
      names[part[1]] = names[part[1]] "  " part[2] "\n"
      removed++
    }
    for (i = 1; i <= m; i++) {
      f = files[i]
      if (count[f] <= declared[f]) continue
      bad = 1
      printf "::error file=%s::%d test(s) removed or renamed, %d declared\n%s", f, count[f], declared[f], names[f]
      want[f] = count[f] - declared[f]
    }
    if (bad) {
      print "Restore them, or state the removal in a commit message of this branch, with the reason:"
      for (i = 1; i <= m; i++) if (files[i] in want) printf "Removed-tests: %s %d\n", files[i], want[files[i]]
      exit 1
    }
    printf "%d test(s) at the fork point, %d removed or renamed, all declared\n", total, removed
  }
' <(printf '%s\n' "${declared}") <(printf '%s\n' "${after}") <(printf '%s\n' "${before}")
