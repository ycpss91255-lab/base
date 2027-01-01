# Integration Tests

Integration specs under `test/bats/integration/`: **981 tests**.

> Part of the `just test` self-test suite — what runs in the `Self Test`
> CI job. See [TEST.md](TEST.md) for the index across all test levels and
> types.

## Test Files

<!-- generated: catalogue sections -->

### test/bats/integration/apk_mirror_spec.bats (2)

The FORWARDING half of the APK_MIRROR contract -- the repo-root
`compose.yaml` passes the arg to the tooling build only when the caller set
one, so the upstream host keeps being named in exactly one place, the
Dockerfile. Passing it unconditionally would put an empty `--build-arg` in
front of the image's own default on every machine that needs no override,
and a `:-` default here would move the declaration of the upstream host into
a file the Dockerfile cannot see.

Compose's own interpolation is what decides this, not the file's text, so
the assertions drive `docker compose config` rather than grepping. The knob
itself -- the default, the skip at the default, the reach over every apk
stage -- is test/bats/unit/apk_mirror_spec.bats'.

| Test | Description |
|------|-------------|
| `compose.yaml: with APK_MIRROR unset the tooling build receives no mirror arg (#1008)` | Unset has to mean "the Dockerfile's default", not "an empty override the Dockerfile then has to defend itself against". This is the case every machine that can reach dl-cdn is in, so an unconditional forward would put an empty `--build-arg` in front of the image's own default everywhere and be noticed nowhere -- and the refutation is preceded by the bare `build.args` declaration that keeps it from being satisfied by a service that forwards the arg in no state at all. |
| `compose.yaml: the caller's APK_MIRROR reaches the tooling build (#1008)` | The other direction, and what makes the case above non-vacuous: a `build.args` entry deleted outright would also forward nothing when unset. Both halves together are what says the bare `- APK_MIRROR` form is doing its job -- override through, nothing through otherwise. |

### test/bats/integration/ci_preflight_contract_spec.bats (6)

Drives `script/ci/preflight.sh` against the ACTUAL shipped requirement
manifests (`script/ci/preflight/build.manifest` + `release.manifest`) with a
deliberately-incomplete fake caller environment. A complete caller passes; a
caller that forgot `image_name` (build) or `archive_name_prefix` (release)
fails early with the plain-language `main.yaml` fix. The build contract
declares NO permission requirement (#980): the one it used to carry demanded
`packages: write` for the `registry` buildx cache backend, which no job of
the worker declares and no caller could supply, so it failed every caller
that followed its instructions. The backend and the requirement were removed
together, and a caller that grants nothing beyond `contents: read` passes.
`--list` self-describes the remaining contract.

| Test | Description |
|------|-------------|
| `build manifest: a complete caller passes preflight` | - |
| `build manifest: a caller that forgot image_name fails early, naming the fix` | - |
| `build manifest: a caller granting no write scope is complete (#980)` | The caller that grants nothing. Every job of build-worker.yaml declares `contents: read` and pushes nothing, so a caller holding no other scope is a COMPLETE caller -- and the build contract must say so. It did not: it demanded `packages: write` for a cache backend no job could reach, so the one caller shape that is entirely correct failed the gate written to help it (#980). |
| `build manifest --list: self-describes the contract, and demands no permission (#980)` | - |
| `release manifest: a complete caller passes preflight` | - |
| `release manifest: a caller that forgot archive_name_prefix fails early, naming the fix` | - |

### test/bats/integration/completions_keep_spec.bats (2)

| Test | Description |
|------|-------------|
| `real just: install twice makes no backup, uninstall removes all three (#2956)` | - |
| `real just: a user's own files survive install and uninstall (#2956)` | - |

### test/bats/integration/compose_handover_spec.bats (17)

| Test | Description |
|------|-------------|
| `upgrade regenerates an untouched generated compose.yaml without backup (base#2852)` | - |
| `upgrade regenerates an empty compose.yaml without backup (base#2852)` | - |
| `upgrade generates a missing compose.yaml without backup (base#2852)` | - |
| `build on first use without .env.generated backs up hand-written compose.yaml and continues (base#2852)` | - |
| `run on first use without .env.generated backs up hand-written compose.yaml and continues (base#2852)` | - |
| `build on config drift backs up an edited generated compose.yaml and continues (base#2852)` | - |
| `run on config drift backs up an edited generated compose.yaml and continues (base#2852)` | - |
| `init on a first install backs up a hand-written compose.yaml and warns (base#2852)` | - |
| `init on a first install keeps both hand-written .env and hand-written compose.yaml (base#2852)` | - |
| `upgrade leaves a hand-written compose.yaml untouched until the first build backs it up (base#2852)` | - |
| `upgrade leaves an edited compose.yaml untouched until the first apply backs it up (base#2852)` | - |
| `upgrade leaves a hand-written compose.yaml untouched until the first run backs it up (base#2852)` | - |
| `upgrade that fails after resync restores a hand-written compose.yaml unchanged (base#2852)` | - |
| `upgrade writes setup.toml changes into an untouched compose.yaml and build stays silent (base#2852)` | - |
| `upgrade updates a compose.yaml without checksum that has no extra lines (base#2852)` | - |
| `upgrade leaves a compose.yaml without checksum but with extra lines until the first build backs it up (base#2852)` | - |
| `apply backs up a compose.yaml written while it waits for the repo lock (base#2852)` | - |

### test/bats/integration/compose_host_identity_spec.bats (5)

| Test | Description |
|------|-------------|
| `compose.yaml: an unset HOST_UID fails naming the entry point to use (#895)` | - |
| `compose.yaml: an unset HOST_GID fails the same way (#895)` | - |
| `compose.yaml: every checkout-mounting service takes the supplied ids verbatim (#895)` | - |
| `compose.yaml: an unset BASE_CHECKOUT_PATH fails naming the entry point to use (#995)` | - |
| `compose.yaml: the label it stamps is the path the caller supplied (#995)` | - |

### test/bats/integration/compose_test_tools_image_spec.bats (5)

How the repo-root `compose.yaml` resolves `TEST_TOOLS_IMAGE` -- the one
variable naming both the image the build-only `test-tools` service writes
and the image the `ci` / `coverage` / `ci-system` services run. The
assertions drive `docker compose config` (pure client-side interpolation:
compose CLI, no daemon, no socket) rather than reading the file's text,
because the text is not what decides which image a run pulls.

| Test | Description |
|------|-------------|
| `compose.yaml: with TEST_TOOLS_IMAGE unset the tag the test-tools build writes is the tag the ci run reads (#896)` | #896 build side vs run side |
| `compose.yaml: with TEST_TOOLS_IMAGE unset every consumer service reaches the same outcome as the build (#896)` | #896 coverage / ci-system too |
| `compose.yaml: an unset TEST_TOOLS_IMAGE fails naming the just recipe to run (#896)` | #896 loud, and actionable |
| `compose.yaml: ci-system hands the container the TEST_TOOLS_IMAGE it runs (base#2173)` | a tag the caller pinned cannot be derived inside the container |
| `compose.yaml: ci-system forwards GITHUB_ACTIONS when it is set, and nothing when it is not (base#2173)` | GITHUB_ACTIONS is how _run_system knows a CI runner from a local run |

### test/bats/integration/config_gen_admit_spec.bats (5)

The Dockerfile's admit stage runs this checker before any Go, to hold the
build context to the host mutation baseline the 00-manifest step wrote
(base#1464). The build-seam proof is config_gen_redpath.sh, which runs these
cases through real docker builds; this spec runs the checker's own contract
fast enough for the required-kill roster
(script/test/mutation_required/s1e.tsv) to probe each of its guards. Every
row writes a real baseline with config_gen_mutation_targets.sh on a Git
fixture, changes the module or the baseline the way a later step could, and
runs the checker on the result; no row reads the checker's source.

config_gen_admit.sh <mutation> <src> admitted: rc 0, nothing on stdout or
stderr refused: rc 1, nothing on stdout, exactly one stderr line cg_event
config_gen_manifest_stale file=<f> reason=<r>

| Test | Description |
|------|-------------|
| `config_gen_admit: the producer's baseline for each observed git state is admitted, and its manifest is the one observed (base#1465)` | Every manifest the producer writes for a module, and the module it wrote it for, must be admitted: the record pairs below repeat an operand (R a d with A a, D a with A a, D c with R a d and A a), list a removed path as ignored, or list a symlink by its target's sha256, all observed from real producer runs (base#1465 redesign r2 §1). A presence rule guessed per record refuses one of them. (base#1465) |
| `config_gen_admit: an unchanged baseline holding café.go, a b.go and one name per byte 0x01-0x7f but / is admitted (base#1465)` | Every name the producer writes, raw or C-quoted, is read back to the name on disk: a checker with a second spelling grammar refuses one of them, and a value it splits on a space names the wrong file. (base#1465) |
| `config_gen_admit: a module file edited, deleted, added or replaced after the baseline is refused naming it (base#1465)` | Whatever reaches the build after the baseline and is not bound by it, by name and by sha256, is compiled by gates that never saw it in the manifest; each change below names its file. (base#1465) |
| `config_gen_admit: a baseline the producer cannot write for the module on disk is refused with the rule's file and reason (base#1465)` | Each row is bytes the producer cannot write for the module on disk: a value its constructors refuse, a spelling it does not write, a record set no git state yields, or a list that is not its listing of the disk. Each was let through or wrongly refused by an earlier checker (base#1465 redesign r1 §1, r2 §1); add-over-src is the green twin of modify-over-src. (base#1465) |
| `config_gen_admit: a refusal reaches the runner as rc 1, no stdout, and JSON stale and admission records naming its file and reason (base#1465)` | The checker's line is not the contract a caller reads; the runner's JSON record is, and its file attribute must survive a name holding a space, a % or a byte past 0x7e intact. (base#1465) |

### test/bats/integration/config_gen_bridge_golden_spec.bats (12)

Every fixture under dockerfile/config-gen/testdata/corpus/s1 carries one
explicit expectation class in testdata/golden/s1/EXPECT, one row per
fixture, `<fixture>\t<class>`:

parity bridge and config-gen print the golden parity-refused both sides give
rc 1 bridge-refused-go-accepted config-gen gives rc 0 and its golden, the
bridge gives rc 1; only toml11_* fixtures may carry it (today's known
divergence, not a parity claim)

A fixture with no row, a row with no fixture, or the divergent class on any
other name fails the spec, so a new fixture can never be read without a
stated expectation and a stale row can never stand for a deleted one.

| Test | Description |
|------|-------------|
| `large_tables.sh writes the large fixture and its golden with the pinned sha256 (base#2639)` | - |
| `large_tables is generated, so neither of its files sits in the config-gen module (base#2639)` | - |
| `partition: a fixture with no EXPECT row fails` | a fixture read with no stated expectation would be judged by whatever class a default picked; the partition check must name it. |
| `partition: an EXPECT row with no fixture fails` | a stale row for a deleted fixture would stand for a case nothing runs any more; the partition check must name it. |
| `partition: bridge-refused-go-accepted on a non-toml11_* fixture fails` | the divergent class is today's known TOML 1.1 gap and nothing else; on any other name it would excuse a real parity break. Exactly the offending row is reported, the toml11_* one is not. |
| `partition: one well-formed row per fixture passes` | the control for the three refusals above: every class on a matching fixture set passes silently, so their failures are the rule firing and not a check that refuses everything. |
| `the s1 corpus is partitioned by golden/s1/EXPECT, one row per fixture` | the same check over the real corpus and EXPECT, so a fixture added or deleted without its row fails here before any per-class comparison. |
| `per EXPECT class, the bridge and the config-gen binary each match golden/s1` | this re-runs BOTH sides over every s1 fixture and checks each one by the fixture's EXPECT class. parity: the golden is the bridge's own `--tables` answer captured once, and the bridge (rc 0) and the binary (rc 0, empty stderr) must each match it byte for byte. parity-refused: both sides must give rc 1 and the binary an empty stdout; no golden is compared. bridge-refused-go-accepted (toml11_* only): the bridge must give rc 1 and only its status is checked; the binary (rc 0, empty stderr) must match the golden, which the bridge can not produce for these fixtures. Every comparison is cmp, never through $(...), which would drop trailing LFs and hide a missing or extra final newline. The binary is the built config-gen that script/test/test.sh provisions as CONFIG_GEN_BIN; an unprovisioned binary fails the spec (ci_config_gen_unprovisioned), it is never skipped, so a run without it can not pass by testing nothing. |
| `every event id the config-gen binary frames is registered in log-events.txt` | log-events.txt is the registered body enum; an unregistered body is fatal once the shell re-emits a frame through _log_* (base#438), so an event id the binary frames but the registry lacks would turn a refusal into a crash of its caller. This drives the built binary down each refusal it can reach -- wrong argv, a parse error, a missing path, a directory, a mode-000 file opened by uid 65534, and a stdout on /dev/full -- and holds each to the five-point refusal contract (_refusal_violations: the status the I/O contract names for it, usage 2, output failure 4, every other refusal 1; empty stdout; one frame with that event id; the label as file and an empty key; no "unregistered log body"), then requires the event id to be a line of the registry (base#1469 I/O contract; files: log-events.txt). Pinning the exact pair per case keeps a refusal that took the wrong path -- a write failure reported as rc 1 with some other registered id -- from passing. The label carries a tab, CR, LF, `"`, `\` and é, except for the uid-65534 case, whose command line passes through `su -c` and /bin/sh, and for wrong argv, which names no label. |
| `config-gen binary refuses a directory, FIFO, char device and socket under timeout 10` | the Go test drives the same four types in-process; this repeats them on the built binary, each under `timeout 10`, so an open that waits for a FIFO writer, or a read that blocks on a socket or a device, ends as rc 124 and fails here instead of hanging the suite. Every type -- a directory, a FIFO with no writer, the character device /dev/null and a unix socket -- must hold to the five-point refusal contract (_refusal_violations): rc 1, empty stdout, exactly one `config_gen_input_not_regular` frame whose file field is the --name label and whose key is empty, no "unregistered log body" (base#1469 Input: open O_RDONLY\|O_NONBLOCK, fstat on the fd). The socket lives in a short /tmp directory of its own: sun_path holds 108 bytes, which the bats tmpdir can exceed. |
| `config-gen binary on a size-limited stdout exits 4 with one frame and a golden prefix` | the Go fault writer covers a write that fails at byte N in-process; this is the same contract on the built binary against a real file whose size limit (RLIMIT_FSIZE via prlimit) lets it take some bytes and then refuse with EFBIG, which /dev/full (0 bytes, ENOSPC) can not show. The answer is exit 4, exactly one `config_gen_output_failed` frame naming the --name label with an empty key (_refusal_violations), and a non-empty stdout that is a strict prefix of the bridge golden (base#1469 I/O contract). SIGXFSZ is ignored so the write returns EFBIG instead of killing the process. prlimit must be on PATH in every environment the spec runs in (test-tools installs util-linux-misc); a missing prlimit fails here, it is never skipped. The same /dev/full and prlimit cases also run under `go test` in Dockerfile.config-gen's test stage (TestTablesDevFullStdoutIsExit4AndOneFrame, TestTablesSizeLimitedStdoutIsExit4AndAGoldenPrefix); this leg holds the shipped static binary to them. |
| `config-gen binary on a closed stdout pipe exits 4 with one frame, not SIGPIPE` | prlimit and /dev/full fail the write on a file; a reader that is gone is the fourth way the single answer write fails, and the only one a signal can end first: a pipe whose read end is closed before the binary starts, as in `config-gen tables ... \| true`. The binary must not be killed by SIGPIPE (rc 141 from the shell, nothing on stderr); it exits 4 with exactly one `config_gen_output_failed` frame naming the --name label with an empty key (_refusal_violations; stdout is the failing sink, so `-`) (base#1469 I/O contract). The golden is more than 65536 bytes, the default pipe buffer, so the case can not pass by the answer fitting into the buffer before the reader goes. |

### test/bats/integration/config_gen_drift_golden_spec.bats (23)

Before any Go code replaces the drift parsing, today's shell behaviour is
pinned as goldens. The shell function is the oracle: this spec re-runs it on
every input in a scratch directory and fails on any byte difference from the
stored golden. The golden format is the one of base#2064:

rc=<exit code> mode=<octal mode of the target file after the call, or
absent> --- file <exact bytes of the target file after the call> --- stdout
<stdout of the call> --- stderr <one event per line: SEVERITY body key=value
...>

The checked artifact is .env.generated, whose bytes are the input, so mode
is always absent and the file section is empty. Event values are written as
JSON strings, so a stored value holding a newline stays on one line. The
current uid is written as <UID>, both in the corpus (the placeholder is
replaced by the real uid before the call) and in the events.
_compute_conf_hash, _compute_dockerfile_hash, detect_gui and detect_gpu are
stubbed (HASHNOW, DFNOW, false, false).

| Test | Description |
|------|-------------|
| `s82 drift corpus: every input has a golden and every golden an input` | a drift corpus input with no golden would be read against nothing, and a stale golden would stand for a case no longer run. |
| `s82 drift: an absent .env.generated reports nothing` | with no .env.generated there is nothing to compare, so rc 0 and no event. |
| `s82 drift: a file with no SETUP_ key reports nothing` | a file with no SETUP_* key stores nothing to compare, so every comparison is skipped: rc 0 and no event. |
| `s82 drift: stored values equal to the current ones report nothing` | stored values equal to the current ones are in sync: rc 0, no event. |
| `s82 drift: five differing values give five detail events` | five stored values all differing from the current ones give rc 1, one env_drift_detected event, then one env_drift_detail per value in the order conf, Dockerfile, GPU, GUI, uid. |
| `s82 drift: the five-difference golden equals the issue's literal events` | the expected events as literals from the issue, so a wrong golden cannot pass by being regenerated the same way as the shell wrote it. |
| `s82 drift: a duplicated SETUP_CONF_HASH is reported as drift` | SETUP_CONF_HASH twice with the same value is read as the two-line string HASHNOW LF HASHNOW, which differs from the current HASHNOW, so it is reported as drift. |
| `s82 drift: a repeated GPU_ENABLED keeps its embedded newline` | GPU_ENABLED=false then GPU_ENABLED=true is read as the two-line value false LF true, kept with its embedded newline in the one detail. |
| `s82 fallback corpus: every input has a golden and every golden an input` | a fallback corpus input with no golden would be read against nothing, and a stale golden would stand for a case no longer run. |
| `s82 fallback: an absent setup.toml gives conf_no_repo_conf` | with no setup.toml the notice is conf_no_repo_conf, rc 0, nothing on stdout. |
| `s82 fallback: a setup.toml without a header gives conf_empty_repo_conf` | a setup.toml with no [section] header gives conf_empty_repo_conf. |
| `s82 fallback: an indented header reports nothing` | an indented [x] counts as a header, so no event. |
| `s82 fallback: an empty setup.toml gives conf_empty_repo_conf` | an empty setup.toml has no header, so conf_empty_repo_conf. |
| `s82 fallback: the goldens equal the issue's literal events` | the expected events as literals from the issue, so a wrong golden cannot pass by being regenerated the same way as the shell wrote it. |
| `s82 hash corpus: every input has a golden and every golden an input` | a hash corpus input with no golden would be read against nothing, and a stale golden would stand for a case no longer run. |
| `s82 hash: no layer present gives the sha256 of empty input` | with neither layer present the hash is that of empty input. |
| `s82 hash: a lone setup.toml is hashed on its own bytes` | a lone setup.toml is hashed on its own bytes. |
| `s82 hash: both layers are concatenated without a separator` | both layers are hashed as setup.toml bytes then setup.local.toml bytes, with no separator. |
| `s82 hash: swapping the layer contents changes the hash` | swapping the two layers' contents changes the digest, so the order matters. |
| `s82 hash: one changed byte in setup.toml changes the hash` | one changed byte in setup.toml changes the digest. |
| `s82 hash: one changed byte in setup.local.toml changes the hash` | one changed byte in setup.local.toml changes the digest. |
| `s82 hash: a refused layer chain gives rc 1 and no digest` | a refused chain (the addressed override cannot be read) gives rc 1 and no digest. |
| `s82 hash: the goldens equal the sha256 of the issue's literal bytes` | the expected digests as literals computed by sha256sum over printf-built bytes, so a wrong golden cannot pass by being regenerated the same way as the shell wrote it. |

### test/bats/integration/config_gen_gitignore_golden_spec.bats (28)

Before any Go code replaces the gitignore parsing, today's shell behaviour
is pinned as goldens. The shell function is the oracle: this spec re-runs it
on every input in a scratch directory and fails on any byte difference from
the stored golden. One golden per input:

rc=<exit code> mode=<octal mode of the target file after the call, or
absent> --- file <exact bytes of the target file after the call> --- stdout
<stdout of the call> --- stderr <one event per line: SEVERITY body key=value
...>

The scratch directory path is written as TMP. Names carry the s82_ prefix,
since corpus basenames are unique across slices. A JSON event line is
projected by _project_stream to `SEVERITY body key=value ...` without
timestamp, code.* and thread.id, which change on every run (base#2086).

| Test | Description |
|------|-------------|
| `s82 corpus: every input has a golden and every golden an input` | a fixture with no golden would be read against nothing, and a stale golden would stand for a case no longer run. |
| `s82 corpus: an orphan golden with an owned prefix fails the pairing check` | the pairing check covers only the goldens this spec owns (the s82_prune_, s82_sync_, s82_pathspec_ and s82_logging_ names). In a scratch copy of the s82 data, which also holds the drift and fallback goldens that config_gen_drift_golden_spec.bats owns, an orphan golden with an owned prefix is the only violation reported; the other specs' goldens are not flagged (base#2372). |
| `s82 prune: retired entries go below the marker only` | the managed half is the lines below the marker; the entry above it is the user's own and stays, both retired entries below go, the missing final newline is added, and the file keeps mode 640 (base#1356). |
| `s82 prune: a file with no marker is unchanged` | with no marker nothing is claimed as managed, so nothing is pruned. |
| `s82 prune: an absent target is a no-op and creates no file` | an absent target is a no-op: rc 0 and no file is created. |
| `s82 prune: the empty production retired list leaves the file unchanged` | the production retired list is empty today, so a marker alone prunes nothing; this case keeps the production function. |
| `s82 sync: a first sync terminates the last line and adds marker and entries` | first sync of a file whose last line has no newline: the newline is added, then the marker and all 18 canonical entries follow (base#2213). |
| `s82 sync: an absent target is created with marker and entries` | an absent target is created holding the marker and all 18 entries (base#2213). |
| `s82 sync: a lone trailing newline gets the marker with no extra blank line` | a file already ending in a lone blank line gets the marker right after it, with no extra blank line (base#2213). |
| `s82 sync: an existing marker gets only the missing entry appended` | a file that already has the marker gets only the missing canonical entry (compose.yaml) appended at the end; every other line stays (base#2215). |
| `s82 sync: a complete file is left unchanged` | a file with the marker and all 18 entries is left byte for byte (base#2215). |
| `s82 sync: an in-place append keeps the file mode` | the missing entry is appended in place, so the file keeps mode 640 (base#2215). |
| `s82 pathspec: a trailing slash is dropped from log/` | a trailing slash marks a directory in a pattern and means nothing in a pathspec, so it is dropped (base#2083). |
| `s82 pathspec: a trailing slash is dropped from coverage/` | - |
| `s82 pathspec: a plain file entry is unchanged` | an entry with no slash passes through unchanged (base#2083). |
| `s82 pathspec: a leading slash is refused` | a leading slash anchors a pattern and has no settled pathspec translation, so it is refused with rc 1 and no output (base#2083). |
| `s82 pathspec: an empty entry is refused` | an empty entry names nothing, so it is refused with rc 1 (base#2083). |
| `s82 logging: the managed block is rewritten to the desired entry` | the lines between the begin and end markers are template-owned and are rewritten to the desired entry; the stale /old/ goes and the lines outside the block stay (base#2084). |
| `s82 logging: an absent file is created with the normalised entries` | only relative paths are entries; a leading ./ and trailing / are normalised, duplicates collapse, and absolute and ~ paths are skipped. An absent file is created holding the block (base#2084). |
| `s82 logging: an emptied block loses both markers` | a block left with no entries is removed, both markers with it (base#2084). |
| `s82 logging: no block and no entries leaves the file unchanged` | no block and nothing desired leaves the file byte for byte (base#2084). |
| `s82 logging: an absent file with no entries stays absent` | an absent file with nothing desired stays absent (base#2084). |
| `s82 logging: a second managed block is refused` | a second managed block is ambiguous, so the sync is refused with rc 1, the file stays byte for byte, and one ERROR event gitignore_managed_block_invalid names line 3 (base#2089). |
| `s82 logging: an end marker with no begin is refused` | an end marker with no begin before it is refused the same way, the event naming the end marker's line 2 (base#2089). |
| `s82 logging: an unterminated managed block is refused` | a begin marker never closed is corruption, not a legacy block; the sync is refused, the file is not modified, and the event names the begin line 2 (base#2089). |
| `s82 logging: a legacy block is migrated and a stale dir is reported` | a legacy unbounded block is migrated to begin/end markers; the stale /stale/ below it is left outside the block and named in an orphans WARN, while the non-/dir/ line `user` is not named (base#2086). |
| `s82 logging: a legacy block with a deploy dir below reports it` | a second orphan shape: a /deploy/ line below the legacy block is reported the same way (base#2086). |
| `s82 logging: a legacy block with nothing below emits no orphans` | nothing below the legacy block means the migration INFO only, no orphans WARN (base#2086). |

### test/bats/integration/config_gen_mutation_targets_spec.bats (42)

The build context has no Git history, and on main after a merge origin/main
equals HEAD, so "which Go files changed" can only be decided on the host,
from an explicit execution context. Each obvious choice of base is wrong in
some checkout shape: HEAD^1 drops commits on a stale local main, merge-base
gives HEAD (an empty diff, a false "none") on main after a merge, and in a
--depth 1 clone merge-base exits 0 with HEAD. Every row below runs
script/test/config_gen_mutation_targets.sh on a real Git fixture; no row
reads the script's source.

CONFIG_GEN_MUTATION_CONTEXT pr (default when unset) | main-push
CONFIG_GEN_MUTATION_BASE optional override, verified + ancestor [--repo
<dir>] <out-dir> writes manifest, visible.sha256, ignored.sha256; replaces
<out-dir> whole

Every refusal row holds the five points and names the script as the file
that logged it (_assert_cgm_refusal). Every refusal row that names an
existing <out-dir> -- a directory, a file or a symlink -- snapshots it first
(_snapshot: entries, types, modes and sha256 of every file) and checks the
snapshot is unchanged; the two usage rows that name no existing <out-dir>
(missing_out, repo_value) have nothing to snapshot.

| Test | Description |
|------|-------------|
| `pr: on a stale local main the base is the merge-base, not HEAD^1 (base#1464)` | The first red of the slice. On a stale local main HEAD^1 drops b.go and a two-dot diff against origin/main adds origin's other.go as a delete; only the merge-base names exactly the PR's two files. |
| `context: unset defaults to pr (base#1464)` | Local runs and the pre-PR mirror pass no context; unset must mean pr. |
| `pr: on a detached PR merge checkout the base is origin/main's tip (base#1464)` | GitHub checks a PR out as a detached merge of its head into origin/main; the base is origin/main's tip, not the head's parent. |
| `main-push: on main after a --no-ff merge the base is HEAD^1 (base#1464)` | After a merge to main origin/main equals HEAD, so the pr rule would give an empty diff; main-push takes HEAD^1, which lists the merged files. |
| `main-push: on main after a squash commit the base is HEAD^1 (base#1464)` | GitHub merges this repo by squash, so the main-push run that matters most sees a single-parent commit; HEAD^1 there must still list every file the squash carried. |
| `override: a verified ancestor CONFIG_GEN_MUTATION_BASE is the base (base#1464)` | The override is the escape hatch for a checkout shape neither rule fits; once verified it must win over the context rule, or it is inert. |
| `base: a missing origin/main is refused as base_unreachable, rc 1 (base#1464)` | Without origin/main the pr rule has nothing to diff against; falling back to HEAD would give an empty diff and a false "none". |
| `base: the missing origin/main refusal names a fetch and an override that both work in a single-branch clone (base#2116)` | - |
| `base: a refusal the origin/main fetch cannot repair does not name it (base#2116)` | - |
| `base: a --depth 1 clone is refused by name, in either context (base#1464)` | In a --depth 1 clone merge-base exits 0 and prints HEAD, which would be a false "none"; the shallow clone is refused by name before any rule. |
| `base: main-push on a root commit (no HEAD^1) is refused, rc 1 (base#1464)` | A root commit has no HEAD^1; diffing against nothing would read as "none" instead of naming the missing parent. |
| `override: a CONFIG_GEN_MUTATION_BASE that is not a commit is refused, rc 1 (base#1464)` | A mistyped override must not silently fall back to the context rule; the caller asked for a specific base and gets a refusal naming it. |
| `override: a CONFIG_GEN_MUTATION_BASE that is not an ancestor of HEAD is refused, rc 1 (base#1464)` | A base off HEAD's history would diff in unrelated changes (origin's other.go here) as if the PR had made them. |
| `base: a repository with no commit (unborn HEAD) is refused as ref=HEAD, rc 1 (base#1464)` | A repository with no commit has no HEAD to diff against; it is refused by name before any base rule runs, in either context. |
| `base: an origin/main with no common ancestor is refused as no_merge_base, rc 1 (base#1464)` | origin/main from an unrelated history (a re-created remote, a wrong fetch) has no merge-base with HEAD; merge-base exits 1 and printing an empty base would diff against nothing. |
| `context: a value other than pr or main-push is refused, rc 2 (base#1464)` | A misspelled context in a workflow must fail loudly, not pick a rule; each rule gives a wrong base in the other's checkout shape. |
| `context: an empty CONFIG_GEN_MUTATION_CONTEXT is refused, not defaulted (base#1464)` | Only an unset variable defaults; an empty one is a caller that meant to set something and did not, which ${X:-pr} would hide. |
| `repo: a directory that is not a Git repository is refused, rc 2 (base#1464)` | Every base rule needs Git history; a non-repository is a caller error (rc 2), distinct from an unreachable base (rc 1). |
| `usage: no <out-dir> is refused as missing_out, rc 2 (base#1464)` | Without an <out-dir> there is nowhere to publish; refusing by name keeps a caller from mistaking an empty run for a clean one. |
| `usage: a second positional argument is refused as extra_arg, rc 2 (base#1464)` | An extra argument is a caller that meant something else; it must be refused before anything is created at either path. |
| `usage: --repo without a value is refused as repo_value, rc 2 (base#1464)` | A bare --repo must not consume the <out-dir> as the repository or fall back to the current directory. |
| `usage: an unknown option is refused as unknown_option, rc 2 (base#1464)` | A misspelled option must not be taken as the <out-dir>, which would then be replaced whole. |
| `usage: an <out-dir> that is a file or a symlink is refused as out_not_dir, rc 2 (base#1464)` | Publication replaces <out-dir> whole; through a file or a symlink that would destroy something the script never created, so both are refused. |
| `manifest: a change outside the module gives exactly the header and none: no-go-change (base#1464)` | The positive none case: a PR that touches no Go file must say so explicitly, and untracked files outside the module must not count. |
| `manifest: a none marker beside a Go diff is refused as none_beside_diff, rc 1 (base#1464)` | The none marker is re-checked against the repository independently of the line builder, so a builder that drops lines is refused rather than written as none. The writer is called with an empty line set in a fixture whose module does differ from the base. |
| `manifest: a none marker beside an untracked module file is refused, rc 1 (base#1464)` | The none re-check has two halves: a tracked diff and an untracked module file. Here the module equals the base and only an untracked file differs, so only the untracked half can refuse. |
| `manifest: a rename keeps both paths as R100 under diff.renames=false (base#1464)` | A user's diff.renames=false splits a rename into D and A unless -M is passed; the fixture sets it, so the row does not lean on Git's default. |
| `manifest: a delete is a D line (base#1464)` | A deleted Go file still changes the generator; dropping D lines would turn a delete-only PR into a false "none". |
| `dirty: a staged edit is dirty=yes and an M line (base#1464)` | Local runs test the working tree, not HEAD; a staged edit must reach the manifest and mark the run dirty. |
| `dirty: an unstaged edit is dirty=yes and an M line (base#1464)` | An unstaged edit is the common local case; diffing the index alone would miss it and report the tree clean. |
| `dirty: a staged new file is dirty=yes and an A line (base#1464)` | A staged new file is in neither HEAD nor the base; only a diff against the working tree lists it as an add. |
| `dirty: an untracked file is dirty=yes and an A line after the diff lines (base#1464)` | git diff never shows an untracked file, so it is appended separately, after the diff lines, keeping the line order stable. |
| `hashes: visible.sha256 covers tracked and untracked module files, ignored.sha256 the ignored ones (base#1464)` | The hash files let the container check it sees the host's tree; an ignored file left out of both would hide a difference the build reads. |
| `paths: names with control bytes, quotes, backslashes and non-ASCII are listed and hashed (base#1464)` | The review's finding: under Git's default quoting a non-ASCII name came out of ls-files as an octal-escaped, double-quoted string, which is no file on disk, so the hash files silently left it out while the run succeeded. Paths are enumerated NUL-delimited and every path in all three files is spelled one way: as is, unless it holds a control byte, a quote or a backslash, which are C-quoted the way Git does with core.quotePath=false. The expected lines are written out literally. |
| `paths: the spelling does not depend on core.quotePath (base#1464)` | The spelling is the script's, not the caller's Git configuration: the same tree under core.quotePath=false gives byte-identical files. |
| `paths: an ignored file with a non-ASCII or tab name is hashed into ignored.sha256 (base#1464)` | An ignored file with an odd name is hashed into ignored.sha256 under the same spelling, not dropped. |
| `publish: a second invocation replaces the output directory whole (base#1464)` | A plain mv into an existing directory nests the new output inside the old one, and writing only the script's own files leaves stale ones beside them; the directory is replaced whole. |
| `publish: the mv shim is on the script's path; a success over an existing output is two renames (base#1464)` | Without the sanity row a green failure row could be a shim the script never reached. Over an existing output a successful publication is exactly two renames, aside and install, and gives the same manifest as an unshimmed run. |
| `publish: an install that fails after the aside restores the destination (base#1464)` | The review's blocking point. With the old output moved aside and the install rename failing, set -e alone exits with the destination gone and its bytes only in an anonymous .cgm-old.* directory. The backup must be put back: same bytes, same file list, same mode. |
| `publish: an aside that fails leaves the destination untouched (base#1464)` | If the first rename fails nothing has moved yet; the refusal must name that stage and leave the destination exactly as it was. |
| `publish: an install that fails with no previous output refuses and leaves nothing (base#1464)` | With no previous output there is nothing to restore; a failed install must still refuse by name and leave neither the destination nor any scratch behind. |
| `publish: an install and a restore that both fail keep the backup and name it (base#1464)` | When the restore fails too, the bytes must survive somewhere named: the backup is kept and the event says where. |

### test/bats/integration/config_gen_parity_spec.bats (6)

Every fixture `<name>.toml` in a parity corpus is one single-layer chain and
carries a sidecar `<name>.toml.expect` beside it, one line:

accept both engines accept; the JSON is byte-identical refuse both engines
refuse differs:<exception> the bridge accepts, config-gen refuses

script/test/config_gen_parity.sh <corpus-dir> runs both engines over each
fixture and compares the observed outcome with the sidecar. It fails, naming
the fixture, on a fixture with no sidecar, on an observed outcome that
differs from the sidecar, and on a chain the bridge refuses but config-gen
accepts. These specs drive it over scratch corpora and then over the real
one, so a divergence can never pass unnamed.

| Test | Description |
|------|-------------|
| `parity harness: a fixture with no .expect sidecar fails, naming it` | a fixture read with no stated expectation would be judged by whatever outcome a default picked; the harness must name it and fail. |
| `parity harness: declared accept but both engines refuse fails, naming it` | a sidecar declaring accept on a chain both engines refuse is a verdict that differs from its sidecar; it must fail naming the fixture. |
| `parity harness: declared refuse but both engines accept fails, naming it` | the opposite direction: declared refuse on a chain both engines accept must also fail, or a stale refuse sidecar would hide an accepted chain. |
| `parity harness: a divergence declared as accept fails, naming it` | differs:unknown-key declares the bridge accepts and config-gen refuses. The bridge answers {"deploy": {"bogus": 1}} rc 0 for this chain (observed), so the declaration is stated wrongly here as accept and the harness must report the divergence instead of passing it. |
| `parity harness: every sidecar matching its observed outcome passes` | the control for the failures above: sidecars that match what both engines do (accept, refuse, differs:unknown-key) pass silently, so the failures are the rule firing and not a harness that refuses everything. |
| `parity harness: the s8 corpus passes, every file carrying its sidecar` | the same harness over the real s8 corpus, so a fixture added without a sidecar, or one whose verdict drifts from its sidecar, fails here. |

### test/bats/integration/config_gen_s43_arg_user_basic_golden_spec.bats (7)

before any Go migration exists, the shell apply_migrations with
_MIGRATIONS=( arg_user ) is the oracle; the Go side must match byte for
byte. Shared generator: s43_arg_user_helper.bash.

| Test | Description |
|------|-------------|
| `s43 arg_user golden: bare` | a bare ARG USER is warned about (line 5) after a literal-default one (line 2). |
| `s43 arg_user golden: alias_root` | two ARG USER="${USER_NAME}" aliases are each warned about as may-run-as-root. |
| `s43 arg_user golden: unrelated` | ARG USERLAND / ARG USER_NAME are not ARG USER; no warning. |
| `s43 arg_user golden: bare events golden equals the issue's literal events` | the issue gives the bare events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 arg_user golden: unrelated events golden is the single none-matched report` | the unrelated case has no warning, only the report event. |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty. |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | each case has exactly one fixture and exactly three goldens. |

### test/bats/integration/config_gen_s43_arg_user_continuation_golden_spec.bats (6)

before any Go migration exists, the shell apply_migrations with
_MIGRATIONS=( arg_user ) is the oracle; the Go side must match byte for
byte. Shared generator: s43_arg_user_helper.bash.

| Test | Description |
|------|-------------|
| `s43 arg_user golden: continuation` | a backslash continuation around ARG USER warns at lines 4 (bare) and 7 (root). |
| `s43 arg_user golden: multiname` | continued declarations and USER as a later name in a multi-name ARG each warn at the line the ARG instruction starts on. |
| `s43 arg_user golden: escape_directive` | a "# escape=`" directive moves the continuation character; an unclosed quote in the default is unreadable and gets the may-run-as-root notice. |
| `s43 arg_user golden: continuation events golden equals the issue's literal events` | the issue gives the continuation events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty. |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | each case has exactly one fixture and exactly three goldens. |

### test/bats/integration/config_gen_s43_arg_user_edge_golden_spec.bats (10)

| Test | Description |
|------|-------------|
| `s43 arg_user edge golden: bom_arg` | - |
| `s43 arg_user edge golden: bom_escape` | - |
| `s43 arg_user edge golden: cr_formfeed` | - |
| `s43 arg_user edge golden: unicode_ws` | - |
| `s43 arg_user edge golden: onbuild` | - |
| `s43 arg_user edge golden: unclosed_quote` | - |
| `s43 arg_user edge golden: unclosed_expansion` | - |
| `s43 arg_user edge golden: bom_arg events golden equals the issue's literal events` | - |
| `s43 arg_user edge golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | - |
| `s43 arg_user edge golden: every case has one fixture and exactly its three goldens` | - |

### test/bats/integration/config_gen_s43_arg_user_heredoc_golden_spec.bats (7)

| Test | Description |
|------|-------------|
| `s43 arg_user golden: heredoc` | - |
| `s43 arg_user golden: heredoc_numeric` | - |
| `s43 arg_user golden: heredoc_literal` | - |
| `s43 arg_user golden: heredoc_escape_term` | - |
| `s43 arg_user golden: heredoc events golden equals the issue's literal events` | - |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | - |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | - |

### test/bats/integration/config_gen_s43_arg_user_long_golden_spec.bats (6)

| Test | Description |
|------|-------------|
| `s43 arg_user golden: long_split3` | - |
| `s43 arg_user golden: long_linepair` | - |
| `s43 arg_user golden: long_split45` | - |
| `s43 arg_user golden: long_split3 events golden equals the issue's literal events` | - |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | - |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | - |

### test/bats/integration/config_gen_s43_arg_user_parser_golden_spec.bats (9)

| Test | Description |
|------|-------------|
| `s43 arg_user golden: crlf` | - |
| `s43 arg_user golden: escaped_quote` | - |
| `s43 arg_user golden: join_nospace` | - |
| `s43 arg_user golden: unknown_directive` | - |
| `s43 arg_user golden: crlf events golden equals the issue's literal events` | - |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | - |
| `s43 arg_user golden: crlf fixture keeps carriage returns` | - |
| `s43 arg_user golden: every fixture equals the bytes its source unit test writes` | - |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | - |

### test/bats/integration/config_gen_s43_arg_user_scope_golden_spec.bats (10)

before any Go migration exists, the shell apply_migrations with
_MIGRATIONS=( arg_user ) is the oracle; the Go side must match byte for
byte. Shared generator: s43_arg_user_helper.bash.

| Test | Description |
|------|-------------|
| `s43 arg_user golden: parent_inherit` | a bare ARG USER in a stage whose parent declares none, after a USER_NAME-default one. |
| `s43 arg_user golden: case_from` | lower-case `from` still opens a stage. |
| `s43 arg_user golden: global_user_name` | a global (pre-FROM) ARG USER_NAME changes which stage lines are warned. |
| `s43 arg_user golden: sibling_stage` | a sibling stage's ARG USER does not leak into this stage. |
| `s43 arg_user golden: inherited_stage` | a stage inheriting from a stage that declares ARG USER. |
| `s43 arg_user golden: decl_order` | declaration order of USER_NAME vs ARG USER. |
| `s43 arg_user golden: quoting` | quoting variants of the USER_NAME default. |
| `s43 arg_user golden: parent_inherit events golden equals the issue's literal events` | the issue gives parent_inherit's warnings as 4:root 6:bare; pin the events as literals so a wrong golden cannot pass by being regenerated the same way. |
| `s43 arg_user golden: dockerfile goldens equal their fixtures and files goldens are 0 bytes` | arg_user only reports, never rewrites: dockerfile golden == fixture, .files empty. |
| `s43 arg_user golden: every case has one fixture and exactly its three goldens` | each case has exactly one fixture and exactly three goldens. |

### test/bats/integration/config_gen_s43_bringup_golden_spec.bats (9)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_bringup_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line: <body> TAB <display> bringup_residue reads
script/entrypoint.sh next to the Dockerfile, so a case may also have
s43_bringup_<case>.entrypoint.sh, copied to script/entrypoint.sh in the
scratch directory. The Dockerfile is run as the relative path `Dockerfile`.
The prefix is s43_bringup_ (corpus basenames must be unique).

| Test | Description |
|------|-------------|
| `s43 bringup golden: exec in the bringup is advised` | a surviving exec in the bringup fires mid-source (advisory only). |
| `s43 bringup golden: a re-sourced helper is advised` | a re-sourced orchestrator helper runs twice (advisory only). |
| `s43 bringup golden: a clean bringup is silent` | a clean bringup is the steady state, no advisory. |
| `s43 bringup golden: no bringup file is silent` | no bringup file at all is a supported shape, no advisory. |
| `s43 bringup golden: exec events golden equals the issue's literal events` | the issue gives the exec events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 bringup golden: plumb events golden equals the issue's literal events` | the issue gives the plumb events as literals. |
| `s43 bringup golden: clean and nobring events goldens equal the issue's literal` | clean and nobring report no match, a single line each. |
| `s43 bringup golden: nothing is rewritten in any case` | the migration is warn-only, so every .files golden is 0 bytes and every .dockerfile golden is the fixture bytes. |
| `s43 bringup golden: every fixture has exactly its three goldens and no extra` | each bringup fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_explicit_copy_golden_spec.bats (9)

Before any Go migration exists, the shell `_migrate_explicit_copy_detect` /
`_migrate_explicit_copy_apply`
(dist/script/docker/lib/dockerfile_migrate.sh) are the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_ecopy_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after detect && apply .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> (0 bytes when
nothing was reported) The fixture is run as the relative path `Dockerfile`
in a scratch directory. The prefix is s43_ecopy_ so basenames stay unique
across the corpus.

| Test | Description |
|------|-------------|
| `s43 ecopy golden: single-line explicit COPY is dropped` | the single-line explicit COPY is dropped, the lib dir COPY stays. |
| `s43 ecopy golden: multi-line backslash COPY block is dropped` | the backslash-continued COPY block is dropped as a whole. |
| `s43 ecopy golden: lib and wrapper dir COPYs are unchanged` | lib and wrapper/*.sh dir COPYs need no rewrite. |
| `s43 ecopy golden: single dockerfile golden equals the issue's literal` | the issue gives the single-line result: the explicit COPY is gone and the lib COPY is kept. |
| `s43 ecopy golden: multi dockerfile golden equals the issue's literal` | the issue gives the multi-line result: whole block gone, lib kept. |
| `s43 ecopy golden: rewritten cases report one dockerfile_patched event` | a rewrite reports dockerfile_patched exactly once. |
| `s43 ecopy golden: rewritten cases record the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 ecopy golden: noop case detect fails and leaves no trace` | detect fails on the noop shape, so nothing is rewritten, recorded or reported and the Dockerfile bytes equal the fixture. |
| `s43 ecopy golden: every fixture has exactly its three goldens and no extra` | each ecopy fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_flat_to_dist_golden_spec.bats (12)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_flat_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory. The prefix is
s43_flat_, not s43_migrate_ (that is the base#2055 partition).

| Test | Description |
|------|-------------|
| `s43 flat golden: lint lib/wrapper COPYs are rewritten` | the flat lint-stage lib/wrapper COPYs are rewritten to .base/dist/. |
| `s43 flat golden: config COPY is rewritten` | the flat config COPY is rewritten, flags and destination unchanged. |
| `s43 flat golden: mixed two-stage Dockerfile is rewritten` | two stages are both rewritten and the blank line between them is kept. |
| `s43 flat golden: dist layout is unchanged` | an already-dist layout is the fixed point, nothing is rewritten. |
| `s43 flat golden: lint, config and mixed events goldens equal the issue's event A` | the issue gives event A as literals; pin them so a wrong golden cannot pass by being regenerated the same way. Cases lint, config, mixed share it. |
| `s43 flat golden: lint dockerfile golden equals the issue's literal` | the issue gives the lint Dockerfile result as a literal. |
| `s43 flat golden: config dockerfile golden equals the issue's literal` | only the source changes; --chown/--chmod flags and destination stay. |
| `s43 flat golden: mixed dockerfile golden equals the issue's literal` | both stages are rewritten and the blank line separator survives. |
| `s43 flat golden: rewritten cases' files goldens are the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 flat golden: dist files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event (event B). |
| `s43 flat golden: dist dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 flat golden: every fixture has exactly its three goldens and no extra` | each flat fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_from_golden_spec.bats (14)

Before any Go parser exists, the shell `_dockerfile_stage_from_line`
(dist/script/docker/lib/stage.sh) is the oracle for which FROM lines are
accepted. Each
dockerfile/config-gen/testdata/corpus/s43/s43_from_<case>.Dockerfile holds
exactly one FROM-relevant line plus optional lint-allow comment lines. Its
goldens in testdata/golden/s43/ are s43_from_<case>.stages (stdout of
`_parse_dockerfile_stages`, empty output is a 0-byte file) and
s43_from_<case>.hash (`_compute_dockerfile_hash` plus a trailing newline).
The Go side must later match these byte for byte. The spec regenerates both
from the shell and compares them with the goldens, and a partition check
keeps fixtures and goldens one-to-one.

| Test | Description |
|------|-------------|
| `s43 from golden: plain lists runtime` | the plain `FROM <image> AS <stage>` form is accepted. |
| `s43 from golden: platform lists runtime` | one --flag=value before the image is accepted. |
| `s43 from golden: multiflag lists runtime` | several flags before the image are accepted. |
| `s43 from golden: lower rejects lowercase as` | a lowercase `as` is not accepted. |
| `s43 from golden: comment rejects a commented FROM` | a commented FROM is not accepted. |
| `s43 from golden: bare rejects a junk word` | an extra word between the image and AS is not accepted. |
| `s43 from golden: inline rejects an inline comment` | an inline comment before AS is not accepted. |
| `s43 from golden: flagimage rejects a flag as image` | a flag standing in for the image is not accepted. |
| `s43 from golden: indented rejects leading spaces` | an indented FROM is not accepted. |
| `s43 from golden: copyfrom rejects COPY --from` | COPY --from is not a FROM line. |
| `s43 from golden: accepted cases carry the issue's hash literals` | the issue's table gives the expected hashes; pin them as literals so a wrong golden cannot pass by being regenerated the same way. |
| `s43 from golden: rejected cases hash to the empty sha256 with a 0-byte stages` | every rejected case hashes to the empty-string sha256 and lists no stage. |
| `s43 from golden: accepted cases list runtime` | accepted cases list exactly the stage runtime. |
| `s43 from golden: every fixture has exactly one .stages and one .hash and no extra` | a fixture missing a .stages or .hash golden, or a golden with no fixture, must fail the spec so the corpus cannot drift from its goldens. |

### test/bats/integration/config_gen_s43_hadolint_dl3007_golden_spec.bats (8)

| Test | Description |
|------|-------------|
| `s43 hadolint dl3007 golden: latest is pinned` | - |
| `s43 hadolint dl3007 golden: pinned keeps its tag` | - |
| `s43 hadolint dl3007 golden: latest events golden equals the issue's literal events` | - |
| `s43 hadolint dl3007 golden: latest dockerfile golden equals the issue's literal` | - |
| `s43 hadolint dl3007 golden: pinned dockerfile golden equals the issue's literal` | - |
| `s43 hadolint dl3007 golden: both cases have files Dockerfile and the same events` | - |
| `s43 hadolint dl3007 golden: latest alpine tag equals ARG ALPINE_VERSION` | - |
| `s43 hadolint dl3007 golden: every fixture has exactly its three goldens and no extra` | - |

### test/bats/integration/config_gen_s43_hadolint_dl3066_golden_spec.bats (11)

| Test | Description |
|------|-------------|
| `s43 hadolint dl3066 golden: insert adds a pragma line above USER root` | - |
| `s43 hadolint dl3066 golden: merge extends the existing pragma` | - |
| `s43 hadolint dl3066 golden: nonroot is unchanged` | - |
| `s43 hadolint dl3066 golden: current is unchanged` | - |
| `s43 hadolint dl3066 golden: insert dockerfile golden equals the issue's literal` | - |
| `s43 hadolint dl3066 golden: merge dockerfile golden equals the issue's literal` | - |
| `s43 hadolint dl3066 golden: rewritten cases have the literal two events and files golden` | - |
| `s43 hadolint dl3066 golden: no-op cases are byte-identical with a 0-byte files golden and the literal event` | - |
| `s43 hadolint dl3066 golden: nonroot fixture is the three non-root USER lines` | - |
| `s43 hadolint dl3066 golden: current fixture carries the insert and merge results` | - |
| `s43 hadolint dl3066 golden: every fixture has exactly its three goldens and no extra` | - |

### test/bats/integration/config_gen_s43_hadolint_golden_spec.bats (16)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_hadolint_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory. The prefix is
s43_hadolint_, which does not collide with s43_migrate_ or s43_wcopy_
(internal/testcorpus wants unique basenames).

| Test | Description |
|------|-------------|
| `s43 hadolint golden: pin_latest is rewritten` | DL3007 pins :latest of bats/bats and alpine; DL4006 adds the SHELL line. |
| `s43 hadolint golden: useradd_mid is rewritten` | DL3046 adds -l to a useradd with options before -u. |
| `s43 hadolint golden: useradd_usermod leaves usermod -l alone` | only useradd gets -l; the usermod -l on the same line stays. |
| `s43 hadolint golden: cd_lint gets a DL3003 pragma` | DL3003 pragma above each `RUN cd /lint`, same indent, echo line untouched. |
| `s43 hadolint golden: pip_r is rewritten` | DL3042 adds --no-cache-dir to pip install. |
| `s43 hadolint golden: from_param gets a DL3006 pragma` | DL3006 pragma above each parameterised FROM. |
| `s43 hadolint golden: user_root_pragma extends the pragma` | an existing DL3002 pragma above USER root is extended with DL3066. |
| `s43 hadolint golden: user_other is unchanged` | non-root USER lines are the fixed point, nothing is rewritten. |
| `s43 hadolint golden: pin_latest events golden equals the issue's literal events` | the issue gives the rewritten pin_latest events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 hadolint golden: pin_latest dockerfile golden equals the issue's literal` | the issue gives the pin_latest Dockerfile as a literal. |
| `s43 hadolint golden: rewritten cases have the single path Dockerfile as files golden` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 hadolint golden: useradd_usermod dockerfile golden equals the issue's literal` | the issue gives the useradd_usermod result: only useradd gets -l. |
| `s43 hadolint golden: user_root_pragma dockerfile golden equals the issue's literal` | the issue gives the user_root_pragma result. |
| `s43 hadolint golden: user_other files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event, dockerfile == fixture. |
| `s43 hadolint golden: user_other dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 hadolint golden: every fixture has exactly its three goldens and no extra` | each hadolint fixture has exactly the three goldens and no golden lacks a fixture; the case set is exactly the eight the issue lists. |

### test/bats/integration/config_gen_s43_harness_golden_spec.bats (11)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) with migration 0
(downstream_to_dist) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_migrate_<case>.Dockerfile has
three goldens under testdata/golden/s43/: .dockerfile the Dockerfile bytes
after apply_migrations .files `migrated_files` stdout (one path per line; 0
bytes when nothing was rewritten) .events one projected event per line, tab
separated: <body> TAB <display> [TAB matched=.. TAB available=.. TAB
names=.. TAB rewritten=..]; no timestamp, code.filepath, code.lineno or
thread.id (they change on every run) The spec regenerates all three from the
shell under LOG_FORMAT=json and compares them byte for byte. The fixture is
run as the relative path `Dockerfile` inside a scratch directory, so the
path in `.files` is stable. A partition check keeps fixtures and goldens
one-to-one-to-one.

| Test | Description |
|------|-------------|
| `s43 migrate golden: lint rewrites both COPY sources` | two lint COPY lines are rewritten, the rest of the file is untouched. |
| `s43 migrate golden: run rewrites COPY and RUN lines` | sed is global, so a RUN line is rewritten too, not only COPY. |
| `s43 migrate golden: current is unchanged and reports 0 matched` | an already-current Dockerfile is left byte for byte and nothing is reported rewritten. |
| `s43 migrate golden: lint events golden equals the issue's literal events` | the issue's table gives the lint events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 migrate golden: run events golden is byte-identical to lint events` | the run fixture shares the lint events (issue table). |
| `s43 migrate golden: lint and run files goldens are the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 migrate golden: current files golden is 0 bytes and events literal` | a no-op run is a 0-byte .files and a single report event. |
| `s43 migrate golden: current dockerfile golden equals its fixture` | the current fixture is the idempotent end state, so its golden equals the fixture. |
| `s43 migrate golden: rewritten goldens hold no .base/downstream/` | no .base/downstream/ may survive in a rewritten golden, and the rewritten COPY source is the dist path from the issue. |
| `s43 migrate golden: a missing Dockerfile skips with one event and no files` | a missing Dockerfile is not an error; the Go side needs rc 0, no migrated files and the one skip event. |
| `s43 migrate golden: every fixture has exactly its three goldens and no extra` | each migrate fixture must have exactly the three goldens and no golden may lack a fixture, so the corpus cannot drift. |

### test/bats/integration/config_gen_s43_logging_rename_golden_spec.bats (11)

Before any Go migration exists, the shell `_migrate_logging_rename_detect` /
`_migrate_logging_rename_apply`
(dist/script/docker/lib/dockerfile_migrate.sh) are the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_logrn_<case>.Dockerfile has
these goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after detect && apply .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> .entrypoint
script/entrypoint.sh after apply; only for a case that has a
s43_logrn_<case>.entrypoint.sh fixture The fixture is run as the relative
path `Dockerfile` in a scratch directory; its entrypoint fixture is copied
to script/entrypoint.sh beside it.

| Test | Description |
|------|-------------|
| `s43 logrn golden: copy case is rewritten` | the Dockerfile COPY alone is renamed (no sibling entrypoint). |
| `s43 logrn golden: entry case is rewritten` | with a sibling entrypoint both files are healed. |
| `s43 logrn golden: new case is unchanged` | already on the new name and no entrypoint, detect is false, bytes unchanged. |
| `s43 logrn golden: partial case heals only the entrypoint` | partial migration heals only the entrypoint. |
| `s43 logrn golden: copy dockerfile golden equals the issue's literal` | the issue gives the rewritten COPY line as a literal. |
| `s43 logrn golden: entry entrypoint golden equals the issue's literal` | the issue gives the rewritten source line as a literal. |
| `s43 logrn golden: entry events are entrypoint_patched then dockerfile_patched` | the issue gives the event order: entrypoint first, then Dockerfile. |
| `s43 logrn golden: copy events are only dockerfile_patched` | copy-only emits just dockerfile_patched. |
| `s43 logrn golden: new goldens are empty and the dockerfile equals its fixture` | the new-name case is a no-op: no events, no files, dockerfile == fixture. |
| `s43 logrn golden: partial keeps the dockerfile bytes and emits only entrypoint_patched` | partial leaves the Dockerfile bytes and emits only entrypoint_patched. |
| `s43 logrn golden: every fixture has exactly its goldens and no extra` | each logrn fixture has exactly its goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_nounset_source_golden_spec.bats (12)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. The oracle is
the shell after base#2153 (fix of base#2149): the `set +u` scope is tracked,
comment-only lines are not wrapped. Every
dockerfile/config-gen/testdata/corpus/s43/s43_nounset_<case>.Dockerfile has
a sibling s43_nounset_<case>.entrypoint.sh input, and four goldens under
testdata/golden/s43/: .dockerfile the Dockerfile bytes after
apply_migrations .entrypoint the script/entrypoint.sh bytes after
apply_migrations .files `migrated_files` stdout (0 bytes when nothing was
rewritten) .events one projected event per line, tab separated: <body> TAB
<display> [TAB matched=.. TAB available=.. TAB names=.. TAB rewritten=..]
The inputs are copied to `Dockerfile` and `script/entrypoint.sh` in a
scratch directory and run as relative paths (same approach as base#2057).

| Test | Description |
|------|-------------|
| `s43 nounset golden: bare source is wrapped` | bare source gets set +u before the shellcheck directive and set -u after. |
| `s43 nounset golden: guarded source is unchanged` | an already guarded source is the fixed point, nothing is rewritten. |
| `s43 nounset golden: mixed wraps only the unguarded source` | only the unguarded second source is wrapped; the first group stays. |
| `s43 nounset golden: orchestrator entrypoint source is wrapped` | with an orchestrator ENTRYPOINT and no set -u, the first line is wrapped. |
| `s43 nounset golden: bare events golden equals the issue's literal events` | the issue gives the bare events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 nounset golden: bare entrypoint golden equals the issue's literal` | the issue gives the bare entrypoint result as a literal. |
| `s43 nounset golden: bare files golden is ./script/entrypoint.sh` | the bare case records the rewritten script as ./script/entrypoint.sh. |
| `s43 nounset golden: guarded files golden is 0 bytes and events literal` | the guarded fixed point: 0-byte .files, one report event, entrypoint == input. |
| `s43 nounset golden: guarded entrypoint golden equals its input` | nothing is rewritten for guarded, so the entrypoint golden is the input bytes. |
| `s43 nounset golden: mixed and orch events and files goldens equal bare's` | mixed and orch end with the same event/files shape as bare. |
| `s43 nounset golden: every dockerfile golden equals its fixture` | this migration never changes the Dockerfile, so every .dockerfile golden is the fixture bytes. |
| `s43 nounset golden: every fixture has exactly its four goldens and no extra` | each nounset fixture has exactly its four goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_orchestrator_golden_spec.bats (9)

Before any Go migration exists, the shell
`_migrate_entrypoint_orchestrator_detect` / `_apply`
(dist/script/docker/lib/dockerfile_migrate.sh) are the oracle. This
migration only notifies, it never rewrites. Every case under
dockerfile/config-gen/testdata/corpus/s43/ is a pair:
s43_orch_<case>.Dockerfile copied to <scratch>/Dockerfile
s43_orch_<case>.entrypoint.sh copied to <scratch>/script/entrypoint.sh and
has four goldens under testdata/golden/s43/: .dockerfile the Dockerfile
bytes after apply (identical to the input) .files `migrated_files` stdout (0
bytes in every case) .events one event per line, <body> TAB <display> (empty
when no apply) .detect the detect exit status, 0 or 1 apply is only called
when detect returns 0, as apply_migrations does.

| Test | Description |
|------|-------------|
| `s43 orch golden: old model is noticed and nothing is rewritten` | the pre-orchestrator model is noticed: detect 0, one advisory, no rewrite. |
| `s43 orch golden: migrated repo is silent` | an already migrated repo is silent. |
| `s43 orch golden: commented ENTRYPOINT is silent` | a commented ENTRYPOINT is not the live model. |
| `s43 orch golden: unrelated ENTRYPOINT is silent` | an unrelated ENTRYPOINT is not this model. |
| `s43 orch golden: old events golden is one advisory line` | the issue pins the old case as one advisory event whose display says nothing was changed; a wrong golden cannot pass by being regenerated alike. |
| `s43 orch golden: detect goldens are 0 for old and 1 otherwise` | detect exit codes are 0 for old and 1 for the other three (issue table). |
| `s43 orch golden: files goldens are 0 bytes, silent events are 0 bytes` | every .files golden is 0 bytes, and the silent cases have empty events. |
| `s43 orch golden: dockerfile goldens equal their fixtures` | the notice rewrites nothing, so every .dockerfile golden is its fixture. |
| `s43 orch golden: every fixture has exactly its four goldens and no extra` | each orch fixture has exactly its four goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_pip_helper_golden_spec.bats (22)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_pip_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2057):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] Two differences
from base#2057: - sidecar: the scratch directory always gets config/; an
optional s43_pip_<case>.requirements is copied to
config/pip/requirements.txt. - events: dockerfile_patched /
dockerfile_unchanged are _log_warn lines on stderr, only the report is on
stdout, so stdout and stderr are merged (2>&1) and the emit order is the
event order. The fixture is run as the relative path `Dockerfile` in a
scratch directory. The prefix is s43_pip_, not s43_migrate_ (that is the
base#2055 partition).

| Test | Description |
|------|-------------|
| `s43 pip golden: absent requirements drops the pip block` | no requirements file, so the pip block (comment + RUN) is dropped. |
| `s43 pip golden: placeholder requirements drops the pip block` | a comment-only requirements file counts as a placeholder, so the block is dropped. |
| `s43 pip golden: real requirements keeps the pip line` | a real requirement keeps the pip line, nothing is rewritten. |
| `s43 pip golden: no pip line matches nothing` | a Dockerfile with no pip line matches nothing. |
| `s43 pip golden: pip line closing a continued RUN is kept` | a pip line closing a backslash-continued RUN is kept, a line delete would break the RUN (base#2331). |
| `s43 pip golden: pip line opening a continued RUN is kept` | a pip line opening a backslash-continued RUN is kept, a line delete would break the RUN (base#2331). |
| `s43 pip golden: continued-RUN events goldens equal the issue's literal events` | the issue gives the kept-line events as literals for both continuation shapes; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 pip golden: continued-RUN files goldens are 0 bytes and dockerfiles equal their fixtures` | nothing is rewritten, so .files is 0 bytes and the dockerfile golden is the fixture bytes. |
| `s43 pip golden: ARG-redirected CONFIG_SRC keeps the pip line` | - |
| `s43 pip golden: setup.toml-redirected CONFIG_SRC keeps the pip line` | - |
| `s43 pip golden: missing config directory keeps the pip line` | - |
| `s43 pip golden: CONFIG_SRC-redirect and noconfig events goldens equal the issue's literal events` | - |
| `s43 pip golden: CONFIG_SRC-redirect and noconfig files goldens are 0 bytes and dockerfiles equal their fixtures` | - |
| `s43 pip golden: absent events golden equals the issue's literal events` | the issue gives the dropped-block events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 pip golden: absent dockerfile golden equals the issue's literal` | the issue gives the Dockerfile after the drop as a literal. |
| `s43 pip golden: absent files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 pip golden: placeholder goldens are byte-identical to absent goldens` | the comment-only requirements ends in the same state as the absent one. |
| `s43 pip golden: real events golden equals the issue's literal events` | real requirements are an unchanged warn plus a 0-rewritten report, the issue gives them as literals. |
| `s43 pip golden: real files golden is 0 bytes and dockerfile equals its fixture` | nothing is rewritten, so .files is 0 bytes and the dockerfile golden is the fixture bytes. |
| `s43 pip golden: noline events golden is the single none report` | no pip line is a no-op: one report event with names=none. |
| `s43 pip golden: noline files golden is 0 bytes and dockerfile equals its fixture` | nothing is rewritten, so .files is 0 bytes and the dockerfile golden is the fixture bytes. |
| `s43 pip golden: every fixture has exactly its three goldens and no extra` | each pip fixture has exactly the three goldens, no golden or sidecar lacks a fixture. Driven by the fixture list so later fixtures do not break it. |

### test/bats/integration/config_gen_s43_repo_smoke_copy_golden_spec.bats (15)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_rsc_<case>.Dockerfile has a
.tree side file and three goldens under testdata/golden/s43/ (same shape as
base#2057): .dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] repo_smoke_copy
depends on the test/bats/smoke/ folders present in the repo, so <case>.tree
lists them: one relative path per line, a trailing `/` is an empty
directory, anything else an empty file (parents are created). The scratch
directory is built from the tree, the fixture is copied there as
`Dockerfile`, and apply_migrations runs on that relative path. stdout and
stderr go to one raw event file, so the event order is the output order.

| Test | Description |
|------|-------------|
| `s43 rsc golden: wholesale COPY becomes shared + per-stage COPYs` | `COPY test/smoke/` is replaced by one COPY per stage folder, shared first. |
| `s43 rsc golden: stage without its own folder gets only shared` | a stage with no folder of its own gets only the shared line. |
| `s43 rsc golden: shipped .base path is handled by smoke_copy` | `.base/test/smoke/` belongs to smoke_copy, not repo_smoke_copy. |
| `s43 rsc golden: per-stage form is unchanged` | the per-stage form is the fixed point, nothing is rewritten. |
| `s43 rsc golden: hand-listed COPY paths are remapped` | a hand-listed spec path is mapped to the folder that holds the file. |
| `s43 rsc golden: retired spec found nowhere reports manual fix` | a retired spec found in no folder needs a manual fix, stderr event first. |
| `s43 rsc golden: wholesale events golden equals the issue's literal events` | the issue gives the wholesale events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 rsc golden: wholesale dockerfile golden equals the issue's literal` | the issue gives the wholesale Dockerfile as a literal. |
| `s43 rsc golden: wholesale files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 rsc golden: shared and hand .files/.events equal wholesale's` | the issue says shared and hand share case 1's .files and .events. |
| `s43 rsc golden: shipped events literal` | the shipped case is reported under smoke_copy (#928), not repo_smoke_copy. |
| `s43 rsc golden: idem files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event, dockerfile == fixture. |
| `s43 rsc golden: idem and manual dockerfile goldens equal their fixtures` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 rsc golden: manual events literal and files golden is 0 bytes` | the manual case reports the stderr event first, then the report. |
| `s43 rsc golden: every fixture has its tree and three goldens and no extra` | each rsc fixture has a .tree and exactly the three goldens, and no golden or tree lacks a fixture. |

### test/bats/integration/config_gen_s43_runtime_dir_copy_golden_spec.bats (16)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_rdcopy_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2055):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory. The prefix is
s43_rdcopy_, not s43_migrate_ (that is the base#2055 partition).
apply_migrations is the driver, so every event the dispatcher reports is
captured; the warning goes to fd 2, hence 2>&1 into the raw event file.

| Test | Description |
|------|-------------|
| `s43 rdcopy golden: three per-file COPYs collapse` | the three per-file helper COPYs collapse into one directory COPY. |
| `s43 rdcopy golden: a pre-dist subset collapses` | a subset in any order at the pre-dist path collapses (flat_to_dist first). |
| `s43 rdcopy golden: one dir COPY per stage` | one dir COPY per stage that had a helper COPY. |
| `s43 rdcopy golden: two helpers on one statement collapse` | a statement hand-listing two helpers collapses to one source. |
| `s43 rdcopy golden: a relocated destination is preserved` | a hand-relocated destination is preserved. |
| `s43 rdcopy golden: commented COPYs are collapsed` | the commented runtime-stage scaffold is rewritten too. |
| `s43 rdcopy golden: an already-collapsed dir COPY is unchanged` | the already-collapsed dir COPY is the fixed point. |
| `s43 rdcopy golden: a continued statement is declined with a warning` | a backslash-continued statement is declined with a manual-fix warning. |
| `s43 rdcopy golden: the real consumer shape is healed` | the shape the real consumers carry (flat path, logging.sh per stage). |
| `s43 rdcopy golden: three dockerfile golden equals the literal` | the three-COPY collapse is a worked literal from the unit spec. |
| `s43 rdcopy golden: three events golden equals the literal events` | one patch event then the dispatcher report, each a worked literal. |
| `s43 rdcopy golden: three files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 rdcopy golden: reloc dockerfile golden keeps /opt/base/` | the relocated destination survives as /opt/base/. |
| `s43 rdcopy golden: continued dockerfile golden equals its fixture, with the warning event` | the continued statement is left byte-for-byte and the warning is reported. |
| `s43 rdcopy golden: collapsed goldens are the fixed point` | the fixed point is a no-op: 0-byte .files, dockerfile == fixture. |
| `s43 rdcopy golden: every fixture has exactly its three goldens and no extra` | each rdcopy fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_runtime_moved_files_golden_spec.bats (11)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_rmove_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2055):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory. The prefix is
s43_rmove_, not s43_migrate_ (that is the base#2055 partition; s43_wcopy_ is
base#2057).

| Test | Description |
|------|-------------|
| `s43 rmove golden: smoke.sh source is rewritten` | smoke.sh named in a commented COPY is rewritten too. |
| `s43 rmove golden: entrypoint.sh source is rewritten` | entrypoint.sh at the pre-dist path goes through flat_to_dist, then this migration. |
| `s43 rmove golden: whole-directory COPY is unchanged` | a whole-directory COPY names neither file, nothing is rewritten. |
| `s43 rmove golden: smoke events golden equals the issue's literal events` | the issue gives event A as literals. |
| `s43 rmove golden: entry events golden equals the issue's literal events` | the issue gives event B as literals (flat_to_dist first). |
| `s43 rmove golden: smoke dockerfile golden equals the issue's literal` | the issue gives the rewritten second lines as literals. |
| `s43 rmove golden: entry dockerfile golden equals the issue's literal` | the issue gives the entry Dockerfile as a literal. |
| `s43 rmove golden: rewritten cases' files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 rmove golden: dist files golden is 0 bytes and events literal` | event C, 0-byte .files, dockerfile == fixture. |
| `s43 rmove golden: dist dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 rmove golden: every fixture has exactly its three goldens and no extra` | each rmove fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_sc1090_golden_spec.bats (13)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh, _migrate_sc1090_detect /
_migrate_sc1090_apply) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_sc1090_<case>.Dockerfile has a
sibling s43_sc1090_<case>.entrypoint.sh and four goldens under
testdata/golden/s43/ (same shape as base#2057, plus .entrypoint.sh):
.dockerfile the Dockerfile bytes after apply_migrations .entrypoint.sh the
script/entrypoint.sh bytes after apply_migrations .files `migrated_files`
stdout (0 bytes when nothing was rewritten) .events one projected event per
line, tab separated: <body> TAB <display> [TAB matched=.. TAB available=..
TAB names=.. TAB rewritten=..] The fixture is run as the relative path
`Dockerfile` in a scratch directory with the entrypoint copied to
script/entrypoint.sh.

| Test | Description |
|------|-------------|
| `s43 sc1090 golden: patch case is rewritten` | a SC1091-only disable line is widened to SC1090,SC1091. |
| `s43 sc1090 golden: done case is unchanged` | an entrypoint already carrying SC1090,SC1091 is the fixed point. |
| `s43 sc1090 golden: indent case keeps its whitespace` | leading / inner / trailing whitespace of the directive line is preserved. |
| `s43 sc1090 golden: patch events golden equals the issue's literal events` | the issue gives the patch events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 sc1090 golden: patch entrypoint golden equals the issue's literal` | the issue gives the patched entrypoint as a literal. |
| `s43 sc1090 golden: patch entrypoint fixture equals the issue's literal input` | the patch input is the issue's literal three lines. |
| `s43 sc1090 golden: patch files golden is the single entrypoint path` | the issue gives the patch files output as the single path ./script/entrypoint.sh. |
| `s43 sc1090 golden: done files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event. |
| `s43 sc1090 golden: done entrypoint golden equals its fixture` | nothing is rewritten, so the done entrypoint golden is the fixture bytes. |
| `s43 sc1090 golden: indent files and events goldens equal the patch ones` | the indent case has the same files / events as patch (issue item 3). |
| `s43 sc1090 golden: indent entrypoint golden line 2 keeps its spaces` | the issue gives the indent line with its exact spaces. |
| `s43 sc1090 golden: dockerfile fixtures and goldens are the one FROM line` | every case's Dockerfile is the single line `FROM busybox AS devel` and migration 6 never touches it. |
| `s43 sc1090 golden: every fixture has exactly its four goldens and no extra` | each sc1090 fixture has exactly its four goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s43_smoke_cont_golden_spec.bats (17)

| Test | Description |
|------|-------------|
| `s43 sccont golden: sources on continuation lines are all rewritten` | - |
| `s43 sccont golden: a source only on the continuation line is rewritten` | - |
| `s43 sccont golden: a retired continuation source is kept and warned` | - |
| `s43 sccont golden: heal dockerfile golden equals the issue's literal` | - |
| `s43 sccont golden: only dockerfile golden equals the issue's literal` | - |
| `s43 sccont golden: warn dockerfile golden equals the issue's literal` | - |
| `s43 sccont golden: the fixtures equal the issue's literal inputs` | - |
| `s43 sccont golden: heal and only events goldens equal the issue's literal` | - |
| `s43 sccont golden: warn events golden equals the issue's literal` | - |
| `s43 sccont golden: all files goldens list Dockerfile` | - |
| `s43 sccont golden: the trees match the issue's table` | - |
| `s43 sccont golden: every fixture has its tree and three goldens and no extra` | - |
| `s43 sccont golden: the partition check passes on an untouched copy` | - |
| `s43 sccont golden: an extra corpus file for a case fails the partition check` | - |
| `s43 sccont golden: an extra golden file for a case fails the partition check` | - |
| `s43 sccont golden: a failing apply_migrations fails the case` | - |
| `s43 sccont golden: an unparsable raw event fails the case` | - |

### test/bats/integration/config_gen_s43_smoke_decline_golden_spec.bats (14)

| Test | Description |
|------|-------------|
| `s43 scdecl golden: a retired spec is left alone and warned` | - |
| `s43 scdecl golden: an ambiguous spec is left alone and warned` | - |
| `s43 scdecl golden: retired dockerfile golden equals the input literal` | - |
| `s43 scdecl golden: ambiguous dockerfile golden equals the input literal` | - |
| `s43 scdecl golden: both fixtures equal the issue's literal inputs` | - |
| `s43 scdecl golden: both events goldens equal the issue's literal events` | - |
| `s43 scdecl golden: both files goldens are 0 bytes` | - |
| `s43 scdecl golden: the trees match the issue's tables` | - |
| `s43 scdecl golden: every fixture has its tree and three goldens and no extra` | - |
| `s43 scdecl golden: the partition check passes on an untouched copy` | - |
| `s43 scdecl golden: an extra corpus file for a case fails the partition check` | - |
| `s43 scdecl golden: an extra golden file for a case fails the partition check` | - |
| `s43 scdecl golden: a failing apply_migrations fails the case` | - |
| `s43 scdecl golden: an unparsable raw event fails the case` | - |

### test/bats/integration/config_gen_s43_smoke_path_golden_spec.bats (12)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_scpath_<case>.Dockerfile has a
`.tree` next to it and three goldens under testdata/golden/s43/: .tree one
path per line, relative to .base/dist/test/bats/smoke/; a trailing `/` is an
empty directory, otherwise a 0-byte file; a 0-byte .tree creates nothing
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory.
apply_migrations writes its warn events to stderr, so the events are merged
with 2>&1 to keep the order in which they were emitted.

| Test | Description |
|------|-------------|
| `s43 scpath golden: lookalike xbase path is left alone, only the real one is rewritten` | `xbase/test/smoke` looks like the retired tree but is not `.base/test/smoke`; only the real `.base/test/smoke/` line is rewritten. |
| `s43 scpath golden: smoke_helpers sibling path is not detected` | `.base/test/smoke_helpers` only starts with smoke; detect stops at the path boundary and the Dockerfile is byte-identical. |
| `s43 scpath golden: continued whole-directory COPY is duplicated as a group` | a whole-directory COPY written with a line continuation is copied twice as a whole two-physical-line group, once for shared and once for the stage. |
| `s43 scpath golden: xbase dockerfile golden equals the issue's literal` | the issue gives the xbase result as a literal; pin it so a wrong golden cannot pass by being regenerated the same way. |
| `s43 scpath golden: xbase events golden equals the issue's literal events` | the issue gives the xbase events as literals, in emitted order. |
| `s43 scpath golden: xbase files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 scpath golden: sibling files golden is 0 bytes and events literal` | nothing is rewritten for the sibling path: 0-byte .files and the single report event, per the issue. |
| `s43 scpath golden: sibling dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 scpath golden: contwhole dockerfile golden equals the issue's literal` | the issue gives the contwhole result as a literal, the two physical lines copied as one group for shared then devel-test. |
| `s43 scpath golden: contwhole events golden equals the xbase events golden` | the issue says the contwhole events equal the xbase events. |
| `s43 scpath golden: contwhole files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 scpath golden: every fixture has its tree and three goldens and no extra` | each scpath fixture has exactly one .tree and the three goldens, and no golden or tree lacks a fixture. |

### test/bats/integration/config_gen_s43_smoke_whole_golden_spec.bats (12)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_scwhole_<case>.Dockerfile has
a `.tree` next to it and three goldens under testdata/golden/s43/: .tree one
path per line, relative to .base/dist/test/bats/smoke/; a trailing `/` is an
empty directory, otherwise a 0-byte file; a 0-byte .tree creates nothing
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory.
apply_migrations writes its warn events to stderr, so the events are merged
with 2>&1 to keep the order in which they were emitted.

| Test | Description |
|------|-------------|
| `s43 scwhole golden: stage with its own folder gets shared and stage COPYs` | the whole `.base/test/smoke/` COPY becomes shared plus the stage's own folder, and the repo-side `test/smoke/` COPY becomes its shared folder. |
| `s43 scwhole golden: stage without its own folder gets shared only` | a stage with no folder of its own in the tree keeps only shared. |
| `s43 scwhole golden: dist smoke COPYs are unchanged` | an already-dist Dockerfile is the fixed point, nothing is rewritten. |
| `s43 scwhole golden: stage dockerfile golden equals the issue's literal` | the issue gives the stage Dockerfile as a literal; pin it so a wrong golden cannot pass by being regenerated the same way. |
| `s43 scwhole golden: stage events golden equals the issue's literal events` | the issue gives the stage events as literals, in emitted order. |
| `s43 scwhole golden: stage files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 scwhole golden: nostage dockerfile golden equals the issue's literal` | the issue gives the nostage Dockerfile as a literal. |
| `s43 scwhole golden: nostage events golden equals the issue's literal events` | the issue gives the nostage events as literals. |
| `s43 scwhole golden: dist files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event. |
| `s43 scwhole golden: dist dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 scwhole golden: dist tree is 0 bytes` | the dist case needs no smoke tree, so its .tree is 0 bytes. |
| `s43 scwhole golden: every fixture has its tree and three goldens and no extra` | each scwhole fixture has exactly one .tree and the three goldens, and no golden or tree lacks a fixture. |

### test/bats/integration/config_gen_s43_stage_golden_spec.bats (20)

Before any Go parser exists, the shell `_parse_dockerfile_stages`
(dist/script/docker/lib/stage.sh) is the oracle for the stage list. Every
dockerfile/config-gen/testdata/corpus/s43/s43_stage_<case>.Dockerfile has
one golden testdata/golden/s43/s43_stage_<case>.stages holding that
function's stdout (one stage per line, trailing newline; empty output is a
0-byte file). The Go side must later match these byte for byte. The spec
regenerates the list from the shell and compares it with the golden, and a
partition check keeps fixtures and goldens one-to-one.

| Test | Description |
|------|-------------|
| `s43 stage golden: legacy_baseline lists no stage` | the legacy baseline fixture lists no stage for the shell, so its golden is empty. |
| `s43 stage golden: new_baseline lists no stage` | the new baseline fixture lists no stage for the shell either, so its golden is empty. |
| `s43 stage golden: devel_test lists devel-test` | a devel-test stage is listed by name. |
| `s43 stage golden: extract lists headless then gui` | two optional stages come out in file order, one per line. |
| `s43 stage golden: order keeps file order` | the list follows the order of the FROM lines, not alphabetical order. |
| `s43 stage golden: dedup lists a repeated stage once` | a stage declared twice is listed once. |
| `s43 stage golden: lower_comment skips a commented FROM` | a FROM inside a comment declares no stage. |
| `s43 stage golden: order golden is gamma, alpha, beta` | the issue's table gives the expected stage lists; pin two of them as literals so a wrong golden cannot pass by being regenerated the same way. |
| `s43 stage golden: baseline goldens are 0-byte files` | an empty stage list is a 0-byte file, not a file holding a blank line. |
| `s43 stage golden: a missing Dockerfile gives empty output and rc 0` | a missing Dockerfile is not an error, so the Go side needs the same empty output and rc 0. |
| `s43 stage golden: every fixture has exactly one golden and no extra` | a fixture with no golden, or a golden with no fixture, must fail the spec so the corpus cannot drift from its goldens. |
| `s43 hash golden: base3 matches its golden` | three stages is the baseline hash. |
| `s43 hash golden: added matches its golden` | adding a stage changes the hash. |
| `s43 hash golden: two matches its golden` | a second added stage changes the hash again. |
| `s43 hash golden: noise_a matches its golden` | RUN and ENV lines do not change the hash. |
| `s43 hash golden: noise_b matches its golden` | other RUN/ENV values and a comment do not change the hash either. |
| `s43 hash golden: goldens equal the issue's literal digests` | the issue's table gives the expected values as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 hash golden: noise goldens are byte-identical to base3` | noise lines must not move the hash, so both noise goldens equal base3's. |
| `s43 hash golden: a missing Dockerfile gives empty hash and rc 0` | a missing Dockerfile is not an error, so the Go side needs the same empty result and rc 0. |
| `s43 hash golden: every hash fixture has exactly one golden and no extra` | a hash fixture with no golden, or a golden with no fixture, must fail. |

### test/bats/integration/config_gen_s43_wrapper_copy_golden_spec.bats (10)

Before any Go migration exists, the shell `apply_migrations`
(dist/script/docker/lib/dockerfile_migrate.sh) is the oracle. Every
dockerfile/config-gen/testdata/corpus/s43/s43_wcopy_<case>.Dockerfile has
three goldens under testdata/golden/s43/ (same shape as base#2055):
.dockerfile the Dockerfile bytes after apply_migrations .files
`migrated_files` stdout (0 bytes when nothing was rewritten) .events one
projected event per line, tab separated: <body> TAB <display> [TAB
matched=.. TAB available=.. TAB names=.. TAB rewritten=..] The fixture is
run as the relative path `Dockerfile` in a scratch directory. The prefix is
s43_wcopy_, not s43_migrate_ (that is the base#2055 partition).

| Test | Description |
|------|-------------|
| `s43 wcopy golden: shape A is rewritten` | shape A (`COPY *.sh`) is rewritten to the wrapper glob, then flat_to_dist. |
| `s43 wcopy golden: shape B is rewritten` | shape B (`COPY .base/script/docker/*.sh`) gives the same result as A. |
| `s43 wcopy golden: dist wrapper glob is unchanged` | the dist wrapper glob is the fixed point, nothing is rewritten. |
| `s43 wcopy golden: shape A events golden equals the issue's literal events` | the issue gives the shape A events as literals; pin them so a wrong golden cannot pass by being regenerated the same way. |
| `s43 wcopy golden: shape A dockerfile golden equals the issue's literal` | the issue gives the shape A Dockerfile as a literal. |
| `s43 wcopy golden: shape B goldens are byte-identical to shape A goldens` | shape B ends in the same state as shape A (issue item 2). |
| `s43 wcopy golden: shape A files golden is the single path Dockerfile` | a rewrite is recorded as the Dockerfile path, one line. |
| `s43 wcopy golden: dist files golden is 0 bytes and events literal` | the fixed point is a no-op: 0-byte .files, one report event, dockerfile == fixture. |
| `s43 wcopy golden: dist dockerfile golden equals its fixture` | nothing is rewritten, so the dockerfile golden must be the fixture bytes. |
| `s43 wcopy golden: every fixture has exactly its three goldens and no extra` | each wcopy fixture has exactly the three goldens and no golden lacks a fixture. |

### test/bats/integration/config_gen_s72_cbv_golden_spec.bats (9)

| Test | Description |
|------|-------------|
| `s72 cbv: the strip, gt and gt_rc corpora each have a golden and no cbv file lacks its pair` | - |
| `s72 cbv: the strip corpus holds the issue's six inputs` | - |
| `s72 cbv: the strip golden holds the issue's results` | - |
| `s72 cbv: the gt corpus holds the issue's nine pairs` | - |
| `s72 cbv: the gt golden holds the issue's exit codes` | - |
| `s72 cbv: _strip_v output matches the golden` | - |
| `s72 cbv: semver_gt exit codes match the golden` | - |
| `s72 cbv: the gt_rc golden puts a release over its rc and orders rc numbers by value` | - |
| `s72 cbv: semver_gt exit codes match the gt_rc golden` | - |

### test/bats/integration/config_gen_s72_dotversion_golden_spec.bats (7)

| Test | Description |
|------|-------------|
| `s72: the dotversion corpus and golden exist` | - |
| `s72: the corpus holds the issue's four inputs` | - |
| `s72: the golden holds the issue's results` | - |
| `s72: the shell result matches the golden` | - |
| `s72: an empty .version stays empty when the remote has a release tag` | - |
| `s72: every dotversion golden has a corpus file` | - |
| `s72: every dotversion corpus file has a golden` | - |

### test/bats/integration/config_gen_s72_interval_golden_spec.bats (6)

Before any Go code selects migrations, the shell's selection and order are
pinned. The corpus file testdata/corpus/s72/s72_interval_decl.txt holds one
declaration per line ("<version> <name>", in declaration order); the golden
testdata/golden/s72/s72_interval_decl.golden holds, per interval, a "<from>
-> <to>" line, the stdout lines of interval_migrations indented by two
spaces, a "warn=<n>" line (the count of interval_migration_declined warnings
on stderr; their text is not pinned) and "rc=<exit code>"
(dist/script/docker/lib/version_migrate.sh). The spec regenerates the golden
from the shell and fails on any byte difference, on a corpus with no golden,
and on a golden with no corpus.

| Test | Description |
|------|-------------|
| `s72: the interval_decl corpus and golden exist` | a missing corpus or golden would silently pin nothing. |
| `s72: the corpus holds the issue's seven declarations` | the declarations must be the issue's own seven, in its order, or the golden pins other cases (base#2301). |
| `s72: the golden holds the issue's results` | the worked results come from the issue's table, not from the shell. Both declined declarations warn on every call, so warn=2 throughout. |
| `s72: the shell result matches the golden` | interval_migrations must select and order the corpus the way the golden says; the shell result must match it byte for byte. |
| `s72: every golden has a corpus file` | a golden whose corpus file was deleted would stand for nothing. |
| `s72: every corpus file has a golden` | a corpus file with no golden would pin nothing; and with no files at all the loops above pass vacuously. |

### test/bats/integration/config_gen_s72_lsremote_golden_spec.bats (6)

| Test | Description |
|------|-------------|
| `s72 lsremote: the mixed and empty corpora each have a golden and no lsremote file lacks its pair` | - |
| `s72 lsremote: the mixed corpus holds the issue's four refs` | - |
| `s72 lsremote: the empty corpus is zero bytes` | - |
| `s72 lsremote: the goldens hold the issue's results` | - |
| `s72 lsremote: both functions match the mixed golden` | - |
| `s72 lsremote: both functions match the empty golden` | - |

### test/bats/integration/config_gen_s72_up_cmp_golden_spec.bats (6)

| Test | Description |
|------|-------------|
| `s72: the up_cmp corpus and golden exist` | - |
| `s72: the corpus holds the issue's twelve pairs` | - |
| `s72: the golden holds the issue's results` | - |
| `s72: the shell result matches the golden` | - |
| `s72: every golden has a corpus file` | - |
| `s72: every corpus file has a golden` | - |

### test/bats/integration/config_gen_s72_vm_golden_spec.bats (6)

Before any Go code reads a version string, the shell's reading of it is
pinned. The corpus file testdata/corpus/s72/s72_vm_versions.txt holds one
input per line; the golden testdata/golden/s72/s72_vm_versions.golden holds,
per input, "<input>TAB<_vm_is_semver exit code>TAB<_vm_key output>"
(dist/script/docker/lib/version_migrate.sh). The third column is "-" when
the exit code is 1: _vm_key is only ever fed a value that passed
_vm_is_semver. The spec regenerates the golden from the shell and fails on
any byte difference, on a corpus with no golden, and on a golden with no
corpus.

| Test | Description |
|------|-------------|
| `s72: the vm_versions corpus and golden exist` | a missing corpus or golden would silently pin nothing. |
| `s72: the corpus holds the issue's nineteen inputs` | the inputs must be the issue's own nineteen, in its order, including the empty line and the line with a leading space, or the golden pins other cases (base#2300). |
| `s72: the golden holds the issue's results` | the worked results come from the issue's table, not from the shell. |
| `s72: the shell result matches the golden` | _vm_is_semver and _vm_key read the corpus the way the golden says; the shell result must match it byte for byte. |
| `s72: every golden has a corpus file` | a golden whose corpus file was deleted would stand for nothing. |
| `s72: every corpus file has a golden` | a corpus file with no golden would pin nothing; and with no files at all the loops above pass vacuously. |

### test/bats/integration/config_gen_s93_cmdout_golden_spec.bats (17)

Before any Go code reads `docker info` or `dpkg-query` output, the shell's
reading of it is pinned. Each corpus file under
dockerfile/config-gen/testdata/corpus/s93 is the text a stubbed `docker`
(s93_docker_*) or `dpkg-query` (s93_dpkg_*) prints; the golden under
testdata/golden/s93/<stem>.golden is the one line `detect_docker_hub_user` /
`detect_gpu` (dist/script/docker/lib/setup_detect.sh) leaves in its outvar,
followed by a newline. The spec regenerates every golden from the shell and
fails on any byte difference, on a corpus file with no golden, and on a
golden with no corpus file.

| Test | Description |
|------|-------------|
| `s93: the nine named corpus files exist` | the issue names nine corpus files; a missing one would silently shrink what is pinned. |
| `s93: detect_docker_hub_user result matches every golden` | detect_docker_hub_user reads the second field of the Username line and falls back to USER when the line or the value is absent. |
| `s93: detect_gpu result matches every golden` | detect_gpu is true only when some status line starts with ii. |
| `s93: the four named nvidia-smi corpus files exist` | base#2072 (S93b) names four nvidia-smi -L corpus files; a missing one would silently shrink what is pinned. |
| `s93: detect_gpu_count result matches every golden` | detect_gpu_count counts only lines starting with "GPU "; indented MIG lines and "No devices were found" do not count. |
| `s93: the four gpu goldens hold the issue's counts` | the worked counts come from the issue, not from the shell. |
| `s93: the seven named env corpus files exist` | base#2075 (S93c) names seven display-variable corpus files; a missing one would silently shrink what is pinned. |
| `s93: detect_gui and _is_ssh_x11 results match every golden` | detect_gui and _is_ssh_x11 read DISPLAY, WAYLAND_DISPLAY and SSH_CONNECTION; the shell result must match every golden byte for byte. |
| `s93: the seven env goldens hold the issue's results` | the worked results come from the issue, not from the shell. |
| `s93: the named image-rule corpus files exist` | base#2079 (S93d) names one rule-applier corpus file and six image rule files; a missing one would silently shrink what is pinned. |
| `s93: the rule appliers match the rules_paths golden` | _rule_prefix / _rule_suffix / _rule_basename read the last non-empty path segment; the shell result must match the golden byte for byte. |
| `s93: the rules_paths golden holds the issue's six results` | the worked results come from the issue, not from the shell. |
| `s93: the rules_paths corpus holds the issue's six paths` | the inputs must be the issue's own, or the goldens pin other cases (base#2079): trailing slash, root, the empty path and an empty segment. |
| `s93: the image corpus holds the issue's six rules` | the image rules must be the issue's own (a space, @default, suffix), or the goldens pin other cases (base#2079). |
| `s93: detect_image_name result matches every golden` | detect_image_name applies [image] rules then sanitizes the name. |
| `s93: the six image goldens hold the issue's names` | the worked names come from the issue, not from the shell. |
| `s93: every golden has a corpus file` | a golden whose corpus file was deleted would stand for nothing. |

### test/bats/integration/config_gen_s93_mount_golden_spec.bats (5)

Before any Go code takes the host path out of a mount spec, the shell's
reading is pinned. testdata/corpus/s93/s93_mount_specs.txt holds one spec
per line; testdata/golden/s93/s93_mount_specs.golden holds, per spec, the
line `_mount_host_path` (dist/script/docker/lib/_tui_conf.sh) leaves in its
outvar. The spec regenerates the golden from the shell and fails on any byte
difference, on a missing corpus or golden, and on a line count that differs
between the two.

| Test | Description |
|------|-------------|
| `s93: the mount spec corpus and golden exist` | a missing corpus or golden would silently pin nothing. |
| `s93: the mount spec corpus holds the issue's six specs` | the inputs must be the issue's own, in the issue's order, or the golden pins other cases (base#2081): ro option, no colon, leading colon, empty line, an unexpanded ${HOME}, and extra colons. |
| `s93: _mount_host_path result matches the golden` | _mount_host_path keeps the text before the first colon; the shell result must match the golden byte for byte. |
| `s93: the mount golden holds the issue's six results` | the worked results come from the issue, not from the shell. |
| `s93: the mount golden has as many lines as the corpus` | one golden line per corpus line, or a spec is unpinned. |

### test/bats/integration/deploy_bundle_flow_spec.bats (88)

The field-deploy generator end-to-end across components (ADR-00000023): a
fixture repo (repo-root `setup.toml`, a Dockerfile with a `runtime` stage, a
`config/<component>/deploy.manifest` declaring one tunable path) drives the
real `_setup_deploy` -> `_generate_deploy_bundle` flow with a docker + xz
PATH-shim (no real daemon), and asserts the produced output folder
`deploy/<repo>-<stage>-<version>/` is correct. Distinct from the
isolated-function unit specs: this exercises the manifest -> resolve ->
resolved-compose -> bundle-files wiring as a flow.

| Test | Description |
|------|-------------|
| `deploy flow: produces the version-named output folder with all bundle files (field-deploy)` | folder + files |
| `deploy flow: the resolved compose is self-contained and pins the versioned image (field-deploy)` | self-contained compose |
| `deploy flow: the manifest path is delivered as an editable copy + a mount-wins bind (field-deploy)` | tunable delivery |
| `deploy flow: the thin launcher drives docker load + compose up/down (field-deploy)` | launcher shape |
| `deploy flow: the bundle ships .env + .env.local and the restart policy end to end (#868)` | - |
| `deploy flow: [environment] is baked as ENV into a stage that is not named runtime (#840)` | - |
| `deploy flow: the README names the versioned image + the tunable config workflow (field-deploy)` | README template |
| `deploy flow: a work dir outside TMPDIR is refused, not removed (base#1661)` | work-dir rm guard (base#1661) |
| `deploy flow: re-running deploy keeps existing .env.local content and mode (#2851)` | - |
| `deploy flow: re-running deploy backs up modified config/ file and prints backup path (#2851)` | - |
| `deploy flow: repeated deploy keeps earlier config/ backup and creates a new numbered backup (#2851)` | - |
| `deploy flow: re-running deploy does not back up an unchanged config/ file (#2851)` | - |
| `deploy flow: --dry-run does not modify user files or create config/ backups (#2851)` | - |
| `deploy flow: backup write failure exits non-zero and leaves existing bundle files untouched (#2851)` | - |
| `deploy flow: generated README documents config/ backup on bundle update (#2851)` | - |
| `deploy flow: re-running deploy backs up only the config/ file that changed (#2851)` | - |
| `deploy flow: re-running deploy recreates a missing .env.local template (#2851)` | - |
| `deploy flow: a failed backup of the other config/ file also leaves every existing file untouched (#2851)` | - |
| `deploy flow: the built-in fallback README documents config/ backup on bundle update (#2851)` | - |
| `deploy flow: re-running deploy fails when existing .env.local is a directory (#2851)` | - |
| `deploy flow: re-running deploy fails when existing .env.local is a broken symlink (#2851)` | - |
| `deploy flow: re-running deploy keeps a valid .env.local symlink and its target content (#2851)` | - |
| `deploy flow: mkdir failure on output dir preserves exit code rc=143 (#2851)` | - |
| `deploy flow: backup path occupied by a directory exits non-zero and leaves existing files untouched (#2851)` | - |
| `deploy flow: edited generated files are backed up and reported before replacement (#2925)` | - |
| `deploy flow: legacy bundles preserve edits without a checksum record (#2925)` | - |
| `deploy flow: successive edits retain both numbered and original backups (#2925)` | - |
| `deploy flow: blocked generated backup leaves all existing files intact (#2925)` | - |
| `deploy flow: checksum record contains only verified hashes and generated filenames (#2925)` | - |
| `deploy flow: template README explains generated file backups (#2925)` | - |
| `deploy flow: fallback README explains generated file backups (#2925)` | - |
| `deploy flow: changed version and settings update unedited files without backups (#2925)` | - |
| `deploy flow: dry run preserves edited generated files without backups (#2925)` | - |
| `deploy flow: skipped Dockerfile retains its checksum for later regeneration (#2925)` | - |
| `deploy flow: launcher commands ignore a broken checksum record (#2925)` | - |
| `deploy flow: an unreadable checksum record still backs up every edited generated file (#2925)` | - |
| `deploy flow: checksum record lists only the generated files that exist (#2925)` | - |
| `deploy flow: a Dockerfile edited before a skipped run is backed up on regeneration (#2925)` | - |
| `deploy flow: a checksum record that cannot be produced leaves the bundle untouched (#2925)` | - |
| `deploy flow: reject a checksum link to .env.local before backups (#2925)` | - |
| `deploy flow: reject a checksum link outside the bundle before backups (#2925)` | - |
| `deploy flow: reject a dangling checksum link before backups (#2925)` | - |
| `deploy flow: report the checksum directory and preserve its contents (#2925)` | - |
| `deploy flow: back up and report a checksum record with a foreign entry (#2925)` | - |
| `deploy flow: failed checksum record backup preserves every existing file (#2925)` | - |
| `deploy flow: preserve sha256sum exit 143 and explain record failure (#2925)` | - |
| `deploy flow: malformed sha256sum output fails with status 1 and a reason (#2925)` | - |
| `deploy flow: a valid checksum record updates across versions without backup (#2925)` | - |
| `deploy flow: reject a checksum FIFO before backups (#2925)` | - |
| `deploy flow: back up a checksum record ending in unterminated user text (#2925)` | - |
| `deploy flow: back up a checksum record with an almost valid line (#2925)` | - |
| `deploy flow: reject .env.local pointing directly to the checksum record (#2925)` | - |
| `deploy flow: reject .env.local pointing through another link to the checksum record (#2925)` | - |
| `deploy flow: preserve sha256sum failure on an existing file (#2925)` | - |
| `deploy flow: reject malformed sha256sum output for an existing file (#2925)` | - |
| `deploy flow: preserve a checksum entry lookup failure (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to compose.yaml (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to deploy.sh (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to .env (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to README (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to Dockerfile.deploy (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to .generated.sha256 (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to image.tar.xz (#2925)` | - |
| `deploy flow: preserve .env.local hard linked to config/camera.yaml (#2925)` | - |
| `deploy flow: reject .env.local pointing to a missing checksum record (#2925)` | - |
| `deploy flow: reject .env.local pointing to the record when the output path has a link (#2925)` | - |
| `deploy flow: reject compose.yaml linked to missing README.bak (#2925)` | - |
| `deploy flow: reject deploy.sh linked to missing README.bak (#2925)` | - |
| `deploy flow: reject .env linked to missing README.bak (#2925)` | - |
| `deploy flow: reject Dockerfile.deploy linked to missing README.bak (#2925)` | - |
| `deploy flow: reject .env.local linked to missing README.bak (#2925)` | - |
| `deploy flow: reject image.tar.xz linked to missing README.bak (#2925)` | - |
| `deploy flow: reject config/camera.yaml linked to missing README.bak (#2925)` | - |
| `deploy flow: reject .env.local linked to missing config/camera.yaml.bak (#2925)` | - |
| `deploy flow: reject README linked to missing config/camera.yaml.bak (#2925)` | - |
| `deploy flow: reject deploy.sh linked indirectly to missing README.bak (#2925)` | - |
| `deploy flow: reject image.tar.xz linked to existing README.bak (#2925)` | - |
| `deploy flow: reject compose.yaml linked to existing README.bak (#2925)` | - |
| `deploy flow: reject compose.yaml linked to existing README.bak.1 (#2925)` | - |
| `deploy flow: reject compose.yaml linked to its own existing backup (#2925)` | - |
| `deploy flow: reject compose.yaml linked to existing .generated.sha256.bak (#2925)` | - |
| `deploy flow: reject image.tar.xz linked to existing config/camera.yaml.bak (#2925)` | - |
| `deploy flow: reject a link to README.bak when the output path has a link (#2925)` | - |
| `deploy flow: reject image.tar.xz linked to a missing unrelated file before backups (#2925)` | - |
| `deploy flow: keep .env.local linked to existing README.bak (#2925)` | - |
| `deploy flow: update image.tar.xz through a valid link outside the bundle (#2925)` | - |
| `deploy flow: dry run accepts compose.yaml linked to missing README.bak (#2925)` | - |
| `deploy flow: ignore a dangling Dockerfile.deploy link when it is not generated (#2925)` | - |

### test/bats/integration/doc_counts_merge_spec.bats (2)

The unit spec drives the resolver's functions over hand-written marker
fixtures. This one reproduces what actually happens: two branches each added
tests, both bumped the same generated total in doc/test/unit.md, and the
merge conflicts on it -- the conflict shape every branch refresh in the base
review batch produced, resolved by hand six times in one of them.

One command has to leave a merged, regenerated, staged, gate-clean tree
behind. The catalogue prose is the half that used to need rescuing, and it
is the half this case now proves needs nothing: both branches authored their
descriptions in the SPEC files, so both collapses regenerate the same rows
from the same merged spec tree and there is nothing left for a collapse to
drop.

What can still be refused is a disagreement OUTSIDE the generated region,
where the document is hand-written and regeneration justifies nothing. The
second case drives that, and asserts nothing is staged.

| Test | Description |
|------|-------------|
| `resolve-doc-counts: resolves a real two-branch counter conflict end to end (#857)` | The whole toil, end to end. The load-bearing assertion is that BOTH branches' descriptions survive: a mechanical collapse keeps one side's document, and under the old design that dropped whichever description the other side had written. Here neither side's document holds a description at all, so there is nothing to drop. |
| `resolve-doc-counts: REFUSES a merge whose sides differ OUTSIDE the generated region, staging nothing (#857)` | The refusal that survives. Inside the fence there is nothing left to disagree about, but the preamble is still hand-written, and adopting one side of a sentence regeneration cannot justify is exactly the trap the hand-typed recipe carried. Nothing is staged, so a half-resolved tree cannot be committed by accident. |

### test/bats/integration/env_generated_compose_spec.bats (6)

| Test | Description |
|------|-------------|
| `docker compose --env-file and _load_env match on ordinary, spaced, backtick, command-sub and Chinese values (#2960)` | - |
| `docker compose --env-file and _load_env resolve identical WS_PATH and mount source for special characters (#2960)` | - |
| `docker compose --env-file and _load_env resolve identical build args and custom values (#2960)` | - |
| `docker compose --env-file and _load_env resolve identical account, network mode and GPU values (#2960)` | - |
| `write_env preserves TZ and APT expressions for both _load_env and compose` | - |
| `write_env preserves network, IPC and PID expressions for _load_env and compose` | - |

### test/bats/integration/env_handover_spec.bats (51)

| Test | Description |
|------|-------------|
| `the setup build runs on first use moves a hand-written .env (base#2843)` | - |
| `the setup run runs on first use moves a hand-written .env (base#2843)` | - |
| `the setup build runs names the setup.toml keys a moved .env overrides (base#2843)` | - |
| `the setup run runs names the setup.toml keys a moved .env overrides (base#2843)` | - |
| `the setup build runs on drift moves a hand-written .env (base#2843)` | - |
| `the setup run runs on drift moves a hand-written .env (base#2843)` | - |
| `build goes on with both files and warns about the set-aside .env (base#2843)` | - |
| `run goes on with both files and warns about the set-aside .env (base#2843)` | - |
| `every build repeats the warning while nothing else triggers setup (base#2843)` | - |
| `every run repeats the warning while nothing else triggers setup (base#2843)` | - |
| `build and run stop warning once .env.local has the variable (base#2843)` | - |
| `build names a variable that only a numbered backup still has (base#2843)` | - |
| `build raises no warning about the backup reset takes (base#2843)` | - |
| `build raises no warning about the backup an old gen-conf --force left (base#2843)` | - |
| `build says where it saved a .env whose names .env.local already has (base#2843)` | - |
| `the TUI shows the warning when it saves (base#2843)` | - |
| `the TUI shows what happened to a hand-written .env on its first run (base#2843)` | - |
| `the TUI shows the warning when it resets (base#2843)` | - |
| `an apply killed during the commit loses nothing and the next one finishes (base#2843)` | - |
| `two applies at once keep one copy of the hand-written .env (base#2843)` | - |
| `apply waits for the repo lock before it touches .env (base#2843)` | - |
| `apply keeps a .env.local written while it waits for the repo lock (base#2843)` | - |
| `apply keeps a hand-written .env on a host without flock (base#2843)` | - |
| `apply stops and keeps .env when .env.local cannot be written (base#2843)` | - |
| `apply stops and keeps .env when the backup cannot be written (base#2843)` | - |
| `apply warns about an unreadable .env.bak and finishes (base#2843)` | - |
| `apply saves a hand-written .env beside an unreadable .env.bak (base#2843)` | - |
| `build goes on past an unreadable .env.bak (base#2843)` | - |
| `run goes on past an unreadable .env.bak (base#2843)` | - |
| `init on a first install keeps a hand-written .env and says so (base#2843)` | - |
| `init on a first install with both files sets .env aside like apply (base#2843)` | - |
| `init on an installed repo moves a hand-written .env like apply (base#2843)` | - |
| `init untracks a git-tracked hand-written .env and moves it to .env.local (base#2843)` | - |
| `init on an installed repo with both files sets .env aside like apply (base#2843)` | - |
| `init backs up an edited generated .env like apply (base#2843)` | - |
| `init says where it saved a .env whose names .env.local already has (base#2843)` | - |
| `init whose apply is refused leaves a hand-written .env where it was like apply (base#2843)` | - |
| `init run by hand after an upgrade merge moves a hand-written .env (base#2843)` | - |
| `upgrade init moves a hand-written .env when HEAD merged no subtree (base#2843)` | - |
| `upgrade init moves a hand-written .env after the first subtree add (base#2843)` | - |
| `a rolled back upgrade leaves a hand-written .env alone and the next build moves it (base#2843)` | - |
| `a rolled back upgrade leaves .env, .env.local and every backup alone (base#2843)` | - |
| `a rolled back upgrade leaves an edited generated .env for apply to back up (base#2843)` | - |
| `a failed upgrade driven by v0.41.0 leaves .env, .env.local and every backup alone (base#2843)` | - |
| `build on drift backs up an edited generated .env and names the added variable (base#2843)` | - |
| `run on drift backs up an edited generated .env and names the added variable (base#2843)` | - |
| `the TUI backs up an edited generated .env and names the added variable (base#2843)` | - |
| `upgrade.sh that fails after the resync leaves a hand-written .env alone (base#2843)` | - |
| `upgrade.sh that fails after the resync leaves .env, .env.local and every backup alone (base#2843)` | - |
| `upgrade.sh leaves a hand-written .env for the first run to move (base#2843)` | - |
| `upgrade.sh leaves both files for the first apply to set .env aside (base#2843)` | - |

### test/bats/integration/fresh_clone_portability_spec.bats (2)

End-to-end verification for the fresh-clone-on-a-different-machine scenario:
the consumer repo's `setup.conf` has already been committed by another
contributor and carries either a stale absolute `mount_1` path (the Jetson
bug) or the portable `${WS_PATH}` form. Runs the real `build.sh` +
`setup.sh` (no mocks) and asserts the auto-migration / per-machine detection
pipeline lands a valid `.env` + `compose.yaml`. **Level 1** (no Docker
invocation — `build.sh --dry-run`).

| Test | Description |
|------|-------------|
| `fresh clone with stale absolute mount_1: setup.conf is regenerated, no path leak (#174)` | - |
| `fresh clone with portable ${WS_PATH} mount_1: no warning, .env gets local path` | Happy path round-trip |

### test/bats/integration/gitattributes_init_spec.bats (14)

End-to-end coverage that wires `lib/gitattributes.sh` through `init.sh`'s
new-repo and existing-repo paths (base#2246). A consumer had no line-ending
rule, so a Windows clone on the default `core.autocrlf` checked scripts out
with CRLF. The existing-repo cases start from a `.gitattributes` a repo
already wrote -- binary asset types, a `-text` fixture, a CRLF script type
-- because the block must land ABOVE those lines: in `.gitattributes` the
last match wins, and a block appended below would override every one of
them. Standalone fixture, as `gitignore_sync_spec.bats` is, because the sync
needs the real `init.sh`.

| Test | Description |
|------|-------------|
| `init.sh marks only the .base subtree as vendored (base#2523)` | GitHub should count downstream code while excluding base recursively. |
| `init.sh new-repo: .gitattributes is created holding exactly the canonical block (base#2246)` | A new repo starts with the rule, without anyone writing it |
| `init.sh new-repo: git resolves LF for a script and CRLF for a .bat (base#2246)` | The file init.sh wrote must make git do what the block says |
| `init.sh marks a renamed subtree and keeps downstream overrides effective (base#2523)` | Derive the prefix from the installation and let downstream rules win. |
| `init.sh marks docker/.base relative to the installed attributes file (base#2523)` | A block under docker/ matches paths relative to that directory. |
| `init.sh existing-repo: creates .gitattributes when the repo has none (base#2246)` | A repo with no .gitattributes at all is the common case -- the resync must give it one |
| `init.sh existing-repo: the repo's own attribute rules still win after the resync (base#2246)` | THE POINT -- an asset repo's own binary / -text / CRLF rules must still decide the paths they name after the resync adds the block |
| `init.sh existing-repo: the repo's own lines survive verbatim below the block (base#2246)` | The repo's lines are copied, never re-emitted or reordered |
| `init.sh existing-repo: a .gitattributes already opening with the canonical block is left byte-identical (base#2246)` | A repo that hand-wrote the block ahead of the upgrade must see no diff when the upgrade's resync arrives |
| `init.sh existing-repo: a second run produces no .gitattributes change (base#2246)` | Re-running the resync must not stack a second block |
| `init.sh existing-repo: the resync does not renormalize files already committed (base#2246)` | The resync changes the RULE, not the repository's content -- a file already committed with CRLF is the repo's to renormalize, in its own commit |
| `init.sh existing-repo: a stale block in a CRLF .gitattributes is rewritten, not stacked (base#2253)` | - |
| `init.sh existing-repo: a malformed block fails the resync and every file is put back (base#2253)` | - |
| `init.sh existing-repo: a failure after the sync restores the repo's .gitattributes byte for byte (base#2253)` | - |

### test/bats/integration/gitignore_sync_spec.bats (20)

End-to-end coverage that wires `lib/gitignore.sh` through `init.sh`'s
new-repo + existing-repo paths and `upgrade.sh`'s commit step. Standalone
fixture (independent of `upgrade_spec.bats`'s stub-init fixture) because
gitignore sync requires the **real** `init.sh` to run during Step 3 of
`upgrade.sh`. Issue #172.

| Test | Description |
|------|-------------|
| `build reset prompt lists only destinations that end up holding the originals (#2732)` | - |
| `init prints working numbered restore commands for all three files in each locale (#2732)` | - |
| `init.sh new-repo: .gitignore and .dockerignore carry the six numbered-backup lines and not a blanket .bak.N glob (#2732)` | - |
| `build reset prompt names the actual numbered backup (#2732)` | - |
| `init refuses an unusable backup destination without changing the source (#2732)` | - |
| `init --gen-conf --force preserves the first backup across repeated resets (#2732)` | - |
| `upgrade delegated force reset preserves the first backup (#2732)` | - |
| `init.sh new-repo: .gitignore contains all canonical entries (#507: runtime.env retired)` | - |
| `init.sh new-repo: .gitignore has the 'managed by template' marker` | Marker comment present |
| `init.sh new-repo: .dockerignore contains all canonical derived entries (#604)` | - |
| `init.sh new-repo: .dockerignore has the 'managed by template' marker (#604)` | - |
| `init.sh new-repo: log/ lands in BOTH the .gitignore and .dockerignore canonical sets (#606)` | - |
| `init.sh existing-repo: appends missing canonical entries to user .gitignore` | Drift fill-in |
| `init.sh existing-repo: untracks compose.yaml that was committed` | 15-repo drift heal |
| `init.sh existing-repo: setup.conf stays committed across init runs (#201)` | 2-file model: setup.conf is user override |
| `init.sh existing-repo: idempotent — second run produces no .gitignore changes` | Re-run no-op |
| `init.sh existing-repo: appends missing canonical entries to a user .dockerignore, preserving build-context lines (#604)` | - |
| `init.sh existing-repo: idempotent — second run produces no .dockerignore changes (#604)` | - |
| `upgrade.sh end-to-end: synced .gitignore + untracked compose.yaml in single commit` | One-shot upgrade |
| `upgrade.sh end-to-end: idempotent on a second run — no extra commits` | Re-upgrade clean |

### test/bats/integration/init_existing_repo_signals_spec.bats (5)

| Test | Description |
|------|-------------|
| `a repo carrying none of the published signals is scaffolded as new (#928)` | The baseline base#928 broke: with no signal present the new-repo path must actually run, and the three artifacts it alone installs are the currency the outage was measured in. |
| `each published signal, on its own, sends init down the existing-repo path (#928)` | The anti-decay half. A published list nothing exercises is a second statement of the branch condition, and a second statement is what goes stale -- so every entry is run through a real init rather than trusted. |
| `a repo carrying a file the list does NOT publish is still scaffolded as new (#928)` | The converse, without which the case above passes on a branch that treats ANY file as a signal: presence must not decide, the list must. |
| `no file a repo can carry, scaffold output or not, can quietly become a signal (#928)` | The case that closes the class rather than one file. base#928 was a file joining the branch condition without joining the list, and the population has to include what no scaffold writes -- `Dockerfile` came from exactly that half. |
| `the new-repo scaffold creates every published signal (#928)` | The other direction of the same proxy. A signal init never installs can only ever be supplied by somebody else, which is precisely how the template's shipped Dockerfile inverted it. |

### test/bats/integration/init_installed_paths_spec.bats (1)

| Test | Description |
|------|-------------|
| `the printed manifest equals what the resync installs (refs #927)` | - |

### test/bats/integration/init_new_repo_spec.bats (64)

End-to-end verification that `init.sh` produces a complete repo skeleton in
an empty directory. **Level 1** (file generation only, no Docker). The
**Level 2** equivalent runs as the `acceptance` job in
`.github/workflows/self-test.yaml` (the host-driven consumer/UX checks; see
[acceptance.md](acceptance.md)), which has access to a Docker daemon on the
host runner. It drives the documented `just` verbs with REAL execution on
native amd64 + arm64: the build / run -d / exec / stop runnability core
(#579/#603) plus (#769) the foreground `run` command variant, `start` (build
+ run), a real `prune`, an explicit `setup apply`, the `base update` check,
and the `base completions` installer. `setup-tui` (interactive) is
intentionally out of the e2e -- it needs a pseudo-TTY and stays covered by
the unit `tui_spec`.

| Test | Description |
|------|-------------|
| `init.sh detects empty dir and creates new repo skeleton` | Smoke |
| `new repo: Dockerfile is copied from template` | Dockerfile gen |
| `new repo: compose.yaml exists and references the repo name` | compose gen |
| `new repo: .env.example is NOT generated (image name via setup.toml rules)` | setup.toml rules drive IMAGE_NAME |
| `new repo: script/entrypoint.sh exists and is executable` | entrypoint gen |
| `new repo: the seeded entrypoint is a clean bringup under base's orchestrator (refs #364)` | the seeded entrypoint carries no base plumbing and no exec, the Dockerfile names the orchestrator, and the orchestrator is vendored -- the [logging] UX guarantee of #364 now held by base's half instead of by a repo-owned copy that a subtree pull could never reach. Also keeps the v0.30.0 regression guards: no ${USER}, no /home/ in the seeded file. |
| `new repo: smoke test skeleton exists for the repo` | smoke skeleton |
| `new repo: smoke tree is per-stage tool-first (shared/devel-test/runtime-test), not flat test/smoke/ (S4 items 5,8)` | - |
| `new repo: shared smoke spec loads test_helper (resolves via Dockerfile COPY at build time) (S4 item 8)` | - |
| `new repo: .github/workflows/main.yaml exists with reusable workflow ref` | CI gen |
| `new repo: .github/workflows/base-version-monitor.yaml exists (#777)` | - |
| `new repo: main.yaml grants contents: write on the release job only (#957)` | "only" asserted over the emitted file's OWN job list as an exact per-job entry set, plus a pinned grep status for the absent workflow-scope block. Inspecting the two known job blocks left the word unbacked: a third seeded job carrying two write grants kept all 62 specs green |
| `new repo: main.yaml leaves the build call at contents: read (#957)` | The build call's entry set is exactly `contents: read`, so an added scope fails as loudly as a widened one; both tests assert the derived job population first |
| `new repo: .gitignore exists` | gitignore |
| `new repo: .dockerignore exists (#604)` | - |
| `new repo: .dockerignore contains compose.yaml (derived artifact) (#604)` | - |
| `new repo: .gitattributes exists and carries the LF rule (base#2246)` | a new repo's text files are LF in every checkout from its first commit, whatever core.autocrlf a contributor's machine carries |
| `new repo: doc/ tree exists with README translations` | i18n docs |
| `new repo: doc/test/TEST.md exists` | TEST.md gen |
| `new repo: TEST.md total matches the actual generated @test count (no stale 1 test) (S4 item 6)` | - |
| `new repo: TEST.md per-file heading is level-3 (### path (N)) so sync-doc-counts can match (S4 item 6)` | - |
| `new repo: doc/changelog/CHANGELOG.md exists` | CHANGELOG gen |
| `new repo: build.sh symlink lives under script/, not root (#330)` | symlink target moved to script/build.sh |
| `new repo: 7 wrapper symlinks under script/, justfile at root (#330, #546)` | symlink set: 7 wrappers + justfile root, no Makefile |
| `new repo: config/ is an empty placeholder (template#254 layered override)` | config placeholder |
| `new repo: init.sh preserves pre-existing config/ directory (no clobber)` | config preservation |
| `new repo: script/local/justfile.local seeded (repo-local command-group registry, #632)` | #632 — repo-owned registry seeded |
| `new repo: init.sh preserves a pre-existing script/local/justfile.local (no clobber, #632)` | #632 — never clobbers repo registrations |
| `new repo: script/local/ seeds a bash companion template alongside justfile.local (S4 item 7)` | - |
| `new repo: init.sh preserves a pre-existing script/local/local.sh (no clobber, S4 item 7)` | - |
| `new repo: init.sh seeds local.sh even when justfile.local already exists (independent guards, S4 item 7)` | - |
| `new repo: script/template/ symlinks wired for the template namespace (#633)` | #633 — justfile.template + new.sh + skel symlinked |
| `new repo: script/base/ symlink wired for the base namespace (#652, #653)` | #652, #653 — justfile.base + completions.sh symlinked; entry mods base |
| `new repo: init.sh drops stale config symlink before creating placeholder` | config-symlink drop |
| `Dockerfile.example references CONFIG_SRC="config" (not .base/dist/config)` | - |
| `Dockerfile.example has layered config COPY chain (template#254): .base/dist/config first, then config` | layered COPY order |
| `Dockerfile.example declares ENV HOME before WORKDIR ${HOME}/work (#334)` | HOME env directive |
| `Dockerfile.example sets up bashrc.d drop-in directory (template#254)` | bashrc.d setup |
| `new repo: Dockerfile contains logging.sh in-image COPY (#368)` | - |
| `new repo: .base/.version exists (no legacy VERSION / .template_version)` | version file |
| `new repo: re-running init.sh on the result is idempotent` | idempotent |
| `new repo: init.sh creates setup_tui.sh symlink under script/ (not legacy tui.sh)` | setup_tui under script/ |
| `new repo: init.sh removes stale tui.sh symlink from earlier versions (#330 stale-removal loop)` | upgrade cleanup |
| `new repo: init.sh removes stale root *.sh symlinks (#330 migration)` | migrate 7 root symlinks to script/ |
| `new repo: build.sh -h works against the generated symlink` | smoke script/build.sh |
| `new repo: run.sh -h works against the generated symlink` | smoke script/run.sh |
| `new repo: exec.sh -h works against the generated symlink` | smoke script/exec.sh |
| `new repo: stop.sh -h works against the generated symlink` | smoke script/stop.sh |
| `new repo: setup.sh symlink under script/ → ../.base/dist/script/docker/wrapper/setup.sh` | - |
| `new repo: setup.sh -h works against the generated symlink` | smoke script/setup.sh |
| `init.sh --gen-conf copies setup.toml to repo root` | setup.toml gen |
| `init.sh --gen-conf refuses to overwrite existing setup.toml` | overwrite safety |
| `new repo: .gitignore contains compose.yaml (derived artifact)` | gitignore compose.yaml |
| `new repo: .gitignore contains .env (derived artifact)` | gitignore .env |
| `new repo: compose.yaml has AUTO-GENERATED header (produced by setup.sh)` | setup.sh generated compose.yaml |
| `new repo: compose.yaml omits devices block by default (#466 opt-in)` | - |
| `new repo: setup.toml mount_1 is NOT empty after first init (workspace detected + written)` | workspace writeback non-empty |
| `new repo: init.sh leaves setup.toml at the umask mode, not 0600 (base#1356)` | The whole first-init flow is what leaves setup.toml behind -- the template copy, then the mount_1 bootstrap upsert, which lands its rewrite with `mv` from a 0600 `mktemp` sibling (base#1356). A fresh repo's setup.toml must come out at the mode a new file gets under the caller's umask, read off a probe file created under the same umask, not 0600. umask 022 so the 0600 the defect leaves and the umask mode differ. |
| `new repo: per-repo setup.toml auto-created on first init (workspace writeback)` | #201 — bootstrap writes WS_PATH back |
| `new repo: init warns + exits 0 + still creates symlinks when just is absent (#607)` | Missing runner -> non-fatal WARN, symlinks still laid down |
| `new repo: init is silent about just when the runner is present (#607)` | Runner present -> no warning |
| `init.sh refuses to run when the subtree root carries .git (base template source)` | Self-run guard (ADR-00000011 sec.8): .git at subtree root -> refuse, no scaffold |
| `existing repo: init never rewrites a main.yaml it did not create (#957)` | Delivery boundary: an existing repo's hand-maintained CI survives init byte-for-byte |
| `existing repo: init syncs the monitor workflow but seeds no main.yaml (#957)` | The same boundary stated positively: the monitor converges, main.yaml is new-repo-only (#927 / #928) |

### test/bats/integration/init_protected_paths_spec.bats (4)

| Test | Description |
|------|-------------|
| `every path the resync touches lies under a protected root (refs #1050)` | The rollback surface is derived from what the resync does, not from a list restated in the spec |
| `a rollback after a successful INI-to-TOML conversion restores the INI (refs base#1137)` | The other side of the containment pair (base#1137). That pair stopped a FAILED conversion from retiring the INI; this is a conversion that SUCCEEDS and is then rolled back. The migration writes `setup.toml` and renames `.setup.conf` to `.setup.conf.bak`, and the rollback surface named neither the source nor the name it is renamed to -- so the snapshot recorded `setup.toml` as absent and removed it, while the rename was left standing. The repo came out of a failed run carrying no configuration any shipped reader looks at, which is the outcome the containment exists to prevent, reached from the successful direction. |
| `a rollback after INI-to-TOML conversion drops the new numbered backup and keeps the prior .bak (#2732)` | - |
| `init that fails after converting both INI layers keeps every earlier numbered backup and leaves no new one (#2732)` | - |

### test/bats/integration/init_rollback_spec.bats (8)

| Test | Description |
|------|-------------|
| `just base init: the recipe passes straight through to init.sh (#937)` | - |
| `just base init: a mid-migration failure leaves the consumer byte-identical (#937)` | - |
| `just base init: the failed resync says it restored the files (#937)` | - |
| `a v0.41.0-style upgrade.sh (no trap): the consumer is left byte-identical (#937)` | - |
| `the current upgrade.sh: inner and outer rollback compose, not fight (#937)` | - |
| `a failed resync leaves the index clean, not just the working tree (base#1160)` | base#1160 -- a rolled-back resync left the smoke-tree rename staged |
| `a successful resync still stages the smoke-tree rename (base#1160)` | base#1160 -- dropping the stager must not drop the rename from the consumer's commit, which is strictly worse than the defect |
| `a failed resync leaves what the consumer had already staged alone (base#1160)` | base#1160 -- the rule _init_restore_index already held, pinned so the change above cannot quietly take it away |

### test/bats/integration/init_user_files_spec.bats (22)

| Test | Description |
|------|-------------|
| `init leaves every file the repo owner wrote at an installed path unchanged (base#2682)` | - |
| `init names every kept link path and stages none of the owner's uncommitted edits (base#2682)` | - |
| `an untouched copy of the previous release's file becomes the link on upgrade (base#2682)` | - |
| `an untouched copy two releases old becomes the link too (base#2682)` | - |
| `an edited copy of an old release and a copy of another base file are kept (base#2682)` | - |
| `a copy older than a shallow clone's history is kept and named (base#2682)` | - |
| `replacing a plain copy of base's file prints which file was replaced (base#2682)` | - |
| `a copy from a release that shipped the file at another path becomes the link (base#2682)` | - |
| `a copy that differs only in mode, line endings or one space is the owner's (base#2682)` | - |
| `a copy of the current file with another mode is the owner's (base#2682)` | - |
| `a .hadolint.yaml symlink to the owner's file is kept and not staged (base#2682)` | - |
| `an empty repo still gets the same nine project files, contents and modes (base#1737)` | - |
| `without a root Dockerfile init keeps the contents and modes of all nine project files (base#1737)` | - |
| `without a root Dockerfile init keeps symlinked project files and what they point to (base#1737)` | - |
| `without a root Dockerfile init keeps dangling project symlinks and creates no target (base#1737)` | - |
| `without a root Dockerfile init keeps the project files present and creates only the missing ones (base#1737)` | - |
| `a generated TEST.md counts the tests in the owner's own smoke spec (base#1737)` | - |
| `without a root Dockerfile init names each kept project file once and does not call it created (base#1737)` | - |
| `the README and its translations are reported kept or created separately (base#1737)` | - |
| `one kept translation is named alone and the set is not called created (base#1737)` | - |
| `a kept project file is logged as init_user_file_kept with its path (base#1737)` | - |
| `--help says a repo without a root Dockerfile keeps the files it already has (base#1737)` | - |

### test/bats/integration/just_runner_version_spec.bats (1)

| Test | Description |
|------|-------------|
| `test-tools image: just --version equals the declared pin (#948)` | - |

### test/bats/integration/kcov_merge_union_spec.bats (3)

the in-job parallel coverage mode (base#726) runs the suite as N independent
kcov processes over disjoint slices and merges their reports with `kcov
--merge`. The merged report is then read as the PROJECT's figure -- the
release badge publishes it, and `just release coverage-badge` accepts it
because the run stamps `scope=full`.

Everything about that rests on one property of a tool this repo does not
own: a line covered in ONE slice and not another must be covered in the
merge. Union is the only correct reading. A sum inflates a shared library's
lines with the slice count; an intersection or a last-writer-wins would
report a whole-suite run as a fraction of itself. base#730 closed exactly
that class of defect on the OTHER merge -- the coverage-gate's per-line
union over the CI matrix's shard artifacts -- and that fix says nothing
about this one, because this one is kcov's.

The unit spec for the mode (test/bats/unit/coverage_local_spec.bats) mocks
kcov, which is right for pinning what the runner CALLS and wrong for pinning
what kcov DOES. This spec runs the real binary from the test-tools image
over a subject with two disjoint branches, so a kcov upgrade that changed
the merge is a red test here rather than a quiet drop in the published rate.

Deliberately NOT asserted: hit COUNTS. Cobertura carries a per-line `hits`,
and whether a merge adds them or takes the maximum is kcov's business --
nothing in this repo reads the number, only `hits > 0`. Asserting the
arithmetic would pin an implementation detail and fail on a change that
costs this repo nothing.

| Test | Description |
|------|-------------|
| `kcov: two slices of one subject cover different lines (#726)` | the guard that keeps every other case in this file from being vacuous. If both slices covered the same lines, a merge that dropped one input entirely -- or that intersected rather than unioned -- would still produce the right answer, and the union assertion would prove nothing. So: the two slices must genuinely disagree, in both directions. |
| `kcov --merge: the merged covered set is the UNION of the slices' (#726)` | the property the whole mode rests on. A line covered in ONE slice is covered in the merge -- exactly the union, neither more nor less. Asserted as set EQUALITY rather than as a count or a rate, because a merge that lost one slice's lines and gained an equal number of another's would match on any percentage and be wrong. |
| `kcov --merge: the merged instrumented set is the union, not a sum (#726)` | the denominator half, and the one a SUM would break first. Each slice's kcov runs with the same `--include-path`, so both reports carry the whole instrumented file; adding their `lines-valid` would count every shared line once per slice and drive the rate down as the slice count rose. That is base#730's defect, on the other merge. The merged denominator must be the union -- here, identical to either slice's. |

### test/bats/integration/prev_release_upgrade_spec.bats (28)

| Test | Description |
|------|-------------|
| `the window holds only stable releases from v0.43.0 below the tree, newest first (base#1729)` | The window is the set of releases a consumer may still be driving (base#1055, base#1041): every stable release from the v0.43.0 floor up to, but not including, the tree under test. A count-sliced window drops the floor once enough releases follow it and keeps pre-floor releases before the floor exists. This arm checks only the bounds and the order: no line is a pre-release, below the floor, at or above the tree, or out of newest-first order. It has no upstream listing, so it cannot see a missing release; that half is pinned by prepare_prev_release_spec.bats, which mocks upstream. |
| `every window release is one a driver arm reaches (base#1948)` | The driver arms below read only lines 1 and 2 of the window, so a third release in it is materialised and driven by nothing: the suite stays green while that release goes untested. This arm makes that gap red the first release it bites. The 2 is the set of indices the arms ask `_release_tag` for, counted by hand; base#1948 makes the arms drive every window line and removes this arm. |
| `the newest released upgrade.sh leaves a tree its own command can upgrade again (#1077)` | An upgrade that deletes the command that performed it passes every other arm here -- one successful run over a tree nobody asks to upgrade again -- and fails at the consumer's terminal on their next release |
| `the previous released upgrade.sh leaves a tree its own command can upgrade again (N-1, #1077)` | The newest release is already on the path the current tree ships, so only the older driver names a path that has to be kept alive by a forwarder; pinning both ends is what stops this narrowing to one tag |
| `the oldest supported upgrade.sh commits what the migrations rewrote (#1036)` | The commit is made by the consumer's OWN released upgrade.sh, so the only proof that the migrated Dockerfile lands in it is to let that script drive; a unit test on the staging helper passes while the real upgrade still leaves the file behind |
| `the newest supported upgrade.sh commits what the migrations rewrote (#1036)` | The oldest driver is the only one whose own Step 5 misses the Dockerfile, so an arm that ran only there would go quiet as the window slides forward and the fix could be deleted with the suite green; the newest driver still leaves the rest of the resync unstaged without it |
| `a released upgrade.sh still migrates a hand-written .env to .env.local (#868)` | - |
| `the #868 .env arm holds with a seed that already carries .env.local (#1950)` | base#1950 -- once a released init.sh seeds .env.local itself, the #868 arm would find that seeded file instead of the migrated one and go red on a consumer the migration handled correctly; this pins the arm's own pre-migration seed so the release can be tagged. |
| `a released upgrade.sh leaves an operator's existing env overrides in effect (base#1163)` | base#1163's loss was done BY the upgrade path, so it reached operators who had only followed the documented procedure, and the only thing holding it off since is a comment in init.sh saying why the converter is not called -- a comment nothing refutes and a later change can delete. The sibling base#868 arm cannot see it: it reads `.env.local` by name, and the loss recreates that name as a comment-only scaffold, so the file whose emptiness IS the defect satisfies it. This arm resolves the value through the emitted compose's own env_file chain rather than reading a named file, so it stays the same question when the env.local.toml readers move which file carries it (base#1168). The newest driver is the one an operator upgrading today runs, and the mechanism lives in the resync of the tree being upgraded INTO, which every supported driver reaches by the same route -- a second arm on an older tag would re-ask the identical question. |
| `the oldest supported upgrade.sh leaves the consumer running on its own configuration (#1086)` | The oldest driver predates the setup.conf relocation, so its own copy carries no migration for it -- this is the arm that fails when the fix lives anywhere the old driver cannot reach, and the upgrade it describes exits 0 with the repo's configuration gone |
| `the newest supported upgrade.sh leaves the consumer running on its own configuration (#1086)` | The newest driver reaches the relocation through its own pre-pull copy, so it answers the same question by a different route; pinning both ends is what stops the guard being read as "only the old driver has to carry a repo's config through an upgrade" |
| `a re-established subtree leaves the consumer running on its own configuration (#1086)` | The arms above ask through a released driver, so they stop being able to see #1086 the moment the compatibility window no longer reaches back past the relocation (base#1084); this one drives init.sh directly, and it is the only coverage the re-establish path -- which never runs upgrade.sh at all -- has |
| `the newest released upgrade.sh drives the current tree to a working consumer` | - |
| `the previous released upgrade.sh drives the current tree to a working consumer (N-1)` | - |
| `a released upgrade.sh runs the migration the version interval covers, and only that one (base#1097)` | The interval is the whole mechanism, and the oldest supported driver is the population it exists for -- its vendored copy knows nothing about any migration, so the only code that can select one is the init.sh the pull just landed. Measured on the unfixed tree the arm cannot even seed: nothing in the published release declares a version-bound migration |
| `neither a standalone resync nor the next release re-runs a migration the interval already covered (base#1097)` | Running once is half the contract. Base cannot stop the consumer re-running `just base init`, and it cannot stop them taking the next release; both re-enter the same runner, and a mechanism that applied everything it had on either would re-run work already done -- the double-apply the declared-interval shape exists to make impossible |
| `an interval the history can no longer supply can be named by hand and re-run (base#1097)` | Every warning this runner emits leaves a consumer owed work, and until the interval can be named by hand none of them could be acted on: the released driver commits at Step 4, so the merge the interval was read from is gone before the user has seen the message. The arm drives the recovery through `just base init`, which is what the message tells them to run, on a tree where the automatic path has already correctly declined |
| `a released upgrade.sh retires the stale devel-scoped restart default (base#1110)` | The population base#1110's migration exists for is a repo arriving from before the rescope, and the defect was that no such repo could reach it. This is that repo, driven by its own released driver over a real pull, reading the answer out of the file the readers use -- the one arm that was impossible to write while the gate read the tree the pull replaces |
| `a released upgrade.sh leaves a post-rescope restart = no alone (base#1110)` | The fail-safe is the other half, and it is the half the old gate was built to protect: past the rescope a `no` cannot be told from a choice somebody made, so a repo whose interval STARTS at the rescope must keep the value it arrived with. An arm that only proved the rewrite would pass just as well over a migration that rewrote everybody's |
| `a released upgrade.sh failing after init keeps .setup.conf, .setup.conf.local and prior backups, and retry + build uses old settings (#3037)` | - |
| `a released upgrade.sh failing after init keeps .setup.conf and .setup.conf.local without prior backups (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh failing after init keeps both INI files and prior backups, never commits them, and the retry builds with them (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh failing after init keeps both INI files in place when no backup exists (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh failing after init adopts .setup.conf.local edits made before retry (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh retry keeps edited setup.local.toml and modified .setup.conf.local with warning (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh retry keeps edited setup.local.toml and untouched .setup.conf.local with warning (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh adopts .setup.conf.local edits when user commits before retry (#3037)` | - |
| `the published v0.43.0-rc9 upgrade.sh retires untouched .setup.conf.local without warning when user commits before retry (#3037)` | - |

### test/bats/integration/release_archive_contract_spec.bats (14)

Drives `script/ci/release-archive.sh` against the REAL shipped payload
manifest (`script/ci/release/archive.manifest`) over synthesised consumer
trees. base's own checkout cannot stand in for a consumer -- it has no
`.base/` subtree (it is the template source) and its smoke templates live
under `dist/` -- and, more to the point, a real tree cannot express the case
that matters: a repo deliberately MISSING a standard path. That vacuity is
why the same defect shipped twice.

| Test | Description |
|------|-------------|
| `archive manifest: a current-layout consumer (test/bats/smoke/) archives its whole payload (#914)` | Full payload, `test/bats/smoke/` layout: every declared path lands |
| `archive manifest: a previous-layout consumer (test/smoke/) archives without restructuring (#914)` | `test/smoke/` layout archives with no restructuring (the v0.42.0 casualty) |
| `archive manifest: neither smoke layout present still cuts a release (#914)` | No smoke tree at all still cuts a release; the absence is reported |
| `archive manifest: a consumer with no doc/ and no .hadolint.yaml still archives (#914)` | Missing docs + lint config degrade the archive, they do not fail it |
| `archive manifest: a consumer with no script/ wrappers still archives (#914)` | Missing wrapper tree degrades the archive, it does not fail it |
| `archive manifest: a tree with no Dockerfile fails, naming Dockerfile (#914)` | Mandatory gap fails naming `Dockerfile`, never `cp: cannot stat` |
| `archive manifest: a tree with no .base/ subtree fails, naming .base/ (#914)` | Mandatory gap fails naming `.base/`, never `cp: cannot stat` |
| `archive manifest: declares exactly two required entries (Dockerfile and .base/) (#914)` | Pins the mandatory set so widening it is a deliberate, reviewed edit |
| `archive manifest: still declares every path the hardcoded cp list carried (#914)` | No payload path was silently pruned while making the list tolerant |
| `archive manifest: a payload entry deleted behind its own comment is no longer declared (#914)` | The payload guard cannot be satisfied by the prose that explains the entry |
| `archive manifest: names no wrapper that init.sh no longer creates at the repo root (#914)` | The #558 instance: no removed root wrapper is declared as a payload path |
| `archive manifest: archives consumer root justfile symlink and setup.toml (#3017)` | Consumers run `just setup` from an unpacked archive; root `justfile` symlinks through `script/justfile` into `.base/`, and `setup.toml` holds the repo's committed configuration (#3017) |
| `archive manifest: a consumer with no root justfile and no setup.toml still archives (#3017)` | Standard consumer files are optional so older or custom layouts still cut a release, while naming both absent paths in the tag log (#3017) |
| `archive manifest: unarchived-files note drops .setup.conf and does not exclude setup.toml (#3017)` | Prevents the manifest's unarchived-files note from contradicting the payload by keeping stale `.setup.conf` or misclassifying `setup.toml` (#3017) |

### test/bats/integration/setup_set_comments_spec.bats (3)

| Test | Description |
|------|-------------|
| `setup set with inline comments and hash values matches between config-gen and toml_bridge (#2982)` | - |
| `setup set --local with inline comments matches across merged layers in config-gen and toml_bridge (#2982)` | - |
| `TUI _write_setup_conf with inline comments matches between config-gen and toml_bridge (#2982)` | - |

### test/bats/integration/smoke_layout_convergence_spec.bats (5)

The two init.sh paths must converge on the smoke layout. Divergence here is
invisible to per-path unit tests and only surfaces on a real downstream repo
months later, which is exactly how this was found.

| Test | Description |
|------|-------------|
| `created and migrated repos agree on the smoke tree layout (#1044)` | The two init.sh paths converge on the layout |
| `created and migrated repos agree on the Dockerfile smoke sources (#1044)` | The two init.sh paths converge on the COPY sources |
| `the migrated repo keeps its own spec, moved rather than dropped (#1044)` | The repo own spec survives the move |
| `the migrated repo's per-stage placeholders match a created one byte for byte (#1044)` | Placeholders come from one definition, so they cannot drift |
| `migrating twice is the same as migrating once (#1044)` | Idempotent end to end, not only per function |

### test/bats/integration/test_tools_pins_spec.bats (1)

The image really ships the versions its Dockerfile pins -- the behavioural
half of `test/bats/unit/test_tools_pins_spec.bats`. The suite runs INSIDE
the test-tools image, so every tool on `PATH` is the image's own copy and
the probe the roster names can simply be run. Fail-closed, for the reason
its `just` sibling states: an image whose tool disagrees with the
declaration is exactly the drift this exists to report, and a skip would
restore the silence. A probe that cannot run at all is reported too -- it is
not evidence that the version is right.

| Test | Description |
|------|-------------|
| `test-tools image: every pinned tool answers with the declared version (#1012)` | It iterates the roster rather than a list of tools, so a pin declared tomorrow is asserted tomorrow -- and a probe that cannot run at all is reported rather than read as agreement. |

### test/bats/integration/test_tools_toml_bridge_spec.bats (3)

The suite runs INSIDE the test-tools image, so `/usr/local/bin/toml-bridge`
on this filesystem is the copy every downstream repo inherits through the
test-tools-stage pattern. What stood for that seam was a grep for the `COPY
--from=` line in the Dockerfile, and a grep cannot tell a parser from a
file: the final stage installed no interpreter, so the bundled bridge
answered `env: 'python3': No such file or directory` on four published tags
while the grep stayed green and the ADR went on saying the capability was
there.

So these cases RUN it and read what it printed. An exit status alone would
not have separated the two states either: the shebang's failure and a parse
are both "the process ended", and only the parsed output says which one
happened. The last case drives the bridge to a non-zero exit on purpose, so
a probe that could not fail cannot be mistaken for one that passed.

DELIBERATELY FAIL-CLOSED, for the reason its pin sibling states
(test/bats/integration/test_tools_pins_spec.bats): an image that cannot run
the parser it ships is exactly the drift this exists to report, and a skip
would restore the silence.

| Test | Description |
|------|-------------|
| `test-tools image: the bundled toml-bridge parses TOML from stdin to JSON (#1222)` | The JSON contract is what the shim's non-KV mode returns to its callers, and the expectation is a worked example rather than a second parse of the same input -- a bridge that echoed its stdin, or one whose interpreter was missing, answers neither. |
| `test-tools image: the bundled toml-bridge emits the KV lines conf.sh reads (#1222)` | KV is the mode conf.sh actually loads a config through, and it is the one that carries a TYPE decision across the boundary: an unquoted TOML integer has to arrive as the bare digits bash compares, not as a quoted string or a Python repr. |
| `test-tools image: the bundled toml-bridge refuses malformed TOML under its own name (#1222)` | The case that keeps the two above from being satisfied by anything that merely produces bytes. A real parser REFUSES malformed input and says so under its own name; an interpreter that never started fails too, which is why the message is read and not just the status. |

### test/bats/integration/upgrade_spec.bats (58)

End-to-end verification for `upgrade.sh` driving a real subtree update
against a fake template remote (bare repo with `v0.9.5` / `v0.9.7` tags on a
minimal subtree layout) attached to a sandbox downstream repo. **Level 1**
(no Docker). Exercises the happy path, the pre-flight guards, the
destructive-FF rollback path added after the Jetson v0.9.7 incident (stubs
`git-subtree pull` via `GIT_EXEC_PATH` to simulate the bug and asserts the
repo is restored), and Step 5's declarative Dockerfile/entrypoint migration
pass (#567 / #579) — sourcing `lib/dockerfile_migrate.sh` and running
`apply_migrations` over the repo-root Dockerfile + sibling
`script/entrypoint.sh` (the per-migration {detect, transform} units are
unit-tested in `dockerfile_migrate_spec.bats`), plus the pre-pull
`[lifecycle] restart` default retirement observed through a real upgrade
run.

| Test | Description |
|------|-------------|
| `upgrade.sh updates the vendored rule in place and commits it (base#2523)` | A real subtree pull runs the new init and commits the refreshed block. |
| `upgrade.sh v0.9.7: bumps .base/.version, pulls new content, updates main.yaml` | - |
| `upgrade.sh v0.9.7: the upgrade commit names the refs it actually rewrote (#1112)` | The commit message used to assert a general rule, and it was false on exactly the repos whose unnamed worker ref it had just left behind (#1112) |
| `upgrade.sh v0.9.7: the upgrade commit tells a moved org from a bumped @ref (base#2118)` | A ref that is not a release tag moves to the current org but is not bumped, so a commit message that lists it as updated to the new version records something that did not happen (base#2118) |
| `upgrade.sh v0.9.7: the upgrade commit names every bumped worker and no other (base#2118)` | The message names what changed, so it has to read the ref that changed: a comment behind it, or a second ref on the same line, must not stand in for it, and a worker two jobs call is still one worker (base#2118) |
| `upgrade.sh v0.9.7: a worker ref the rewrite cannot reach is reported (base#2118)` | A ref the rewrite cannot reach stays at an org that no longer resolves, or at the old release. Exiting 0 over it and recording that nothing needed updating hides a job that will fail on the next run (base#2118) |
| `upgrade.sh v0.9.7: a worker ref pinned to a commit sha is moved or reported (base#2172)` | A ref pinned to a commit sha has no version for the rewrite to match, so an upgrade left it at the old commit and said nothing. A sha whose line names the release it is moves to the target's commit; any other sha that is not that commit is named with its line (base#2172) |
| `upgrade.sh v0.9.7: a sha ref is moved to the commit of an annotated tag, not to the tag object (base#2172)` | An annotated tag has a sha of its own, and a workflow ref written with it does not start. The sha written is the commit the tag points at (base#2172) |
| `upgrade.sh Step 5 announces the migration pass (#567)` | Step 5 runs the declarative migration dispatcher |
| `upgrade.sh heals a legacy wrapper-COPY Dockerfile via the migration list (#567 m1)` | End-to-end wrapper-copy heal + staged into the upgrade commit |
| `upgrade.sh nounset-guards a sibling entrypoint ROS source (#567 m8 / #579)` | End-to-end entrypoint nounset guard around the ROS setup.bash source |
| `upgrade.sh keeps a migrated entrypoint's 100755 mode in git (base#1323)` | a migration that rewrites a committed 100755 entrypoint must not turn it into 100644 in the upgrade's commit (base#1323). |
| `upgrade.sh Step 5 continues cleanly when no Dockerfile at repo root (#567)` | Subtree-only repos (no consumer Dockerfile) skip silently |
| `upgrade.sh migrations are idempotent — already-migrated Dockerfile unchanged (#567)` | A second upgrade is a no-op on an already-migrated Dockerfile |
| `upgrade.sh keeps the pip install when the repo ships real requirements (#956)` | Fanout guard: Step 5 must not delete a working dependency install |
| `upgrade.sh prints each Dockerfile migration notice once per run (base#1372)` | One upgrade reaches the migration dispatcher twice -- through the init.sh its Step 3 re-runs and again at its own Step 5 -- and every notice the dispatcher prints came out on both passes. Each warning, the ENTRYPOINT advisory and the summary line must print once per run |
| `upgrade.sh v0.9.7 is idempotent on a second run` | Re-run is no-op |
| `upgrade.sh --check reports update available from v0.9.5 → v0.9.7` | --check flag |
| `just base update (downstream entry): exit 0 when update available (#175, #546, #652)` | Regression #175: recipe wraps exit 1 (skips w/o just) |
| `just base update (downstream entry): exit 0 when up-to-date (#546)` | Up-to-date path stays green (skips w/o just) |
| `upgrade.sh --check: a fetch failure exits 2 or above, not the 'update available' 1 (base#1370)` | A fatal --check error is not "update available" (base#1370) |
| `just base update (downstream entry): a fetch failure exits non-zero with the check's own code (base#1370)` | Recipe propagates a failed check (skips w/o just, base#1370) |
| `upgrade.sh --check: a refused WRAPPER_TRANSCRIPT exits 2 or above, not the 'update available' 1 (base#1370)` | Every fatal --check path, not only the fetch, exits >= 2 (base#1370) |
| `upgrade.sh --check: a missing sourced helper exits 2 or above, not the 'update available' 1 (base#1370)` | A failure before any upgrade.sh code runs is still not "update available" (base#1370) |
| `just base update (downstream entry): a refused WRAPPER_TRANSCRIPT exits non-zero (base#1370)` | Recipe propagates a check refused outside _error (skips w/o just, base#1370) |
| `upgrade.sh fails fast when git identity is missing` | Pre-flight identity guard |
| `upgrade.sh fails fast when MERGE_HEAD is present` | Pre-flight merge-state guard |
| `upgrade.sh leaves no merge in progress when the subtree pull conflicts (#956)` | A conflicting pull aborts its own merge instead of leaving a mid-merge tree |
| `upgrade.sh --check: an unreachable remote logs upgrade_fetch_failed, not upgrade_rollback (base#1369)` | A log filtered for rollbacks must not see one on every network failure; a fetch failure under --check logs a fetch-failure body |
| `upgrade.sh (no version): an unreachable remote logs upgrade_fetch_failed, not upgrade_rollback (base#1369)` | The bare upgrade resolves the latest tag first; failing that fetch pulled nothing, so it is a fetch failure, not a rollback |
| `upgrade.sh: an unknown argument logs upgrade_unknown_arg, not upgrade_rollback (base#1369)` | A typo on the command line is an argument error; logging it as a rollback reports a repo restore that never happened |
| `upgrade.sh --check: an extra argument exits 2 with upgrade_unknown_arg, not the 'update available' 1 (base#2536)` | - |
| `upgrade.sh: --lang with no value logs upgrade_arg_missing_value (base#1369)` | `--lang` with no value is an argument error too; it used to die through a bare `${2:?}` expansion that logged no event at all |
| `upgrade.sh: a tree that is not a git repository logs upgrade_not_a_git_repo (base#1369)` | A downstream tree copied without its .git dies on the merge-state preflight's `git rev-parse --git-dir`; under set -e that used to leave only git's own stderr and no event naming what failed |
| `upgrade.sh: a repo with no commits logs upgrade_no_commits (base#1385)` | A downstream tree in a repo with no commits yet (git init, unborn HEAD) passed the merge-state preflight and then died under set -e on `git rev-parse HEAD` with only git's own stderr and no event |
| `upgrade.sh rolls back when git-subtree does a destructive fast-forward` | Destructive-FF rollback |
| `upgrade.sh rolls back the whole upgrade when a post-pull step fails` | - |
| `upgrade.sh: a successful upgrade finalizes its transcript (base#1371)` | - |
| `upgrade.sh: a rolled-back upgrade restores the repo AND finalizes its transcript (base#1371)` | - |
| `upgrade.sh: a rolled-back upgrade keeps the failing step's own exit code (base#1371)` | The rollback reads the exit status the transcript handler hands it rather than its own; with a failing step that exits 1, a rollback that always reported 1 would be indistinguishable, so the step exits 7 and the caller and the transcript must both carry 7 |
| `upgrade.sh: a failed rescue reset says so, exits 1 and still finalizes its transcript (base#1371)` | A rescue reset that cannot run is the one rollback outcome where an `exit` inside the exit-time callback would skip the transcript finalize, and where a "restored" message would tell the user a still-broken tree is safe to build on; init.sh leaves an index.lock behind so the reset fails |
| `upgrade.sh: a post-pull rollback logs upgrade_rollback only once the repo is restored (base#1369)` | A rollback record logged before the rescue reset runs claims a restore that has not happened; the exit rollback logs it only after |
| `upgrade.sh: an integrity-check rollback logs upgrade_rollback only once the repo is restored (base#1369)` | The integrity-check rollback is the second restore path; it too logs upgrade_rollback only after the reset has put the repo back |
| `upgrade.sh: a failed post-pull reset logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | When the exit rollback's reset fails, the tree is not restored, so the log carries upgrade_rollback_failed and no upgrade_rollback |
| `upgrade.sh: a failed integrity-check reset logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | The integrity-check rollback's reset can fail the same way; the stub leaves an index.lock after its destructive reset so the rescue reset cannot run |
| `upgrade.sh: a failed post-pull cleanup logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | The reset can succeed and the sweep of upgrade-created files still fail; a failed removal followed by a successful one must not read as a restored repo, so the log carries upgrade_rollback_failed and no upgrade_rollback while the leftover file is still there |
| `upgrade.sh: a failed integrity-check cleanup logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | The integrity-check rollback runs the same sweep; a failed removal there must not end on upgrade_rollback either |
| `upgrade.sh: a failed untracked-file enumeration logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | The sweep cannot remove files it never enumerated; when listing the untracked files fails, the rollback has not restored the tree and must end on upgrade_rollback_failed, never upgrade_rollback |
| `upgrade.sh: a failed pre-upgrade untracked snapshot stops the upgrade before the pull (base#1384)` | The pre-upgrade snapshot is what tells a rollback the user's own untracked files from the ones the upgrade created; a snapshot that failed to enumerate would make a later rollback sweep the user's files, so a failed snapshot must stop the upgrade before anything is pulled |
| `upgrade.sh: a rollback removes upgrade-created files whose names git quotes (base#1381)` | An aborted upgrade's files must all go, including those whose names git quotes; otherwise the rollback reports a restore that left them behind |
| `upgrade.sh: a rollback keeps the user's own untracked files whose names git quotes (base#1381)` | The snapshot and the sweep must agree on a quoted name, or a rollback deletes a file the user made before the upgrade started |
| `upgrade.sh: an aborted conflicting pull logs upgrade_subtree_pull_failed, never upgrade_rollback (base#1369)` | Aborting a conflicted pull's merge puts back a repo nothing was committed to; it is not a rollback, and a successful abort ends on upgrade_subtree_pull_failed with no upgrade_rollback record |
| `upgrade.sh: a failed merge abort logs upgrade_rollback_failed, never upgrade_rollback (base#1369)` | A merge abort that fails leaves the tree mid-merge; the log says upgrade_rollback_failed and claims no rollback |
| `upgrade.sh (#654 relocated): git subtree pull uses --prefix=.base, not --prefix=base` | Walk-up self-location resolves the subtree prefix to `.base` after the deep relocation; real subtree pull lands with no stray `base/` dir |
| `upgrade.sh refuses to run when the subtree root carries .git (base template source, #721)` | - |
| `upgrade.sh names a vendored edit on a path upstream did not touch (#1092)` | A squashed subtree pull reports a hand edit only where upstream touched the same path, so an edit to a path base shipped identically across the interval rides through the upgrade with no conflict and no message; the one real instance in the org sat in a vendored tree across seven releases and an upgrade before a byte-exact census found it, and silence is what invariant 2 exists to forbid |
| `upgrade.sh names a file the consumer added inside the vendored tree (#1092)` | The edited-path case and the extra-file case reach the report by different sides of the tree comparison, and a check built only on the first reads a file the consumer added into the vendored tree as upstream's own; that is the shape the census counted separately as only-in-consumer |
| `upgrade.sh reports no vendored drift when the pull lands byte-exact (#1092)` | The negative control for the two arms above. A report that fires on every upgrade names nothing, and the census that motivated this check reported zero partial upgrades across 2217 files -- so a clean pull has to stay quiet, and this is the arm that fails if the comparison picks up the resync's own work rather than the consumer's |

### test/bats/integration/verify_tag_current_spec.bats (8)

| Test | Description |
|------|-------------|
| `verify_tag_current.sh: a tag that still points at the checked commit is admitted (base#2856)` | - |
| `verify_tag_current.sh: a tag that now points at another commit is refused, naming both commits (base#2856)` | - |
| `verify_tag_current.sh: a deleted tag is refused, even when a branch ends in the same name (base#2856)` | - |
| `verify_tag_current.sh: tags that cannot be read are refused, not taken as unchanged (base#2856)` | - |
| `verify_tag_current.sh: the tags are asked for three times before it gives up (base#2856)` | - |
| `verify_tag_current.sh: a reply cut off by a failure is dropped before the retry (base#2856)` | - |
| `verify_tag_current.sh: a ref that is not a tag is refused (base#2856)` | - |
| `self-test.yaml: the last step before the Release asks whether the tag moved, and its refusal stops the job (base#2856)` | - |

### test/bats/integration/verify_tag_on_main_spec.bats (6)

Tests for `script/ci/verify-tag-on-main.sh`, the guard the release worker
runs before cutting a Release. The org's tag rulesets (base#1124) admit any
commit that passed CI, including one that went green inside a PR that was
never merged, because a tag ruleset can only ask whether the target commit
passed its checks -- not whether it is on main. This guard asserts the one
thing the ruleset cannot: the commit under release is an ancestor of the
remote's main (base#1143). It is deliberately ONE rule for both of the
worker's entry paths -- a pushed tag and the direct auto-release call whose
commit is main's own tip -- so these drive a real git graph: a historical
main commit and the tip pass, a commit on an unmerged branch is refused, and
every unreadable case (no GITHUB_SHA, an unfetched main ref) fails CLOSED
with a message rather than passing, since failing to know where main is is
not evidence the commit is on it. The refusal writes to stderr only, so a
caller cannot mistake it for a pass.

Level: integration -- the subject's whole job is a `git merge-base
--is-ancestor` query, so the fixtures are real repositories rather than
stubs.

| Test | Description |
|------|-------------|
| `verify-tag-on-main: a commit on main is admitted` | A historical main commit (not the tip) is on main and must pass -- the guard tests reachability, not equality with the tip, so releasing an older main commit is admitted. |
| `verify-tag-on-main: main's own tip is admitted (the auto-release path)` | The direct auto-release path (release-version.sh's `version` input) runs on a push to main, so GITHUB_SHA is main's tip. The single rule admits it with no special case -- this pins that the tip passes. |
| `verify-tag-on-main: a commit that is not on main is refused, naming it` | The whole point. A commit on a branch that was never merged is exactly what the tag ruleset admits (it passed CI) and what this refuses, naming the commit so the failure says which tag to delete. |
| `verify-tag-on-main: an unset GITHUB_SHA is refused` | No commit to check is a caller-contract error, not a pass. The release job always has GITHUB_SHA; its absence means this was wired wrong, and guessing "on main" would defeat the guard. |
| `verify-tag-on-main: an unresolvable main ref is refused, not treated as off-main` | The fail-closed property. If main was never fetched the ref does not resolve, and "not an ancestor of nothing" must NOT read as off-main -- it is refused by name so a missing fetch step fails loudly rather than quietly blocking every release or, worse, passing one it never checked. |
| `verify-tag-on-main: a refusal prints nothing on stdout` | The release step must never mistake a refusal for a pass. A refusal writes to stderr and prints nothing on stdout, so no wiring that keys off this step's stdout can misread it. |

### test/bats/integration/wrapper_compose_dispatch_spec.bats (10)

Behaviour-based assertion (#490) that every wrapper routes its `docker
compose` calls through the `-p`-injecting dispatcher. Reuses the
`fresh_clone_portability_spec.bats` fixture pattern (cp `/source` ->
`.base/`, symlink the wrappers from the repo root, materialize `.env` +
`compose.yaml` via `build.sh --dry-run`), then runs each wrapper with
`--dry-run` and inspects the planned `[dry-run] docker compose -p <project>
<verb>` line. Immune to internal renames (replaces the old name-coupled
`_compose_project` / `_app_cleanup` greps in `template_spec.bats`) and
catches a raw-`docker compose` bypass (a missing `-p`). **Level 1** (no
Docker invocation).

| Test | Description |
|------|-------------|
| `build.sh --dry-run dispatches compose build with -p project flag` | build dispatch |
| `run.sh --dry-run (default devel) dispatches compose up + exec with -p` | run devel up+exec |
| `exec.sh --dry-run dispatches compose exec with -p` | exec dispatch |
| `stop.sh --dry-run dispatches compose down with -p` | stop dispatch |
| `run.sh foreground --dry-run installs cleanup that downs with --remove-orphans` | EXIT-trap cleanup |
| `no wrapper dispatches compose without -p (bypass regression)` | bypass catcher |
| `the -p project name and compose.yaml's name: are one value, not two computations` | - |
| `[project] name in setup.local.toml moves BOTH the -p and the emitted name:` | - |
| `two checkouts of one repo dispatch different projects after a local override` | - |
| `an unchanged repo keeps the project name it resolved before [project] existed` | - |

<!-- /generated -->
