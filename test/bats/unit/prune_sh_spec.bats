#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/wrapper/prune.sh argument handling and target
# selection. Mirrors the sandbox/mock strategy from build_sh_spec.bats:
# a sandbox tree with symlinked prune.sh + a PATH-shimmed `docker` stub
# that echoes its argv so tests can assert which prune subcommand was
# invoked with which flags.
#
# Refs
#
# why: Unit tests for the new `script/docker/prune.sh` wrapper (#319) —
# atomic docker garbage cleanup with conservative per-target `--filter
# until=` defaults (network=10m, image=24h, builder=24h, volume=no filter).
# Sandbox + PATH-shimmed `docker` stub mirrors the build/run/exec/stop spec
# strategy; `docker compose` is never invoked here so no `.env` seeding is
# required beyond the sandbox layout.
#
# Covers: `--help` (en/zh-TW/zh-CN/ja), no-target exit-2 hint (English +
# zh-TW), `--until` / `--lang` value-required guards, unknown-flag exit-2,
# individual `--networks` / `--images` / `--builder` / `--volumes` dry-run
# output (each with its own default grace; volume output omits `--filter`),
# **`--all` aggregator** (network + image + builder; volumes intentionally
# excluded), **`--until <dur>` override** across network / image / builder
# targets, **`--until` with `--volumes` warns (base#2539)** instead of
# logging a volume `until=` that `docker volume prune` never applies,
# **volume confirmation prompt** (`n` aborts with exit-1 + i18n "aborted"
# message; closed-stdin EOF aborts cleanly with no set-e crash (#702); `-y`
# skips the prompt; zh-TW prompt body asserts), `-C` / `--chdir` parity
# (accepted but no-op for daemon-wide prune; value-required + directory
# guards), usage help mentions every flag family, and **#388
# `--worktree-orphans` mode** (13 cases): per-test smart docker stub keyed
# on `DOCKER_IMAGES_OUTPUT` / `DOCKER_RMI_LOG` mocks `docker images` +
# `rmi`; fixtures construct real `<workspace>/worktree/<name>/` dirs so the
# existence check has something to consult. Cases cover empty-list no-op,
# owner-match + missing worktree → rmi, owner-match + worktree alive → keep,
# main-checkout pattern (no hyphen) → keep, **two safety gates**: bare-name
# image → skip ("Skipping N bare-name image" log), other-owner image → skip
# ("Skipping N image(s) owned by another user" log). Plus `--repo` filter,
# `--dry-run` plan-only output, `-y` skip prompt, missing `--workspace` +
# empty `.env` → exit 2, `--workspace` flag wins over `.env` `WS_PATH`,
# `--owner` flag wins over `.env` `DOCKER_HUB_USER`, and `--help` mentions
# all four new flags.
#
# Plus the **`--worktree-orphans` interactive confirmation gate (#699)** —
# the destructive `docker rmi` loop only reaches its prompt when neither
# `-y` nor `--dry-run` is given, a branch the cases above never exercised.
# Three cases mirror the `--volumes` prompt pair for the more destructive
# image removal: piped `y` confirms and the candidate lands in
# `DOCKER_RMI_LOG`; piped `n` aborts with exit-1 + "aborted by user" and an
# empty `DOCKER_RMI_LOG`; closed stdin (`</dev/null`, no `-y`) aborts
# cleanly with the same diagnostic instead of dying on a `set -e` `read` EOF
# — prune.sh maps `read` EOF to an empty reply (`read -r _reply ||
# _reply=""`) so the default case treats it as an explicit abort.
#
# Regression guard for **issue #282** — the four user-facing wrappers
# (`build.sh` / `run.sh` / `exec.sh` / `stop.sh`) must resolve `_lib.sh`
# through the post-#263 `.base/` subtree prefix on a fresh clone of any
# downstream repo. Pre-fix the wrappers hard-coded `template/` and a freshly
# cloned downstream repo (where the subtree now lives under `.base/`) failed
# at the `_lib.sh` source step with "cannot find _lib.sh".
#
# Covers: `--help` succeeds for each wrapper when
# `.base/script/docker/_lib.sh` exists alongside the wrapper symlink; the
# documented "cannot find _lib.sh" error path still fires (with the new
# `.base/...` path in the diagnostic) when neither `.base/` nor the sibling
# fallback is present.

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR

  SANDBOX="${TEMP_DIR}/repo"
  mkdir -p "${SANDBOX}/.base/dist/script/docker/lib"

  cp /source/dist/script/docker/lib/_lib.sh  "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh  "${SANDBOX}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${SANDBOX}/.base/dist/script/docker/lib/"
  ln -s /source/dist/script/docker/wrapper/prune.sh "${SANDBOX}/prune.sh"

  # prune.sh doesn't load .env, but a seed file keeps the sandbox layout
  # uniform with stop_sh_spec / exec_sh_spec.
  : > "${SANDBOX}/.env.generated"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'docker'
printf ' %q' "$@"
printf '\n'
EOS
  chmod +x "${BIN_DIR}/docker"

  export PATH="${BIN_DIR}:${PATH}"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# ── usage / help in 4 languages ─────────────────────────────────────────────

_assert_kept_help() {
  local section="${output#*  --images  }"
  section="${section%%  --volumes  *}"
  section="$(printf '%s' "${section}" | tr -s '[:space:]' ' ')"
  local kept_part="${section#*-kept-}"
  [[ "${section}" == *"-kept-"* ]]
  [[ "${section}" =~ $1 ]]
  [[ "${section}" =~ $2 ]]
  [[ "${section}" =~ $3 ]]
  [[ "${kept_part}" =~ $4 ]]
  [[ "${kept_part}" =~ $5 ]]
}

@test "prune.sh --help exits 0 and shows usage" {
  run bash "${SANDBOX}/prune.sh" --help
  assert_success
  assert_output --partial "prune.sh"
  _assert_kept_help 'Remove.*built by this directory' \
    'Remove.*kept by this directory.*without a recorded source' \
    'Only list.*built by another directory that still exists' \
    '(--until|24h|24 hours)' \
    '(creat|older|younger|(^|[^[:alpha:]])age([^[:alpha:]]|$)|time|cutoff)'
}

# why: Both Chinese usage heredocs open with the same two characters
# meaning "Usage", so asserting that shared token could not tell
# Traditional from Simplified: pointing the zh-CN arm at the Traditional
# block left every locale test green. The token asserted here is the
# help-flag description line in its Traditional spelling, which the
# Simplified block cannot contain, and the refute names the Simplified
# spelling that must not appear -- so the pair is red in both directions.
@test "prune.sh --lang zh-TW prints Traditional Chinese usage text" {
  run bash "${SANDBOX}/prune.sh" --lang zh-TW --help
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
  _assert_kept_help '清除.*這個目錄所建' '清除.*這個目錄保留.*沒有來源記錄' '其他仍存在的目錄所建.*只列出' \
    '(--until|24h|24 小時|24小時)' '(建立|時間|未滿|未達|超過|滿)'
}

# why: The Simplified half of the same decision. The shared "Usage" token
# this used to assert is byte-identical in both Chinese heredocs, so a
# zh-CN arm rendering the Traditional block read green. The token asserted
# here is the help-flag description line in its Simplified spelling, which
# the Traditional block cannot contain.
@test "prune.sh --lang zh-CN prints Simplified Chinese usage text" {
  run bash "${SANDBOX}/prune.sh" --lang zh-CN --help
  assert_success
  assert_output --partial "显示此说明"
  refute_output --partial "顯示此說明"
  _assert_kept_help '清除.*这个目录所建' '清除.*这个目录保留.*没有来源记录' '其他仍存在的目录所建.*只列出' \
    '(--until|24h|24 小时|24小时)' '(创建|建立|时间|未满|未达|超过|满)'
}

@test "prune.sh --lang ja prints Japanese usage text" {
  run bash "${SANDBOX}/prune.sh" --lang ja --help
  assert_success
  assert_output --partial "使用法"
  _assert_kept_help 'このディレクトリでビルドした.*削除' 'このディレクトリで保持した.*作成元の記録がない.*削除' \
    '現在も存在する別のディレクトリでビルドした.*一覧表示のみ' \
    '(--until|24h|24 時間|24時間)' '(作成|時間|経過|未満|超え)'
}

# ── argument validation ─────────────────────────────────────────────────────

@test "prune.sh with no target exits 2 with hint" {
  run bash "${SANDBOX}/prune.sh"
  assert_failure 2
  assert_output --partial "No prune target selected"
}

@test "prune.sh --until without a value exits non-zero" {
  run bash "${SANDBOX}/prune.sh" --networks --until
  assert_failure
}

@test "prune.sh --lang without a value exits non-zero" {
  run bash "${SANDBOX}/prune.sh" --lang
  assert_failure
}

@test "prune.sh unknown flag exits 2 with error" {
  run bash "${SANDBOX}/prune.sh" --networks --bogus
  assert_failure 2
  assert_output --partial "unknown flag"
}

@test "prune.sh accepts -v and --verbose and still prunes (base#2545)" {
  local _flag
  for _flag in -v --verbose; do
    run bash "${SANDBOX}/prune.sh" "${_flag}" --networks --dry-run
    assert_success
    assert_output --partial "docker network prune -f --filter until=10m"
    run bash "${SANDBOX}/prune.sh" --networks --dry-run "${_flag}"
    assert_success
    assert_output --partial "docker network prune -f --filter until=10m"
  done
}

@test "prune.sh -v sets BUILDKIT_PROGRESS=plain, and only -v does (base#2545)" {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'progress=[%s]\n' "${BUILDKIT_PROGRESS:-}"
EOS
  chmod +x "${BIN_DIR}/docker"
  unset BUILDKIT_PROGRESS
  run bash "${SANDBOX}/prune.sh" -v --builder
  assert_success
  assert_output --partial "progress=[plain]"
  run bash "${SANDBOX}/prune.sh" --builder
  assert_success
  assert_output --partial "progress=[]"
}

@test "prune.sh accepts -vv and --very-verbose and still prunes (base#2545)" {
  local _flag
  for _flag in -vv --very-verbose; do
    run bash "${SANDBOX}/prune.sh" "${_flag}" --networks --dry-run
    assert_success
    assert_output --partial "docker network prune -f --filter until=10m"
  done
}

# bats test_tags=kcov-fragile
@test "prune.sh accepts -vv and --very-verbose and traces the wrapper (base#2545)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "set -x trace not observable under kcov instrumentation (#613)"
  local _flag
  for _flag in -vv --very-verbose; do
    run bash "${SANDBOX}/prune.sh" "${_flag}" --networks --dry-run
    assert_success
    assert_output --partial "+ DO_NETWORKS=true"
    assert_output --partial "docker network prune -f --filter until=10m"
  done
  run bash "${SANDBOX}/prune.sh" -v --networks --dry-run
  assert_success
  refute_output --partial "+ DO_NETWORKS=true"
}

@test "prune.sh -vv sets BUILDKIT_PROGRESS=plain (base#2545)" {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'progress=[%s]\n' "${BUILDKIT_PROGRESS:-}"
EOS
  chmod +x "${BIN_DIR}/docker"
  unset BUILDKIT_PROGRESS
  run bash "${SANDBOX}/prune.sh" -vv --builder
  assert_success
  assert_output --partial "progress=[plain]"
}

@test "prune.sh -v is not --volumes: every mode makes the same docker calls with and without it (base#2545)" {
  local _mode _flag _plain _status
  local -a _args=()
  export DOCKER_CALLS="${TEMP_DIR}/docker_calls"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_CALLS}"
EOS
  chmod +x "${BIN_DIR}/docker"
  for _mode in "" "--networks" "--images" "--builder" "--all" "--volumes -y" \
      "--all --until 1h" "--orphan-projects" "--tool-tags" "--reclaim" \
      "--worktree-orphans --workspace ${TEMP_DIR} --owner tester -y"; do
    read -r -a _args <<< "${_mode}"
    : > "${DOCKER_CALLS}"
    run bash "${SANDBOX}/prune.sh" "${_args[@]}"
    _status="${status}"
    _plain="$(< "${DOCKER_CALLS}")"
    [[ -z "${_mode}" || -n "${_plain}" ]] || fail "[${_mode}] called no docker command"
    for _flag in -v --verbose -vv --very-verbose; do
      : > "${DOCKER_CALLS}"
      run bash "${SANDBOX}/prune.sh" "${_flag}" "${_args[@]}"
      assert_equal "${status}" "${_status}"
      assert_equal "$(< "${DOCKER_CALLS}")" "${_plain}"
    done
  done
}

@test "prune.sh -v alone still reports that no target is selected (base#2545)" {
  run bash "${SANDBOX}/prune.sh" -v
  assert_failure 2
  assert_output --partial "No prune target selected"
}

@test "prune.sh --help lists -v and -vv in all four languages (base#2545)" {
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/prune.sh" --lang "${_lang}" --help
    assert_success
    assert_output --partial "[-v|--verbose] [-vv|--very-verbose]"
    assert_output --regexp $'\n  -v, --verbose '
    assert_output --regexp $'\n  -vv, --very-verbose\n'
  done
}

@test "prune.sh no-target hint names every flag that selects a target, in all four languages (base#2545)" {
  local _lang _flag _hint
  local -a _flags=()
  mapfile -t _flags < <(awk '
    /^      --[a-z-]+\)$/ { flag = $1; sub(/\)$/, "", flag); next }
    /^        DO_[A-Z_]+=true$/ && flag != "" { print flag; flag = "" }
  ' /source/dist/script/docker/wrapper/prune.sh)
  for _flag in --networks --images --volumes --builder --all --reclaim \
      --orphan-projects --tool-tags --worktree-orphans; do
    [[ " ${_flags[*]} " == *" ${_flag} "* ]] \
      || fail "${_flag} was not read from the parser: ${_flags[*]}"
  done
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/prune.sh" --lang "${_lang}"
    assert_failure 2
    _hint="${output//[^a-z-]/ }"
    for _flag in "${_flags[@]}"; do
      [[ " ${_hint} " == *" ${_flag} "* ]] \
        || fail "${_lang} hint does not name ${_flag}: ${output}"
    done
  done
}

# ── individual target flags + default until grace ──────────────────────────

@test "prune.sh --networks --dry-run prints network prune with default 10m filter" {
  run bash "${SANDBOX}/prune.sh" --networks --dry-run
  assert_success
  assert_output --partial "docker network prune -f --filter until=10m"
}

@test "prune.sh --images --dry-run prints image prune with default 24h filter" {
  run bash "${SANDBOX}/prune.sh" --images --dry-run
  assert_success
  assert_output --partial "docker image prune -f --filter until=24h"
}

@test "prune.sh --builder --dry-run prints builder prune with default 24h filter" {
  run bash "${SANDBOX}/prune.sh" --builder --dry-run
  assert_success
  assert_output --partial "docker builder prune -f --filter until=24h"
}

@test "prune.sh --volumes -y --dry-run prints volume prune (no filter)" {
  run bash "${SANDBOX}/prune.sh" --volumes -y --dry-run
  assert_success
  assert_output --partial "docker volume prune -f"
  # docker volume prune does not honor --filter until on most engines; we
  # intentionally omit it to avoid a "filter unsupported" warning.
  refute_output --partial "docker volume prune -f --filter"
}

# ── --all aggregator ───────────────────────────────────────────────────────

@test "prune.sh --all --dry-run prints network + image + builder (NOT volumes)" {
  run bash "${SANDBOX}/prune.sh" --all --dry-run
  assert_success
  assert_output --partial "docker network prune -f --filter until=10m"
  assert_output --partial "docker image prune -f --filter until=24h"
  assert_output --partial "docker builder prune -f --filter until=24h"
  refute_output --partial "docker volume prune"
}

# ── --until override applies across selected targets ───────────────────────

@test "prune.sh --networks --until 1h --dry-run overrides default 10m grace" {
  run bash "${SANDBOX}/prune.sh" --networks --until 1h --dry-run
  assert_success
  assert_output --partial "docker network prune -f --filter until=1h"
  refute_output --partial "until=10m"
}

@test "prune.sh --all --until 1h --dry-run overrides all default graces" {
  run bash "${SANDBOX}/prune.sh" --all --until 1h --dry-run
  assert_success
  assert_output --partial "docker network prune -f --filter until=1h"
  assert_output --partial "docker image prune -f --filter until=1h"
  assert_output --partial "docker builder prune -f --filter until=1h"
}

# ── --until does not apply to --volumes (base#2539) ───────────────────────

# why: `docker volume prune` has no `until` filter, so _run_prune never
# passes one for volumes -- but the volume log used to print
# `until=<value>`, telling a user who ran `--volumes --until 7d` that only
# week-old volumes would go when every unused volume goes. The chosen
# behaviour is a warning, not a refusal: `--until` still governs the other
# targets selected in the same call (`--images --volumes --until 1h`), so
# refusing the combination would take a valid use away. The volume log
# carries no `until=` at all, and the warning names both flags.
@test "prune.sh --volumes --until 1h --dry-run warns and never claims until=1h (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --volumes --until 1h --dry-run
  assert_success
  refute_output --partial "until=1h"
  assert_output --partial "--until does not apply to --volumes"
  assert_output --partial "docker volume prune -f"
  refute_output --partial "docker volume prune -f --filter"
}

@test "prune.sh --volumes --until 1h --lang zh-TW warns in Traditional Chinese (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --lang zh-TW --volumes --until 1h --dry-run
  assert_success
  refute_output --partial "until=1h"
  assert_output --partial "--until 不適用於 --volumes"
}

@test "prune.sh --volumes --dry-run without --until prints no until= and no warning (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --volumes --dry-run
  assert_success
  refute_output --partial "until="
  refute_output --partial "--until does not apply"
}

@test "prune.sh --images --until 1h --dry-run still filters images by until=1h (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --images --until 1h --dry-run
  assert_success
  assert_output --partial "docker image prune -f --filter until=1h"
  refute_output --partial "--until does not apply"
}

@test "prune.sh --images --volumes --until 1h --dry-run keeps the image filter and warns for volumes (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --images --volumes --until 1h --dry-run
  assert_success
  assert_output --partial "docker image prune -f --filter until=1h"
  assert_output --partial "--until does not apply to --volumes"
  refute_output --partial "docker volume prune -f --filter"
  refute_output --partial "Pruning volumes (until="
}

@test "prune.sh --help in all four languages says --until does not apply to --volumes (base#2539)" {
  run bash "${SANDBOX}/prune.sh" --help
  assert_success
  assert_output --partial "does not apply to --volumes"
  run bash "${SANDBOX}/prune.sh" --lang zh-TW --help
  assert_success
  assert_output --partial "不適用於 --volumes"
  run bash "${SANDBOX}/prune.sh" --lang zh-CN --help
  assert_success
  assert_output --partial "不适用于 --volumes"
  run bash "${SANDBOX}/prune.sh" --lang ja --help
  assert_success
  assert_output --partial "--volumes には適用されません"
}

# ── --volumes confirmation prompt ──────────────────────────────────────────

@test "prune.sh --volumes without -y prompts and aborts on 'n'" {
  run bash -c "echo n | bash '${SANDBOX}/prune.sh' --volumes"
  assert_failure 1
  assert_output --partial "Aborted volume prune"
}

@test "prune.sh --volumes without -y on closed stdin aborts cleanly, no set-e crash (#702, #700)" {
  # EOF path: with no -y and a closed stdin, `read` returns non-zero on
  # EOF. Pre-fix, the bare `read _reply` under `set -e` aborted the
  # script at the read line BEFORE the case could map empty->abort, so a
  # piped/CI invocation died with NO 'Aborted volume prune' diagnostic.
  # Post-fix, EOF maps to an empty reply which the default case treats as
  # an explicit (safe) abort.
  run bash "${SANDBOX}/prune.sh" --volumes </dev/null
  assert_failure 1
  assert_output --partial "Aborted volume prune"
}

@test "prune.sh --volumes -y skips the prompt (dry-run for safety)" {
  run bash "${SANDBOX}/prune.sh" --volumes -y --dry-run
  assert_success
  refute_output --partial "Proceed?"
  refute_output --partial "About to run"
  assert_output --partial "docker volume prune"
}

# ── i18n on the "nothing selected" + "volume prompt" paths ────────────────

@test "prune.sh no target with --lang zh-TW prints Chinese hint" {
  run bash "${SANDBOX}/prune.sh" --lang zh-TW
  assert_failure 2
  assert_output --partial "未指定任何"
}

@test "prune.sh --volumes prompt with --lang zh-TW shows Chinese prompt" {
  run bash -c "echo n | bash '${SANDBOX}/prune.sh' --volumes --lang zh-TW"
  assert_failure 1
  assert_output --partial "永久刪除"
}

# ── -C / --chdir parity with other wrappers (no-op for prune but accepted) ─

@test "prune.sh -C <dir> --networks --dry-run is accepted (chdir parity)" {
  local ALT="${TEMP_DIR}/alt"
  mkdir -p "${ALT}/.base/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/_lib.sh "${ALT}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${ALT}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${ALT}/.base/dist/script/docker/lib/"
  : > "${ALT}/.env.generated"
  run bash "${SANDBOX}/prune.sh" -C "${ALT}" --networks --dry-run
  assert_success
  assert_output --partial "docker network prune"
}

@test "prune.sh -C without a value exits 2" {
  run bash "${SANDBOX}/prune.sh" -C
  assert_failure 2
  assert_output --partial "requires a value"
}

@test "prune.sh -C with a non-existent directory exits 2" {
  run bash "${SANDBOX}/prune.sh" -C /definitely/does/not/exist
  assert_failure 2
  assert_output --partial "not a directory"
}

# ── help mentions all 5 target flags + --until + -y ──────────────────────

@test "prune.sh -h mentions all flag families" {
  run bash "${SANDBOX}/prune.sh" --help
  assert_success
  assert_output --partial "--networks"
  assert_output --partial "--images"
  assert_output --partial "--volumes"
  assert_output --partial "--builder"
  assert_output --partial "--all"
  assert_output --partial "--until"
  assert_output --partial "--dry-run"
  assert_output --partial "-y"
}

# ── --worktree-orphans: surgical removal of removed-worktree images ──
#
# Strategy mirrors build_sh_prune_spec.bats: a per-test docker stub keyed
# on env vars overrides the default arg-echo stub. The orphan flow uses
# 3 docker verbs:
#   docker images --format '...'  → emit DOCKER_IMAGES_OUTPUT (newline list)
#   docker rmi <tag>              → append <tag> to DOCKER_RMI_LOG
#   anything else                 → silent exit 0
# Per-test setup also configures DOCKER_HUB_USER + WS_PATH in .env and
# constructs `<workspace>/worktree/<name>/` directories so the worktree-
# existence check has something real to consult.

# _orphans_setup_stub installs a docker stub honouring DOCKER_IMAGES_OUTPUT
# and DOCKER_RMI_LOG, and primes .env with WS_PATH=$1, DOCKER_HUB_USER=$2.
_orphans_setup_stub() {
  local _ws="${1:-/nonexistent}"
  local _owner="${2:-tester}"
  DOCKER_RMI_LOG="${TEMP_DIR}/rmi.log"
  export DOCKER_RMI_LOG
  : > "${DOCKER_RMI_LOG}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
if [[ "${1:-}" == "images" ]]; then
  if [[ -n "${DOCKER_IMAGES_OUTPUT:-}" ]]; then
    printf '%s\n' "${DOCKER_IMAGES_OUTPUT}"
  fi
  exit 0
fi
if [[ "${1:-}" == "rmi" ]]; then
  shift
  printf '%s\n' "$*" >> "${DOCKER_RMI_LOG}"
  exit 0
fi
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
  {
    printf 'WS_PATH=%s\n' "${_ws}"
    printf 'DOCKER_HUB_USER=%s\n' "${_owner}"
  } > "${SANDBOX}/.env.generated"
}

@test "prune.sh --worktree-orphans on empty image list → no rmi" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  unset DOCKER_IMAGES_OUTPUT
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  assert_output --partial "No worktree orphans found."
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans: owner match + missing worktree → rmi" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "tester/repo-99:devel"
}

@test "prune.sh --worktree-orphans: owner match + worktree exists → keep" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree/repo-99"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  assert_output --partial "No worktree orphans found."
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans: main-checkout pattern (no hyphen) → keep" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/ros1_bridge:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  assert_output --partial "No worktree orphans found."
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans: bare-name image (no owner prefix) → SAFETY skip" {
  # Safety gate #1: cannot prove ownership, refuse to delete.
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="repo-99:runtime"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  assert_output --partial "Skipping 1 bare-name image"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans: other-owner image → SAFETY skip" {
  # Safety gate #2: other user's image, not ours to delete.
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" bob
  export DOCKER_IMAGES_OUTPUT="alice/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  assert_output --partial "Skipping 1 image(s) owned by another user"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans --repo <name> filter" {
  # Only ros1_bridge-* should be considered; foo-99 is ignored even though
  # its worktree is missing.
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/ros1_bridge-59:test
tester/foo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans --repo ros1_bridge -y
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "tester/ros1_bridge-59:test"
  refute_output --partial "tester/foo-99:devel"
}

@test "prune.sh --worktree-orphans --dry-run prints plan, no real rmi" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  # --separate-stderr: the `[dry-run] docker rmi ...` plan is printed to
  # stdout by _dry_run_cmd, while scan progress (_log_info) goes to stderr.
  # Asserting the merged stream let a stderr line interleave between the
  # plan's `[dry-run]` and ` docker rmi` chunks under the parallel suite
  # Isolating stdout makes the assertion cross-stream-independent.
  run --separate-stderr bash "${SANDBOX}/prune.sh" --worktree-orphans --dry-run
  assert_success
  assert_output --partial "[dry-run] docker rmi"
  assert_output --partial "tester/repo-99:devel"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans -y skips confirmation" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  # No stdin piping needed — -y bypasses the prompt and rmi fires.
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "tester/repo-99:devel"
}

@test "prune.sh --worktree-orphans without --workspace + empty .env → exit 2" {
  # No WS_PATH in .env, no --workspace flag → must error out.
  : > "${SANDBOX}/.env.generated"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans -y
  assert_failure
  [ "$status" -eq 2 ]
  assert_output --partial "cannot resolve workspace"
}

@test "prune.sh --worktree-orphans --workspace <flag> wins over .env WS_PATH" {
  local _env_ws="${TEMP_DIR}/env_ws"
  local _flag_ws="${TEMP_DIR}/flag_ws"
  mkdir -p "${_env_ws}/worktree/repo-99"   # would KEEP if env-ws used
  mkdir -p "${_flag_ws}/worktree"          # MISSING repo-99 → orphan if flag-ws used
  _orphans_setup_stub "${_env_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans --workspace "${_flag_ws}" -y
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "tester/repo-99:devel"
}

@test "prune.sh --worktree-orphans --owner <flag> wins over .env DOCKER_HUB_USER" {
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" bob          # .env says bob
  export DOCKER_IMAGES_OUTPUT="alice/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans --owner alice -y
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "alice/repo-99:devel"
}

# ── --worktree-orphans interactive confirmation gate ────────────────
#
# Every test above passes -y or --dry-run, so the interactive prompt
# branch (prune.sh _run_worktree_orphans_prune) was never exercised:
# the confirm-'y' delete path, the abort-on-non-'y' refuse path, and
# the closed-stdin/EOF behaviour under `set -e`. Mirrors the --volumes
# prompt set (abort-on-'n' + closed-stdin EOF + -y-skip) for the MORE
# destructive image removal. The volumes prompt carries its own EOF
# spec at the top of this file; both bare-read sites are guarded with
# `read -r _reply || _reply=""`.

@test "prune.sh --worktree-orphans without -y confirms 'y' and removes the image (#699)" {
  # Confirm path: a piped 'y' must reach the destructive docker rmi loop.
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash -c "echo y | bash '${SANDBOX}/prune.sh' --worktree-orphans"
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "tester/repo-99:devel"
}

@test "prune.sh --worktree-orphans without -y aborts on 'n' and removes nothing (#699)" {
  # Abort path: a non-'y' reply must refuse, emit 'aborted', and skip rmi.
  # _run_worktree_orphans_prune returns 1; main runs it unguarded under
  # set -e, so the whole run exits 1 (intended: a user abort is a failure).
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash -c "echo n | bash '${SANDBOX}/prune.sh' --worktree-orphans"
  assert_failure 1
  assert_output --partial "aborted by user"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --worktree-orphans without -y on closed stdin aborts cleanly, no set-e crash (#699)" {
  # EOF path: with no -y and a closed stdin, `read` returns non-zero on
  # EOF. Pre-fix, `set -e` aborted the script at the `read` line BEFORE
  # the case could map empty->abort, so a piped/CI invocation died with
  # exit 1 and NO 'aborted' diagnostic. Post-fix, EOF maps to an empty
  # reply which the case treats as an explicit abort with a clear message.
  local _ws="${TEMP_DIR}/ws"
  mkdir -p "${_ws}/worktree"
  _orphans_setup_stub "${_ws}" tester
  export DOCKER_IMAGES_OUTPUT="tester/repo-99:devel"
  run bash "${SANDBOX}/prune.sh" --worktree-orphans </dev/null
  assert_failure 1
  assert_output --partial "aborted by user"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh --help mentions --worktree-orphans (#388)" {
  run bash "${SANDBOX}/prune.sh" --help
  assert_success
  assert_output --partial "--worktree-orphans"
  assert_output --partial "--workspace"
  assert_output --partial "--owner"
  assert_output --partial "--repo"
}

# ════════════════════════════════════════════════════════════════════
# Pre-prune hook abort
#
# prune.sh guards its prune work with `_run_pre_hook prune "${ORIG_ARGV[@]}" || exit $?`
# (after arg parsing + target selection, before any `docker ... prune`).
# A failing pre-hook must abort with the hook's rc AND must NOT run any
# docker prune. Locked here so a refactor that drops/reorders the
# `|| exit $?` cannot silently delete resources after a pre-hook said
# 'do not proceed'. Real mode + a target selected (the hook no-ops under
# --dry-run, and a no-target invocation exits 2 before the hook).
@test "prune.sh aborts on a failing pre-prune hook and skips docker prune (#690)" {
  mkdir -p "${SANDBOX}/script/hooks/pre"
  cat > "${SANDBOX}/script/hooks/pre/prune.sh" <<'HOOK'
#!/usr/bin/env bash
echo "PRE_PRUNE_HOOK_FIRED"
exit 7
HOOK
  chmod +x "${SANDBOX}/script/hooks/pre/prune.sh"
  run -7 bash "${SANDBOX}/prune.sh" --networks
  assert_output --partial "PRE_PRUNE_HOOK_FIRED"
  refute_output --partial "docker network prune"
}

@test "prune.sh pre/post hooks receive the wrapper's original argv (base#2540)" {
  seed_argv_hooks "${SANDBOX}" prune
  run bash "${SANDBOX}/prune.sh" --networks --images -y
  assert_success
  assert_hook_argv pre --networks --images -y
  assert_hook_argv post --networks --images -y
}

# ════════════════════════════════════════════════════════════════════
# Concurrent prune on a shared daemon (base#2329)
#
# why: CPU 主機上同一個 docker daemon 被多個 job 共用，docker 同一時間只
# 允許一個 prune；另一個 job 正在 prune 時，這個 job 的 prune 會回
# `a prune operation is already running` 並 exit 1。這不是本 job 的失敗，
# prune.sh 要印 notice、略過該類別、繼續下一個類別，結束碼與沒有錯誤時
# 相同。假 docker 把每次呼叫記到 DOCKER_CALLS，讓測試能斷言「其餘類別仍
# 然被呼叫」。
@test "prune.sh --all skips a kind whose prune is already running and continues (base#2329)" {
  export DOCKER_CALLS="${TEMP_DIR}/docker-calls"
  : > "${DOCKER_CALLS}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_CALLS}"
if [[ "$1" == "image" && "$2" == "prune" ]]; then
  echo "Error response from daemon: a prune operation is already running" >&2
  exit 1
fi
EOS
  chmod +x "${BIN_DIR}/docker"
  run --separate-stderr bash "${SANDBOX}/prune.sh" --all
  assert_success
  [[ "${stderr}" == *"another prune is running on this daemon, skipped image"* ]]
  run cat "${DOCKER_CALLS}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
}

# why: 只有 `a prune operation is already running` 是「別人正在 prune」；
# 其他錯誤（這裡是 daemon 連不上）仍然是真的失敗，行為維持原樣：結束碼
# 非 0、不印 skipped notice、錯誤訊息照常出現在 stderr。
@test "prune.sh --all still fails on any other prune error (base#2329)" {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == "image" && "$2" == "prune" ]]; then
  echo "Cannot connect to the Docker daemon" >&2
  exit 1
fi
EOS
  chmod +x "${BIN_DIR}/docker"
  run --separate-stderr bash "${SANDBOX}/prune.sh" --all
  assert_failure
  [[ "${stderr}" == *"Cannot connect to the Docker daemon"* ]]
  [[ "${stderr}" != *"::notice::prune"* ]]
}

# ── --lang pre-pass stops at `--` (base#2568) ─────────────────────────────
#
# prune.sh has no container CMD, but `--` still ends the wrapper's own
# options -- the same boundary the -C pre-scan honours (base#2534). The
# --help exit happens before the main parser reaches `--`, so the usage
# locale shows exactly what the --lang pre-pass decided.

# why: AC4 -- a --lang after `--` is not the wrapper's.
@test "prune.sh --help -- --lang zh-TW: --lang after -- does not localise usage (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/prune.sh" --help -- --lang zh-TW
  assert_success
  assert_output --partial "Show this help"
  refute_output --partial "顯示此說明"
}

# why: AC3 -- --help before the wrapper's own --lang still localises usage.
@test "prune.sh --help --lang zh-TW: wrapper --lang still localises usage (base#2568 regression)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/prune.sh" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"
}

_prune_owner_id() {
  [[ -f /source/dist/script/docker/lib/image_owner.sh ]] || return 0
  cat > "${TEMP_DIR}/prune_owner_id.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/image_owner.sh
_checkout_id
EOS
  FILE_PATH="${1}" bash "${TEMP_DIR}/prune_owner_id.sh"
}

_prune_kept_files() {
  local _dir="${XDG_STATE_HOME}/base-docker/kept"
  [[ -d "${_dir}" ]] || return 0
  find "${_dir}" -maxdepth 1 -type f | LC_ALL=C sort
}

_prune_seed_kept() {
  local _keeper="$1" _base_tag="$2" _id="$3" _lbl="$4" _cr="${5-2020-01-01T00:00:00Z}"
  local _before _after _tmp
  cat > "${TEMP_DIR}/prune_seed_kept.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_image "$@"
EOS
  _before="$(_prune_kept_files)"
  _tmp="${DOCKER_STORE_FILE}.seed"
  awk -F'\t' -v t="${_base_tag}" '$1 != t' "${DOCKER_STORE_FILE}" > "${_tmp}"
  printf '%s\t%s\t%s\t%s\n' "${_base_tag}" "${_id}" "${_lbl}" "${_cr}" >> "${_tmp}"
  mv -f "${_tmp}" "${DOCKER_STORE_FILE}"
  FILE_PATH="${_keeper}" bash "${TEMP_DIR}/prune_seed_kept.sh" "${_base_tag}" "${_id}"
  awk -F'\t' -v t="${_base_tag}" '$1 != t' "${DOCKER_STORE_FILE}" > "${_tmp}"
  mv -f "${_tmp}" "${DOCKER_STORE_FILE}"
  _after="$(_prune_kept_files)"
  comm -13 <(printf '%s\n' "${_before}") <(printf '%s\n' "${_after}") | sed '/^$/d' | head -n 1
}

_kept_images_setup() {
  export XDG_STATE_HOME="${TEMP_DIR}/state"
  export CONFIG_GEN_IMAGE="config-gen:prune-spec"
  export QUIET=1
  mkdir -p "${XDG_STATE_HOME}"

  DOCKER_RMI_LOG="${TEMP_DIR}/kept-rmi.log"
  DOCKER_PRUNE_LOG="${TEMP_DIR}/kept-prune.log"
  DOCKER_FAIL_LOG="${TEMP_DIR}/kept-fail.log"
  DOCKER_STORE_FILE="${TEMP_DIR}/kept-store.tsv"
  export DOCKER_RMI_LOG DOCKER_PRUNE_LOG DOCKER_FAIL_LOG DOCKER_STORE_FILE
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  : > "${DOCKER_STORE_FILE}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
set -uo pipefail
_store="${DOCKER_STORE_FILE}"
if [[ "${1:-}" == "info" ]]; then
  printf ' Username: mockuser\n'
  exit 0
fi
if [[ "${1:-}" == "run" ]]; then
  for _a in "$@"; do
    [[ "${_a}" == "tables" ]] && exec /usr/local/bin/toml-bridge --tables
  done
  exit 0
fi
if [[ "${2:-}" == "prune" && ( "${1:-}" == "image" || "${1:-}" == "network" || "${1:-}" == "builder" ) ]]; then
  printf '%s\n' "$*" >> "${DOCKER_PRUNE_LOG}"
  if [[ "${DOCKER_CONCURRENT_PRUNE_KIND:-}" == "${1}" ]]; then
    printf 'Error response from daemon: a prune operation is already running\n' >&2
    exit 1
  fi
  exit 0
fi
if [[ "${1:-}" == "tag" ]]; then
  _src="${2:-}" _dst="${3:-}"
  while IFS=$'\t' read -r _ref _id _lbl _cr; do
    [[ -n "${_id}" ]] || continue
    if [[ "${_ref}" == "${_src}" || "${_id}" == "${_src}" ]]; then
      _tmp="${_store}.tmp"
      awk -F'\t' -v d="${_dst}" '$1 != d' "${_store}" > "${_tmp}"
      printf '%s\t%s\t%s\t%s\n' "${_dst}" "${_id}" "${_lbl}" "${_cr:-2020-01-01T00:00:00Z}" >> "${_tmp}"
      mv -f "${_tmp}" "${_store}"
      exit 0
    fi
  done < "${_store}"
  exit 1
fi
if [[ "${1:-}" == "image" && "${2:-}" == "inspect" ]] || [[ "${1:-}" == "inspect" ]]; then
  [[ "${1}" == "image" ]] && shift 2 || shift
  _fmt="" _targets=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --format|-f) _fmt="$2"; shift 2 ;;
      --format=*)  _fmt="${1#--format=}"; shift ;;
      --type|--type=*) [[ "$1" == "--type" ]] && shift 2 || shift ;;
      -*)          shift ;;
      *)           _targets+=("$1"); shift ;;
    esac
  done
  if [[ -n "${DOCKER_FAIL_INSPECT_TARGET:-}" || -n "${DOCKER_FAIL_INSPECT_FMT:-}" ]]; then
    _lower="${_fmt,,}"
    if [[ ( -z "${DOCKER_FAIL_INSPECT_TARGET:-}" || " ${_targets[*]} " == *"${DOCKER_FAIL_INSPECT_TARGET}"* ) \
        && ( -z "${DOCKER_FAIL_INSPECT_FMT:-}" || "${_lower}" == *"${DOCKER_FAIL_INSPECT_FMT,,}"* ) ]]; then
      printf 'inspect %s %s\n' "${_fmt}" "${_targets[*]}" >> "${DOCKER_FAIL_LOG}"
      printf 'Error response from daemon: temporary failure\n' >&2
      exit 1
    fi
  fi
  _rc=0
  for _target in "${_targets[@]}"; do
    _hit=""
    while IFS=$'\t' read -r _ref _id _lbl _cr; do
      [[ -n "${_id}" ]] || continue
      if [[ "${_ref}" == "${_target}" || "${_id}" == "${_target}" || "sha256:${_target}" == "${_id}" ]]; then
        _hit="${_id}"$'\t'"${_lbl}"$'\t'"${_cr:-2020-01-01T00:00:00Z}"
        break
      fi
    done < "${_store}"
    if [[ -z "${_hit}" ]]; then
      printf '\n'
      printf 'Error response from daemon: No such image: %s\n' "${_target}" >&2
      _rc=1
      continue
    fi
    _id="${_hit%%$'\t'*}"
    _rest="${_hit#*$'\t'}"
    _lbl="${_rest%%$'\t'*}"
    _cr="${_rest#*$'\t'}"
    [[ "${_cr}" == "<empty>" ]] && _cr=""
    if [[ "${_fmt}" == *RepoTags* ]]; then
      while IFS=$'\t' read -r _ref _rid _rlbl _rcr; do
        [[ "${_rid}" == "${_id}" && "${_ref}" != "<none>:<none>" ]] && printf '%s\n' "${_ref}"
      done < "${_store}"
    elif [[ -z "${_fmt}" ]]; then
      if [[ -n "${_lbl}" ]]; then
        printf '[{"Id":"%s","Created":"%s","Config":{"Labels":{"base.image.checkout":"%s"}}}]\n' "${_id}" "${_cr}" "${_lbl}"
      else
        printf '[{"Id":"%s","Created":"%s","Config":{"Labels":{}}}]\n' "${_id}" "${_cr}"
      fi
    else
      _out="${_fmt}"
      _out="${_out//'{{.Id}}'/${_id}}"
      _out="${_out//'{{.ID}}'/${_id}}"
      _out="${_out//'{{json .Created}}'/"\"${_cr}\""}"
      _out="${_out//'{{.Created}}'/${_cr}}"
      _out="${_out//'{{index .Config.Labels "base.image.checkout"}}'/${_lbl}}"
      _out="${_out//'{{index .Config.Labels '\''base.image.checkout'\''}}'/${_lbl}}"
      _out="${_out//'{{with .Config.Labels}}{{index . "base.image.checkout"}}{{end}}'/${_lbl}}"
      _out="${_out//'{{if .Config.Labels}}{{index .Config.Labels "base.image.checkout"}}{{end}}'/${_lbl}}"
      _out="${_out//'{{"\t"}}'/$'\t'}"
      _out="${_out//'\t'/$'\t'}"
      printf '%s\n' "${_out}"
    fi
  done
  exit "${_rc}"
fi
if [[ "${1:-}" == "images" || ( "${1:-}" == "image" && ( "${2:-}" == "ls" || "${2:-}" == "list" ) ) ]]; then
  [[ "${1}" == "image" ]] && shift
  shift
  if [[ "${DOCKER_FAIL_LS:-0}" == "1" ]]; then
    printf 'ls %s\n' "$*" >> "${DOCKER_FAIL_LOG}"
    printf 'Error response from daemon: temporary failure\n' >&2
    exit 1
  fi
  _fmt="" _filters=() _pos_ref="" _notrunc=false _quiet=false
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --format)    _fmt="$2"; shift 2 ;;
      --format=*)  _fmt="${1#--format=}"; shift ;;
      --filter|-f) _filters+=("$2"); shift 2 ;;
      --filter=*)  _filters+=("${1#--filter=}"); shift ;;
      --no-trunc)  _notrunc=true; shift ;;
      -q|--quiet)  _quiet=true; shift ;;
      -a|--all)    shift ;;
      -*)          shift ;;
      *)           _pos_ref="$1"; shift ;;
    esac
  done
  [[ -n "${_pos_ref}" ]] && _filters+=("reference=${_pos_ref}")
  while IFS=$'\t' read -r _ref _id _lbl _cr; do
    [[ -n "${_id}" ]] || continue
    _cr="${_cr:-2020-01-01T00:00:00Z}"
    [[ "${_cr}" == "<empty>" ]] && _cr=""
    _keep=true
    for _f in "${_filters[@]}"; do
      if [[ "${_f}" == reference=* ]]; then
        _pat="${_f#reference=}"
        # shellcheck disable=SC2053
        [[ "${_ref}" == ${_pat} || "${_ref%:*}" == ${_pat} ]] || _keep=false
      elif [[ "${_f}" == label=base.image.checkout=* ]]; then
        [[ "${_lbl}" == "${_f#label=base.image.checkout=}" ]] || _keep=false
      elif [[ "${_f}" == label=base.image.checkout ]]; then
        [[ -n "${_lbl}" ]] || _keep=false
      fi
    done
    [[ "${_keep}" == true ]] || continue
    _repo="${_ref%:*}"
    _tag="${_ref##*:}"
    if [[ "${_notrunc}" == true ]]; then
      _shown="${_id}"
    else
      _shown="${_id#sha256:}"
      _shown="${_shown:0:12}"
    fi
    if [[ "${_quiet}" == true ]]; then
      printf '%s\n' "${_shown}"
    elif [[ -z "${_fmt}" ]]; then
      printf '%s\t%s\t%s\t1 minute ago\t1GB\n' "${_repo}" "${_tag}" "${_shown}"
    else
      _line="${_fmt#table }"
      _line="${_line//'{{.Repository}}'/${_repo}}"
      _line="${_line//'{{.Tag}}'/${_tag}}"
      _line="${_line//'{{.ID}}'/${_shown}}"
      _line="${_line//'{{.Id}}'/${_shown}}"
      _line="${_line//'{{.CreatedAt}}'/${_cr}}"
      _line="${_line//'{{.Label "base.image.checkout"}}'/${_lbl}}"
      _line="${_line//'{{"\t"}}'/$'\t'}"
      _line="${_line//'\t'/$'\t'}"
      printf '%s\n' "${_line}"
    fi
  done < "${_store}"
  exit 0
fi
if [[ "${1:-}" == "rmi" ]]; then
  shift
  printf '%s\n' "$*" >> "${DOCKER_RMI_LOG}"
  for _arg in "$@"; do
    [[ "${_arg}" == -* ]] && continue
    _tmp="${_store}.tmp"
    awk -F'\t' -v t="${_arg}" '$1 != t' "${_store}" > "${_tmp}"
    mv -f "${_tmp}" "${_store}"
  done
  exit 0
fi
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"

  CO_A="${TEMP_DIR}/co_a"
  CO_B="${TEMP_DIR}/co_b"
  rm -rf "${CO_A}" "${CO_B}" "${XDG_STATE_HOME}/base-docker"
  local _d
  for _d in "${CO_A}" "${CO_B}"; do
    mkdir -p "${_d}/.base/dist/script/docker/lib" "${_d}/.base/dist/script/docker/wrapper"
    cp /source/dist/script/docker/lib/* "${_d}/.base/dist/script/docker/lib/"
    cp /source/dist/setup.toml "${_d}/.base/dist/setup.toml"
    ln -s /source/dist/script/docker/wrapper/setup.sh "${_d}/.base/dist/script/docker/wrapper/setup.sh"
    ln -s /source/dist/script/docker/wrapper/prune.sh "${_d}/prune.sh"
    cat > "${_d}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel-base
FROM devel-base AS devel
FROM devel AS runtime
DOCK
    cat > "${_d}/setup.toml" <<'TOML'
[[image.rules]]
rule = "string:mockimg"

[deploy]
gpu_mode = "off"
dri_groups = "off"

[gui]
mode = "off"
TOML
    "${_d}/.base/dist/script/docker/wrapper/setup.sh" apply --base-path "${_d}" >/dev/null 2>&1
  done
  CO_A_REAL="$(cd -- "${CO_A}" && pwd -P)"
  CO_B_REAL="$(cd -- "${CO_B}" && pwd -P)"
  CO_A_ID="$(_prune_owner_id "${CO_A}")"
  CO_B_ID="$(_prune_owner_id "${CO_B}")"
  CO_A_ID="${CO_A_ID:-11111111111111111111111111111111}"
  CO_B_ID="${CO_B_ID:-22222222222222222222222222222222}"
  mkdir -p "${XDG_STATE_HOME}/base-docker/checkouts" "${XDG_STATE_HOME}/base-docker/kept"
  printf '%s\n' "${CO_B_REAL}" > "${XDG_STATE_HOME}/base-docker/checkouts/${CO_B_ID}"

  _prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${CO_A_ID}" >/dev/null
  _prune_seed_kept "${CO_B}" mockuser/mockimg:runtime "sha256:bbbb222222220000000000000000000000000000000000000000000000000000" "${CO_A_ID}" >/dev/null
  _prune_seed_kept "${CO_A}" mockuser/mockimg:devel "sha256:cccc333333330000000000000000000000000000000000000000000000000000" "${CO_B_ID}" >/dev/null
  _prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:dddd444444440000000000000000000000000000000000000000000000000000" "" >/dev/null
  _prune_seed_kept "${CO_A}" mockuser/mockimg:devel "sha256:ffff666666660000000000000000000000000000000000000000000000000000" "" >/dev/null

  {
    printf 'mockuser/mockimg:my-kept-copy\tsha256:1234567890ab0000000000000000000000000000000000000000000000000000\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}"
    printf 'mockuser/mockimg:devel\tsha256:eeee555555550000000000000000000000000000000000000000000000000000\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}"
  } >> "${DOCKER_STORE_FILE}"
}

@test "prune.sh --images removes kept tags of this checkout and only lists kept tags of other checkouts (base#1551)" {
  _kept_images_setup
  run bash "${CO_A}/prune.sh" --images
  assert_success
  assert_output --partial "mockuser/mockimg:devel-kept-cccc33333333"
  assert_output --partial "${CO_B_REAL}"
  assert_output --partial "mockuser/mockimg:devel-kept-dddd44444444"

  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune -f --filter until=24h"

  local _rmi
  _rmi="$(< "${DOCKER_RMI_LOG}")"
  [[ "${_rmi}" == *"mockuser/mockimg:devel-kept-aaaa11111111"* ]]
  [[ "${_rmi}" == *"mockuser/mockimg:runtime-kept-bbbb22222222"* ]]
  [[ "${_rmi}" == *"mockuser/mockimg:devel-kept-ffff66666666"* ]]
  [[ "${_rmi}" != *"cccc33333333"* ]]
  [[ "${_rmi}" != *"dddd44444444"* ]]
  [[ "${_rmi}" != *"my-kept-copy"* ]]
  run grep -vxF "mockuser/mockimg:devel" <<< "${_rmi}"
  assert_success
  assert_output "${_rmi}"
  [[ "${_rmi}" != *"eeee55555555"* ]]
}

@test "prune.sh --images --dry-run previews kept tag removal without running docker rmi (base#1551)" {
  _kept_images_setup
  run bash "${CO_A}/prune.sh" --images --dry-run
  assert_success
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "mockuser/mockimg:devel-kept-cccc33333333"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

@test "prune.sh -C <dir> --images scopes kept-tag removal to the target checkout (base#1551)" {
  _kept_images_setup
  run bash "${CO_B}/prune.sh" -C "${CO_A}" --images
  assert_success

  local _rmi
  _rmi="$(< "${DOCKER_RMI_LOG}")"
  [[ "${_rmi}" == *"mockuser/mockimg:devel-kept-aaaa11111111"* ]]
  [[ "${_rmi}" != *"cccc33333333"* ]]
}

@test "prune.sh --help documents kept image cleanup in all four languages (base#1551)" {
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/prune.sh" --lang "${_lang}" --help
    assert_success
    assert_output --partial "-kept-"
  done
}

@test "prune.sh --images and --all enforce default 24h and --until cutoffs on kept images and list fresh or unreadable ones (base#1551)" {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  local _now_epoch _now _ago48 _ago6 _rec_old _rec_mid _rec_six _rec_fresh _rec_bad
  _now_epoch="$(date +%s)"
  _now="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${_now_epoch}")"
  _ago48="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now_epoch - 48 * 3600 ))")"
  _ago6="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now_epoch - 6 * 3600 ))")"
  _rec_old="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:old "sha256:1111111111110000000000000000000000000000000000000000000000000001" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  _rec_mid="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:mid "sha256:2222222222220000000000000000000000000000000000000000000000000002" "${CO_A_ID}" "${_ago48}")"
  _rec_six="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:six "sha256:3333333333330000000000000000000000000000000000000000000000000003" "${CO_A_ID}" "${_ago6}")"
  _rec_fresh="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:fresh "sha256:4444444444440000000000000000000000000000000000000000000000000004" "${CO_A_ID}" "${_now}")"
  _rec_bad="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:bad "sha256:5555555555550000000000000000000000000000000000000000000000000005" "${CO_A_ID}" "not-a-timestamp")"

  run bash "${CO_A}/prune.sh" --images --until 168h
  assert_success
  assert_output --partial "mockuser/mockimg:mid-kept-222222222222"
  assert_output --partial "mockuser/mockimg:six-kept-333333333333"
  assert_output --partial "mockuser/mockimg:fresh-kept-444444444444"
  assert_output --partial "mockuser/mockimg:bad-kept-555555555555"
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune -f --filter until=168h"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:old-kept-111111111111"
  refute_output --partial "222222222222"
  refute_output --partial "333333333333"
  refute_output --partial "444444444444"
  refute_output --partial "555555555555"
  assert [ ! -e "${_rec_old}" ]
  assert [ -e "${_rec_mid}" ]

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --all --until 168h
  assert_success
  assert_output --partial "mockuser/mockimg:mid-kept-222222222222"
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune -f --filter until=168h"
  assert_output --partial "image prune -f --filter until=168h"
  assert_output --partial "builder prune -f --filter until=168h"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --images
  assert_success
  assert_output --partial "mockuser/mockimg:six-kept-333333333333"
  assert_output --partial "mockuser/mockimg:fresh-kept-444444444444"
  assert_output --partial "mockuser/mockimg:bad-kept-555555555555"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:mid-kept-222222222222"
  refute_output --partial "333333333333"
  refute_output --partial "444444444444"
  refute_output --partial "555555555555"
  assert [ ! -e "${_rec_mid}" ]

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --all --until 1h
  assert_success
  assert_output --partial "mockuser/mockimg:fresh-kept-444444444444"
  assert_output --partial "mockuser/mockimg:bad-kept-555555555555"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:six-kept-333333333333"
  refute_output --partial "444444444444"
  refute_output --partial "555555555555"
  assert [ ! -e "${_rec_six}" ]
  assert [ -e "${_rec_fresh}" ]
  assert [ -e "${_rec_bad}" ]
}

@test "prune.sh --images only lists kept tags whose suffix or kept record is missing, legacy, corrupt, unreadable, or mismatched (base#1551)" {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  local _rec_leg _rec_cor _rec_unr _rec_tag _rec_ok _content _id_suf _key_suf _rec_suf
  _id_suf="sha256:0000111122220000000000000000000000000000000000000000000000000010"
  {
    printf 'mockuser/mockimg:devel-kept-123456789abc\tsha256:1111111111110000000000000000000000000000000000000000000000000001\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}"
    printf 'mockuser/mockimg:devel-kept-abcdef123456\t%s\t%s\t2020-01-01T00:00:00Z\n' "${_id_suf}" "${CO_A_ID}"
    printf 'mockuser/mockimg:devel-kept-222222222222\tsha256:2222222222220000000000000000000000000000000000000000000000000002\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}"
    printf 'mockuser/mockimg:devel-kept-333333333333\tsha256:3333333333330000000000000000000000000000000000000000000000000003\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}"
  } > "${DOCKER_STORE_FILE}"
  _key_suf="$(printf '%s' "mockuser/mockimg:devel-kept-abcdef123456" | sha256sum | cut -d' ' -f1)"
  _rec_suf="${XDG_STATE_HOME}/base-docker/kept/${_key_suf}"
  printf '%s\n' "mockuser/mockimg:devel-kept-abcdef123456" "${_id_suf}" "${CO_B_REAL}" > "${_rec_suf}"
  printf '%s\n' "${CO_B_REAL}" > "${XDG_STATE_HOME}/base-docker/kept/333333333333"

  _rec_leg="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:4444444444440000000000000000000000000000000000000000000000000004" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  printf '%s\n' "${CO_B_REAL}" > "${_rec_leg}"

  _rec_cor="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:5555555555550000000000000000000000000000000000000000000000000005" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  printf 'corrupt-record\n' > "${_rec_cor}"

  _rec_unr="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:6666666666660000000000000000000000000000000000000000000000000006" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  rm -f "${_rec_unr}" && mkdir "${_rec_unr}"

  _prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:7777777777770000000000000000000000000000000000000000000000000007" "${CO_A_ID}" "2020-01-01T00:00:00Z" >/dev/null
  awk -F'\t' '$1 != "mockuser/mockimg:devel-kept-777777777777"' "${DOCKER_STORE_FILE}" > "${DOCKER_STORE_FILE}.tmp"
  printf 'mockuser/mockimg:devel-kept-777777777777\tsha256:7777777777770000000000000000000000000000000000000000000000009999\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}" >> "${DOCKER_STORE_FILE}.tmp"
  mv -f "${DOCKER_STORE_FILE}.tmp" "${DOCKER_STORE_FILE}"

  _rec_tag="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:8888888888880000000000000000000000000000000000000000000000000008" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  _content="$(< "${_rec_tag}")"
  printf '%s\n' "${_content//mockuser\/mockimg:devel-kept-888888888888/mockuser\/mockimg:other-kept-888888888888}" > "${_rec_tag}"

  _rec_ok="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:9999999999990000000000000000000000000000000000000000000000000009" "${CO_A_ID}" "2020-01-01T00:00:00Z")"

  run bash "${CO_A}/prune.sh" --images
  assert_success
  local _suf
  for _suf in 123456789abc abcdef123456 222222222222 333333333333 444444444444 555555555555 666666666666 777777777777 888888888888; do
    assert_output --partial "mockuser/mockimg:devel-kept-${_suf}"
  done
  run cat "${DOCKER_RMI_LOG}"
  assert_output "mockuser/mockimg:devel-kept-999999999999"
  assert [ ! -e "${_rec_ok}" ]
  assert [ -f "${_rec_suf}" ]
}

@test "prune.sh --images removes eligible full 64-hex kept tags as well as 12-hex ones (base#1551)" {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  local _id_a="sha256:aaaa111111110000000000000000000000000000000000000000000000000001"
  local _hex_a="aaaa111111110000000000000000000000000000000000000000000000000001"
  local _id_b="sha256:bbbb222222220000000000000000000000000000000000000000000000000002"
  local _id_c="sha256:cccc333333330000000000000000000000000000000000000000000000000003"
  local _rec_a _rec_b
  printf 'mockuser/mockimg:devel-kept-aaaa11111111\t%s\t%s\t2020-01-01T00:00:00Z\n' "${_id_c}" "${CO_B_ID}" > "${DOCKER_STORE_FILE}"
  _rec_a="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:devel "${_id_a}" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  _rec_b="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:runtime "${_id_b}" "${CO_A_ID}" "2020-01-01T00:00:00Z")"

  run bash "${CO_A}/prune.sh" --images
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-${_hex_a}"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  refute_line --regexp 'mockuser/mockimg:devel-kept-aaaa11111111$'
  assert [ -n "${_rec_a}" ]
  assert [ ! -e "${_rec_a}" ]
  assert [ -n "${_rec_b}" ]
  assert [ ! -e "${_rec_b}" ]
}

@test "prune.sh --images and --all read image settings without executing .env.generated when paths contain spaces (base#1551)" {
  _kept_images_setup
  printf 'WS_PATH=/data/my workspace\nTRAP_CMD=$(touch %s/env_executed)\n' "${TEMP_DIR}" >> "${CO_A}/.env.generated"

  run bash "${CO_A}/prune.sh" --all --dry-run
  assert_success
  assert [ ! -e "${TEMP_DIR}/env_executed" ]
  assert_output --partial "docker network prune"
  assert_output --partial "docker image prune"
  assert_output --partial "docker builder prune"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_B}/prune.sh" -C "${CO_A}" --images
  assert_success
  assert [ ! -e "${TEMP_DIR}/env_executed" ]
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  refute_output --partial "cccc33333333"

  _prune_seed_kept "${CO_B}" mockuser/mockimg:devel "sha256:aaaa111111110000000000000000000000000000000000000000000000000000" "${CO_A_ID}" "2020-01-01T00:00:00Z" >/dev/null
  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --all
  assert_success
  assert [ ! -e "${TEMP_DIR}/env_executed" ]
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
}

@test "prune.sh --images and --all explain and skip kept images when .env.generated is missing, unreadable, or lacks IMAGE_NAME (base#1551)" {
  _kept_images_setup
  unset IMAGE_NAME DOCKER_HUB_USER
  rm -f "${CO_A}/.env.generated"

  run bash "${CO_A}/prune.sh" --all
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --all --dry-run
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  assert_output --partial "docker builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_B}/prune.sh" -C "${CO_A}" --images
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  mkdir "${CO_A}/.env.generated"
  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --all
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  rmdir "${CO_A}/.env.generated"
  printf 'WS_PATH=/data/my workspace\nDOCKER_HUB_USER=mockuser\n' > "${CO_A}/.env.generated"
  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --images
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
}

_seed_mid_and_other_kept() {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  local _ago48
  _ago48="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( $(date +%s) - 48 * 3600 ))")"
  REC_MID="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:mid "sha256:2222222222220000000000000000000000000000000000000000000000000002" "${CO_A_ID}" "${_ago48}")"
  REC_OTHER="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:other "sha256:3333333333330000000000000000000000000000000000000000000000000003" "${CO_A_ID}" "$1")"
}

@test "prune.sh --images removes no kept image when its creation time is empty or --until is newer than it or unreadable (base#1551)" {
  _seed_mid_and_other_kept "<empty>"
  local _until
  for _until in someday 72h30m 7d 2020-06-01T00:00:00Z; do
    run bash "${CO_A}/prune.sh" --images --until "${_until}"
    assert_success
    assert_output --partial "mockuser/mockimg:mid-kept-222222222222"
    assert_output --partial "mockuser/mockimg:other-kept-333333333333"
    run cat "${DOCKER_RMI_LOG}"
    assert_output ""
  done
  assert [ -f "${REC_MID}" ]
  assert [ -f "${REC_OTHER}" ]

  run bash "${CO_A}/prune.sh" --images --until 30m
  assert_success
  assert_output --partial "mockuser/mockimg:other-kept-333333333333"
  run cat "${DOCKER_RMI_LOG}"
  assert_output "mockuser/mockimg:mid-kept-222222222222"
  assert [ ! -e "${REC_MID}" ]
  assert [ -f "${REC_OTHER}" ]
}

@test "prune.sh --images --dry-run plans removal only for kept images past the cutoff (base#1551)" {
  _seed_mid_and_other_kept "$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)"
  run bash "${CO_A}/prune.sh" --images --dry-run
  assert_success
  assert_line "[dry-run] docker rmi mockuser/mockimg:mid-kept-222222222222"
  refute_line "[dry-run] docker rmi mockuser/mockimg:other-kept-333333333333"
  assert_output --partial "mockuser/mockimg:other-kept-333333333333"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert [ -f "${REC_MID}" ]
}

@test "prune.sh --images takes image settings only from .env.generated, not from the caller environment (base#1551)" {
  _kept_images_setup
  export IMAGE_NAME=mockimg DOCKER_HUB_USER=mockuser
  printf 'WS_PATH=/data\n' > "${CO_A}/.env.generated"
  run bash "${CO_A}/prune.sh" --images
  assert_success
  assert_output --regexp '(kept|\.env\.generated|IMAGE_NAME)'
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  export IMAGE_NAME=elsewhere DOCKER_HUB_USER=nobody
  printf 'DOCKER_HUB_USER=mockuser\nIMAGE_NAME=mockimg\n' > "${CO_A}/.env.generated"
  run bash "${CO_A}/prune.sh" --images
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_line "mockuser/mockimg:devel-kept-aaaa11111111"
}

_assert_prune_query_fail_line() {
  local _line
  _line="$(grep -F "$1" <<< "${output}" | head -n 1)"
  assert [ -n "${_line}" ]
  [[ "${_line}" != *"()"* ]]
  [[ "${_line}" != *"does not record which directory built it"* ]]
  [[ "${_line,,}" =~ (query|lookup|inspect|read|check|could\ not|failed|unable) ]]
}

@test "prune.sh --images leaves kept images alone with a reason when Docker lookups fail and prunes normally when lookups succeed (base#1551)" {
  _kept_images_setup
  DOCKER_FAIL_INSPECT_FMT="base.image.checkout" DOCKER_FAIL_INSPECT_TARGET="cccc33333333" \
    run bash "${CO_A}/prune.sh" --images
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  _assert_prune_query_fail_line "mockuser/mockimg:devel-kept-cccc33333333"
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "cccc33333333"

  _kept_images_setup
  DOCKER_FAIL_INSPECT_FMT=".Id" DOCKER_FAIL_INSPECT_TARGET="aaaa11111111" \
    run bash "${CO_A}/prune.sh" --images
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  _assert_prune_query_fail_line "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "aaaa11111111"

  _kept_images_setup
  DOCKER_FAIL_INSPECT_FMT="Created" DOCKER_FAIL_INSPECT_TARGET="aaaa11111111" \
    run bash "${CO_A}/prune.sh" --images
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  _assert_prune_query_fail_line "mockuser/mockimg:devel-kept-aaaa11111111"
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "aaaa11111111"

  _kept_images_setup
  DOCKER_FAIL_LS=1 run bash "${CO_A}/prune.sh" --all
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  [[ "${output,,}" =~ (list|query|lookup|inspect|could\ not|failed|unable) ]]
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""

  _kept_images_setup
  run bash "${CO_A}/prune.sh" --images
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  assert_output --partial "mockuser/mockimg:devel-kept-ffff66666666"
  refute_output --partial "cccc33333333"
}

_seed_left_reasons_matrix() {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  local _now
  _now="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)"
  _prune_seed_kept "${CO_A}" mockuser/mockimg:other "sha256:1111111111110000000000000000000000000000000000000000000000000001" "${CO_B_ID}" "2020-01-01T00:00:00Z" >/dev/null
  _prune_seed_kept "${CO_A}" mockuser/mockimg:elsewhere "sha256:6666666666660000000000000000000000000000000000000000000000000006" "99999999999999999999999999999999" "2020-01-01T00:00:00Z" >/dev/null
  _prune_seed_kept "${CO_B}" mockuser/mockimg:nosrc "sha256:2222222222220000000000000000000000000000000000000000000000000002" "" "2020-01-01T00:00:00Z" >/dev/null
  _prune_seed_kept "${CO_B}" mockuser/mockimg:fresh "sha256:3333333333330000000000000000000000000000000000000000000000000003" "${CO_A_ID}" "${_now}" >/dev/null
  printf 'mockuser/mockimg:badrec-kept-444444444444\tsha256:4444444444440000000000000000000000000000000000000000000000000004\t%s\t2020-01-01T00:00:00Z\n' "${CO_A_ID}" >> "${DOCKER_STORE_FILE}"
  _prune_seed_kept "${CO_A}" mockuser/mockimg:qfail "sha256:5555555555550000000000000000000000000000000000000000000000000005" "${CO_B_ID}" "2020-01-01T00:00:00Z" >/dev/null
}

_reason_for_tag() {
  local _line
  _line="$(grep -F "$1" <<< "${output}" | head -n 1)"
  [[ "${_line}" =~ \((.+)\)$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}

_assert_left_reasons_locale() {
  local _lang="$1" _old_head="$2" _head_rx="$3" _else_rx="$4" _nosrc_rx="$5" _young_rx="$6" _rec_rx="$7" _qfail_rx="$8"
  local _head _r_other _r_else _r_nosrc _r_young _r_rec _r_qfail
  : > "${DOCKER_RMI_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  DOCKER_FAIL_INSPECT_FMT="base.image.checkout" DOCKER_FAIL_INSPECT_TARGET="555555555555" \
    run bash "${CO_A}/prune.sh" --lang "${_lang}" --images
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  refute_output --partial "()"
  refute_output --partial "${_old_head}"
  assert_output --partial "docker rmi <tag>"
  _head="$(grep -F 'docker rmi <tag>' <<< "${output}" | head -n 1)"
  [[ "${_head,,}" =~ ${_head_rx} ]]
  _r_other="$(_reason_for_tag "mockuser/mockimg:other-kept-111111111111")"
  _r_else="$(_reason_for_tag "mockuser/mockimg:elsewhere-kept-666666666666")"
  _r_nosrc="$(_reason_for_tag "mockuser/mockimg:nosrc-kept-222222222222")"
  _r_young="$(_reason_for_tag "mockuser/mockimg:fresh-kept-333333333333")"
  _r_rec="$(_reason_for_tag "mockuser/mockimg:badrec-kept-444444444444")"
  _r_qfail="$(_reason_for_tag "mockuser/mockimg:qfail-kept-555555555555")"
  [[ "${_r_other}" == *"${CO_B_REAL}"* ]]
  [[ "${_r_else,,}" =~ ${_else_rx} ]]
  [[ "${_r_nosrc,,}" =~ ${_nosrc_rx} ]]
  [[ "${_r_young,,}" =~ ${_young_rx} ]]
  [[ "${_r_rec,,}" =~ ${_rec_rx} ]]
  [[ "${_r_qfail,,}" =~ ${_qfail_rx} ]]
  assert_equal "$(printf '%s\n' "${_r_else}" "${_r_nosrc}" "${_r_young}" "${_r_rec}" "${_r_qfail}" | sort -u | wc -l)" 5
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  printf '%s\n' "${_head#*INFO : }" >> "${TEMP_DIR}/left_heads"
}

@test "prune.sh --images lists actual left-alone reasons and heading without empty parens in all four languages (base#1551)" {
  _seed_left_reasons_matrix
  : > "${TEMP_DIR}/left_heads"
  _assert_left_reasons_locale en "another directory may still need them" \
    '(left alone|not removed|kept|not deleted)' \
    '(another|other).*(director|checkout)' \
    '(does not record|no.*record|unrecorded|unknown source)' \
    '(new|recent|cutoff|until|(^|[^[:alpha:]])age([^[:alpha:]]|$)|old enough|not reached|within|young|time)' \
    '(record|mismatch|suffix|unverified|does not match|no matching)' \
    '(query|lookup|inspect|read|check|could not|failed|unable)'
  _assert_left_reasons_locale zh-TW "可能還有其他目錄需要" \
    '(沒有刪除|未刪除|保留)' \
    '(另一個|其他).*(目錄|checkout)' \
    '(沒有記錄|無來源記錄|沒有來源|無記錄)' \
    '(未達|未滿|時間|期限|太新|建立時間)' \
    '(紀錄|記錄|後綴)' \
    '(查詢|讀取|檢查|無法|失敗)'
  _assert_left_reasons_locale zh-CN "可能还有其他目录需要" \
    '(没有删除|未删除|保留)' \
    '(另一个|其他).*(目录|checkout)' \
    '(没有记录|无来源记录|没有来源|无记录)' \
    '(未达|未满|时间|期限|太新|创建时间)' \
    '(记录|后缀)' \
    '(查询|读取|检查|无法|失败)'
  _assert_left_reasons_locale ja "別のディレクトリが必要としている可能性があるため" \
    '(残しました|削除しませんでした|削除せず|保持)' \
    '(別の|他の).*(ディレクトリ|checkout)' \
    '(記録なし|記録がない|記録がありません)' \
    '(時間|経過|未満|新しい|期限|満たない)' \
    '(記録|一致|不一致|サフィックス)' \
    '(取得|照会|確認|読み取|クエリ|失敗|でき)'
  assert_equal "$(sort -u "${TEMP_DIR}/left_heads" | wc -l)" 4
}

@test "prune.sh --images supports decimal and millisecond --until durations and explains unparseable --until (base#1551)" {
  _kept_images_setup
  : > "${DOCKER_STORE_FILE}"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  local _now _ago2h _ago75m _ago10s _rec_old _rec_mid _rec_short _rec_keep
  _now="$(date +%s)"
  _ago2h="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 7200 ))")"
  _ago75m="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 4500 ))")"
  _ago10s="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 10 ))")"
  _rec_old="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:old "sha256:1111111111110000000000000000000000000000000000000000000000000001" "${CO_A_ID}" "${_ago2h}")"
  _rec_mid="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:mid "sha256:2222222222220000000000000000000000000000000000000000000000000002" "${CO_A_ID}" "${_ago75m}")"
  _rec_short="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:short "sha256:3333333333330000000000000000000000000000000000000000000000000003" "${CO_A_ID}" "${_ago10s}")"

  run bash "${CO_A}/prune.sh" --images --until 1.5h
  assert_success
  refute_output --partial "()"
  assert_output --partial "mockuser/mockimg:mid-kept-222222222222"
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune -f --filter until=1.5h"
  run cat "${DOCKER_RMI_LOG}"
  assert_output "mockuser/mockimg:old-kept-111111111111"
  assert [ ! -e "${_rec_old}" ]
  assert [ -f "${_rec_mid}" ]

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --images --until 500ms
  assert_success
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "image prune -f --filter until=500ms"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:short-kept-333333333333"
  assert [ ! -e "${_rec_short}" ]

  _rec_keep="$(_prune_seed_kept "${CO_B}" mockuser/mockimg:keep "sha256:4444444444440000000000000000000000000000000000000000000000000004" "${CO_A_ID}" "2020-01-01T00:00:00Z")"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --images --until someday
  assert_success
  refute_output --partial "()"
  assert_output --partial "--until"
  [[ "${output,,}" =~ (parse|convert|invalid|unreadable|interpret|understand|recogni|cannot|could\ not|unable) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert [ -f "${_rec_keep}" ]
}

@test "prune.sh --images and --all skip kept image cleanup with a reason when image prune is skipped as concurrent and continue (base#1551)" {
  _kept_images_setup
  local _kept_before
  _kept_before="$(_prune_kept_files)"

  DOCKER_CONCURRENT_PRUNE_KIND=image run bash "${CO_A}/prune.sh" --images
  assert_success
  assert_output --partial "skipped image"
  refute_output --partial "cccc33333333"
  [[ "${output,,}" =~ (^|[^-])(kept|preserved|retained)[[:space:]-]+(image|tag) ]]
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert_equal "$(_prune_kept_files)" "${_kept_before}"

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  DOCKER_CONCURRENT_PRUNE_KIND=image run bash "${CO_A}/prune.sh" --all
  assert_success
  assert_output --partial "skipped image"
  refute_output --partial "cccc33333333"
  [[ "${output,,}" =~ (^|[^-])(kept|preserved|retained)[[:space:]-]+(image|tag) ]]
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output ""
  assert_equal "$(_prune_kept_files)" "${_kept_before}"

  : > "${DOCKER_PRUNE_LOG}"
  : > "${DOCKER_RMI_LOG}"
  run bash "${CO_A}/prune.sh" --images
  assert_success
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  assert_output --partial "mockuser/mockimg:devel-kept-ffff66666666"
  refute_output --partial "cccc33333333"
}

@test "prune.sh --all still cleans kept images when only the network prune is skipped as concurrent (base#1551)" {
  _kept_images_setup

  DOCKER_CONCURRENT_PRUNE_KIND=network run bash "${CO_A}/prune.sh" --all
  assert_success
  assert_output --partial "skipped network"
  refute_output --partial "skipped image"
  run cat "${DOCKER_PRUNE_LOG}"
  assert_output --partial "network prune"
  assert_output --partial "image prune"
  assert_output --partial "builder prune"
  run cat "${DOCKER_RMI_LOG}"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert_output --partial "mockuser/mockimg:runtime-kept-bbbb22222222"
  assert_output --partial "mockuser/mockimg:devel-kept-ffff66666666"
  refute_output --partial "cccc33333333"
}

@test "prune.sh --images keeps an image with a reason when its checkout state record is unreadable or missing (base#1551)" {
  _kept_images_setup
  local _foreign_id="0123456789abcdef0123456789abcdef" _rec_f _reason
  _rec_f="$(_prune_seed_kept "${CO_A}" mockuser/mockimg:foreign "sha256:1111111111110000000000000000000000000000000000000000000000000001" "${_foreign_id}" "2020-01-01T00:00:00Z")"

  run bash "${CO_A}/prune.sh" --images
  assert_success
  refute_output --partial "()"
  refute_output --partial "Is a directory"
  refute_output --partial "Docker query failed"
  _reason="$(_reason_for_tag "mockuser/mockimg:foreign-kept-111111111111")"
  assert [ -n "${_reason}" ]
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "111111111111"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert [ -f "${_rec_f}" ]

  _kept_images_setup
  _rec_f="$(_prune_seed_kept "${CO_A}" mockuser/mockimg:foreign "sha256:1111111111110000000000000000000000000000000000000000000000000001" "${_foreign_id}" "2020-01-01T00:00:00Z")"
  mkdir -p "${XDG_STATE_HOME}/base-docker/checkouts/${_foreign_id}"

  run bash "${CO_A}/prune.sh" --images
  assert_success
  refute_output --partial "()"
  refute_output --partial "Is a directory"
  refute_output --partial "Docker query failed"
  _reason="$(_reason_for_tag "mockuser/mockimg:foreign-kept-111111111111")"
  assert [ -n "${_reason}" ]
  run cat "${DOCKER_RMI_LOG}"
  refute_output --partial "111111111111"
  assert_output --partial "mockuser/mockimg:devel-kept-aaaa11111111"
  assert [ -f "${_rec_f}" ]
}
