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

if ! fork="$(git merge-base --all "${BASE_SHA}" "${HEAD_SHA}")"; then
  printf '::error::%s and %s share no commit to compare from\n' "${BASE_SHA}" "${HEAD_SHA}"
  exit 1
fi

mapfile -t forks <<< "${fork}"
if ((${#forks[@]} > 1)); then
  printf '::error::the branch and its base have %d common ancestors, so a removal cannot be attributed; merge the base branch into this one and check again\n' "${#forks[@]}"
  exit 1
fi

suites=(
  ':(top,glob)test/bats/unit/**/*.bats'
  ':(top,glob)test/bats/integration/**/*.bats'
  ':(top,glob)test/bats/system/**/*.bats'
  ':(top,glob)dist/test/bats/smoke/**/*.bats'
)

_tests_at() {
  local rc=0
  git grep --full-name --text --no-line-number --no-column --no-color \
    -E '^@test[[:space:]]' "$1" -- "${suites[@]}" \
    | sed -E "s/^$1:([^:]+):/\\1\\t/; s/[[:space:]]*\\{?[[:space:]]*\$//" || rc=$?
  ((rc <= 1))
}

before="$(_tests_at "${fork}")"
if [[ -z "${before}" ]]; then
  printf '::error::no tests found at the fork point. Cannot check for removed or renamed tests.\n'
  exit 1
fi

after="$(_tests_at "${HEAD_SHA}")"
messages="$(git log --format='%B' "${BASE_SHA}..${HEAD_SHA}")"
line='^Removed-tests:[[:space:]]+([^[:space:]]+\.bats)[[:space:]]+([0-9]+)([[:space:]].*)?$'
declared="$(sed -nE "s/${line}/\\1\\t\\2/p" <<< "${messages}")"
sed -nE "/${line}/d; s/^Removed-tests:/::warning::not a declaration this check can read: &/p" <<< "${messages}"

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
      print "Restore them, or state the removal and its reason in a commit message of this branch."
      print "A new commit can carry it (git commit --allow-empty); pushed history stays as it is:"
      for (i = 1; i <= m; i++) if (files[i] in want) printf "Removed-tests: %s %d\n", files[i], want[files[i]]
      exit 1
    }
    for (f in declared) if (declared[f] > count[f])
      printf "::notice file=%s::%d declared, %d removed or renamed\n", f, declared[f], count[f]
    printf "%d test(s) at the fork point, %d removed or renamed, all declared\n", total, removed
  }
' <(printf '%s\n' "${declared}") <(printf '%s\n' "${after}") <(printf '%s\n' "${before}")
