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
- **Action at removal (v1.0.0):** drop the alias from every file below.
  `test/bats/unit/deprecations_doc_spec.bats` fails when a file that reads
  the alias is missing from this list.
  - `dist/script/docker/lib/deploy.sh`: the legacy fallback in
    `_resolve_deploy_context`.
  - `dist/script/docker/lib/stage.sh`: the per-stage fallback that reads
    `deploy.runtime`, and `deploy.runtime` in
    `_validate_stage_override_key`.
  - `dist/script/docker/lib/schema.sh`: the `deploy.runtime` rows in
    `SCHEMA_VALIDATOR` and `SCHEMA_I18N`.
  - `dist/script/docker/wrapper/setup.sh`: the `runtime_deprecated` message
    in every language.
  - `dist/script/docker/wrapper/setup_tui.sh`: the `deploy.runtime.migrate`
    message in every language, the message box that shows it, the read
    that falls back to `deploy.runtime`, the `per_stage.runtime.migrate`
    message in every language, the legacy fallback in `_edit_stage_deploy`,
    and the legacy prefill, suggestion and removal in `_edit_stage_scalar`.
    Keep the per-stage `gpu_runtime` row. The messages
    `deploy.runtime.prompt`, `deploy.runtime.auto`, `deploy.runtime.nvidia`
    and `deploy.runtime.off` belong to `gpu_runtime` and stay.
  - `dockerfile/toml_bridge.py`: the pairs in `_LEGACY_ALIASES`.
  - `dockerfile/config-gen/internal/merge/merge.go`: the pairs in
    `aliases`.
  - `dockerfile/config-gen/internal/schema/decode.go`: the legacy branch
    and the deprecation in `projectDeploy`.
  - `dockerfile/config-gen/internal/schema/stage.go`: the legacy branch in
    `stageDeploy`.
  - `dockerfile/config-gen/internal/schema/validate.go`: the
    `deploy.runtime` row.
- **Action at removal, keep:** the INI to TOML converters rename the key
  while they convert, so a repo that still carries an INI config gets a valid
  `setup.toml`. Leave the rename in
  `dist/script/docker/lib/ini_to_toml_migrate.sh` and
  `dockerfile/config-gen/internal/convert/runtime.go` until the converters
  themselves are removed.
- **After removal:** the old key fails differently in the two tables.
  - `runtime` under `[deploy]`: `apply` stops with an error.
  - `deploy.runtime` under `[stage:<name>]`: `apply` succeeds and prints one
    warning that the key is not allowed. Field-deploy bundle generation
    skips the key without warning. In both cases, the stage ignores the old
    key and uses the runtime resolved from `[deploy]` unless the stage sets
    `deploy.gpu_runtime`.
- **Before removal:** the v1.0.0 downstream-upgrade workflow must rewrite both
  keys, `[deploy] runtime` and every `[stage:<name>] deploy.runtime`.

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
