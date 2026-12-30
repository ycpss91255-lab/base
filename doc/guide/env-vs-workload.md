# Where each parameter lives (env vs workload)

Part of the [base README](../../README.md). The README keeps a short summary of this topic and links here.

Not every runtime value belongs in `setup.toml`. The dividing question
(axis A, [ADR-00000003](../adr/00000003-env-vs-workload-param-boundary.md))
is **"does this value change when you switch machines?"** -- if yes it is
*environment* (machine-bound, stays in `setup.toml`); if it changes per
task it is *workload*. "Does it need a rebuild?" (axis C) breaks grey
cases. Three channels carry these values, and only the first survives
into a field deployment that ships just the image:

| Parameter kind | Examples | Where it lives | Dev host | Field |
|---|---|---|---|---|
| machine-bound / set-once | GPU reservation, `privileged`, device/volume mounts, `IMAGE_NAME`, APT mirror | `setup.toml` (committed) | rendered into `compose.yaml` | resolved into the bundle's self-contained `compose.yaml` (literal values, no `${VAR}`) |
| volatile workload **env vars** | `ROS_DOMAIN_ID`, `LOG_LEVEL`, API tokens, dataset selectors | `.env.local` (hand-authored, gitignored) | `env_file: [.env, .env.local]` -- the generated `.env` carries the `[environment]` defaults, yours override them (later file wins) | the bundle ships both: `.env` lists every default it runs with (incl. `WATCHDOG_*`), `.env.local` is where the operator retunes one without a rebuild |
| structured app **config** | bridge topic lists, pipeline definitions | `config/<component>/` (#504, #1000) | every component directory bind-mounted at `/opt/app/config/<component>` (edit + restart, no rebuild) | each `COPY`-baked at the same path + optional mount-wins override via `config/<component>/deploy.manifest` (edit `config/` + `./deploy.sh up`, no rebuild) |

`setup.toml`'s `[environment]` section is the *first* kind -- stable,
machine-bound env defaults. They are written into the generated `.env` and
baked into the runtime image as `ENV`. Put per-task env vars in `.env.local`
instead, so a tweak needs only `just docker run` (no `compose.yaml`
regenerate, no `SETUP_CONF_HASH` drift, no git churn).

Nothing in either file is emitted into a service's compose `environment:`
list, and that is deliberate: compose ranks `environment:` above `env_file`,
so a default left there would silently outrank your `.env.local` entry and
nothing would report it.

> The env-file pair, the runtime-stage `ENV` bake, and the self-contained
> field-deploy bundle land through the
> [#497](https://github.com/ycpss91255-lab/base/issues/497) epic; this
> section documents the routing model they implement.

### Recovering local settings after an upgrade

Since v0.42, shared `[environment]` entries go into `.env` in single
quotes. Compose no longer expands host variables in those values.
Setup resolves simple references to cached variables and earlier entries.
Upgrade and `just docker setup apply` now warn once per entry if any
`${...}` references remain. The warning names the source file, line,
variable and unresolved references. The generated value stays literal.

For example, replace `env_1 = "TIMEOUT=${VAR:-600}"` in `setup.toml`
with `env_1 = "TIMEOUT=600"` for a fixed shared default. To use the
host's `VAR` instead, remove that entry from `setup.toml` and put
`TIMEOUT=${VAR:-600}` in `.env.local` without single quotes.

After upgrading, run `just docker setup apply`, `just docker build` or
`just docker run` once in each clone before using `docker compose` directly.
The upgrade leaves local files in place for rollback. Until the first
apply, Compose may fail because `.env.local` does not yet exist.

In v0.42.0, a value in `setup.toml` took precedence over the same variable
in a hand-written `.env`. After migration, `.env.local` takes precedence
over the defaults from `setup.toml`. If the two values differ, the container
now receives the local value. Remove the variable from `.env.local` to use
the shared default.

If `.env.local` was absent, look there for your settings. If it
already existed, check the backup named in the warning (`.env.bak`,
`.env.bak.1`, and so on). Compose never loads the backup. Copy only the
settings you want into `.env.local`. A warning stops when that file defines
every listed name, regardless of value, or you remove the corresponding
backup after reviewing it.

An edit to the generated `.env` stops taking effect when setup replaces it.
Setup checks the file against the checksum in its first line and backs up
a changed file, even for a comment-only edit. For older generated files
without a checksum, setup checks whether each nonblank, non-comment line
still appears verbatim in the new defaults. If you only added comments
to a generated file without a checksum, setup replaces the file without
preserving those comments. A hand-written file containing only comments
is preserved.

Setup names the backup when it saves your changes. If the file contains
only comments or all names are already in `.env.local`, the notice appears
only once. An unreadable backup triggers a warning on each check. Check
its permissions. Setup continues with the other backups.

For old caches containing `SETUP_CONF_HASH`, setup preserves the file and
reports additional variable names. It cannot distinguish edits to cache
fields or assignments added directly to the extra build arguments block
from the output of the old generator. Review the backup for those changes.

New files include a checksum for each generated assignment in the header.
Setup uses those checksums to recognize the original defaults even after
`setup.toml` changes. It keeps reminding you about edited values and added
variables until you define their names in `.env.local` or remove the backup.
A line containing only a variable name without an assignment does not
trigger reminders.

For a generated file without checksums, setup cannot tell whether a changed
value came from a local edit or a new default. It saves the file and reports
the backup once for names that the current defaults already define. Review
the differences before overriding a new default. Other names still trigger
reminders unless they are in `.env.local` or their assignments exactly match
the `[environment]` entries named `env_N` in a readable, regular
`setup.toml.bak`. Setup skips symlinks when reading that backup.
