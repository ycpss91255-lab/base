# Smoke Tests

Shared smoke specs that ship under `dist/test/bats/smoke/`.

> **Not** part of the `just test` self-test suite — these are
> Dockerfile `-test`-stage build-time assertions, not self-tests. See
> [TEST.md](TEST.md) for the index across all test types.

Shared specs that ship with `dist/test/bats/smoke/` (tool-first: the
`bats` layer mirrors base's own `test/bats/`) and run at Dockerfile
`-test`-stage build time (i.e. during `just docker build test`) inside
both this repo and every downstream repo that consumes the template.
They assert the integrity of the generated `compose.yaml` + the wrapper
scripts' `-h` / `--help` paths, plus the universal "does it even come
up" baseline (entrypoint installed, bash on PATH). **Not** part of the
`just test` self-test suite (see [TEST.md](TEST.md)) (those run via
`just test` and never enter the build graph).

The tree is split per Dockerfile `-test` stage so each stage runs only
the specs that apply to it:

```
dist/test/bats/smoke/
  shared/        # runs on EVERY -test stage (entrypoint + bash baseline)
  devel-test/    # devel-test stage only (wrappers + compose.yaml)
  runtime-test/  # runtime-test stage only (reserved; opt-in runtime split)
```

How they reach downstream repos: each `Dockerfile` `-test` stage does an
explicit selective COPY of only `shared/` + its own `<stage>/`, from
both the template (`.base/dist/test/bats/smoke/`) and the repo
(`test/bats/smoke/`), then runs bats over the flattened `/smoke_test/`:

```dockerfile
COPY .base/dist/test/bats/smoke/shared/     /smoke_test/
COPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/
COPY test/bats/smoke/shared/                /smoke_test/
COPY test/bats/smoke/devel-test/            /smoke_test/
RUN bats /smoke_test/
```

No whole-tree COPY, so the ephemeral `-test` image stays small; adding a
stage is a folder plus an analogous COPY block. The shared baseline and
any per-repo `test/bats/smoke/` overlay execute together.

## Running them: `just test smoke`

```bash
just test smoke              # run every shipped smoke spec
just test smoke --no-cache   # ignore the layer cache and re-run them
```

base is the template SOURCE, so it has no `Dockerfile` and no `-test`
stage of its own -- which used to leave the specs it *ships* with nowhere
to run at all. Verifying one meant hand-reproducing the stage with raw
`docker build` / `docker run`, twice (once as root, once as the real
stage's non-root user), which interrupts for a permission decision on
every invocation and leaves nothing the next person can reuse.

`just test smoke` builds `dockerfile/Dockerfile.smoke` through the
`docker` namespace (ADR-00000011 sec.5), the same way `just test system`
builds the tooling image. **Building it IS the test**: the file ends in
`RUN bats /smoke_test/`, exactly as the `-test` stage does, so a failing
spec fails a build rather than being reported by something that could
stop reporting.

### What it mirrors, and what it trades away

Mirrored, because it is what makes the run meaningful:

- the `/lint` COPY set -- the wrappers plus the `lib/` chain they source,
  copied **root-owned** and not `--chown`'d, as the stage does;
- the flattened `/smoke_test/`, built from `smoke/shared/` +
  `smoke/devel-test/`;
- `/entrypoint.sh`, which the shared baseline asserts;
- `BATS_LIB_PATH`, without which every spec errors in `setup`;
- a **non-root** `USER` before the bats run. A harness that ran these as
  root against the source tree would be green in exactly the cases the
  real stage is red.

`test/bats/unit/smoke_harness_spec.bats` walks the shipped stage's COPY
lines and fails when the harness stops reproducing one, so the mirror
cannot quietly fall a stage behind.

Traded away, deliberately: **the base image**. A real `devel-test` stage
is `FROM devel` -- the consumer's Ubuntu image with its apt packages --
and building that means scaffolding a whole consumer repo and a
multi-minute apt build, which is base's `acceptance` CI job's work, not a
local one-command loop's. The harness is `FROM ${TEST_TOOLS_IMAGE}`
instead (the Alpine tooling image, which already carries bats +
bats-support + bats-assert), so anything OS- or package-specific is out of
its reach. That is also why the per-repo `test/bats/smoke/` overlay is not
copied in: base ships these specs, it does not consume them. The stage's
lint half (ShellCheck over the wrappers, Hadolint over the Dockerfile) is
not duplicated either -- `just test lint` already runs both.

### Scope, cache, and why it is not in the default gate

**Scope is `devel-test`**, which is every shipped smoke spec today. There
is no stage argument: `runtime-test` ships none, and its real base is the
MINIMAL runtime image, so running the shared baseline against this
devel-shaped harness and labelling the result `runtime-test` would be a
false green. A unit test fails the day `smoke/runtime-test/` gains a spec,
which is when that decision is due.

**A `CACHED` run is a true statement, not a skipped one -- and it now says
so.** The specs, the wrappers and the lib chain are all COPYed in the
layers directly above `RUN bats`, so touching any of them invalidates it;
a cache hit means these exact inputs already passed. What used to be left
to the reader is that a cache hit and a real run printed the same thing,
so `just test smoke` could be read as evidence of a run that never
happened. The build wrapper now reports which check steps executed and
which were CACHED, and an all-cached run warns that this invocation
verified nothing. Use `--no-cache` when you want to watch it happen
anyway.

**Not part of the default `just test`.** That gate is the fast self-test
-- no daemon, no image build -- and these are a different level: a
Dockerfile stage's build-time assertions, which is also why they are
excluded from the self-test suite in [TEST.md](TEST.md). Their CI
coverage stays the `acceptance` job, which builds a real scaffolded
consumer's `-test` stage on both arches. The harness itself is covered by
`test/bats/unit/smoke_harness_spec.bats` (in the default gate) and
`test/bats/system/smoke_harness_spec.bats` (under `just test system`).

Nothing in this tree skips, and nothing here asserts against the
generated `compose.yaml`. `compose.yaml` is a derived artifact listed in
`.dockerignore`, so it is not in any repo's build context and
`/lint/compose.yaml` cannot exist in any `-test` stage -- assertions
gated on its presence skipped in every build of every repo while reading
as coverage. What the emitter puts in the GUI block (and the structural
no-duplicate-service-key property) is asserted instead in
[unit.md](unit.md)'s `compose_emit/gen_spec.bats`, where
`generate_compose_yaml` can be driven with the GUI resolved both on and
off.

## The shared test helper

### dist/test/bats/smoke/shared/test_helper.bash

Not a spec — runtime helpers loaded by every smoke spec via
`load "${BATS_TEST_DIRNAME}/test_helper"`: the `assert_cmd_installed` /
`assert_cmd_runs` / `assert_file_exists` / `assert_dir_exists` /
`assert_file_owned_by` / `assert_pip_pkg` assertions, plus the
`run_wrapper_xhost` wrapper driver. Everything in this file is exercised
via `test/bats/unit/smoke_helper_spec.bats` (which IS in the `just test`
self-test suite) — including `run_wrapper_xhost` against the wrapper at its
source path, so the `xhost` branch is covered by base's own gate and not
only by a downstream image build.
