#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir

  TRUST="/source/script/ci/merge_group_trust.sh"

  export REPO="ycpss91255-lab/base"
  export BASE_REF="refs/heads/main"
  unset GITHUB_OUTPUT

  mock_cmd "gh" '
case "$1:$2" in
  api:graphql)
    printf "%s\n" "$@" > "${BATS_TEST_TMPDIR}/graphql-args"
    _jq=""
    while (( $# > 0 )); do
      if [[ "$1" == "--jq" || "$1" == "-q" ]]; then _jq="$2"; shift; fi
      shift
    done
    if [[ -n "${_jq}" ]]; then
      printf "%s\n" "${MOCK_REPLY}" | jq -r "${_jq}"
    else
      printf "%s\n" "${MOCK_REPLY}"
    fi
    ;;
  *) printf "unexpected gh %s\n" "$*" >&2; exit 9 ;;
esac
'
}

teardown() { cleanup_mock_dir; }

# _entry <position> <oid> <pr-number> <isCrossRepository> <nameWithOwner>
_entry() {
  printf '{"position":%s,"headCommit":{"oid":"%s"},"pullRequest":{"number":%s,"isCrossRepository":%s,"headRepository":{"nameWithOwner":"%s"}}}' \
    "$1" "$2" "$3" "$4" "$5"
}

# _queue <entry-json>...: a mergeQueue(branch:"main") reply holding them.
_queue() {
  local _nodes
  _nodes="$(IFS=,; printf '%s' "$*")"
  printf '{"data":{"repository":{"mergeQueue":{"entries":{"nodes":[%s]}}}}}' "${_nodes}"
}

@test "merge_group_trust.sh: a group of three same-repository pull requests is trusted (base#1587)" {
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false ycpss91255-lab/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run bash "${TRUST}"
  assert_success
  assert_line "same_repo=true"
  assert_line "authors_trusted=false"
}

_author_group() {
  local _entry1_filter="$1"
  local _entry2_filter="${2:-.pullRequest.authorAssociation = \"MEMBER\"}"
  export HEAD_SHA="2222222222222222222222222222222222222222"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-102-${HEAD_SHA}"
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false "${REPO}" | jq -c "${_entry1_filter}")" \
    "$(_entry 2 "${HEAD_SHA}" 102 false "${REPO}" | jq -c "${_entry2_filter}")" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false "${REPO}")")"
  export MOCK_REPLY
  run --separate-stderr bash "${TRUST}"
  assert_success
}

@test "merge_group_trust.sh: OWNER and MEMBER are trusted despite a later entry without author data (base#2547)" {
  _author_group '.pullRequest.authorAssociation = "OWNER"'
  assert_output $'same_repo=true\nauthors_trusted=true'
  grep -qw authorAssociation "${BATS_TEST_TMPDIR}/graphql-args"
}

@test "merge_group_trust.sh: a COLLABORATOR ahead of the HEAD_SHA entry prevents author trust while keeping same_repo true (base#2547)" {
  _author_group '.pullRequest.authorAssociation = "COLLABORATOR"'
  assert_output $'same_repo=true\nauthors_trusted=false'
}

@test "merge_group_trust.sh: a COLLABORATOR as the HEAD_SHA entry prevents author trust while keeping same_repo true (base#2547)" {
  _author_group '.pullRequest.authorAssociation = "OWNER"' '.pullRequest.authorAssociation = "COLLABORATOR"'
  assert_output $'same_repo=true\nauthors_trusted=false'
}

@test "merge_group_trust.sh: null author association prevents author trust while keeping same_repo true (base#2547)" {
  _author_group '.pullRequest.authorAssociation = null'
  assert_output $'same_repo=true\nauthors_trusted=false'
}

@test "merge_group_trust.sh: missing author association prevents author trust while keeping same_repo true (base#2547)" {
  _author_group '.'
  assert_output $'same_repo=true\nauthors_trusted=false'
}

@test "merge_group_trust.sh: cross-repository group with OWNER and MEMBER authors reports same_repo false and authors_trusted true (base#2547)" {
  export HEAD_SHA="2222222222222222222222222222222222222222"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-102-${HEAD_SHA}"
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false "${REPO}" | jq -c '.pullRequest.authorAssociation = "OWNER"')" \
    "$(_entry 2 "${HEAD_SHA}" 102 true someone/base | jq -c '.pullRequest.authorAssociation = "MEMBER"')" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false "${REPO}")")"
  export MOCK_REPLY

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=true'
}

# why: An API outage proves nothing about the group, so it must not read
# as trusted; and a non-zero exit would turn classify red and hide the
# reason the rollup is meant to print (base#1587).
@test "merge_group_trust.sh: a failed gh call leaves the group untrusted and exits 0 (base#1587)" {
  # gh fails on every attempt; retry.sh's back-off sleep is stubbed so
  # the spec does not wait. Exit 0 with same_repo=false keeps classify
  # green, so the ci-rollup can name the reason (fail closed).
  mock_cmd "gh" 'printf "gh: HTTP 502\n" >&2; exit 1'
  mock_cmd "sleep" 'exit 0'
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
}

# why: One transient API 5xx must not mark the group untrusted: the
# rollup would then fail every queue run on a blip. The call goes through
# retry.sh, so a gh that fails once and then answers still proves the
# group same-repository; a bare `gh api graphql` call fails this spec
# (base#1587).
@test "merge_group_trust.sh: a gh call that fails once and then answers is retried and trusted (base#1587)" {
  MOCK_REPLY="$(_queue \
    "$(_entry 1 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export GH_CALLS="${BATS_TEST_TMPDIR}/gh_calls"
  : > "${GH_CALLS}"
  mock_cmd "gh" '
printf "x\n" >> "${GH_CALLS}"
if (( $(wc -l < "${GH_CALLS}") == 1 )); then
  printf "gh: HTTP 502\n" >&2
  exit 1
fi
printf "%s\n" "${MOCK_REPLY}"
'
  mock_cmd "sleep" 'exit 0'
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=true\nauthors_trusted=false'
  [[ "$(wc -l < "${GH_CALLS}")" -eq 2 ]]
}

# why: A merge_group run while the queue is off (or turned off mid-run)
# has no entries to prove anything with; treating null as "no forks" would
# open the runner on an unproven group (base#1587).
@test "merge_group_trust.sh: a null merge queue leaves the group untrusted and names why (base#1587)" {
  # `repository.mergeQueue(branch:"main")` returned null in a live
  # GraphQL query while the queue was off. Nothing is proven, so the
  # answer is false, and an `::error::` line says why: classify stays
  # green (exit 0), so this line is the only place the reason shows.
  export MOCK_REPLY='{"data":{"repository":{"mergeQueue":null}}}'
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  [[ "${stderr}" == *"::error::merge_group_trust: "*"has no merge queue for main"* ]]
}

# why: The queue exists, so the null-queue case does not cover it; a
# resolver that read "no cross-repository entry found" as trust would
# answer true here with nothing proven (base#1587).
@test "merge_group_trust.sh: an empty merge queue leaves the group untrusted and names why (base#1587)" {
  # The queue exists but lists no entries, so no entry holds HEAD_SHA and
  # nothing about the group is proven. The answer is false, and an
  # `::error::` line says why, since classify stays green (exit 0).
  export MOCK_REPLY='{"data":{"repository":{"mergeQueue":{"entries":{"nodes":[]}}}}}'
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  [[ "${stderr}" == *"::error::merge_group_trust: "*"merge queue for main has no entries"* ]]
}

# why: Other groups in the queue being same-repository says nothing about
# this run's commit; trusting them would let a run whose own group is not
# listed borrow their answer (base#1587).
@test "merge_group_trust.sh: a queue with no entry for HEAD_SHA leaves the group untrusted and names why (base#1587)" {
  # The queue holds same-repository entries, but none has HEAD_SHA as its
  # head commit, so this run's group is not among them and nothing about
  # it is proven. The answer is false, and an `::error::` line says why,
  # since classify stays green (exit 0).
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  [[ "${stderr}" == *"::error::merge_group_trust: "*"has no entry for ${HEAD_SHA}"* ]]
}

# why: The commit and the group ref must name the same entry, or the
# group whose code is running is not proven to be the one that was
# checked (base#1587).
@test "merge_group_trust.sh: an entry whose pull request is not HEAD_REF's pr-<N> leaves the group untrusted and names why (base#1587)" {
  # The entry with HEAD_SHA as its head commit belongs to PR 103, but the
  # group head ref names pr-999. The two disagree, so this run's group is
  # not proven to be that entry. The answer is false, and an `::error::`
  # line says why, since classify stays green (exit 0).
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false ycpss91255-lab/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-999-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  [[ "${stderr}" == *"::error::merge_group_trust: the entry for ${HEAD_SHA} is pull request 103, but ${HEAD_REF} names pr-999"* ]]
}

# why: A deleted head repository leaves isCrossRepository false as the
# only signal; a resolver that read that field alone would answer true for
# code whose author is no longer provable (base#1587).
@test "merge_group_trust.sh: an entry whose head repository is null leaves the group untrusted and names why (base#1587)" {
  # PullRequest.headRepository is null when the head repository was
  # deleted, so who wrote the code is not proven even though
  # isCrossRepository says false. Entry 2, ahead of the HEAD_SHA entry,
  # has it null. The answer is false, and an `::error::` line says why,
  # since classify stays green (exit 0).
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    '{"position":2,"headCommit":{"oid":"2222222222222222222222222222222222222222"},"pullRequest":{"number":102,"isCrossRepository":false,"headRepository":null}}' \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  [[ "${stderr}" == *"::error::merge_group_trust: pull request 102 in the group has no head repository"* ]]
}

# why: The load-bearing case: a group builds the code of every pull
# request ahead of its head, so a fork there runs on the self-hosted
# runner unless the resolver checks the whole group, not only the head
# entry or HEAD_REF's pull request (base#1587).
@test "merge_group_trust.sh: a cross-repository pull request ahead of the HEAD_SHA entry leaves the group untrusted (base#1587)" {
  # Entry 2 is in the group (ahead of entry 3) and comes from a fork, so
  # the group holds fork-authored code. The answer is false.
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 true someone/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
}

# why: The group head is the pull request the run is named after; a
# resolver that checked only the entries ahead of it would let a fork at
# the head through (base#1587).
@test "merge_group_trust.sh: a cross-repository pull request as the HEAD_SHA entry leaves the group untrusted (base#1587)" {
  # The group head itself, entry 3, comes from a fork. The answer is false.
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false ycpss91255-lab/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 true someone/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
}

# why: Pins the position filter from the other side: checking the whole
# queue would make one parked fork block every same-repository group ahead
# of it, and the queue would stall (base#1587).
@test "merge_group_trust.sh: a cross-repository pull request behind the HEAD_SHA entry does not block the group (base#1587)" {
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false ycpss91255-lab/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)" \
    "$(_entry 4 4444444444444444444444444444444444444444 104 true someone/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=true\nauthors_trusted=false'
}

# why: isCrossRepository alone is one field; the resolver also requires
# nameWithOwner to be REPO, and this is the only case where the two
# disagree, so dropping the second check is caught here (base#1587).
@test "merge_group_trust.sh: a head repository named for another repository leaves the group untrusted (base#1587)" {
  # Entry 2 says isCrossRepository false but its head repository is not
  # REPO, so the two fields disagree and same-repository is not proven.
  # The answer is false.
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 false someone/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
}

@test "merge_group_trust.sh: an entry marked cross-repository under this repository's own name leaves the group untrusted (base#1600)" {
  MOCK_REPLY="$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 false ycpss91255-lab/base)" \
    "$(_entry 2 2222222222222222222222222222222222222222 102 true ycpss91255-lab/base)" \
    "$(_entry 3 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
  export MOCK_REPLY
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
}

_assert_unreadable_reply() {
  export MOCK_REPLY="${1}"
  export HEAD_SHA="3333333333333333333333333333333333333333"
  export HEAD_REF="refs/heads/gh-readonly-queue/main/pr-103-a61b898dd898e4c4bf5c5cf00b3ef76076d0a1d3"

  run --separate-stderr bash "${TRUST}"
  assert_success
  assert_output $'same_repo=false\nauthors_trusted=false'
  assert_equal "${stderr}" \
    "::error::merge_group_trust: the merge queue reply could not be read"
}

@test "merge_group_trust.sh: a reply that is not JSON leaves the group untrusted, names why and exits 0 (base#1600)" {
  _assert_unreadable_reply 'not json'
}

@test "merge_group_trust.sh: an empty reply leaves the group untrusted, names why and exits 0 (base#1600)" {
  _assert_unreadable_reply ''
}

@test "merge_group_trust.sh: a JSON reply of another shape leaves the group untrusted, names why and exits 0 (base#1600)" {
  _assert_unreadable_reply '{"data":"unavailable"}'
  _assert_unreadable_reply '[]'
  _assert_unreadable_reply '{"data":{"repository":{"mergeQueue":{"entries":{"nodes":["x"]}}}}}'
}

@test "merge_group_trust.sh: an entry with no numeric position leaves the group untrusted, names why and exits 0 (base#1600)" {
  _assert_unreadable_reply "$(_queue \
    "$(_entry 1 1111111111111111111111111111111111111111 101 true someone/base)" \
    "$(_entry null 3333333333333333333333333333333333333333 103 false ycpss91255-lab/base)")"
}

_HEAD=3333333333333333333333333333333333333333
_SAME='{"nameWithOwner":"ycpss91255-lab/base"}'

_node() {
  printf '{"position":%s,"headCommit":%s,"pullRequest":%s}' "$1" "$2" "$3"
}

_pr() {
  printf '{"number":%s,"isCrossRepository":false,"headRepository":%s}' "$1" "$2"
}

@test "merge_group_trust.sh: a position that is not an integer leaves the group untrusted, names why and exits 0 (base#1600)" {
  local _position
  for _position in nan 3.5 '"3"'; do
    _assert_unreadable_reply "$(_queue \
      "$(_entry 1 1111111111111111111111111111111111111111 101 true someone/base)" \
      "$(_entry "${_position}" "${_HEAD}" 103 false ycpss91255-lab/base)")"
  done
}

@test "merge_group_trust.sh: a pull request number that is not an integer leaves the group untrusted, names why and exits 0 (base#1600)" {
  local _number
  for _number in '"103"' 103.5 null; do
    _assert_unreadable_reply "$(_queue \
      "$(_entry 1 "${_HEAD}" "${_number}" false ycpss91255-lab/base)")"
  done
}

@test "merge_group_trust.sh: an entry whose nested fields cannot be read leaves the group untrusted, names why and exits 0 (base#1600)" {
  _assert_unreadable_reply "$(_queue \
    "$(_node 1 '"x"' "$(_pr 102 "${_SAME}")")" \
    "$(_node 2 "{\"oid\":\"${_HEAD}\"}" "$(_pr 103 "${_SAME}")")")"
  _assert_unreadable_reply "$(_queue \
    "$(_node 1 '{"oid":"1"}' '"x"')" \
    "$(_node 2 "{\"oid\":\"${_HEAD}\"}" "$(_pr 103 "${_SAME}")")")"
  _assert_unreadable_reply "$(_queue \
    "$(_node 1 '{"oid":"1"}' "$(_pr 102 '"x"')")" \
    "$(_node 2 "{\"oid\":\"${_HEAD}\"}" "$(_pr 103 "${_SAME}")")")"
}

@test "merge_group_trust.sh: a reply that is null or holds two JSON documents leaves the group untrusted, names why and exits 0 (base#1600)" {
  local _one
  _one="$(_queue "$(_entry 1 "${_HEAD}" 103 false ycpss91255-lab/base)")"
  _assert_unreadable_reply 'null'
  _assert_unreadable_reply "${_one} ${_one}"
}
