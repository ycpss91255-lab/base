# Contributing to base

## Enable Git hooks

After cloning base, run these commands from the repository root. The first
sets `core.hooksPath` to `.githooks` for this clone only. The second exits
with status 0 when the hooks are active.

```bash
just githooks install
just githooks check
```

Git does not enable the tracked hooks automatically. Install them once per
clone. The `commit-msg` hook rejects messages containing AI attribution
markers. Before each push, `pre-push` rejects tags outside the `vX.Y.Z` and
`vX.Y.Z-rcN` formats and runs the `workflow-run-name` lint without Docker.
These hooks give early feedback. CI repeats the checks and determines
whether the change can merge.

## Run tests

From the base checkout (`script/test/justfile.test`):

```bash
just test               # every linter + Bats (no kcov), via docker compose
just test lint          # every linter the lint phase runs
just test lint --shellcheck   # narrow to one linter (--hadolint, --readme-sync, ...)
just test coverage      # the Bats suite under kcov; no lint phase
just test coverage-local      # the same kcov run, local in-job mode
just test go            # Go config-gen: build, lint, test, coverage floors, mutation
just test system        # opt-in System level (host docker)
just test acceptance    # Acceptance level: a real scaffolded consumer
just test smoke         # the shipped smoke specs
just release coverage-badge   # re-render doc/badge/coverage.svg from coverage/
```

The coverage badge is the kcov line rate of the Bash sources under the Bats
suite, measured once per release; Go packages are gated by per-package
floors (`just test go`). See
[ADR-00000008](../adr/00000008-coverage-sharded-pr-gate.md) for how the
figure is measured, [TEST.md](../test/TEST.md) for the test index
(per-category catalogs: [unit](../test/unit.md) /
[integration](../test/integration.md) / [system](../test/system.md) /
[acceptance](../test/acceptance.md) / [smoke](../test/smoke.md)), and
`script/test/justfile.test` for every recipe.

## Pull requests

- Use a Conventional Commits title, such as `fix(setup): preserve user mounts`.
- Keep each commit focused on one change. See [Commit and PR sizing](../agents/commit-and-pr-sizing.md).
- Follow [TDD](../agents/commit-and-pr-sizing.md#red-then-green). Write a failing test first, make it pass, then refactor.
