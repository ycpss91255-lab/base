# Host portability: GNU-specific call sites

Part of the [base PRD](../PRD.md). base's host tooling supports Linux only
today; cross-platform host support is a later goal (base#1644). This page
lists the host-side call sites that rely on a GNU form, so that effort starts
from a list and not from rediscovery. It is an inventory, not a port plan.

## How this list was made

It comes from `grep` over `dist/script/`, `init.sh` and `upgrade.sh` at the
commit that added this page, for these patterns: `grep -P`, `--reference`,
`stat -c`/`stat -f`, `date -d`, `sort -V`, `sed -i`, `readlink -f`, `xargs -r`,
`find -printf`, `cp --`, `mktemp --`, `realpath -`. It is not an exhaustive
audit, and no site was run on a macOS or BSD host: whether each form fails
there is not tested here.

A site is written as `file:function`, or as the file alone when the call is
outside any function. `test/bats/unit/doc_code_refs_spec.bats` checks that each
one exists and still makes the call of its row.

## Call sites

| Call | Sites | If the host tool lacks it |
|------|-------|---------------------------|
| `grep -oP` (PCRE) | `dist/script/docker/lib/drift.sh:_check_setup_drift` (5 reads and a probe) | `-P` is a GNU grep option that needs a PCRE build. The function probes for it first: without it, it warns with `drift_grep_p_unsupported` and reports drift, so the generated files are rebuilt. |
| `chmod --reference` | `dist/script/docker/lib/wrapper.sh:_wrapper_record_project_name`, `dist/script/docker/lib/dockerfile_migrate.sh:_dfm_install`, `dist/script/docker/lib/conf.sh:_conf_take_mode`, `dist/script/docker/lib/gitignore.sh:_prune_retired_entries`, `dist/script/docker/lib/gitattributes.sh:_gitattributes_install` | Copies the mode of an existing file onto its replacement temp file. `wrapper.sh` ignores a failure (`2>/dev/null \|\| true`); the others do not. |
| `stat -c` | `dist/script/docker/lib/resolve.sh:_detect_dri_groups` | Reads the group ids of `/dev/dri` nodes; stderr is discarded, so a failure yields an empty list. |
| `date -d` | `dist/script/docker/lib/project_reclaim.sh:_reclaim_epoch` | Parses a creation timestamp to epoch seconds; stderr is discarded and the call ends in `\|\| true`. |
| `sort -V` | `dist/script/base/upgrade.sh:_semver_cmp` | Version ordering in the upgrade comparison. |
| `sed -i` (no backup suffix) | `dist/script/base/upgrade.sh:_rewrite_sha_worker_refs`, `dist/script/base/upgrade.sh:_upgrade`, `dist/script/docker/lib/dockerfile_migrate.sh:_dfm_sed` | In-place edit with `-i` and no suffix argument. |
| `readlink -f` | `dist/script/docker/wrapper/{build,exec,run,stop,prune,setup,setup_tui}.sh`, `dist/script/docker/lib/help.sh`, `dist/script/base/completions.sh`, `dist/script/template/new.sh`, `dist/script/template/new.sh:main`, `dist/script/docker/lib/deploy.sh:_generate_deploy_launcher` | Most of these fall back to the unresolved path with `\|\| printf`. `main` in `new.sh` and `_generate_deploy_launcher` have no fallback. The latter sits in the text of the generated field-deploy launcher, so it runs on the field host, not the build host. |

The sites inside the `grep -P` and `chmod --reference` rows are the ones the
base#1644 issue named, plus `gitattributes.sh`, which came later; the
`sort -V`, `sed -i` and `readlink -f` rows were added by the grep above.

## Out of scope

Porting these calls, Windows hosts, and the target image platforms
(`linux/amd64`, `linux/arm64`), which are handled by the build worker's
`platforms` input.
