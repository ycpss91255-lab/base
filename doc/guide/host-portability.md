# Host portability: GNU-specific call sites

Part of the [base PRD](../PRD.md). base's host tooling supports Linux only
today; cross-platform host support is a later goal (base#1644). This page
lists the host-side call sites that rely on a GNU form, so that effort starts
from a list and not from rediscovery. It is an inventory, not a port plan.

## How this list was made

It comes from a line-by-line search of the shell scripts and justfiles under
`dist/script/` and `script/`, `init.sh`, `upgrade.sh` and the root
`justfile`, comments excluded, for GNU-only options of `grep`, `stat`,
`date`, `sort`, `sed`, `readlink`, `realpath`, `find`, `xargs`, `mktemp`,
`cp`, `mv`, `ln`, `chmod` and `base64`, and for the commands `sha256sum`,
`nproc`, `timeout`, `flock`, `setsid` and `tac`. `find`, `xargs`, `mktemp`,
`cp` and `ln` use no GNU-only option, and no host script uses the last three
commands. A call whose option sits on a continuation line is not found this
way. No site was run on a macOS or BSD host: whether each form fails there is not
tested here.

Two things are outside this list:

- Programs that run in a container, because the image supplies their tools:
  `dist/test/` and `dist/script/docker/runtime/`, except `logrotate.sh` there,
  which `transcript.sh` also runs on the host and which uses none of these.
  For example, `watchdog.sh` there uses `setsid` and `timeout`.
- GNU extensions inside a pattern or a script text, such as `\t` in `sed` or
  `\b` in `grep`. Only options and commands were searched.

Each place is named by file and function, never by line number: a line number
is wrong as soon as a line is added above it. "top level" is code outside any
function, a justfile recipe included.
`test/bats/unit/host_portability_doc_spec.bats` fails when a listed function
no longer makes the call. It does not find calls missing from the list.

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
| `dist/script/template/new.sh` | `main` | no fallback |
| `dist/script/base/justfile.base` | top level | no fallback; `help` does not find the help script |
| `dist/script/docker/justfile.docker` | top level | no fallback; `help` does not find the help script |
| `dist/script/template/justfile.template` | top level | no fallback; `help` does not find the help script |
| `dist/script/docker/lib/deploy.sh` | `_generate_deploy_launcher` | no fallback; this is the text of the field-deploy launcher, so it runs on the field host |

### `%6N`

`date` format for microseconds. BSD `date` does not know `%N`.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/base/upgrade.sh` | top level | no fallback; the log line carries a wrong timestamp |
| `dist/script/docker/lib/log.sh` | `_log_emit_json` | no fallback; the log line carries a wrong timestamp |
| `dist/script/docker/lib/log.sh` | `_log_text` | no fallback; the log line carries a wrong timestamp |
| `dist/script/docker/lib/transcript.sh` | `_transcript_meta_line` | writes `unknown` when `date` fails |

### `date -Iseconds`

ISO 8601 output.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/env_emit.sh` | `write_env` | falls back to a portable `date` format |

### `sha256sum`

A GNU coreutils command. BSD has `sha256` and macOS has `shasum`.

| File | Function | If the host tool lacks it |
|------|----------|---------------------------|
| `dist/script/docker/lib/conf.sh` | `_conf_load_layers` | the merged layers are not cached |
| `dist/script/docker/lib/project_reclaim.sh` | `_reclaim_project_for_path` | the caller gets no digest |
| `dist/script/docker/lib/project_reclaim.sh` | `_reclaim_tool_dockerfile_hash` | the caller gets no digest |
| `dist/script/docker/lib/resolve.sh` | `_compute_conf_hash` | no fallback |
| `dist/script/docker/lib/stage.sh` | `_compute_dockerfile_hash` | no fallback |

## Call sites in base's own tooling

`script/` holds the test, CI and release tooling of base itself. It never runs
in a downstream repo, so these calls matter only to someone who develops base.
The wrapper names directly under `script/` are symlinks into `dist/` and are
covered above. None of these places has a portable fallback unless the script
says so.

### `chmod --reference`

| File | Function |
|------|----------|
| `script/release/changelog_index.sh` | `_ci_write` |
| `script/test/drivers/changelog_entry.sh` | `_changelog_entry_fold_write` |

### `stat -c`

| File | Function |
|------|----------|
| `script/release/coverage_badge.sh` | `assert_measures_head` |
| `script/watch/pins.sh` | `_pins_writable` |
| `script/watch/pins.sh` | `_pins_commit` |
| `script/watch/pins.sh` | `_pins_stage_go_mod` |
| `script/test/mutation-probe.sh` | `_mutation_probe_root_id` |
| `script/test/mutation-probe.sh` | `_mutation_probe_verify_restored` |
| `script/test/mutation-probe.sh` | `_mutation_probe_fingerprint` |

### `date -d`

| File | Function |
|------|----------|
| `script/ci/reclaim.sh` | `_created_epoch` |

### `sort -V`

| File | Function |
|------|----------|
| `script/watch/check.sh` | `_watch_latest_dockerhub` |
| `script/watch/check.sh` | `_watch_is_newer` |

### `sort -z`

| File | Function |
|------|----------|
| `script/test/config_gen_admit.sh` | `_cga_lists` |
| `script/test/drivers/action_ref_agreement.sh` | `_run_action_ref_agreement` |
| `script/test/drivers/arch_literal.sh` | `_run_arch_literal` |
| `script/test/drivers/bash_source_guard.sh` | `_run_bash_source_guard` |
| `script/test/drivers/derived_figures.sh` | `_run_derived_figures` |
| `script/test/drivers/early_close_reader.sh` | `_run_early_close_reader` |
| `script/test/drivers/errexit_bang.sh` | `_errexit_bang_collect` |
| `script/test/drivers/home_literal.sh` | `_run_home_literal` |
| `script/test/drivers/i18n_orphan.sh` | `_run_i18n_orphan` |
| `script/test/drivers/issueref.sh` | `_run_issueref` |
| `script/test/drivers/just_provenance.sh` | `_run_just_provenance` |
| `script/test/drivers/log_event_registry.sh` | `_ler_collect` |
| `script/test/drivers/moving_tag.sh` | `_run_moving_tag` |
| `script/test/drivers/self_hosted_guard.sh` | `_run_self_hosted_guard` |
| `script/test/drivers/spec_repo_root.sh` | `_spec_repo_root_files` |
| `script/test/drivers/stale_setup_conf.sh` | `_run_stale_setup_conf` |
| `script/test/drivers/test_name_backtick.sh` | `_tnb_collect` |
| `script/test/drivers/tool_provenance.sh` | `_run_tool_provenance` |

### `grep -lIZ`

`-Z` ends each file name with a NUL byte. BSD and macOS `grep` read `-Z` as
"decompress the input".

| File | Function |
|------|----------|
| `script/test/drivers/just_provenance.sh` | `_jp_candidates` |

### `sort -zu`

| File | Function |
|------|----------|
| `script/test/config_gen_mutation_targets.sh` | `_cgm_hashes` |

### `sed -i`

| File | Function |
|------|----------|
| `script/test/config_gen_redpath.sh` | `_rp_stale_body` |
| `script/test/config_gen_redpath.sh` | `_rp_floor` |
| `script/test/config_gen_redpath.sh` | `_rp_plant` |
| `script/test/sync-doc-counts.sh` | `_sync_type_total` |

### `readlink -f`

| File | Function |
|------|----------|
| `script/ci/reclaim.sh` | top level |

### `realpath -`

| File | Function |
|------|----------|
| `script/ci/config_gen_readers.sh` | `_cgr_paths` |

### `mv -T`

| File | Function |
|------|----------|
| `script/test/config_gen_mutation_targets.sh` | `_cgm_publish` |

### `mv -f -T`

| File | Function |
|------|----------|
| `script/test/config_gen_steps/05-floors-base.sh` | `main` |

### `base64 -w0`

| File | Function |
|------|----------|
| `script/ci/config_gen_readers.sh` | `_cgr_expand` |
| `script/test/test.sh` | `main` |

### `sha256sum`

| File | Function |
|------|----------|
| `script/ci/install-just.sh` | top level |
| `script/watch/pins.sh` | `_pins_checksum_digests` |
| `script/test/config_gen_inputs.sh` | `_cg_inputs_digest` |
| `script/test/config_gen_mutation_lang.sh` | `_cgm_hash_line` |
| `script/test/mutation-probe.sh` | `_mutation_probe_git_state` |
| `script/test/mutation-probe.sh` | `_mutation_probe_fingerprint` |
| `script/test/sync-readme-hashes.sh` | `_readme_sections` |

### `nproc`

| File | Function |
|------|----------|
| `script/test/config_gen_redpath.sh` | `main` |
| `script/test/drivers/bats.sh` | `_bats_args_with_label` |
| `script/test/test.sh` | `main` |

### `timeout`

| File | Function |
|------|----------|
| `script/ci/config_gen_readers.sh` | `_cgr_traced` |
| `script/test/drivers/mutation_required.sh` | `_mr_worker` |
| `script/test/test.sh` | `_run_via_compose` |

## Out of scope

Porting these calls, Windows hosts, and the target image platforms
(`linux/amd64`, `linux/arm64`), which are handled by the build worker's
`platforms` input.
