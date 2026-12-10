# Deprecations

Items kept for backward compatibility behind a permanent alias / shim,
scheduled for removal at the next major version (**v1.0.0**). This is the
W3 strategy: rather than a short N-release deprecation window (which a
downstream that upgrades infrequently would skip straight past, breaking
on the removal), the legacy form is kept working indefinitely and a
deprecation warning nudges migration. **Grep this file before cutting
v1.0.0** and remove every entry's legacy path.

| Deprecated | Replacement | Since | Remove at | Ref |
|---|---|---|---|---|
| `[deploy] runtime` | `[deploy] gpu_runtime` | v0.41.0 | v1.0.0 | #481 |

## `[deploy] runtime` -> `[deploy] gpu_runtime`

- **Deprecated:** v0.41.0 (#481)
- **Why:** `runtime` was an overloaded word in `setup.conf` (file preamble
  "runtime configuration", `[environment]` "runtime env vars", and this
  GPU-runtime key). Renaming to `gpu_runtime` puts it in the GPU family
  (`gpu_mode` / `gpu_count` / `gpu_capabilities` / `gpu_runtime`) and
  removes the collision.
- **Alias behaviour:** `setup.sh` reads `gpu_runtime` first; if absent but
  `[deploy] runtime` is present, it consumes the legacy value and emits a
  `_log_warn` deprecation. The `.env` variable name stays `RUNTIME`
  (downstream back-compat). `gpu_runtime` wins when both are present.
- **Precedence across layers:** "absent" is decided per LAYER, never on
  the merged result. `setup.toml` is a three-file chain (template / repo /
  `setup.local.toml`) whose tables merge key by key, and the template
  always ships `gpu_runtime = "auto"`, so the merged view always carries
  the canonical key. Decided there, the "canonical absent" branch could
  never fire and a repo writing `runtime = "runc"` resolved silently to
  `auto`. The rule the merge applies instead: **a layer that supplies ONLY
  the legacy spelling un-inherits the canonical value from the layers
  below**, so the highest layer that spells the setting out is the layer
  that decides it. A canonical key the layer supplies itself is kept,
  whether or not the same layer also supplies the legacy one -- that is
  where "`gpu_runtime` wins when both are present" applies. The
  deprecation warning is unchanged: it fires on the legacy key's presence
  in ANY layer, because a chain that still carries it has a half-finished
  migration. The pairs are declared in `dockerfile/toml_bridge.py`'s
  `_LEGACY_ALIASES`.
- **Action at removal (v1.0.0):** drop the legacy-key fallback branch in
  `setup.sh`'s deploy resolution, drop `deploy.runtime` from
  `_validate_stage_override_key`, drop the per-stage `deploy.runtime`
  fallback resolve, drop the `_setup_msg_deploy runtime_deprecated`
  message, and drop the pair from `dockerfile/toml_bridge.py`'s
  `_LEGACY_ALIASES`. Downstream `setup.conf` still carrying `runtime` will
  then error -- the v1.0.0 downstream-upgrade workflow must rewrite the
  key first.

## Upgrading from below v0.43.0

The support floor is `v0.43.0`, release candidates included (#1055,
#1949). `init.sh` refuses an upgrade that starts below it, undoes the
pull, and prints the two steps to take instead (#2818).

The first step goes to `v0.43.0-rc9`. It is the last release that still
rewrites every older layout and does not refuse. **Never delete the
`v0.43.0-rc9` tag, its GitHub release, or the `test-tools:v0.43.0-rc9`
image**: without them no repo below the floor can be upgraded. The value
is `_SUPPORT_STEP` in `dist/script/docker/lib/version_migrate.sh`.

Known problems on the way:

- The upgrade scripts of `v0.40.0` and older stop on their own, before
  this check runs. They report a failed integrity check that names
  `setup.sh`, and put the repo back (#1049). From `v0.39.0` or `v0.40.0`
  go to `v0.41.0` first, commit the files it leaves behind (#2142), then
  take the two steps.
- `v0.43.0-rc9` cannot upgrade to `v0.43.0-rc10` or a later release
  candidate of `v0.43.0` with two digits. It compares them as text and
  reads the target as older (#2680). `v0.43.0` and everything after it
  work.
- `v0.43.0-rc9` rewrites every `.base/script/` path in the `Dockerfile`,
  including `.base/script/ci/`, which did not move. If yours copies a file
  from there, change that line back before you build (#2681).
- If `v0.43.0-rc9` rejects the settings file, the first step stops after
  the pull was committed and before your settings were
  converted to `setup.toml` (#2923). **Do not build or run anything in this state**:
  that writes a `setup.toml` with default values, and the team's settings
  stop applying. Running the same upgrade again only says it is already at
  that version. To finish the step:
  1. Correct the line the error names, in `.setup.conf` (from `v0.42.0`)
     or `config/docker/setup.conf` (from `v0.41.0`).
  2. If a `setup.toml` was already written and nobody edited it, remove
     it.
  3. Run `./.base/dist/script/base/init.sh`, check that your settings are
     in `setup.toml`, and commit the result.

  To give up instead, from `v0.42.0`: check that `HEAD` is the upgrade
  merge and that `git status` lists nothing, then run
  `git reset --hard HEAD^1`.
- From below `v0.39.0` no upgrade path is tested. Remove `.base`, add it
  again at `v0.43.0-rc9`, then upgrade.

## Removed in v0.11.0: `setup.sh` without a subcommand (BREAKING, no alias)

Not a kept alias, so it has no row in the table above; it is recorded here
because the README used to carry it (moved by #1545).

`setup.sh` (no args) and `setup.sh --base-path X --lang Y` (no subcommand)
used to silently fall through to `apply`. v0.11.0 removed that
fall-through:

| Invocation | Pre-v0.11 | v0.11+ |
|---|---|---|
| `setup.sh` | runs apply | prints help, exits 0 |
| `setup.sh --base-path X --lang Y` | runs apply | exit 1 "Unknown subcommand" |
| `setup.sh apply [...]` | runs apply | runs apply (unchanged) |

If a downstream repo has custom scripts invoking `setup.sh` directly,
prepend `apply`. The bundled `build.sh` / `run.sh` / `init.sh` /
`setup_tui.sh` already do.
