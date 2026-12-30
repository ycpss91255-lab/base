# Host portability: GNU-specific call sites

Part of the [base PRD](../PRD.md). base's host tooling supports Linux only
today; cross-platform host support is a later goal (base#1644). This page
lists the host-side call sites that rely on a GNU form, so that effort starts
from a list and not from rediscovery. It is an inventory, not a port plan.

## How this list was made

It comes from `grep` over `dist/script/`, `init.sh` and `upgrade.sh`, for
these patterns: `grep -P`, `--reference`, `stat -c`/`stat -f`, `date -d`,
`sort -V`, `sed -i`, `readlink -f`, `xargs -r`, `find -printf`, `cp --`,
`mktemp --`, `realpath -`. It is not an exhaustive audit, and no site was run
on a macOS or BSD host: whether each form fails there is not tested here.

Each place is named by file and function, never by line number: a line number
is wrong as soon as a line is added above it. "top level" is code outside any
function. `test/bats/unit/host_portability_doc_spec.bats` fails when a listed
function no longer makes the call. It does not find calls missing from the
list.

## Call sites

### `grep -oP`

`-P` is a GNU grep option that needs a PCRE build.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/drift.sh` | `_check_setup_drift` | probes for it first; without it, warns `drift_grep_p_unsupported` and treats the generated files as drifted |

### `chmod --reference`

Copies the mode of an existing file onto its replacement.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/conf.sh` | `_conf_take_mode` | returns non-zero; the caller does not replace the file |
| `dist/script/docker/lib/dockerfile_migrate.sh` | `_dfm_install` | no fallback |
| `dist/script/docker/lib/gitattributes.sh` | `_gitattributes_install` | logs an error and leaves the file unchanged |
| `dist/script/docker/lib/gitignore.sh` | `_prune_retired_entries` | logs an error and leaves the file unchanged |
| `dist/script/docker/lib/transcript.sh` | `_transcript_publish` | the wrapper tries to rename the current raw log without overwriting an existing log and leaves interrupted runs' raw logs for retry |
| `dist/script/docker/lib/wrapper.sh` | `_wrapper_record_project_name` | ignored |

### `stat -c`

Prints one field of a file. BSD `stat` spells it `-f`.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/resolve.sh` | `_detect_dri_groups` | stderr is discarded, so the `/dev/dri` group list is empty |

### `date -d`

Parses a date. BSD `date` uses `-j -f` instead.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/project_reclaim.sh` | `_reclaim_epoch` | stderr is discarded and the answer is empty |

### `sort -V`

Sorts by version number.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/base/upgrade.sh` | `_semver_cmp` | no fallback |

### `sed -i`

Edits in place with no backup suffix. BSD `sed` requires the suffix argument.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/base/upgrade.sh` | `_rewrite_sha_worker_refs` | no fallback |
| `dist/script/base/upgrade.sh` | `_upgrade` | no fallback |
| `dist/script/docker/lib/dockerfile_migrate.sh` | `_dfm_sed` | no fallback |

### `readlink -f`

Resolves every symlink in a path.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/base/completions.sh` | top level | uses the unresolved path |
| `dist/script/docker/lib/help.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/build.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/exec.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/prune.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/run.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/setup.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/setup_tui.sh` | top level | uses the unresolved path |
| `dist/script/docker/wrapper/stop.sh` | top level | uses the unresolved path |
| `dist/script/template/new.sh` | top level | uses the unresolved path |
| `dist/script/template/new.sh` | `_scaffold_group` | no fallback |
| `dist/script/docker/lib/deploy.sh` | `_generate_deploy_launcher` | no fallback; this is the text of the field-deploy launcher, so it runs on the field host |

## Out of scope

Porting these calls, Windows hosts, and the target image platforms
(`linux/amd64`, `linux/arm64`), which are handled by the build worker's
`platforms` input.
