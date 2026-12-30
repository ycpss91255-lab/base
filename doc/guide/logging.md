# Logging output to host

Part of the [base README](../../README.md). The README keeps a short summary of this topic and links here.

Set `[logging] local_path` to tee container stdout/stderr to a host-side
file, in addition to the docker daemon's json-file log:

```toml
[logging]
local_path = "./log/"   # repo-relative; or /abs/, or ~/dir/
container_log_keep = 20  # keep at most N most-recent per-start files
container_log_days = 14  # AND drop files older than D days (stricter wins)
```

Re-run any wrapper to regenerate `compose.yaml`. On each container start
the tee writes a per-start file `<local_path>/<svc>_<ts>.log` and repoints
a stable symlink `<local_path>/<svc>.log` at it (glog-style): `tail
<svc>.log` always shows the current run, while earlier runs stay on disk.
Old per-start files are pruned by `container_log_keep` most-recent AND
`container_log_days` age (stricter wins), never the symlink. `docker logs
<ct>` is unaffected (json-file keeps rolling history).

Setting `[logging] local_path` is the only step for any repo running
base's `ENTRYPOINT` orchestrator, which sources the helper for you. A repo
still running its own `/entrypoint.sh` as the `ENTRYPOINT` should take the
one-time migration in [entrypoint.md](entrypoint.md). Until it migrates,
that file needs this single un-guarded line before its final `exec`:

```bash
. /usr/local/lib/base/logging.sh
```

The helper is COPY'd into the image at the stable in-image path
`/usr/local/lib/base/logging.sh` by `Dockerfile`'s devel stage (refs
#368), together with its `logrotate.sh` sibling (refs #805), so the
source line works at build-time AND runtime in every workspace layout —
no `$USER` deref, no workspace bind-mount dependence.

Troubleshooting: `local_path` set but the host file stays empty → check
which model the repo is on (`grep ENTRYPOINT Dockerfile`). On the
orchestrator, nothing else is needed; on its own `/entrypoint.sh`, check
that file actually contains the source line
(`grep logging.sh script/entrypoint.sh`).

## Wrapper transcripts

Separate from the container-app logging above, each non-interactive
container-ops verb (`just docker build` / `setup` / `stop` / `prune` /
`upgrade`) tees its own combined output to a plaintext transcript for
debugging:

```
log/<verb>/<UTC-ts>-<traceid8>.log    # normally ANSI stripped
log/<verb>/latest.log                 # symlink to the most recent run
```

The terminal output is unchanged (stdout and stderr stay separate); the
transcript normally copies the output without ANSI escapes, ending in a
`transcript_complete exit_code=… duration=…s` line. Retention keeps the
most recent `wrapper_transcript_keep` (20) per verb and drops anything
older than `wrapper_transcript_days` (14), stricter wins. Turn it off
with `[logging] wrapper_transcript = false`. Interactive verbs
(`run` attached / `exec` / `setup-tui`) capture only the orchestration
phase and then detach before the interactive session (`run -d` is
non-interactive and is captured in full). `log/` is git- and
docker-ignored automatically.

At exit or before an interactive session, the wrapper waits for both
output streams to drain and tries to recover interrupted runs for the
same verb. If recovery fails, it keeps the raw file for a later attempt.
It then appends the closing line to the current capture. If conversion
fails, the wrapper tries to rename the current raw file
directly to `.log` and point `latest.log` at it. This log can contain
ANSI escapes. If the target already exists, the wrapper keeps the
`.log.raw` file and leaves `latest.log` unchanged.

If a wrapper is killed before it finishes, its output stays in a
`.log.raw` file. With `flock`, the next transcript for the same verb
skips locked files and symbolic links. It converts unlocked files with
an owner record to plain `.log` files, preserving their modification
times so both retention limits apply. A recovered log may lack the
completion line. Only files with an owner record trigger cleanup of
matching conversion scratch files. Files without an owner record are removed only after
`wrapper_transcript_days`. If `flock` is missing or cannot lock the
current file, the wrapper still records output without an owner record.
Recovery skips any file it cannot lock.

```toml
[logging]
wrapper_transcript = true   # kill switch (default true)
wrapper_transcript_keep = 20
wrapper_transcript_days = 14
```

The `WRAPPER_TRANSCRIPT` environment variable **outranks that conf key**,
in both directions, for one invocation:

```bash
WRAPPER_TRANSCRIPT=false just docker build   # no transcript, conf untouched
WRAPPER_TRANSCRIPT=true  just docker build   # transcript even if the conf says false
```

It exists so a CI job or a test run can switch capture off without editing
a file that is committed and shared (base's own suite exports it, which is
why its specs never leave a `log/` tree in the checkout). Because it wins
over a setting you configured and can read back in `setup.sh show`, only
`true` and `false` are accepted: any other value **aborts the verb** naming
the variable, rather than quietly handing the decision back to the conf
key. Unset (or empty) means "no override".

To browse a transcript in [lnav](https://lnav.org) with timestamp
ordering and level highlighting, load the bundled regex format once:

```bash
lnav -i .base/dist/script/docker/lib/transcript.lnav-format.json   # one-time install
lnav log/build/latest.log
```

It recognizes the `<ISO ts> [service] LEVEL: msg` lines (DEBUG / INFO /
WARN / ERROR / FATAL); raw docker output falls through as body. It
coexists with `log.lnav-format.json` (the JSON `*.jsonl` format).
