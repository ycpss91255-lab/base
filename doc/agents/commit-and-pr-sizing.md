# Commit and PR rules

How a change is developed, committed, recorded and reviewed in this repo, how
big a pull request and a commit may be, and how to split work that is bigger.
These rules apply to people and to agents alike. This file is their only
source; other documents link here. Enforcement is a separate concern, tracked
in `ycpss91255-lab/base#1629`.

## One issue = one PR = one behaviour

An issue and a PR each address exactly one bug, one focused feature, or one
cohesive refactor.
Issues found on the same day, or in the same CI run, are still separate issues
and separate PRs unless they are one behaviour.

## Stacked slices

Work that does not fit in one small PR is split into slices that can each be
reviewed and tested on their own, for example:

1. the library or helper layer;
2. fixtures and golden-file updates;
3. the CLI or workflow integration that uses them.

Each slice is its own PR. A later slice may be stacked on an earlier one, but
every slice must pass CI by itself. Inside a slice, one red/green pair covers
one behaviour.

## Red, then green

Every change that alters behaviour is developed test first:

1. **Red commit**: the test and the test catalogue generated from it
   (`doc/test/*.md`), nothing else. The test fails, and it fails for the
   reason the issue describes, not because of a typo or a missing file.
2. **Green commit**: the fix. The same test passes.
3. **Docs commit**: the changelog entry and other documents.

The test must catch the original mistake if it comes back. Do not delete or
weaken an existing test to make a change pass.

Some work has no natural red. Do not invent a red commit:

- **A missing test for behaviour that is already correct**: break the
  implementation temporarily, show that the test fails, restore it, and write
  what was broken and the output in the PR.
- **A document that a test checks**: do the same with the document.
- **A document that no test checks**: write in the PR that there is no test,
  and how each statement was checked, such as the file, the command or the
  issue it was compared with.

## Break every new condition before review

A test that catches the bug in the issue often misses the other limits the
same PR adds: the code is right, but breaking it leaves the tests green.
Before asking for review:

1. List every acceptance criterion, and every condition the PR adds or
   changes: an `if`, a match, a boundary value, a rejected input, how an error
   or an exit code is passed on, the `if:` and `needs:` of a workflow job.
2. Break them one at a time, run the spec that covers each, and check that it
   fails. Restore the file and confirm with `git diff` that nothing is left.
3. If the tests still pass, add the missing test. If you decide not to, write
   the reason in the table.

Easy to miss:

- `|| true` or `continue-on-error` hiding a failure;
- spaces before or after a value, and an empty list;
- boundary values tested at only one length or count: use at least two, such
  as `01` and `001`;
- an entry added to one list but not to the table it must match;
- a result that depends on map or file order: the test must fail every time,
  not only in some runs.

Put the table in the PR body. A PR that changes only documents or the
changelog does not need one. This example is for
`script/ci/single_issue_pr.sh`, run with
`just test bats-path test/bats/unit/single_issue_pr_spec.bats`:

| Condition | How it was broken | Test that failed |
|---|---|---|
| More than one issue is rejected | `> 1` changed to `> 2` | `two closing references fail and the message names both`, and 10 more |
| The check exits 1 | `return 1` changed to `return 0` | the same test, and 9 more |
| A keyword inside a code fence does not count | the fence filter prints every line | `a closing keyword inside a fenced code block is ignored` |
| An exemption needs a reason | `-n` changed to `-z` | `an exemption marker with a reason passes and prints the reason`, and 10 more |
| Spaces after the reason are dropped | the trailing-space match removed | none; not added, because only the spacing of one log line changes |

## Check what a document says against the code

A document copied from an issue or an older document repeats its mistakes.
When a PR changes a document, a help text, or the reason given in its own
body, the body lists each statement and how it was checked:

- **Names** of functions, files, flags and configuration keys: search for
  them. If the issue has the wrong name, correct the issue too.
- **Behaviour**, such as "fails with an error", "makes a backup" or the order
  of steps: run it once. Reading the code is not enough: a path that looks
  like an error may only print a warning.
- **A decision** taken from an ADR or an issue: open it and check that it says
  so, then link the section or the comment.

Write down what was only read and not run. An example, from #2737:

| Statement | How it was checked |
|---|---|
| The legacy fallback is in `_resolve_deploy_context` | Searched `lib/deploy.sh`; the name in the issue did not exist |
| After removal, `[stage:<name>] deploy.runtime` only prints a warning | Removed the alias and ran `apply`: exit 0, one warning, no `runtime: nvidia` in `compose.yaml` |
| The INI converters keep renaming the key | #1327 added the rename for this reason |

## Atomic commits

A commit is the minimum logical unit: one cohesive change that builds and
tests green. The red commit is the one exception, and only for the failure it
is there to show. The last commit of a PR passes everything. Keep commit
messages scoped to that one change.

## No comments in code

New code has no comments, and neither do new tests: no `# why:` either. The
reason goes in the commit message, where `git blame` finds it. These stay,
because something breaks or a user is left without help if they go:

- tool directives: the shebang, `shellcheck disable`, `hadolint ignore`,
  `nolint`, `//go:`, the `allow` markers of the lints;
- comments a program or a spec reads: the recipe descriptions `just --list`
  prints, the file header a script prints for `--help`, markers such as
  `# lifecycle:`;
- explanations in configuration files a user edits, such as `setup.toml`;
- short notes in the template `dist/dockerfile/Dockerfile` and `entrypoint.sh`
  that say what a downstream repo fills in.

When a change makes an existing comment wrong, delete the comment or correct
it. The other existing comments, `# why:` included, are being removed in
separate pull requests that change nothing else (#2182). This rule dates from
2026-12-08 (#2623) and 2026-12-10 (#2182). It replaces point 4 of the
2026-11-26 revision in ADR-00000013.

## Record decisions and evidence

In the issue: each decision, what it is based on (the numbers of the earlier
issues, ADRs or PRs), and its effect. Follow an earlier decision when there is
one. Before deciding something that affects downstream repos, check how the
repos in the organisation use it, and write down which ones were checked and
how many are affected.

In the PR body:

- **Red evidence**: the command, the commit and the actual output.
- **Green evidence**: the same, on the last commit.
- **Downstream test**, when the change reaches downstream repos: the scenario
  (which configuration, which commands), the actual result, and what it does
  not cover.
- **Not verified**: whatever was not run or not checked.

Issues, commits and PRs carry no local paths, host names, IP addresses,
personal data or AI attribution.

## Review and merge

Someone who took no part in the implementation, a person or an agent, reviews
every PR. The reviewer checks each acceptance criterion, repeats the red and
the green run, and breaks the fix to see that the tests notice.

A PR merges only after both of these, and neither replaces the other:

- every check CI requires has passed on the exact commit to be merged. That is
  the lints, actionlint, the Go gates and the rest, not only the tests;
- the independent review has passed.

CI is the normal way to meet the first one, and contributors cannot skip it.
When CI cannot give a result, a maintainer may merge on a complete run done
elsewhere instead, if it ran all of those checks on that same commit and its
result is recorded in the PR. The required checks on GitHub are unchanged.

## Merge commit

Squash merging is forbidden. Every PR lands with a merge commit, so each
commit on the branch keeps its sha for bisect and blame, and
`git log --first-parent` gives the PR-level history of `main`.

Because every branch commit reaches `main`, keep each PR to one behaviour and
avoid noise commits: merge `main` only when needed, and add no fixup or
review-round commits that carry no change. A PR that needs several distinct
behaviours is a sign it should be split into slices.

## When to split

Split before opening the PR if any of these hold:

- the PR body describes a second concern;
- the changed files include unrelated areas.

An "and" in the title is a hint to check for a second concern, not a rule:
many accurate titles contain one.

## Landing

Squash merging and rebase merging are both off in this repository
(`allow_squash_merge=false`, `allow_rebase_merge=false`, read from the GitHub
API on 2026-12-11) and PRs land with merge commits; the merge queue sets the
method. Every commit on the branch therefore reaches main, so do not
add empty "refactor none" or "review approved" commits.
