#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/wrapper/exec.sh argument handling, i18n log lines,
# and the "service not running" guard. Mirrors the sandbox/mock strategy
# from build_sh_spec.bats / run_sh_spec.bats: a sandbox tree with symlinked
# exec.sh, real _lib.sh / i18n.sh, and a PATH-shimmed `docker` stub whose
# `docker compose ... ps` answer is controlled by ${COMPOSE_PS_FILE} (one
# running SERVICE name per line) so individual tests can toggle "service
# running" state.
#
# why: Unit tests for `exec.sh` argument parsing, the container-running
# precheck, and i18n. Sandbox tree mirrors build_sh_spec.bats; `docker ps`
# reads from a controllable stub file so tests can toggle "container
# running" state without a real docker daemon. `.env` is pre-seeded so
# `_load_env` / `_compute_project_name` succeed without a bootstrap step.
#
# Covers: `--help` (en/zh/zh-CN/ja), `--lang` / `--target` value validation,
# English-default not-running error, Chinese / Simplified Chinese / Japanese
# not-running error text, the `./run.sh` start hint (en + zh-TW),
# `--dry-run` bypassing the guard, compose exec routing when container is
# running, **`--` flag/CMD separator** (#289: standalone `--` consumed
# before CMD flows through to `docker compose exec`, lets a dash-leading CMD
# pass through, works after `-t TARGET` for run.sh parity, no-`--`
# positional path stays backward-compatible, `-h` usage mentions `--`),
# fallback `_detect_lang` branches when `template/` is absent, **`-C` /
# `--chdir` flag** (docker_harness#53: redirect FILE_PATH so .env / project
# name come from the alt repo, short + long form, value-required and
# directory guards, usage help mention), **`-v` / `--verbose` / `-vv` /
# `--very-verbose` flag** (#311: symmetry-only for exec since `docker exec`
# itself does not build, but flag is accepted and `-vv` enables wrapper
# trace), and **`-T` / `--no-tty` + `-i` / `--tty` TTY-mode flags +
# auto-detect of `bash|sh|dash|zsh|ash|ksh -c '...'`** (#382 Option 1+2: 17
# assertions covering the no-CMD default (TTY), interactive binary default
# (TTY), 4 shell flavours with `-c` auto-add `-T`, `bash hello.sh` (no `-c`)
# keeps TTY, explicit `-T`/`--no-tty` forces no-TTY, explicit `-i`/`--tty`
# overrides heuristic, last-wins precedence between `-T` and `-i` in both
# orders, `-T` + `-t TARGET` attaches to the right service, `-T` + `--`
# separator round-trip, `--help` mentions both flag pairs), and **#690
# exit-code forwarding + pre/post hook error paths** (the container
# command's exit code is forwarded unchanged via `return "${_exec_rc}"` — 42
# / 0 / 7 cases; a failing post-exec hook overrides the forwarded rc via `||
# exit $?`; a failing pre-exec hook aborts before `compose exec` runs).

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
  # _lib.sh is an umbrella that sources lib/*.sh sub-libs.
  cp /source/dist/script/docker/lib/* "${SANDBOX}/.base/dist/script/docker/lib/"
  ln -s /source/dist/script/docker/wrapper/exec.sh "${SANDBOX}/exec.sh"

  # Seed .env so _load_env / _compute_project_name succeed without bootstrap.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"

  # One running SERVICE name per line -- the probe asks compose for the
  # project's containers of ONE service, so the stub answers per service.
  COMPOSE_PS_FILE="${TEMP_DIR}/compose_ps.out"
  export COMPOSE_PS_FILE
  : > "${COMPOSE_PS_FILE}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
# `docker compose [-p X -f Y ...] ps ... <service>` is the running probe:
# answer it from ${COMPOSE_PS_FILE} instead of echoing the argv, so a
# probe of a stopped service reads as empty output rather than as a
# command echo. Every other compose verb keeps echoing (the dispatch
# specs assert on that line).
if [[ "$1" == "compose" ]]; then
  _is_ps=0
  for _arg in "$@"; do
    [[ "${_arg}" == "ps" ]] && _is_ps=1
  done
  if (( _is_ps )); then
    _svc="${!#}"
    if grep -qxF -- "${_svc}" "${COMPOSE_PS_FILE}" 2>/dev/null; then
      printf '%s\n' "cid-${_svc}"
    fi
    # Opt-in late write (${COMPOSE_PS_LATE_FILE}): ids that arrive only
    # after a reader which stops reading has already left, so the write
    # finds no reader. `exec` so the SIGPIPE is this stub's own exit
    # status rather than being swallowed by the `exit 0` below.
    if [[ -n "${COMPOSE_PS_LATE_FILE:-}" ]]; then
      sleep 0.2
      exec cat "${COMPOSE_PS_LATE_FILE}"
    fi
    exit 0
  fi
fi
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

@test "exec.sh --help exits 0 and shows usage" {
  run bash "${SANDBOX}/exec.sh" --help
  assert_success
  assert_output --partial "exec.sh"
}

# why: Both Chinese usage heredocs open with the same two characters
# meaning "Usage", so asserting that shared token could not tell
# Traditional from Simplified: pointing the zh-CN arm at the Traditional
# block left every locale test green. The token asserted here is the
# help-flag description line in its Traditional spelling, which the
# Simplified block cannot contain, and the refute names the Simplified
# spelling that must not appear -- so the pair is red in both directions.
@test "exec.sh --lang zh-TW prints Traditional Chinese usage text" {
  run bash "${SANDBOX}/exec.sh" --lang zh-TW --help
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
}

# why: The Simplified half of the same decision. The shared "Usage" token
# this used to assert is byte-identical in both Chinese heredocs, so a
# zh-CN arm rendering the Traditional block read green. The token asserted
# here is the help-flag description line in its Simplified spelling, which
# the Traditional block cannot contain.
@test "exec.sh --lang zh-CN prints Simplified Chinese usage text" {
  run bash "${SANDBOX}/exec.sh" --lang zh-CN --help
  assert_success
  assert_output --partial "显示此说明"
  refute_output --partial "顯示此說明"
}

@test "exec.sh --lang ja prints Japanese usage text" {
  run bash "${SANDBOX}/exec.sh" --lang ja --help
  assert_success
  assert_output --partial "使用法"
}

@test "exec.sh --lang requires a value" {
  run bash "${SANDBOX}/exec.sh" --lang
  assert_failure
}

@test "exec.sh --target requires a value" {
  run bash "${SANDBOX}/exec.sh" --target
  assert_failure
}

@test "exec.sh fails when container not running (default English)" {
  run bash "${SANDBOX}/exec.sh"
  assert_failure
  assert_output --partial "is not running"
}

@test "exec.sh --lang zh-TW prints Chinese not-running error" {
  run bash "${SANDBOX}/exec.sh" --lang zh-TW
  assert_failure
  assert_output --partial "未在執行中"
}

@test "exec.sh --lang zh-CN prints Simplified Chinese not-running error" {
  run bash "${SANDBOX}/exec.sh" --lang zh-CN
  assert_failure
  assert_output --partial "未在运行中"
}

@test "exec.sh --lang ja prints Japanese not-running error" {
  run bash "${SANDBOX}/exec.sh" --lang ja
  assert_failure
  assert_output --partial "実行されていません"
}

@test "exec.sh prints start hint when container not running" {
  run bash "${SANDBOX}/exec.sh"
  assert_failure
  assert_output --partial "just docker run"
}

@test "exec.sh --lang zh-TW start hint translates" {
  run bash "${SANDBOX}/exec.sh" --lang zh-TW
  assert_failure
  assert_output --partial "請先以"
  assert_output --partial "just docker run"
}

@test "exec.sh --dry-run bypasses container-running check" {
  # No container running, but --dry-run should short-circuit the guard
  # and fall through to _compose_project exec (which the docker stub logs).
  run bash "${SANDBOX}/exec.sh" --dry-run
  assert_success
}

@test "exec.sh runs docker compose exec when the service is running" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run
  assert_success
  assert_output --partial "exec"
}

# ── -t <non-devel> precheck is per SERVICE, inside the project ───

@test "exec.sh -t <non-devel>: the precheck asks about the named service (#335)" {
  # Previously the precheck always asked about the devel container
  # regardless of -t, so any non-devel target aborted with "not running".
  # The question is now `is service <TARGET> up in this project`, and the
  # error says which service and which project.
  run bash "${SANDBOX}/exec.sh" -t headless
  assert_failure
  assert_output --partial "headless"
  assert_output --partial "mockuser-mockimg"
}

@test "exec.sh -t devel: the precheck asks about the devel service (parity, #335)" {
  run bash "${SANDBOX}/exec.sh" -t devel
  assert_failure
  assert_output --partial "devel"
  assert_output --partial "mockuser-mockimg"
}

@test "exec.sh: the precheck never names a reconstructed container (#920)" {
  # `${USER_NAME}-${IMAGE_NAME}` is a name nothing owns any more: with no
  # container_name emitted, compose derives <project>-<service>-<n>. Naming
  # the old string would send the user looking for a container that does
  # not exist under that name.
  run bash "${SANDBOX}/exec.sh" -t headless
  assert_failure
  refute_output --partial "tester-mockimg"
}

@test "exec.sh -t <non-devel>: precheck passes when that service is running (#335)" {
  echo "headless" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" -t headless --dry-run
  assert_success
  assert_output --partial "exec"
}

@test "exec.sh: another service being up does not satisfy the precheck (#920)" {
  # The probe is per service inside the project, not "anything is running".
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" -t headless
  assert_failure
  assert_output --partial "headless"
}

@test "exec.sh: a probe still writing cannot make the precheck miss a running service (#905)" {
  # Same inverted answer as run.sh's guard, taken through a NEGATION:
  # `! <probe> | <reader>`. A reader that stops reading strands a probe
  # still writing, exec.sh's file-scope `pipefail` makes the pipeline 141,
  # the `if` reads that as "no match", and the `!` turns it into "not
  # running" -- so exec.sh refuses a service that is running, exits 1, and
  # tells the user to start it. Loud, and wrong. The probe captures the
  # whole stream instead of piping it into a reader that leaves early.
  #
  # The matching id is written first so a real early-closing reader
  # genuinely matches and genuinely leaves; the late write then finds
  # nobody. Draining the whole stream is unaffected by either half.
  echo "devel" > "${COMPOSE_PS_FILE}"
  COMPOSE_PS_LATE_FILE="${TEMP_DIR}/compose_ps.late"
  export COMPOSE_PS_LATE_FILE
  echo "cid-someone-else" > "${COMPOSE_PS_LATE_FILE}"

  run bash "${SANDBOX}/exec.sh" -- true
  assert_success
  refute_output --partial "is not running"
}

# ── -- flag/CMD separator ──────────────────────────────────────

@test "exec.sh -- separator: standalone -- is consumed, CMD flows through (#289)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -- ls /tmp
  assert_success
  assert_output --partial " ls /tmp"
  # The literal -- must not survive into the docker exec command line —
  # confirm there's no ` -- ` standalone token in the captured docker args.
  refute_output --partial " -- "
}

@test "exec.sh --detatch=value: omits the value from output and transcript" {
  run env WRAPPER_TRANSCRIPT=true bash "$SANDBOX/exec.sh" --detatch=FAKE_VALUE=FAKE_SUFFIX
  assert_failure 2
  assert_output --partial "--detatch"
  local -a transcripts=("$SANDBOX"/log/*/*)
  [[ -f "${transcripts[0]}" ]]
  grep -Fq -- '--detatch' "${transcripts[@]}"
  refute_output --partial "FAKE_VALUE"
  refute_output --partial "FAKE_SUFFIX"
  run grep -rF -e FAKE_VALUE -e FAKE_SUFFIX "$SANDBOX/log"
  assert_failure 1
}

@test "exec.sh --detatch=value: omits the value from the JSON log attributes" {
  run env LOG_FORMAT=json WRAPPER_TRANSCRIPT=true bash "${SANDBOX}/exec.sh" --detatch=FAKE_VALUE=FAKE_SUFFIX
  assert_failure 2
  local -a transcripts=("${SANDBOX}"/log/*/*)
  [[ -f "${transcripts[0]}" ]]
  grep -Fq -- '--detatch' "${transcripts[@]}"
  assert_output --partial '"flag":"--detatch"'
  refute_output --partial "FAKE_VALUE"
  refute_output --partial "FAKE_SUFFIX"
  run grep -rF -e FAKE_VALUE -e FAKE_SUFFIX "${SANDBOX}/log"
  assert_failure 1
}

@test "exec.sh --detatch: rejects before calling docker" {
  printf '%s\n' '#!/usr/bin/env bash' 'touch "${TEMP_DIR}/docker.called"' > "${BIN_DIR}/docker"
  run bash "${SANDBOX}/exec.sh" --detatch
  assert_failure 2
  assert_output --partial "--detatch"
  [[ ! -e "${TEMP_DIR}/docker.called" ]]
}

@test "exec.sh --detatch: four distinct localized errors suggest a standalone separator" {
  local lang message previous
  local -a messages=()
  for lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/exec.sh" --lang "${lang}" --detatch
    assert_failure 2
    message="$(printf '%s\n' "${output}" | grep -F -- '--detatch' | cut -d ' ' -f 2-)"
    [[ "${message}" == *--detatch* ]]
    [[ "${message}" =~ (^|[^[:alnum:]_-])--([^[:alnum:]_-]|$) ]]
    for previous in "${messages[@]}"; do
      [[ "${message}" != "${previous}" ]]
    done
    messages+=("${message}")
  done
}

@test "exec.sh -Z: rejects an unknown single-dash flag before calling docker" {
  printf '%s\n' '#!/usr/bin/env bash' 'touch "${TEMP_DIR}/docker.called"' > "${BIN_DIR}/docker"
  run bash "${SANDBOX}/exec.sh" -t devel -Z
  assert_failure 2
  assert_output --partial "-Z"
  [[ ! -e "${TEMP_DIR}/docker.called" ]]
}

@test "exec.sh -- --version: preserves the container command" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -- --version
  assert_success
  assert_output --partial "exec devel --version"
}

@test "exec.sh -- separator: lets a dash-leading CMD pass through (#289)" {
  # The whole point of -- is to send a CMD starting with a dash to the
  # container without exec.sh's own option parser capturing it.
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -- my-tool --version
  assert_success
  assert_output --partial "my-tool"
  assert_output --partial "--version"
  refute_output --partial " -- "
}

@test "exec.sh -- separator: works after -t TARGET (run.sh parity, #289)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -t devel -- echo hi
  assert_success
  assert_output --partial "echo hi"
  refute_output --partial " -- "
}

@test "exec.sh: no -- still works for positional CMD (backward compat, #289)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run ls -la /tmp
  assert_success
  assert_output --partial "ls"
}

@test "exec.sh --help mentions the -- separator (#289)" {
  run bash "${SANDBOX}/exec.sh" --help
  assert_success
  # Either the synopsis token [--] or the standalone Options entry.
  assert_output --partial "--"
}

# ── /lint/-layout _resolve_lang (flat dir with _lib.sh + i18n.sh) ─────

# why: The flat layout has no `template/` beside the wrapper, so the
# wrapper's own bootstrap has to find `lib/i18n.sh` next to it and let
# `_resolve_lang` pick the heredoc. That composition is the property only a
# test in this file can pin, and one locale pins it. The zh_CN and ja twins
# were folded away because the halves they added are pinned closer to the
# source: the LANG-to-code mapping at the function seam in lib_spec.bats
# (`_resolve_lang sets 'zh-CN' for zh_CN.UTF-8`, `... for zh_SG`, `... 'ja'
# for ja_JP.UTF-8`) and each usage() arm by the `--lang` tests above.
# Measured on the whole unit tier: pointing `_detect_lang`'s `zh_CN*|zh_SG*`
# and `ja*` arms at "en" turned 14 of 4726 tests red with the twins present
# and 6 with them gone -- the three `_resolve_lang` tests, the two
# `_sanitize_lang` locale tests, and justfile_user_spec's Japanese recipe
# summaries (base#1117).
@test "exec.sh in /lint/ layout maps zh_TW.UTF-8 to zh-TW" {
  local _tmp
  _tmp="$(mktemp -d)"
  ln -s /source/dist/script/docker/wrapper/exec.sh "${_tmp}/exec.sh"
  mkdir -p "${_tmp}/lib"
  cp /source/dist/script/docker/lib/* "${_tmp}/lib/"
  LANG=zh_TW.UTF-8 run bash "${_tmp}/exec.sh" -h
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
  rm -rf "${_tmp}"
}

# ════════════════════════════════════════════════════════════════════
# -C / --chdir flag (issue docker_harness#53) — see build_sh_spec.
# ════════════════════════════════════════════════════════════════════

@test "exec.sh -C <dir> redirects FILE_PATH to <dir>" {
  # Seed an alt sandbox with its own .env carrying a distinct IMAGE_NAME.
  # When -C points there, exec.sh's docker exec invocation must reference
  # the alt IMAGE_NAME, proving FILE_PATH was redirected.
  local ALT="${TEMP_DIR}/alt"
  mkdir -p "${ALT}/.base/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/_lib.sh "${ALT}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${ALT}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${ALT}/.base/dist/script/docker/lib/"
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=altimg"
    echo "DOCKER_HUB_USER=altuser"
  } > "${ALT}/.env.generated"

  # Make the probe claim the alt project's devel service is up so exec
  # proceeds.
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" -C "${ALT}" --dry-run
  assert_success
  # The compose project name is derived from DOCKER_HUB_USER + IMAGE_NAME
  # in .env. If FILE_PATH still pointed at SANDBOX, project would say
  # mockuser-mockimg.
  assert_output --partial "altuser-altimg"
  refute_output --partial "mockuser-mockimg"
}

@test "exec.sh --chdir <dir> long form is equivalent to -C" {
  local ALT="${TEMP_DIR}/alt2"
  mkdir -p "${ALT}/.base/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/_lib.sh "${ALT}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${ALT}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${ALT}/.base/dist/script/docker/lib/"
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=altimg2"
    echo "DOCKER_HUB_USER=altuser2"
  } > "${ALT}/.env.generated"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" --chdir "${ALT}" --dry-run
  assert_success
  assert_output --partial "altuser2-altimg2"
}

@test "exec.sh -C without a value exits 2" {
  run bash "${SANDBOX}/exec.sh" -C
  assert_failure 2
  assert_output --partial "requires a value"
}

@test "exec.sh -C with a non-existent directory exits 2" {
  run bash "${SANDBOX}/exec.sh" -C /definitely/does/not/exist
  assert_failure 2
  assert_output --partial "not a directory"
}

@test "exec.sh -C is mentioned in usage help" {
  run bash "${SANDBOX}/exec.sh" --help
  assert_success
  assert_output --partial "-C"
  assert_output --partial "--chdir"
}

# ── -C pre-scan stops at `--` / at the CMD (base#2534) ─────────────────
#
# The bootstrap pre-scan that applies -C used to walk the WHOLE argv, so a
# `-C` belonging to the container CMD (`git -C sub status`, `make -C dir`,
# `ls -C`) was taken as the wrapper's own -C. When the value happened to be
# an existing host directory, FILE_PATH silently moved to that directory and
# exec.sh targeted a different repo's container. Each test below seeds an
# alt repo with a distinct project name (altuser-altimg) so a wrong redirect
# is visible in the dry-run compose line, while the CMD must still carry the
# literal `-C <dir>`.

_seed_alt_exec_repo() {
  local _dir="$1"
  mkdir -p "${_dir}/.base/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/* "${_dir}/.base/dist/script/docker/lib/"
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=altimg"
    echo "DOCKER_HUB_USER=altuser"
  } > "${_dir}/.env.generated"
}

# why: usage documents `--` as the way to pass a literal -C inside CMD;
# the pre-scan must stop at `--` so the -C after it reaches the container
# untouched and the wrapper keeps operating on its own repo.
@test "exec.sh -- git -C <dir> status: -C after -- stays in CMD, FILE_PATH unchanged (base#2534)" {
  local ALT="${TEMP_DIR}/alt"
  _seed_alt_exec_repo "${ALT}"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" --dry-run -- git -C "${ALT}" status
  assert_success
  assert_output --partial "git -C ${ALT} status"
  assert_output --partial "mockuser-mockimg"
  refute_output --partial "altuser-altimg"
}

# why: the main parser ends option parsing at the first non-option token
# (`*) break`); the pre-scan must stop at the same place, otherwise
# `just docker exec git -C sub status` silently switches repos.
@test "exec.sh git -C <dir> status: -C inside CMD stays in CMD, FILE_PATH unchanged (base#2534)" {
  local ALT="${TEMP_DIR}/alt"
  _seed_alt_exec_repo "${ALT}"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" --dry-run git -C "${ALT}" status
  assert_success
  assert_output --partial "git -C ${ALT} status"
  assert_output --partial "mockuser-mockimg"
  refute_output --partial "altuser-altimg"
}

# why: stopping the pre-scan at the CMD must not stop it before the
# wrapper's own -C -- a leading -C still selects the alt repo.
@test "exec.sh -C <repo> bash: wrapper -C before CMD still redirects FILE_PATH (base#2534 regression)" {
  local ALT="${TEMP_DIR}/alt"
  _seed_alt_exec_repo "${ALT}"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" -C "${ALT}" --dry-run bash
  assert_success
  assert_output --partial "altuser-altimg"
  refute_output --partial "mockuser-mockimg"
}

# why: `-t` / `--lang` take a value; a pre-scan that stops at the first
# non-dash token would stop at `devel` and miss the -C that follows.
@test "exec.sh -t devel -C <repo> bash: value of -t is not mistaken for the CMD start (base#2534 regression)" {
  local ALT="${TEMP_DIR}/alt"
  _seed_alt_exec_repo "${ALT}"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/exec.sh" -t devel --lang en -C "${ALT}" --dry-run bash
  assert_success
  assert_output --partial "altuser-altimg"
  refute_output --partial "mockuser-mockimg"
}

# ── --lang pre-pass stops at `--` / at the CMD (base#2568) ──────────────
#
# The --lang pre-pass in lib/wrapper.sh used to walk the WHOLE argv, so a
# `--lang` belonging to the container CMD re-localised the wrapper and an
# unsupported value printed `[exec] WARNING:`. It must stop where the -C
# pre-scan stops (base#2534): at `--` and at the CMD start. --help exits
# from the main parser before it ever reaches the CMD, so the usage locale
# shows exactly what the pre-pass decided.

# why: AC2 -- `--lang xx` after `--` is the tool's, not exec.sh's.
@test "exec.sh -- tool --lang xx: no locale WARNING, --lang reaches the CMD (base#2568)" {
  echo "devel" > "${COMPOSE_PS_FILE}"

  LANG=en_US.UTF-8 run bash "${SANDBOX}/exec.sh" --dry-run -- tool --lang xx
  assert_success
  assert_output --partial "tool --lang xx"
  refute_output --partial "WARNING: unsupported --lang"
}

# why: AC2 -- the wrapper's _LANG must not move either.
@test "exec.sh --help -- tool --lang zh-TW: usage stays in the default locale (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/exec.sh" --help -- tool --lang zh-TW
  assert_success
  assert_output --partial "Show this help"
  refute_output --partial "顯示此說明"
}

# why: the main parser ends options at the first non-option token, so a
# --lang after `tool` is the CMD's even without `--`.
@test "exec.sh --help tool --lang zh-TW: --lang inside CMD does not localise usage (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/exec.sh" --help tool --lang zh-TW
  assert_success
  assert_output --partial "Show this help"
  refute_output --partial "顯示此說明"
}

# why: AC3 -- --help before --lang is why the pre-pass exists; it must
# still localise the early usage exit.
@test "exec.sh --help --lang zh-TW: wrapper --lang before CMD still localises usage (base#2568 regression)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/exec.sh" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"
}

# why: AC3 -- value-taking options (-t, -C) must be skipped as a pair;
# stopping at their value would drop the wrapper's own --lang.
@test "exec.sh -t devel -C <repo> --help --lang zh-TW: option values are not the CMD start (base#2568 regression)" {
  local ALT="${TEMP_DIR}/alt"
  _seed_alt_exec_repo "${ALT}"

  LANG=en_US.UTF-8 run bash "${SANDBOX}/exec.sh" -t devel -C "${ALT}" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"
}

# ════════════════════════════════════════════════════════════════════
# -v / --verbose / -vv / --very-verbose (BUILDKIT_PROGRESS=plain,)
# ════════════════════════════════════════════════════════════════════

@test "exec.sh -v / --verbose / -vv / --very-verbose are mentioned in usage help (#311)" {
  run bash "${SANDBOX}/exec.sh" --help
  assert_success
  assert_output --partial "-v, --verbose"
  assert_output --partial "-vv, --very-verbose"
  assert_output --partial "BUILDKIT_PROGRESS=plain"
}

@test "exec.sh -v --dry-run is accepted and exits 0 (#311)" {
  run bash "${SANDBOX}/exec.sh" -v --dry-run
  assert_success
}

@test "exec.sh --verbose long form is accepted (#311)" {
  run bash "${SANDBOX}/exec.sh" --verbose --dry-run
  assert_success
}

# bats test_tags=kcov-fragile
@test "exec.sh -vv --dry-run enables bash trace (set -x output on stderr) (#311)" {
  run --separate-stderr bash "${SANDBOX}/exec.sh" -vv --dry-run
  assert_success
  # kcov instruments bash (set -x/PS4), so the wrapper's `-vv` trace
  # prefix `+ ` does not reach stderr under coverage; the real -vv
  # behaviour is covered by the normal (non-kcov) job. Skip the fragile
  # observation under kcov.
  [ "${COVERAGE:-0}" = 1 ] && skip "set -x trace not observable under kcov instrumentation (#613)"
  [[ "${stderr}" == *"+ "* ]]
}

# ── TTY auto-detect + explicit -T / -i (Option 1+2) ──────────────
#
# `docker compose exec` defaults to -it; running a one-shot CMD inherits
# that TTY so container-side bash echoes terminal escape sequences
# (focus-in `^[[I`, bracketed-paste, etc.) into stdout. Fix shape:
#   - auto-detect: positional CMD `bash|sh|dash|zsh|ash|ksh -c ...`
#     implies no-TTY (the 90% case)
#   - explicit `-T / --no-tty` forces no-TTY (escape hatch for the
#     heuristic-misses case, e.g. `whoami`, `env BAR=1 bash -c '...'`)
#   - explicit `-i / --tty` forces TTY (override for the rare case
#     where a `bash -c` actually wants a TTY, e.g. `bash -c 'tput cols'`)
#   - last-wins between -T and -i (standard CLI convention)
#
# Verification is via --dry-run path: _compose prints all argv via
# `printf '%q'` so we can grep for the literal `-T` between `exec` and
# the target name.

@test "exec.sh --dry-run with no CMD: no -T (default interactive bash entry, #382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run
  assert_success
  assert_output --partial "exec devel"
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run with interactive binary (htop): no -T (auto-detect doesn't fire, #382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run htop
  assert_success
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run bash -c '...': auto-detect adds -T (#382 Option 2)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run bash -c 'echo hi'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run sh -c '...': auto-detect adds -T (#382 Option 2)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run sh -c 'echo hi'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run dash -c '...': auto-detect adds -T (#382 Option 2)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run dash -c 'echo hi'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run zsh -c '...': auto-detect adds -T (#382 Option 2)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run zsh -c 'echo hi'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run bash hello.sh: no -T (no -c → not a one-shot, #382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run bash hello.sh
  assert_success
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run -T whoami: explicit -T forces no-TTY (#382 Option 1)" {
  # Heuristic doesn't fire (whoami isn't bash/sh + -c); explicit -T
  # covers this leaked-output case.
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -T whoami
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run --no-tty long form forces no-TTY (#382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run --no-tty whoami
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run -T env BAR=1 bash -c '...': covers auto-detect's heuristic gap (#382)" {
  # `env` is the first positional so the bash + -c heuristic misses;
  # explicit -T is the escape hatch for this case.
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -T env BAR=1 bash -c 'echo $BAR'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run -i bash -c '...': explicit -i overrides heuristic (#382 Option 1)" {
  # User wants TTY for `bash -c 'tput cols'`-style commands; -i wins
  # over the auto-detect -T.
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -i bash -c 'tput cols'
  assert_success
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run --tty long form overrides heuristic (#382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run --tty bash -c 'tput cols'
  assert_success
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run -T -i: last-wins gives TTY (#382)" {
  # Standard CLI last-wins precedence. -T then -i → -i (TTY).
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -T -i bash -c 'echo hi'
  assert_success
  refute_output --partial "exec -T"
}

@test "exec.sh --dry-run -i -T: last-wins gives no-TTY (#382)" {
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -i -T bash -c 'echo hi'
  assert_success
  assert_output --partial "exec -T devel"
}

@test "exec.sh --dry-run -T after -t TARGET still attaches to the right service (#382)" {
  echo "headless" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -t headless -T whoami
  assert_success
  assert_output --partial "exec -T headless"
}

@test "exec.sh --dry-run -- separator: -T propagates, CMD flows through (#382 + #289)" {
  # The -- separator stops exec.sh option parsing. -T must be BEFORE --.
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/exec.sh" --dry-run -T -- my-tool --version
  assert_success
  assert_output --partial "exec -T devel"
  assert_output --partial "my-tool"
  assert_output --partial "--version"
}

@test "exec.sh --help mentions -T / --no-tty and -i / --tty flags (#382)" {
  run bash "${SANDBOX}/exec.sh" --help
  assert_success
  assert_output --partial "-T"
  assert_output --partial "--no-tty"
  assert_output --partial "-i"
  assert_output --partial "--tty"
}

# ════════════════════════════════════════════════════════════════════
# Exit-code forwarding + error-path integration
#
# exec.sh forwards the in-container command's exit code so that
# `./exec.sh false` / `./exec.sh my-test` propagate a container-command
# failure for scripting/CI (exec.sh: `_compose_project exec ...;
# _exec_rc=$?; ...; return "${_exec_rc}"`). The default docker stub in
# this file always exits 0 for non-probe calls, so a non-zero container
# exit was never exercised. _exec_rc_fixture swaps in a docker stub whose
# `compose exec` exits ${DOCKER_EXEC_RC}, so a test can drive the wrapper
# exit code. Mirrors run_sh_spec's _exit_code_fixture pattern.
_exec_rc_fixture() {
  # Service running so the not-running guard passes and exec proceeds.
  echo "devel" > "${COMPOSE_PS_FILE}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == "compose" ]]; then
  _is_ps=0
  for _a in "$@"; do
    [[ "${_a}" == "ps" ]] && _is_ps=1
  done
  if (( _is_ps )); then
    _svc="${!#}"
    if grep -qxF -- "${_svc}" "${COMPOSE_PS_FILE}" 2>/dev/null; then
      printf '%s\n' "cid-${_svc}"
    fi
    exit 0
  fi
fi
_has_exec=0
for _a in "$@"; do
  [[ "${_a}" == "exec" ]] && _has_exec=1
done
printf 'docker'
printf ' %q' "$@"
printf '\n'
(( _has_exec )) && exit "${DOCKER_EXEC_RC:-0}"
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
}

@test "exec.sh forwards a non-zero container command exit code (#690)" {
  _exec_rc_fixture
  export DOCKER_EXEC_RC=42
  # Real mode (not --dry-run) so _compose_project exec actually runs and
  # its rc is captured + forwarded by `return "${_exec_rc}"`.
  run -42 bash "${SANDBOX}/exec.sh" -- false
}

@test "exec.sh forwards exit code 0 on success (#690)" {
  _exec_rc_fixture
  export DOCKER_EXEC_RC=0
  run -0 bash "${SANDBOX}/exec.sh" -- true
}

@test "exec.sh forwards a distinct non-zero exit code unchanged (#690)" {
  # A second non-zero code guards against the wrapper hard-coding 1 (or
  # any fixed value) instead of forwarding the container command's rc.
  _exec_rc_fixture
  export DOCKER_EXEC_RC=7
  run -7 bash "${SANDBOX}/exec.sh" -- some-test
}

@test "exec.sh post-exec hook failure overrides the forwarded rc (#690)" {
  # exec.sh: `_run_post_hook exec "${ORIG_ARGV[@]}" || exit $?` (after capturing
  # _exec_rc). A failing post-hook must override the container rc so the
  # wrapper surfaces the hook failure. Container command succeeds (rc 0);
  # the post-hook exits 9 → wrapper must exit 9, not 0.
  _exec_rc_fixture
  export DOCKER_EXEC_RC=0
  mkdir -p "${SANDBOX}/script/hooks/post"
  cat > "${SANDBOX}/script/hooks/post/exec.sh" <<'HOOK'
#!/usr/bin/env bash
echo "POST_EXEC_HOOK_FIRED"
exit 9
HOOK
  chmod +x "${SANDBOX}/script/hooks/post/exec.sh"
  run -9 bash "${SANDBOX}/exec.sh" -- true
  assert_output --partial "POST_EXEC_HOOK_FIRED"
}

@test "exec.sh runs the post-exec hook when the container command fails (#956)" {
  # The documented use for a post-exec hook is final reporting, and the run
  # worth reporting on is the one that failed. Under `set -euo pipefail` an
  # unguarded `_compose_project exec` aborts main the moment the container
  # command exits non-zero, so the hook never fires on exactly that path.
  # run.sh / lib/deploy.sh already capture with `|| _rc=$?` for this reason.
  _exec_rc_fixture
  export DOCKER_EXEC_RC=42
  mkdir -p "${SANDBOX}/script/hooks/post"
  cat > "${SANDBOX}/script/hooks/post/exec.sh" <<'HOOK'
#!/usr/bin/env bash
echo "POST_EXEC_HOOK_FIRED"
HOOK
  chmod +x "${SANDBOX}/script/hooks/post/exec.sh"
  run -42 bash "${SANDBOX}/exec.sh" -- false
  assert_output --partial "POST_EXEC_HOOK_FIRED"
}

@test "exec.sh post-exec hook failure still overrides a non-zero container rc (#956)" {
  # Capturing the container rc must not demote the hook: a failing
  # post-hook is the wrapper's exit code whatever the container did.
  _exec_rc_fixture
  export DOCKER_EXEC_RC=42
  mkdir -p "${SANDBOX}/script/hooks/post"
  cat > "${SANDBOX}/script/hooks/post/exec.sh" <<'HOOK'
#!/usr/bin/env bash
echo "POST_EXEC_HOOK_FIRED"
exit 9
HOOK
  chmod +x "${SANDBOX}/script/hooks/post/exec.sh"
  run -9 bash "${SANDBOX}/exec.sh" -- false
  assert_output --partial "POST_EXEC_HOOK_FIRED"
}

@test "exec.sh aborts on a failing pre-exec hook and skips compose exec (#690)" {
  # exec.sh: `_run_pre_hook exec "${ORIG_ARGV[@]}" || exit $?` fires AFTER the
  # not-running guard, BEFORE `_compose_project exec`. A pre-hook that
  # exits 7 must abort the wrapper (status 7) and the docker `exec`
  # command must NEVER run. Real mode (pre-hook no-ops under --dry-run).
  _exec_rc_fixture
  mkdir -p "${SANDBOX}/script/hooks/pre"
  cat > "${SANDBOX}/script/hooks/pre/exec.sh" <<'HOOK'
#!/usr/bin/env bash
echo "PRE_EXEC_HOOK_FIRED"
exit 7
HOOK
  chmod +x "${SANDBOX}/script/hooks/pre/exec.sh"
  run -7 bash "${SANDBOX}/exec.sh" -- whoami
  assert_output --partial "PRE_EXEC_HOOK_FIRED"
  refute_output --partial "docker compose exec"
}

@test "exec.sh pre/post hooks receive the wrapper's original argv (base#2540)" {
  _exec_rc_fixture
  seed_argv_hooks "${SANDBOX}" exec
  run bash "${SANDBOX}/exec.sh" -C "${SANDBOX}" -T -t devel -- echo "hi there"
  assert_success
  assert_hook_argv pre -C "${SANDBOX}" -T -t devel -- echo "hi there"
  assert_hook_argv post -C "${SANDBOX}" -T -t devel -- echo "hi there"
}
