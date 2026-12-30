#!/usr/bin/env bats
#
# Unit tests for script/ci/single_issue_pr.sh -- the check that fails a
# pull request whose merge would close more than one issue, base#1629.
#
# The script is pure bash. Inputs arrive in the environment:
# PR_CLOSING_REFS (GitHub's closingIssuesReferences, one `owner/repo#N`
# per line), PR_COMMITS, PR_BODY, REPO. The verdict is the exit code and
# stderr.
#
# why: Nothing read what a PR will close, so "Closes #1 Closes #2"
# passed every check. These specs pin the verdict at the script's
# public interface, base#1629.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  CHECK="/source/script/ci/single_issue_pr.sh"

  export REPO="ycpss91255-lab/base"
  unset PR_CLOSING_REFS PR_COMMITS PR_BODY
}

# why: The whole point of the check. A script that always exited 0 would
# leave the bundled-PR habit unenforced; the message must name both
# issues so the author knows what to split (base#1629).
@test "single_issue_pr.sh: two closing references fail and the message names both (base#1629)" {
  export PR_CLOSING_REFS=$'ycpss91255-lab/base#1\nycpss91255-lab/base#2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"base#1"* ]]
  [[ "${stderr}" == *"base#2"* ]]
}

# why: The repo squashes with COMMIT_MESSAGES, so a closing keyword in a
# branch commit closes the issue even when GitHub's reference list for
# the PR is empty. A script that ignored PR_COMMITS would pass a bundled
# squash body (base#1629).
@test "single_issue_pr.sh: two closing keywords in commit messages fail with empty closing refs (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: first\n\nCloses #1\n\nfix: second\n\nFixes #2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: The same issue reached two ways (GitHub's qualified reference and
# a bare `#1` in a commit message) is one issue. A script that counted
# distinct strings would fail a PR that closes exactly one issue
# (base#1629).
@test "single_issue_pr.sh: the same issue as a qualified ref and a bare commit ref passes (base#1629)" {
  export PR_CLOSING_REFS="ycpss91255-lab/base#1"
  export PR_COMMITS=$'fix: only\n\nCloses #1'

  run --separate-stderr bash "${CHECK}"
  assert_success
}

# why: A closing keyword inside a fenced code block is quoted text, not
# a directive, and GitHub does not act on it. A script that grepped raw
# text would fail a PR that closes exactly one issue because a commit
# message quotes an example (base#1629).
@test "single_issue_pr.sh: a closing keyword inside a fenced code block is ignored (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: only\n\nCloses #1\n\n```\nCloses #2\n```'

  run --separate-stderr bash "${CHECK}"
  assert_success
}

# why: Inline code is quoted text too. A script that only stripped fenced
# blocks would fail a PR that closes exactly one issue because a commit
# message mentions `Closes #2` in backticks (base#1629).
@test "single_issue_pr.sh: a closing keyword inside inline code is ignored (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: only\n\nCloses #1\n\nDo not write `Closes #2` here.'

  run --separate-stderr bash "${CHECK}"
  assert_success
}

# why: An HTML comment is not rendered and GitHub does not act on a
# closing keyword inside it (PR templates ship such comments). A script
# that only stripped code would fail a PR that closes exactly one issue
# because a commit message carries a commented-out example (base#1629).
@test "single_issue_pr.sh: a closing keyword inside an HTML comment is ignored (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: only\n\nCloses #1\n\n<!-- Closes #2 -->'

  run --separate-stderr bash "${CHECK}"
  assert_success
}

# why: GitHub accepts a colon after the closing keyword ("Closes: #2").
# A script that only matched keyword-space-number would pass a PR that
# closes two issues written in that form (base#1629).
@test "single_issue_pr.sh: closing keywords written with a colon count (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: first\n\nCloses: #1\n\nfix: second\n\nFixes: #2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: GitHub's closing keyword applies to every reference in a
# comma-separated list ("Closes #1, #2" closes both). A script that only
# read the number right after the keyword would pass a PR that closes two
# issues written as one list (base#1629).
@test "single_issue_pr.sh: a comma-separated list after one keyword counts every issue (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'fix: both\n\nCloses #1, #2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: The check needs an explicit, visible escape hatch for a PR that
# legitimately closes several issues. A script with no exemption would
# force authors to defeat the check some other way; the reason must be
# echoed so the bypass is visible in the job log (base#1629).
@test "single_issue_pr.sh: an exemption marker with a reason passes and prints the reason (base#1629)" {
  export PR_CLOSING_REFS=$'ycpss91255-lab/base#1\nycpss91255-lab/base#2'
  export PR_BODY=$'Closes #1\nCloses #2\n\nSingle-issue-exempt: one mechanical rename spans both issues'

  run --separate-stderr bash "${CHECK}"
  assert_success
  [[ "${output}${stderr}" == *"one mechanical rename spans both issues"* ]]
}

# why: Outside CI (a local run, or a hook) there is no GraphQL answer.
# With PR_CLOSING_REFS unset the script must fall back to the closing
# keywords in PR_BODY; a script that read only PR_CLOSING_REFS would pass
# a body that closes two issues (base#1629).
@test "single_issue_pr.sh: with PR_CLOSING_REFS unset the PR body is parsed instead (base#1629)" {
  unset PR_CLOSING_REFS
  unset PR_COMMITS
  export PR_BODY=$'Closes #1\nCloses #2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: Issue numbers are per repository. a/b#1 and c/d#1 are two
# different issues, so a script that compared only the number after `#`
# would call this PR single-issue and pass it (base#1629).
@test "single_issue_pr.sh: the same number in two repositories counts as two issues (base#1629)" {
  export PR_CLOSING_REFS=$'octo/alpha#1\nocto/beta#1'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"octo/alpha#1"* ]]
  [[ "${stderr}" == *"octo/beta#1"* ]]
}

# why: Authors write closing keywords in markdown bold. A parser that
# requires the keyword to be followed directly by whitespace misses
# `**Closes** #1`, so a PR closing two issues that way would pass (base#1629).
@test "single_issue_pr.sh: bold closing keywords in commit messages count (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'**Closes** #1\n\n**Fixes** #2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: A closing keyword can point at an issue in another repository
# (`Closes owner/repo#N`). A parser that only accepts `#N` right after
# the keyword drops these, so a PR closing two cross-repository issues
# through its commit messages would pass (base#1629).
@test "single_issue_pr.sh: owner/repo qualified closing refs in commit messages count (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'Closes octo/alpha#1\n\nCloses octo/beta#2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"octo/alpha#1"* ]]
  [[ "${stderr}" == *"octo/beta#2"* ]]
}

# why: Commit messages get wrapped, so the keyword can end a line and the
# reference start the next. A parser that matches line by line misses
# `CLOSES` followed by `#1` on the next line, so a PR closing two issues
# that way would pass (design item 7, base#1629).
@test "single_issue_pr.sh: an upper-case keyword and its reference on the next line count (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'CLOSES\n#1\n\nCLOSES\n#2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#2"* ]]
}

# why: GitHub accepts a full issue URL after a closing keyword, and a
# squash body that carries one closes that issue. A parser that read only
# `#N` forms would pass a PR closing two issues by URL (base#1629).
@test "single_issue_pr.sh: closing keywords followed by issue URLs count (base#1629)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'Closes https://github.com/octo/alpha/issues/1\n\nFixes https://github.com/octo/beta/issues/2'

  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"alpha#1"* ]]
  [[ "${stderr}" == *"beta#2"* ]]
}

@test "single_issue_pr.sh: all nine closing keywords count GH- and gh- refs as #N (#2949)" {
  export PR_CLOSING_REFS=""
  local kw ref
  for kw in close closes closed fix fixes fixed resolve resolves resolved; do
    for ref in GH-7 gh-7; do
      export PR_COMMITS=$'Closes #1\n\n'"${kw} ${ref}"
      run --separate-stderr bash "${CHECK}"
      assert_failure 1
      [[ "${stderr}" == *"2 issues:"* ]]
      [[ "${stderr}" == *"#1"* ]]
      [[ "${stderr}" == *"#7"* ]]
      [[ "${stderr}" != *"${ref}"* ]]
    done
  done
}

@test "single_issue_pr.sh: colon, bold, line-break, closing refs, and PR_BODY fallback count GH- refs as #N (#2949)" {
  export PR_CLOSING_REFS=""
  local clause
  for clause in 'Closes: GH-7' 'fixes: gh-7' '**Closes** GH-7' '**Fixes:** gh-7' $'CLOSES\nGH-7' 'Closes Gh-7'; do
    export PR_COMMITS=$'Closes #1\n\n'"${clause}"
    run --separate-stderr bash "${CHECK}"
    assert_failure 1
    [[ "${stderr}" == *"2 issues:"* ]]
    [[ "${stderr}" == *"#1"* ]]
    [[ "${stderr}" == *"#7"* ]]
    [[ "${stderr}" != *"GH-7"* && "${stderr}" != *"gh-7"* && "${stderr}" != *"Gh-7"* ]]
  done
  export PR_CLOSING_REFS="ycpss91255-lab/base#1"
  export PR_COMMITS='Closes GH-7'
  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"2 issues:"* ]]
  [[ "${stderr}" == *"ycpss91255-lab/base#1"* ]]
  [[ "${stderr}" == *"#7"* ]]
  [[ "${stderr}" != *"GH-7"* ]]
  unset PR_CLOSING_REFS PR_COMMITS
  export PR_BODY=$'Closes #1\n\nCloses GH-7'
  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"2 issues:"* ]]
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"#7"* ]]
  [[ "${stderr}" != *"GH-7"* ]]
}

@test "single_issue_pr.sh: comma-separated lists count GH- refs alone and mixed with #N or qualified refs (#2949)" {
  export PR_CLOSING_REFS=""
  local line
  for line in 'Closes #1, GH-7' 'Closes GH-1, #7' 'Closes GH-1, gh-7' 'Closes: #1, gh-7'; do
    export PR_COMMITS="${line}"
    run --separate-stderr bash "${CHECK}"
    assert_failure 1
    [[ "${stderr}" == *"2 issues:"* ]]
    [[ "${stderr}" == *"#1"* ]]
    [[ "${stderr}" == *"#7"* ]]
    [[ "${stderr}" != *"GH-"* && "${stderr}" != *"gh-"* ]]
  done
  export PR_COMMITS='Closes octo/alpha#1, gh-7'
  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"2 issues:"* ]]
  [[ "${stderr}" == *"octo/alpha#1"* ]]
  [[ "${stderr}" == *"#7"* ]]
  [[ "${stderr}" != *"gh-7"* ]]
  export PR_COMMITS='Closes GH-1, octo/alpha#7'
  run --separate-stderr bash "${CHECK}"
  assert_failure 1
  [[ "${stderr}" == *"2 issues:"* ]]
  [[ "${stderr}" == *"#1"* ]]
  [[ "${stderr}" == *"octo/alpha#7"* ]]
  [[ "${stderr}" != *"GH-1"* ]]
}

@test "single_issue_pr.sh: GH-7 deduplicates with #7, owner/repo#7, and gh-7 (#2949)" {
  export PR_CLOSING_REFS=""
  export PR_COMMITS=$'Closes #7\n\nCloses GH-7'
  run --separate-stderr bash "${CHECK}"
  assert_success
  export PR_COMMITS=$'Closes ycpss91255-lab/base#7\n\nCloses GH-7'
  run --separate-stderr bash "${CHECK}"
  assert_success
  export PR_CLOSING_REFS="ycpss91255-lab/base#7"
  local ref
  for ref in GH-7 gh-7; do
    export PR_COMMITS="Closes ${ref}"
    run --separate-stderr bash "${CHECK}"
    assert_success
  done
  export PR_CLOSING_REFS=""
  local msg
  for msg in $'Closes #1\n\nCloses GH-7\n\nCloses gh-7' 'Closes #1, GH-7, #7, gh-7'; do
    export PR_COMMITS="${msg}"
    run --separate-stderr bash "${CHECK}"
    assert_failure 1
    [[ "${stderr}" == *"2 issues:"* ]]
    [[ "${stderr}" == *"#1"* ]]
    [[ "${stderr}" == *"#7"* ]]
    [[ "${stderr}" != *"GH-"* && "${stderr}" != *"gh-"* ]]
  done
}

@test "single_issue_pr.sh: non-matching GH- text and quoted GH- directives do not count (#2949)" {
  export PR_CLOSING_REFS=""
  local line
  for line in \
    'Closes XGH-7' 'Closes GH-abc' 'Closes GH-7abc' 'Closes GH-7_1' \
    'Closes octo/repo-GH-7' 'Closes foo-GH-7' 'Closes octo/repoGH-7' \
    'See GH-7' 'Refs gh-7' 'GH-7'; do
    export PR_COMMITS=$'Closes #1\n\n'"${line}"
    run --separate-stderr bash "${CHECK}"
    assert_success
  done
  for line in \
    'Closes #1, XGH-7' 'Closes #1, GH-abc' 'Closes #1, GH-7abc' \
    'Closes #1, GH-7_1' 'Closes #1, octo/repo-GH-7' 'Closes #1, see GH-7'; do
    export PR_COMMITS="${line}"
    run --separate-stderr bash "${CHECK}"
    assert_success
  done
  for line in \
    $'```\nCloses GH-7\n```' \
    $'Do not write `Closes GH-7` here.' \
    '<!-- Closes GH-7 -->'; do
    export PR_COMMITS=$'Closes #1\n\n'"${line}"
    run --separate-stderr bash "${CHECK}"
    assert_success
  done
}

@test "single_issue_pr.sh: multi-digit GH- refs count in full and before punctuation (#2949)" {
  export PR_CLOSING_REFS=""
  local clause
  for clause in \
    'Closes GH-42' 'Fixes GH-42.' '(closes gh-42)' 'Resolves GH-42; done' \
    'Closes GH-42, then more' 'Closes GH-5,gh-42' 'Closes #5, GH-42.'; do
    export PR_COMMITS=$'Closes #5\n\n'"${clause}"
    run --separate-stderr bash "${CHECK}"
    assert_failure 1
    [[ "${stderr}" == *"2 issues:"* ]]
    [[ "${stderr}" =~ \#5([[:space:]]|$) ]]
    [[ "${stderr}" =~ \#42([[:space:]]|$) ]]
    [[ "${stderr}" != *"GH-"* && "${stderr}" != *"gh-"* ]]
  done
}

@test "single_issue_pr.sh: a multi-digit GH- number joined to text does not count its leading digits (#2949)" {
  export PR_CLOSING_REFS=""
  local line
  for line in \
    $'Closes #5\n\nCloses GH-42abc' $'Closes #5\n\nCloses gh-42_1' \
    'Closes #5, GH-42abc' 'Closes #5, gh-42_1'; do
    export PR_COMMITS="${line}"
    run --separate-stderr bash "${CHECK}"
    assert_success
  done
}
