# System Tests (opt-in)

System specs under `test/bats/system/`.

> **Not** part of the `just test` self-test suite -- these require
> host docker access and are opt-in. See [TEST.md](TEST.md) for the index
> across all test levels.

ISTQB taxonomy (ADR-00000018): the **System** level exercises the whole
built image end-to-end; these specs are the **Regression** type -- they
guard the previously-fixed runtime smoke-gate defects (#249 / #243).
They replace the retired `behavioural` category.

System is base's OWN image / build-gate perspective (technical specs),
distinct from the **Acceptance** level ([acceptance.md](acceptance.md)),
which verifies what the downstream consumer receives (the scaffolded
framework + its `just` UX, UAT/OAT) via the host-driven `acceptance` CI
job. Two adjacent top levels, two vehicles: System = these bats specs on
the `ci-system` compose service; Acceptance = the `acceptance` job.

The System level has a second, CI-only vehicle for the **build-gate
mechanism itself**: the `worker-selftest` job in `self-test.yaml` (#802).
Base only checked its shared reusable worker `build-worker.yaml`
*statically* (actionlint + the structural `build_worker_yaml_spec.bats`
grep); it was never actually *run* in base's own CI, so a semantic break
(an input that became required with no caller passing it, a broken cache
change, a matrix condition that produces no jobs, a removed build step)
surfaced only when a downstream ran the worker in production. The
`worker-selftest` job closes that gap by invoking the worker end-to-end via
a local reusable-workflow call (`uses: ./.github/workflows/build-worker.yaml`)
against a minimal fixture (`test/fixtures/build-worker/Dockerfile` -- a
trivial alpine no-op that builds in seconds; the point is to exercise the
orchestration, not build a real image). Deliberately breaking the worker
turns it red. It is gated on `system_relevant` and joins the `ci-rollup`
aggregator + the `release` gate, so it is required before a tag. The
worker's own extractable logic is pushed further down the pyramid to Unit
level (`build_worker_compute_matrix_spec.bats` / `build_worker_cache_scope_spec.bats`)
and the caller-contract preflight to Acceptance (#800), so this job only
proves the residual orchestration wires together and really builds. This
vehicle is CI-only (a reusable-workflow call runs only on GitHub); its
wiring is locked by `self_test_yaml_spec.bats` and its real execution is the
CI job.

Specs that drive `docker buildx build --target runtime-test` against
synthesized fixtures so the runtime smoke gate in `Dockerfile.example`
is genuinely exercised end-to-end -- not just static-grep asserted
in `template_spec.bats`. Issue #249.

Excluded from the `just test` self-test suite (see [TEST.md](TEST.md)) because they require host
docker access (mounted via the `ci-system` compose service)
which the default `ci` service does NOT provide. Run with `just
test system` locally, or via the dedicated
`System Regression Test` job in `self-test.yaml` on CI. Each test
invokes one `docker buildx build` (~5-15s amd64, ~30-60s arm64
QEMU); the dedicated `template-system` buildx builder
(created/pruned per test.sh run) isolates the cache from the host's
default context.

### A missing prerequisite: a skip locally, a failure on CI

A spec skips when something it needs is absent: the docker socket or CLI,
the compose plugin, `xz`, the tooling image, a host architecture the pin
specs know. bats counts a skip as a pass, and locally that is the whole
effect. (`_system_setup` refuses a missing socket or CLI before bats
starts, so those two skip only when a spec is run directly.)

On a CI runner a skip fails the run. `ci-system` forwards the runner's
`GITHUB_ACTIONS`, and with it set to `true` `_run_system`
(`script/test/drivers/bats.sh`) reads bats' junit report and exits with
`ci_system_skip`, naming every test that skipped -- or saying that the
report held no test. The `System Regression Test` job exists to supply the
prerequisites, so every test of this level runs there.

`ci-system` also forwards `TEST_TOOLS_IMAGE`, the tag it runs. The
`smoke_harness_spec.bats` cases build FROM that image, and CI's tag is
run-keyed, so it cannot be derived inside the container.

### Pointing the system suite at another daemon: `SYSTEM_DOCKER_SOCK`

`_system_setup` (`script/test/drivers/bats.sh`) refuses to start unless a
docker socket is there and the docker CLI can reach it. Which socket that
is comes from `SYSTEM_DOCKER_SOCK`, defaulting to `/var/run/docker.sock`
-- the supported way to run this level against an alternate daemon
(a rootless socket under `$XDG_RUNTIME_DIR`, a remote one forwarded to a
local path):

```bash
SYSTEM_DOCKER_SOCK="${XDG_RUNTIME_DIR}/docker.sock" just test system
```

It is also what keeps the two prerequisite-guard specs in `ci_spec.bats`
parallel-safe: one asserts the guard fires when the socket is absent while
the other creates a socket to get past it, and on the single global
`/var/run/docker.sock` those two raced under `bats --jobs`. Each points
the variable at its own `BATS_TEST_TMPDIR` path instead. Production
behaviour with the variable unset is unchanged.
