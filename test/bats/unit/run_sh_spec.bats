#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/wrapper/run.sh argument handling and control flow.
# See build_sh_spec.bats for the sandbox/mock strategy — this file mirrors it
# and focuses on run.sh-specific branches: --detach, TARGET
# routing (devel vs non-devel), already-running guard, and bootstrap/drift.
#
# why: Unit tests for `run.sh`. Mirrors the build_sh_spec.bats harness; the
# `docker compose ... ps` probe reads from a controllable stub file (one
# running service per line, either bare `<service>` or `<project>/<service>`
# for the tests that are about project scoping -- the qualified form is
# visible only to a probe carrying that same `-p`) so tests can simulate
# "container already running" scenarios.
#
# Covers: `--help` (en/zh/zh-CN/ja), `--setup`/`-s`, bootstrap on missing
# `.env` / `setup.conf` / `compose.yaml`, drift-check path, bootstrap
# staying non-interactive (setup.sh, not TUI), defensive guard when setup
# produces no `.env`, `--detach`, devel vs non-devel TARGET routing,
# already-running guard, `--lang` argument validation,
# fallback `_detect_lang` branches, **runtime log-line i18n** (bootstrap +
# already-running error translate in all four languages via the local
# `_msg()` table), **#216/#429 auto-build gate** (image present → silent +
# no build, image absent → auto-delegates to `./build.sh TARGET`, non-devel
# target forwarded, build failure aborts run, per-target image inspect,
# `--build` invokes `./build.sh test` before compose up, `--build` after
# check-drift), and **`-C` / `--chdir` flag** (docker_harness#53: redirect
# FILE_PATH, short + long form, value-required and directory guards, usage
# help mention), and **`-v` / `--verbose` / `-vv` / `--very-verbose` flag**
# (#311: same export + trace pattern as build.sh, parity across wrappers),
# and **#386 foreground exit auto compose-down** (default-on for devel +
# one-shot non-devel targets, `--no-rm` opts out, `-d` suppresses the trap;
# the trap fires `down --remove-orphans` to mirror stop.sh and close the
# worktree-removed-before-stop network leak), and **#448 `--` CMD
# separator** (`--` stops flag parsing so CMD flags like `--target` don't
# collide; positional CMD also stops parsing; usage documents `--`), and
# **#580 interactive exit-code normalization** (`_normalize_interactive_rc`
# maps clean-exit codes 0 and 130 to 0 on the no-CMD foreground paths --
# devel attached shell and one-shot stage `compose up` -- so a
# Ctrl-C-cleared line carried out on exit isn't a recipe failure, while a
# genuine non-clean code like 127 still propagates and command mode `just
# run <cmd>` keeps the real exit code), and **#679 non-`devel` CMD-override
# dispatch** (a non-`devel` one-shot target WITH a CMD dispatches `compose
# run --rm <SERVICE> <CMD…>` so the ENTRYPOINT runs and the override
# replaces the default CMD — NOT the pre-#679 `up -d` + `exec` pair that
# bypassed the ENTRYPOINT and double-launched the default CMD; the #679
# repro shape `-t runtime ros2 launch …` is asserted; `devel` + CMD still
# uses `up -d` + `exec`; the no-CMD paths are unchanged; #580 exit-code
# propagation rides the `run` path for non-`devel` command mode), and **#690
# pre-run hook abort + foreground post-run hook exit override** (a failing
# `script/hooks/pre/run.sh` aborts the wrapper with the hook's rc before the
# build delegate / `compose up`; in the foreground path a failing
# `script/hooks/post/run.sh` makes `_app_cleanup` override the wrapper exit
# with the hook's rc while `compose down --remove-orphans` still runs).

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR

  SANDBOX="${TEMP_DIR}/repo"
  mkdir -p "${SANDBOX}/.base/dist/script/docker/lib" \
           "${SANDBOX}/.base/dist/script/docker/wrapper" \
           "${SANDBOX}/config/docker"

  cp /source/dist/script/docker/lib/_lib.sh  "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh  "${SANDBOX}/.base/dist/script/docker/lib/i18n.sh"
  # _lib.sh is an umbrella that sources lib/*.sh sub-libs.
  cp /source/dist/script/docker/lib/* "${SANDBOX}/.base/dist/script/docker/lib/"
  # Symlink (not copy) so kcov attributes coverage to /source/dist/script/docker/wrapper/run.sh.
  ln -s /source/dist/script/docker/wrapper/run.sh "${SANDBOX}/run.sh"

  MOCK_SETUP_LOG="${TEMP_DIR}/setup.log"
  export MOCK_SETUP_LOG

  cat > "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" <<'EOS'
#!/usr/bin/env bash
# Mock setup.sh (subprocess-only after Phase B-1):
#   - `check-drift` subcommand → exit 0 (no drift baseline)
#   - apply (default / explicit / legacy flag-only) → write .env + compose
set -euo pipefail
_subcmd="apply"
case "${1:-}" in
  check-drift) _subcmd="check-drift"; shift ;;
  apply)       shift ;;
esac
_base=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-path) _base="$2"; shift 2 ;;
    --lang)      shift 2 ;;
    *)           shift ;;
  esac
done
case "${_subcmd}" in
  check-drift) exit 0 ;;
  apply)
    printf 'setup.sh invoked --base-path %s\n' "${_base}" >> "${MOCK_SETUP_LOG}"
    {
      echo "USER_NAME=tester"
      echo "IMAGE_NAME=mockimg"
      echo "DOCKER_HUB_USER=mockuser"
    } > "${_base}/.env.generated"
    echo "# mock compose" > "${_base}/compose.yaml"
    ;;
esac
EOS
  chmod +x "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"

  # docker stub: `docker compose ... ps <service>` reads from
  # COMPOSE_PS_FILE so individual tests can simulate a running service;
  # everything else is a no-op.
  #
  # A line is either `<service>` -- running, project not modelled, for the
  # tests that are not about scoping -- or `<project>/<service>`, which
  # only a probe carrying that same `-p` sees. The qualified form is what
  # makes the project-scoping tests bite: the stub answers the question
  # compose was actually asked, so a probe that dropped `-p` gets a
  # different answer rather than the same one.
  COMPOSE_PS_FILE="${TEMP_DIR}/compose_ps.out"
  export COMPOSE_PS_FILE
  : > "${COMPOSE_PS_FILE}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == "compose" ]]; then
  _is_ps=0
  _project=""
  _prev=""
  for _a in "$@"; do
    [[ "${_a}" == "ps" ]] && _is_ps=1
    [[ "${_prev}" == "-p" ]] && _project="${_a}"
    _prev="${_a}"
  done
  if (( _is_ps )); then
    _svc="${!#}"
    if grep -qxF -- "${_svc}" "${COMPOSE_PS_FILE}" 2>/dev/null \
       || grep -qxF -- "${_project}/${_svc}" "${COMPOSE_PS_FILE}" 2>/dev/null; then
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
# image inspect: drives the soft guard. Env var
# DOCKER_IMAGE_PRESENT=true makes the inspect succeed (image present
# locally), anything else makes it fail (image missing → guard fires).
if [[ "$1" == "image" && "$2" == "inspect" ]]; then
  if [[ "${DOCKER_IMAGE_PRESENT:-false}" == "true" ]]; then
    echo "sha256:0000000000000000000000000000000000000000000000000000000000000000"
    exit 0
  fi
  printf 'Error: No such image\n' >&2
  exit 1
fi
printf 'docker'
printf ' %q' "$@"
printf '\n'
EOS
  chmod +x "${BIN_DIR}/docker"

  # build.sh stub: drives the --build opt-in path. Logs every
  # invocation to BUILD_SH_LOG so tests can assert the call (or its
  # absence). Exits 0 to mimic a successful build.
  BUILD_SH_LOG="${TEMP_DIR}/build.log"
  export BUILD_SH_LOG
  : > "${BUILD_SH_LOG}"
  cat > "${SANDBOX}/build.sh" <<'EOS'
#!/usr/bin/env bash
printf 'build.sh invoked: %s\n' "$*" >> "${BUILD_SH_LOG}"
exit 0
EOS
  chmod +x "${SANDBOX}/build.sh"

  cat > "${BIN_DIR}/xhost" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
  chmod +x "${BIN_DIR}/xhost"

  export PATH="${BIN_DIR}:${PATH}"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

@test "run.sh --help exits 0 and shows usage" {
  run bash "${SANDBOX}/run.sh" --help
  assert_success
  assert_output --partial "run.sh"
}

@test "run.sh --setup forces setup.sh to run" {
  run bash "${SANDBOX}/run.sh" --setup --dry-run
  assert_success
  assert [ -f "${MOCK_SETUP_LOG}" ]
}

@test "run.sh -s short flag triggers setup.sh" {
  run bash "${SANDBOX}/run.sh" -s --dry-run
  assert_success
  assert [ -f "${MOCK_SETUP_LOG}" ]
}

@test "run.sh -t runtime-test fails without building or starting and points to just docker build runtime-test (#2933)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  echo "# mock compose" > "${SANDBOX}/compose.yaml"
  cat > "${SANDBOX}/Dockerfile" <<'EOF'
FROM ubuntu:24.04 AS sys
FROM sys AS devel
FROM ubuntu:24.04 AS runtime
FROM runtime AS runtime-test
RUN bash -c "true"
EOF
  export DOCKER_LOG="${TEMP_DIR}/rt_docker.log"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
if [[ "$1" == "image" && "$2" == "inspect" ]]; then
  if [[ "${DOCKER_IMAGE_PRESENT:-false}" == "true" ]]; then
    echo "sha256:0000000000000000000000000000000000000000000000000000000000000000"
    exit 0
  fi
  exit 1
fi
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"

  local _case _present _flags
  for _case in \
    "false|-t runtime-test" \
    "true|--target runtime-test" \
    "false|-t runtime-test -d" \
    "false|-t runtime-test --build" \
    "true|-t runtime-test bash" \
    "false|--dry-run -t runtime-test"; do
    _present="${_case%%|*}"
    _flags="${_case#*|}"
    : > "${DOCKER_LOG}"
    : > "${BUILD_SH_LOG}"
    # shellcheck disable=SC2086
    DOCKER_IMAGE_PRESENT="${_present}" run bash "${SANDBOX}/run.sh" ${_flags}
    assert_failure
    assert_output --partial "runtime-test"
    assert_output --partial "just docker build runtime-test"
    refute_output --partial "unregistered log body"
    assert_equal "$(cat "${BUILD_SH_LOG}")" ""
    run grep -E ' (pull|build|up|run|exec|down)( |$)' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh leaves self-managed repo behaviour unchanged for -t runtime-test (#2933)" {
  local _self="${TEMP_DIR}/self_run_rt"
  mkdir -p "${_self}/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/* "${_self}/dist/script/docker/lib/"
  ln -s /source/dist/script/docker/wrapper/run.sh "${_self}/run.sh"
  echo "# hand-authored compose" > "${_self}/compose.yaml"

  run bash "${_self}/run.sh" --dry-run -t runtime-test
  assert_success
  assert_output --partial "up runtime-test"
  refute_output --partial "just docker build runtime-test"
}

@test "run.sh -t runtime-test is refused even when the Dockerfile does not declare it or is missing (#2933)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  echo "# mock compose" > "${SANDBOX}/compose.yaml"
  export DOCKER_LOG="${TEMP_DIR}/rt_undeclared_docker.log"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
[[ "$1" == "image" && "$2" == "inspect" ]] && exit 1
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"

  local _dockerfile
  for _dockerfile in undeclared missing; do
    rm -f "${SANDBOX}/Dockerfile"
    if [[ "${_dockerfile}" == undeclared ]]; then
      printf '%s\n' 'FROM ubuntu:24.04 AS sys' 'FROM sys AS devel' \
        '# FROM runtime AS runtime-test' > "${SANDBOX}/Dockerfile"
    fi
    : > "${DOCKER_LOG}"
    : > "${BUILD_SH_LOG}"
    run bash "${SANDBOX}/run.sh" -t runtime-test
    assert_failure
    assert_output --partial "just docker build runtime-test"
    refute_output --partial "unregistered log body"
    assert_equal "$(cat "${BUILD_SH_LOG}")" ""
    run grep -E ' (pull|build|up|run|exec|down)( |$)' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh bootstraps setup.sh when .env is missing" {
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "First run"
  assert [ -f "${SANDBOX}/.env.generated" ]
}

@test "run.sh auto-regens .env / compose.yaml when drift detected" {
  # Regression (v0.9.5): mirror of the build.sh drift auto-regen test.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  : > "${SANDBOX}/compose.yaml"
  cat > "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
_subcmd="apply"
case "${1:-}" in
  check-drift) _subcmd="check-drift"; shift ;;
  apply)       shift ;;
esac
_base=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --base-path) _base="$2"; shift 2 ;;
    --lang)      shift 2 ;;
    *)           shift ;;
  esac
done
case "${_subcmd}" in
  check-drift)
    printf '[setup] drift detected: stub\n' >&2
    exit 1
    ;;
  apply)
    printf 'setup.sh invoked --base-path %s\n' "${_base}" >> "${MOCK_SETUP_LOG}"
    {
      echo "USER_NAME=tester"
      echo "IMAGE_NAME=mockimg"
      echo "DOCKER_HUB_USER=mockuser"
    } > "${_base}/.env.generated"
    echo "# mock compose" > "${_base}/compose.yaml"
    ;;
esac
EOS
  chmod +x "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "regenerating"
  assert [ -f "${MOCK_SETUP_LOG}" ]
}

@test "run.sh skips setup.sh when .env AND setup.conf AND compose.yaml exist (drift-check path)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  : > "${SANDBOX}/compose.yaml"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  refute_output --partial "First run"
  assert [ ! -f "${MOCK_SETUP_LOG}" ]
}

@test "run.sh bootstraps setup.sh when setup.conf is missing (even if .env exists)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  rm -f "${SANDBOX}/setup.toml"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "First run"
  assert [ -f "${MOCK_SETUP_LOG}" ]
}

@test "run.sh bootstraps setup.sh when compose.yaml is missing (fresh clone)" {
  # Regression (v0.9.2): compose.yaml is gitignored since v0.9.0, so
  # a fresh clone lands here with .env / setup.conf present but no
  # compose.yaml. That case must also bootstrap.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  rm -f "${SANDBOX}/compose.yaml"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "First run"
  assert [ -f "${MOCK_SETUP_LOG}" ]
  assert [ -f "${SANDBOX}/compose.yaml" ]
}

@test "run.sh bootstrap calls setup.sh directly, not setup_tui.sh" {
  # Regression (v0.9.2): bootstrap used to launch setup_tui.sh on a
  # TTY; user cancelling left the repo with no .env. Bootstrap must
  # always be non-interactive.
  cat > "${SANDBOX}/setup_tui.sh" <<'EOS'
#!/usr/bin/env bash
echo "TUI_INVOKED" >> "${MOCK_SETUP_LOG}.tui"
exit 0
EOS
  chmod +x "${SANDBOX}/setup_tui.sh"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert [ -f "${MOCK_SETUP_LOG}" ]
  assert [ ! -f "${MOCK_SETUP_LOG}.tui" ]
}

@test "run.sh fails with clear error if setup.sh produced no .env" {
  cat > "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
  chmod +x "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_failure
  assert_output --partial ".env"
  assert_output --partial "--setup"
}

@test "run.sh --detach routes to 'compose up -d'" {
  run bash "${SANDBOX}/run.sh" --detach --dry-run
  assert_success
  assert_output --partial "up"
  assert_output --partial "-d"
}

@test "run.sh -d runs the repo-local post/run hook (#537)" {
  # detached mode installs no foreground EXIT trap, so the post-run
  # hook must be invoked directly after `compose up -d`. Regression
  # guard: the hook fired only in foreground before this fix. NOTE: not
  # --dry-run -- __hook_run no-ops under DRY_RUN, so the hook must run for
  # real (docker is the BIN_DIR stub; DOCKER_IMAGE_PRESENT skips the guard).
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
  mkdir -p "${SANDBOX}/script/hooks/post"
  cat > "${SANDBOX}/script/hooks/post/run.sh" <<'HOOK'
#!/usr/bin/env bash
echo "POST_RUN_HOOK_FIRED"
HOOK
  chmod +x "${SANDBOX}/script/hooks/post/run.sh"
  run bash "${SANDBOX}/run.sh" -t test -d
  assert_success
  assert_output --partial "POST_RUN_HOOK_FIRED"
}

@test "run.sh pre/post hooks receive the wrapper's original argv (base#2540)" {
  _hook_fixture
  seed_argv_hooks "${SANDBOX}" run
  run bash "${SANDBOX}/run.sh" -t test -d
  assert_success
  assert_hook_argv pre -t test -d
  assert_hook_argv post -t test -d
}

@test "run.sh --dry-run still skips both hooks (base#2540)" {
  _hook_fixture
  seed_argv_hooks "${SANDBOX}" run
  run bash "${SANDBOX}/run.sh" --dry-run -t test -d
  assert_success
  assert [ ! -e "${HOOK_ARGV_DIR}/pre" ]
  assert [ ! -e "${HOOK_ARGV_DIR}/post" ]
}

# why: The detach branch is the one place the wrapper hands compose a target
# and nothing read it back. The foreground paths are pinned at argv level
# ("up test"), and the two existing detached cases assert a post-run hook
# fired and what reached the build.sh stub -- all three stay green when the
# compose target is replaced by a literal `devel`. The consequence under PRD
# invariant 8 is not a loud one: `just docker run -d -t runtime` would start
# devel, swapping baked config for a source bind mount on a running machine
# with nothing saying so
@test "run.sh -d hands compose the requested target, not devel (#1115)" {
  run bash "${SANDBOX}/run.sh" --dry-run -t runtime -d
  assert_success
  # The positive form of the refutation two cases below already use
  # (refute_output --partial "up -d runtime"): a refutation on its own is
  # satisfied by a wrapper that dispatches nothing at all.
  assert_compose_verb_target "up -d" runtime
  refute_output --partial "up -d devel"
}

@test "run.sh devel target routes to 'compose up -d' + 'compose exec'" {
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "exec"
}

@test "run.sh non-devel target without CMD uses 'compose up' foreground (#458)" {
  # non-devel stages used to use 'compose run --rm', which never ran the
  # Dockerfile CMD. Now unified to 'compose up' so the CMD drives.
  run bash "${SANDBOX}/run.sh" --dry-run -t test
  assert_success
  refute_output --partial "run --rm test"
  refute_output --partial "run --rm 'test'"
  # foreground compose up for the target (no -d, no run --rm)
  assert_output --partial "compose"
  assert_output --partial "up test"
}

@test "run.sh non-devel target WITH CMD uses 'compose run --rm' (#679)" {
  # non-devel + CMD must run the ENTRYPOINT (env/ROS sourced) AND
  # replace the default CMD (no double-launch / device contention). The
  # 'up -d' + 'exec' path bypassed the ENTRYPOINT and left the
  # default CMD running as PID 1. `compose run --rm` runs the ENTRYPOINT
  # and replaces the CMD. `up -d` + `exec` stays for devel only.
  run bash "${SANDBOX}/run.sh" --dry-run -t test bash
  assert_success
  assert_output --partial "run --rm test bash"
  refute_output --partial "up -d test"
  refute_output --partial "exec test bash"
}

@test "run.sh positional args after options become CMD passthrough (devel)" {
  # New semantics: positionals = cmd, default target = devel.
  # Expect exec of `ls /tmp` inside the devel service.
  run bash "${SANDBOX}/run.sh" --dry-run ls /tmp
  assert_success
  assert_output --partial "exec"
  assert_output --partial "ls /tmp"
}

@test "run.sh -t runtime with CMD overrides Dockerfile runtime CMD (#679 compose run --rm)" {
  # repro shape: the documented `just run -t runtime <cmd>` override
  # (e.g. `ros2 launch ...` to lower a camera profile on a USB 2.x link)
  # must go through `compose run --rm` so the ENTRYPOINT sources ROS and
  # the override REPLACES the default CMD. The `up -d` + `exec`
  # path bypassed the ENTRYPOINT (no ROS on PATH) and double-launched the
  # default CMD.
  run bash "${SANDBOX}/run.sh" --dry-run -t runtime ros2 launch realsense2_camera rs_launch.py
  assert_success
  assert_output --partial "run --rm runtime ros2 launch realsense2_camera rs_launch.py"
  refute_output --partial "up -d runtime"
  refute_output --partial "exec runtime"
}

# ──-- CMD separator ────────────────────────────────────────────────

@test "run.sh -- separates CMD from run.sh flags (#448)" {
  run bash "${SANDBOX}/run.sh" --dry-run -t cli -- sdkmanager --target JETSON
  assert_success
  assert_output --partial "sdkmanager"
  assert_output --partial "--target"
  assert_output --partial "JETSON"
  refute_output --partial "service name"
}

@test "run.sh positional CMD stops flag parsing — --target in CMD is not consumed (#448)" {
  run bash "${SANDBOX}/run.sh" --dry-run -t cli sdkmanager --target JETSON
  assert_success
  assert_output --partial "sdkmanager"
  assert_output --partial "--target"
  assert_output --partial "JETSON"
}

@test "run.sh --help mentions -- CMD separator (#448)" {
  run bash "${SANDBOX}/run.sh" --help
  assert_output --partial "--"
}

# ──foreground exit auto compose-down ────────────────────────────────
# trap _compose_cleanup EXIT is installed for any foreground invocation
# (devel + one-shot stages). It fires on normal exit, Ctrl-C, and signal.
# Under --dry-run the trap still fires but _compose only prints, never
# touches docker, which is what these tests assert against.

@test "run.sh default foreground (devel) installs auto-down trap" {
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  # The trap-fired teardown is distinguishable from the -d branch's
  # pre-up bare `down` by the --remove-orphans flag mirrored from stop.sh.
  assert_output --partial "down --remove-orphans"
}

@test "run.sh foreground non-devel target also installs auto-down trap" {
  # The trap only covered devel; one-shot stages (runtime / test)
  # leaked the project default network because `compose run --rm` removes
  # the container but leaves the network. The central install now covers
  # both paths.
  run bash "${SANDBOX}/run.sh" --dry-run -t test
  assert_success
  assert_output --partial "down --remove-orphans"
}

@test "run.sh --no-rm disables auto-down trap" {
  run bash "${SANDBOX}/run.sh" --dry-run --no-rm
  assert_success
  # exec/up still appear; only the trap-fired down is suppressed.
  refute_output --partial "down --remove-orphans"
}

@test "run.sh -d does not install auto-down trap" {
  # Detached mode leaves lifecycle to the user. The pre-up explicit
  # `down` (bare, no --remove-orphans) still runs to clear any stale
  # instance, but the trap path must not fire.
  run bash "${SANDBOX}/run.sh" --dry-run -d
  assert_success
  refute_output --partial "down --remove-orphans"
}

@test "run.sh -d combined with CMD is rejected with exit 2" {
  run bash "${SANDBOX}/run.sh" --dry-run -d ls /tmp
  assert_failure
  [ "$status" -eq 2 ]
  assert_output --partial "does not accept a CMD"
  assert_output --partial "just docker exec"
}

@test "run.sh refuses to start when the service is already running (devel + no -d)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  # The devel service is up inside THIS project. The guard asks compose,
  # which is what scopes the question to the project rather than to the
  # daemon's flat container-name namespace.
  echo "devel" > "${COMPOSE_PS_FILE}"

  # Real mode (no --dry-run) triggers the guard; DRY_RUN=true bypasses it.
  run bash "${SANDBOX}/run.sh"
  assert_failure
  assert_output --partial "already running"
}

@test "run.sh names the service and the project when it refuses (#920)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/run.sh"
  assert_failure
  assert_output --partial "devel"
  assert_output --partial "mockuser-mockimg"
  # `tester-mockimg` is a name nothing owns now that compose derives it.
  refute_output --partial "tester-mockimg"
}

@test "run.sh: a service running in ANOTHER project does not block this one (#920)" {
  # The whole point of dropping container_name: two stacks of the same repo
  # coexist under distinct project names. The guard must therefore ask
  # about THIS project only -- which asking compose does by construction,
  # since the probe carries -p.
  #
  # Real mode, deliberately: --dry-run skips the guard outright, so a
  # dry-run version of this test would assert nothing about it.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
    echo "PROJECT_NAME=mockimg-wt2"
  } > "${SANDBOX}/.env.generated"
  # Both present so the bootstrap does not regenerate .env.generated over
  # the resolved project name this test is about.
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  # devel IS up -- in the neighbouring project. Only a probe carrying
  # `-p mockuser-mockimg` sees it, and this run carries -p mockimg-wt2.
  echo "mockuser-mockimg/devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/run.sh"
  assert_success
  refute_output --partial "already running"
  assert_output --partial "-p mockimg-wt2"
}

@test "run.sh: the SAME project's running service still blocks (#920)" {
  # The other half of the pair above: same stub, same shape of seed, and
  # the ONLY difference is which project owns the running devel. Without
  # this, "another project does not block" would also pass against a probe
  # that can never find anything at all.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
    echo "PROJECT_NAME=mockimg-wt2"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  echo "mockimg-wt2/devel" > "${COMPOSE_PS_FILE}"

  run bash "${SANDBOX}/run.sh"
  assert_failure
  assert_output --partial "already running"
  assert_output --partial "mockimg-wt2"
}

@test "run.sh: a probe still writing cannot make the guard miss a running service (#905)" {
  # The already-running guard used to ask `docker ps ... | <reader>`. A
  # reader that stops reading (`grep -q` leaves on its first match) strands
  # a probe that is still writing: SIGPIPE, exit 141, and run.sh's
  # file-scope `pipefail` makes 141 the PIPELINE's status -- which the
  # `if` reads as "not running". The answer is inverted, not lost, and
  # run.sh then does not refuse at all: it starts a second container on
  # top of the live one instead of printing the guard's error.
  #
  # The stub pins that interleaving. The matching id is written first,
  # so a real early-closing reader really does match and really does
  # leave; the late write then finds nobody. Draining the whole stream
  # never leaves it, so the late write lands and the guard fires.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "devel" > "${COMPOSE_PS_FILE}"
  COMPOSE_PS_LATE_FILE="${TEMP_DIR}/compose_ps.late"
  export COMPOSE_PS_LATE_FILE
  echo "cid-someone-else" > "${COMPOSE_PS_LATE_FILE}"

  run bash "${SANDBOX}/run.sh"
  assert_failure
  assert_output --partial "already running"
}

# why: Both Chinese usage heredocs open with the same two characters
# meaning "Usage", so asserting that shared token could not tell
# Traditional from Simplified: pointing the zh-CN arm at the Traditional
# block left every locale test green. The token asserted here is the
# help-flag description line in its Traditional spelling, which the
# Simplified block cannot contain, and the refute names the Simplified
# spelling that must not appear -- so the pair is red in both directions.
@test "run.sh --lang zh-TW prints Traditional Chinese usage text" {
  run bash "${SANDBOX}/run.sh" --lang zh-TW --help
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
}

@test "run.sh --lang requires a value" {
  run bash "${SANDBOX}/run.sh" --lang
  assert_failure
}


# why: The Simplified half of the same decision. The shared "Usage" token
# this used to assert is byte-identical in both Chinese heredocs, so a
# zh-CN arm rendering the Traditional block read green. The token asserted
# here is the help-flag description line in its Simplified spelling, which
# the Traditional block cannot contain.
@test "run.sh --lang zh-CN prints Simplified Chinese usage text" {
  run bash "${SANDBOX}/run.sh" --lang zh-CN --help
  assert_success
  assert_output --partial "显示此说明"
  refute_output --partial "顯示此說明"
}

@test "run.sh --lang ja prints Japanese usage text" {
  run bash "${SANDBOX}/run.sh" --lang ja --help
  assert_success
  assert_output --partial "使用法"
}

@test "run.sh --help documents QUIET in every locale (#895)" {
  # Same knob, same summary, same silence: QUIET mutes the pre-run
  # configuration summary and was documented only in a code comment.
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/run.sh" --lang "${_lang}" --help
    assert_success
    assert_output --partial "QUIET=1"
  done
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
@test "run.sh in /lint/ layout maps zh_TW.UTF-8 to zh-TW" {
  local _tmp
  _tmp="$(mktemp -d)"
  ln -s /source/dist/script/docker/wrapper/run.sh "${_tmp}/run.sh"
  mkdir -p "${_tmp}/lib"
  cp /source/dist/script/docker/lib/* "${_tmp}/lib/"
  LANG=zh_TW.UTF-8 run bash "${_tmp}/run.sh" -h
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
  rm -rf "${_tmp}"
}

# ── i18n log lines (bootstrap / drift / err_no_env / already-running) ──────
# Exercises _msg across all four languages on the log lines run.sh emits
# itself. Usage-text coverage is above.

@test "run.sh --lang zh-TW prints Chinese bootstrap log" {
  run bash "${SANDBOX}/run.sh" --lang zh-TW --dry-run
  assert_success
  assert_output --partial "首次執行"
}

@test "run.sh --lang zh-CN prints Simplified Chinese bootstrap log" {
  run bash "${SANDBOX}/run.sh" --lang zh-CN --dry-run
  assert_success
  assert_output --partial "首次运行"
}

@test "run.sh --lang ja prints Japanese bootstrap log" {
  run bash "${SANDBOX}/run.sh" --lang ja --dry-run
  assert_success
  assert_output --partial "初回実行"
}

@test "run.sh default bootstrap log is English" {
  run bash "${SANDBOX}/run.sh" --dry-run
  assert_success
  assert_output --partial "First run"
}

@test "run.sh --lang zh-TW prints Chinese already-running error" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/run.sh" --lang zh-TW
  assert_failure
  assert_output --partial "已在執行中"
}

@test "run.sh --lang ja prints Japanese already-running error" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "devel" > "${COMPOSE_PS_FILE}"
  run bash "${SANDBOX}/run.sh" --lang ja
  assert_failure
  assert_output --partial "すでに実行中"
}

# ════════════════════════════════════════════════════════════════════
# — auto-build gate (first-run auto-delegate to build.sh)
# ════════════════════════════════════════════════════════════════════

@test "run.sh: image present → no build.sh invoked, no INFO printed" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
  run bash -c "exec 2>&1; bash '${SANDBOX}/run.sh' --detach"
  assert_success
  refute_output --partial "not found locally"
  run cat "${BUILD_SH_LOG}"
  assert_output ""
}

@test "run.sh: image absent → auto-delegates to build.sh (#429)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=false
  run bash -c "exec 2>&1; bash '${SANDBOX}/run.sh' --detach"
  assert_success
  assert_output --partial "not found locally"
  assert_output --partial "Delegating to just docker build"
  run grep -F "build.sh invoked" "${BUILD_SH_LOG}"
  assert_output --partial "devel"
}

@test "run.sh: image absent + non-devel target → build.sh receives target (#429)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=false
  run bash "${SANDBOX}/run.sh" --detach -t runtime
  assert_success
  run grep -F "build.sh invoked" "${BUILD_SH_LOG}"
  assert_output --partial "runtime"
}

@test "run.sh: image absent + build.sh fails → run.sh aborts (#429)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=false
  cat > "${SANDBOX}/build.sh" <<'EOS'
#!/usr/bin/env bash
printf 'build.sh invoked: %s\n' "$*" >> "${BUILD_SH_LOG}"
exit 1
EOS
  chmod +x "${SANDBOX}/build.sh"
  run bash "${SANDBOX}/run.sh" --detach
  assert_failure
}

@test "run.sh: image-inspect uses per-target tag (-t headless inspects :headless)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
{
  printf 'docker'
  printf ' %q' "$@"
  printf '\n'
} >> "${TEMP_DIR}/docker.log"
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
if [[ "$1" == "image" && "$2" == "inspect" ]]; then
  exit 1
fi
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
  run bash "${SANDBOX}/run.sh" --detach -t headless
  run grep -F "image inspect" "${TEMP_DIR}/docker.log"
  assert_output --partial ":headless"
}

@test "run.sh --build: invokes ./build.sh test before compose up" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
  run bash "${SANDBOX}/run.sh" --build --detach
  assert_success
  run grep -F "build.sh invoked" "${BUILD_SH_LOG}"
  assert_output --partial "test"
}

@test "run.sh --build: always builds even if image cached (explicit opt-in)" {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
  run bash "${SANDBOX}/run.sh" --build --detach
  assert_success
  run wc -l < "${BUILD_SH_LOG}"
  [[ "${output}" -eq 1 ]] || { echo "expected 1 build.sh call, got ${output}"; return 1; }
}

@test "run.sh --build: runs after check-drift (build sees regenerated state)" {
  # Order matters: check-drift must regenerate .env / compose.yaml
  # BEFORE build.sh invocation, otherwise build runs against stale
  # compose. Mock setup.sh logs check-drift and apply calls; build.sh
  # logs its own. Assert chronological order.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"

  # Replace mock setup.sh with one that logs to a shared timeline.
  EVENT_LOG="${TEMP_DIR}/timeline.log"
  export EVENT_LOG
  cat > "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" <<'EOS'
#!/usr/bin/env bash
case "${1:-}" in
  check-drift) printf '%s\n' "setup-check-drift" >> "${EVENT_LOG}"; exit 0 ;;
  apply)       printf '%s\n' "setup-apply"       >> "${EVENT_LOG}"; exit 0 ;;
esac
EOS
  chmod +x "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh"

  cat > "${SANDBOX}/build.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "build-sh" >> "${EVENT_LOG}"
exit 0
EOS
  chmod +x "${SANDBOX}/build.sh"

  export DOCKER_IMAGE_PRESENT=true
  run bash "${SANDBOX}/run.sh" --build --detach
  assert_success

  # Read timeline; setup-check-drift must precede build-sh.
  run head -1 "${EVENT_LOG}"
  assert_output "setup-check-drift"
  run grep -n 'build-sh' "${EVENT_LOG}"
  # build-sh appears AFTER setup-check-drift (line ≥ 2)
  [[ "${output%%:*}" -ge 2 ]] || { echo "expected build-sh after check-drift, got: ${output}"; return 1; }
}

# ════════════════════════════════════════════════════════════════════
# -C / --chdir flag (issue docker_harness#53) — see build_sh_spec for the
# rationale; run.sh mirrors the build.sh pre-pass.
# ════════════════════════════════════════════════════════════════════

@test "run.sh -C <dir> redirects FILE_PATH to <dir>" {
  local ALT="${TEMP_DIR}/alt"
  mkdir -p "${ALT}/.base/dist/script/docker/lib" "${ALT}/.base/dist/script/docker/wrapper"
  cp /source/dist/script/docker/lib/_lib.sh "${ALT}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${ALT}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${ALT}/.base/dist/script/docker/lib/"
  cp "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" "${ALT}/.base/dist/script/docker/wrapper/setup.sh"
  chmod +x "${ALT}/.base/dist/script/docker/wrapper/setup.sh"

  run bash "${SANDBOX}/run.sh" -C "${ALT}" --dry-run --detach
  assert_success
  assert [ -f "${MOCK_SETUP_LOG}" ]
  run cat "${MOCK_SETUP_LOG}"
  assert_output --partial "setup.sh invoked --base-path ${ALT}"
}

@test "run.sh --chdir <dir> long form is equivalent to -C" {
  local ALT="${TEMP_DIR}/alt2"
  mkdir -p "${ALT}/.base/dist/script/docker/lib" "${ALT}/.base/dist/script/docker/wrapper"
  cp /source/dist/script/docker/lib/_lib.sh "${ALT}/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${ALT}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${ALT}/.base/dist/script/docker/lib/"
  cp "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" "${ALT}/.base/dist/script/docker/wrapper/setup.sh"
  chmod +x "${ALT}/.base/dist/script/docker/wrapper/setup.sh"

  run bash "${SANDBOX}/run.sh" --chdir "${ALT}" --dry-run --detach
  assert_success
  run cat "${MOCK_SETUP_LOG}"
  assert_output --partial "setup.sh invoked --base-path ${ALT}"
}

@test "run.sh -C without a value exits 2" {
  run bash "${SANDBOX}/run.sh" -C
  assert_failure 2
  assert_output --partial "requires a value"
}

@test "run.sh -C with a non-existent directory exits 2" {
  run bash "${SANDBOX}/run.sh" -C /definitely/does/not/exist
  assert_failure 2
  assert_output --partial "not a directory"
}

@test "run.sh -C is mentioned in usage help" {
  run bash "${SANDBOX}/run.sh" --help
  assert_success
  assert_output --partial "-C"
  assert_output --partial "--chdir"
}

# ── -C pre-scan stops at `--` / at the CMD (base#2534) ─────────────────

# why: the bootstrap pre-scan used to walk the whole argv, so a trailing
# `-C` in the container CMD (`ls -C`) aborted with "-C/--chdir requires a
# value". It must stop at the first non-option token like the main parser.
@test "run.sh ls -C: -C inside CMD is passed through, not parsed as --chdir (base#2534)" {
  run bash "${SANDBOX}/run.sh" --dry-run ls -C
  assert_success
  assert_output --partial "ls -C"
  refute_output --partial "requires a value"
}

# why: usage tells users to put `--` before a CMD carrying a literal -C;
# the pre-scan must honour `--` or that documented workaround fails.
@test "run.sh -- ls -C: -C after -- is passed through, not parsed as --chdir (base#2534)" {
  run bash "${SANDBOX}/run.sh" --dry-run -- ls -C
  assert_success
  assert_output --partial "ls -C"
  refute_output --partial "requires a value"
}

# why: run.sh's main parser sends any token it has no arm for -- dash or
# not -- to `*) CMD_ARGS+=; break`; the pre-scan must stop at that same
# token, or a dash-leading CMD such as `--version -C` dies on a -C the
# main parser would have passed to the container.
@test "run.sh --version -C: an unknown dash token starts the CMD, as in the main parser (base#2534)" {
  run bash "${SANDBOX}/run.sh" --dry-run --version -C
  assert_success
  assert_output --partial "--version -C"
  refute_output --partial "requires a value"
}

# ── --lang pre-pass stops at `--` / at the CMD (base#2568) ──────────────
#
# Same boundary as the -C pre-scan above: the --lang pre-pass must not
# take a `--lang` that belongs to the container CMD. --help exits from the
# main parser before the CMD, so the usage locale shows what the pre-pass
# decided.

# why: AC2 -- `mytool --lang foo` is the CMD's; no locale WARNING.
@test "run.sh mytool --lang foo: no locale WARNING, --lang reaches the CMD (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" --dry-run mytool --lang foo
  assert_success
  assert_output --partial "mytool --lang foo"
  refute_output --partial "WARNING: unsupported --lang"
}

@test "run.sh -- mytool --lang foo: no locale WARNING after -- (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" --dry-run -- mytool --lang foo
  assert_success
  assert_output --partial "mytool --lang foo"
  refute_output --partial "WARNING: unsupported --lang"
}

# why: AC2 -- the wrapper's _LANG must not move either.
@test "run.sh --help mytool --lang zh-TW: --lang inside CMD does not localise usage (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" --help mytool --lang zh-TW
  assert_success
  assert_output --partial "Show this help"
  refute_output --partial "顯示此說明"
}

# why: an unknown dash token starts the CMD in run.sh's main parser, so
# the pre-pass must stop there too (same rule as base#2534's --version -C).
@test "run.sh --version --lang foo: an unknown dash token starts the CMD (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" --dry-run --version --lang foo
  assert_success
  assert_output --partial "--version --lang foo"
  refute_output --partial "WARNING: unsupported --lang"
}

# why: AC3 -- --help before --lang still localises the early usage exit,
# and value options (-t, --gui, -C) are skipped as pairs.
@test "run.sh -t devel -C <dir> --help --lang zh-TW: wrapper --lang before CMD still localises usage (base#2568 regression)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"

  LANG=en_US.UTF-8 run bash "${SANDBOX}/run.sh" -t devel -C "${SANDBOX}" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"
}

# ════════════════════════════════════════════════════════════════════
# -v / --verbose / -vv / --very-verbose (BUILDKIT_PROGRESS=plain,)
# ════════════════════════════════════════════════════════════════════

@test "run.sh -v / --verbose / -vv / --very-verbose are mentioned in usage help (#311)" {
  run bash "${SANDBOX}/run.sh" --help
  assert_success
  assert_output --partial "-v, --verbose"
  assert_output --partial "-vv, --very-verbose"
  assert_output --partial "BUILDKIT_PROGRESS=plain"
}

@test "run.sh -v --dry-run is accepted and exits 0 (#311)" {
  run bash "${SANDBOX}/run.sh" -v --dry-run
  assert_success
}

@test "run.sh --verbose long form is accepted (#311)" {
  run bash "${SANDBOX}/run.sh" --verbose --dry-run
  assert_success
}

# bats test_tags=kcov-fragile
@test "run.sh -vv --dry-run enables bash trace (set -x output on stderr) (#311)" {
  run --separate-stderr bash "${SANDBOX}/run.sh" -vv --dry-run
  assert_success
  # kcov instruments bash (set -x/PS4), so the wrapper's `-vv` trace
  # prefix `+ ` does not reach stderr under coverage; the real -vv
  # behaviour is covered by the normal (non-kcov) job. Skip the fragile
  # observation under kcov.
  [ "${COVERAGE:-0}" = 1 ] && skip "set -x trace not observable under kcov instrumentation (#613)"
  [[ "${stderr}" == *"+ "* ]]
}

# ════════════════════════════════════════════════════════════════════
# — interactive / foreground-up exit-code normalization
# ════════════════════════════════════════════════════════════════════
# A no-CMD foreground session (devel attached shell, or a one-shot stage's
# foreground `compose up`) carries out the exit status of the LAST command the
# user ran -- e.g. a Ctrl-C-cleared line leaves $?=130 (128 + SIGINT), which
# then rides out on Ctrl-D / exit. That is not a run.sh failure, so the no-CMD
# foreground paths normalize the clean-exit codes (0 and 130) to 0. WITH a CMD
# (command mode, `just run <cmd>`) the real exit code still propagates so
# scripting can detect genuine failures.

# Installs a real-mode fixture: .env/setup.conf/compose present, image cached
# (skip the build delegate), and a docker stub whose `compose exec` exits
# DOCKER_EXEC_RC and foreground `compose up` (no -d) exits DOCKER_UP_RC, so a
# test can drive run.sh's final exit code. `up -d` (devel pre-step) stays 0.
_exit_code_fixture() {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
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
if [[ "$1" == "image" && "$2" == "inspect" ]]; then exit 0; fi
_has_up=0; _has_d=0; _has_exec=0; _has_run=0
for _a in "$@"; do
  [[ "${_a}" == "up" ]]   && _has_up=1
  [[ "${_a}" == "-d" ]]   && _has_d=1
  [[ "${_a}" == "exec" ]] && _has_exec=1
  [[ "${_a}" == "run" ]]  && _has_run=1
done
(( _has_exec )) && exit "${DOCKER_EXEC_RC:-0}"
(( _has_run )) && exit "${DOCKER_RUN_RC:-0}"
(( _has_up && ! _has_d )) && exit "${DOCKER_UP_RC:-0}"
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
}

@test "run.sh: interactive devel shell exiting 130 normalizes to 0 (#580)" {
  _exit_code_fixture
  export DOCKER_EXEC_RC=130
  run -0 bash "${SANDBOX}/run.sh"
}

@test "run.sh: interactive devel shell exiting 0 stays 0 (#580)" {
  _exit_code_fixture
  export DOCKER_EXEC_RC=0
  run -0 bash "${SANDBOX}/run.sh"
}

@test "run.sh: interactive devel shell exiting 127 still propagates (genuine breakage) (#580)" {
  _exit_code_fixture
  export DOCKER_EXEC_RC=127
  run -127 bash "${SANDBOX}/run.sh"
}

@test "run.sh: command mode (devel WITH CMD) exiting 130 propagates, not normalized (#580)" {
  _exit_code_fixture
  export DOCKER_EXEC_RC=130
  run -130 bash "${SANDBOX}/run.sh" ls /tmp
}

@test "run.sh: non-devel foreground up exiting 130 normalizes to 0 (#580)" {
  _exit_code_fixture
  export DOCKER_UP_RC=130
  run -0 bash "${SANDBOX}/run.sh" -t runtime
}

@test "run.sh: command mode (non-devel WITH CMD) exiting 130 propagates (#580)" {
  # non-devel + CMD now dispatches via `compose run --rm`, so the
  # real exit code rides out on the `run` stub (DOCKER_RUN_RC), not exec.
  _exit_code_fixture
  export DOCKER_RUN_RC=130
  run -130 bash "${SANDBOX}/run.sh" -t runtime bash
}

# ════════════════════════════════════════════════════════════════════
# Pre-run hook abort + foreground post-run hook exit override
# ════════════════════════════════════════════════════════════════════

# Installs a real-mode fixture with .env/setup.conf/compose present and
# the target image cached, so run.sh skips bootstrap + the build delegate
# and proceeds straight to the pre-run hook / compose lifecycle. Distinct
# from _exit_code_fixture: keeps the default BIN_DIR/docker stub (which
# echoes argv so we can grep for `up` / `down`).
_hook_fixture() {
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"
  echo "# mock" > "${SANDBOX}/compose.yaml"
  echo "# stub" > "${SANDBOX}/setup.toml"
  export DOCKER_IMAGE_PRESENT=true
}

@test "run.sh aborts on a failing pre-run hook and skips compose up (#690)" {
  # run.sh: `_run_pre_hook run "$@" || exit $?` fires after env prep,
  # BEFORE the build delegate and `_compose_project up`. A pre-hook that
  # exits 7 must abort the wrapper (status 7) and no `compose up` may run.
  # Locked so a refactor dropping/reordering the `|| exit $?` cannot start
  # the container after a pre-hook said 'do not proceed'.
  _hook_fixture
  mkdir -p "${SANDBOX}/script/hooks/pre"
  cat > "${SANDBOX}/script/hooks/pre/run.sh" <<'HOOK'
#!/usr/bin/env bash
echo "PRE_RUN_HOOK_FIRED"
exit 7
HOOK
  chmod +x "${SANDBOX}/script/hooks/pre/run.sh"
  run -7 bash "${SANDBOX}/run.sh" -t test
  assert_output --partial "PRE_RUN_HOOK_FIRED"
  refute_output --partial "compose up"
}

@test "run.sh foreground post-run hook failure overrides exit while teardown still runs (#690)" {
  # run.sh's EXIT-trap _app_cleanup captures a failing post-run hook's rc
  # and overrides the wrapper exit (`exit "${_post_rc}"`) while STILL
  # running `compose down --remove-orphans`. The existing post-hook test
  # is the --detach path; this covers the foreground (devel) path where
  # the override lives in the atexit cleanup. A post/run hook that exits 9
  # → wrapper exits 9 AND `down --remove-orphans` still appears.
  _hook_fixture
  # _app_cleanup redirects the real-mode `compose down` to /dev/null, so
  # the teardown is invisible in $output. Record it to a file instead:
  # the stub appends every `down` invocation to DOCKER_DOWN_LOG before the
  # caller's redirection takes effect.
  DOCKER_DOWN_LOG="${TEMP_DIR}/down.log"
  export DOCKER_DOWN_LOG
  : > "${DOCKER_DOWN_LOG}"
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
if [[ "$1" == "image" && "$2" == "inspect" ]]; then exit 0; fi
for _a in "$@"; do
  [[ "${_a}" == "down" ]] && printf 'down %s\n' "$*" >> "${DOCKER_DOWN_LOG}"
done
printf 'docker'
printf ' %q' "$@"
printf '\n'
exit 0
EOS
  chmod +x "${BIN_DIR}/docker"
  mkdir -p "${SANDBOX}/script/hooks/post"
  cat > "${SANDBOX}/script/hooks/post/run.sh" <<'HOOK'
#!/usr/bin/env bash
echo "POST_RUN_HOOK_FIRED"
exit 9
HOOK
  chmod +x "${SANDBOX}/script/hooks/post/run.sh"
  # Foreground devel command-mode so the session returns and the atexit
  # cleanup (post-hook + teardown) fires. CMD keeps it non-interactive.
  run -9 bash "${SANDBOX}/run.sh" -- true
  assert_output --partial "POST_RUN_HOOK_FIRED"
  # Teardown ran despite the override: `compose down --remove-orphans`
  # reached the docker stub (recorded even though its stdout is silenced).
  assert [ -s "${DOCKER_DOWN_LOG}" ]
  run cat "${DOCKER_DOWN_LOG}"
  assert_output --partial "down --remove-orphans"
}


_seed_x11_compose() {
  printf 'USER_NAME=tester\nIMAGE_NAME=mockimg\nDOCKER_HUB_USER=mockuser\n' \
    > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  XHOST_LOG="${TEMP_DIR}/xhost.log"
  export XHOST_LOG
  : > "${XHOST_LOG}"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "${XHOST_LOG}"\n' \
    > "${BIN_DIR}/xhost"
  cat > "${SANDBOX}/compose.yaml"
}

_run_x11_target() {
  DOCKER_IMAGE_PRESENT=true XDG_SESSION_TYPE=x11 \
    run bash "${SANDBOX}/run.sh" "$@"
  assert_success
}

@test "run.sh leaves the host X access list alone when the target has no X11 mount (base#2665)" {
  _seed_x11_compose <<'YAML'
services:
  devel:
    image: mock
    volumes:
      - /srv/data:/data
  headless:
    extends:
      service: devel
    image: mock
YAML
  _run_x11_target -d
  _run_x11_target -t headless -d
  run cat "${XHOST_LOG}"
  assert_output ""
}

@test "run.sh grants X access per stage: only the stage that mounts X11 (base#2665)" {
  _seed_x11_compose <<'YAML'
services:
  devel:
    image: mock
  gui:
    image: mock
    volumes:
      - /tmp/.X11-unix:/tmp/.X11-unix:ro
  headless:
    extends:
      service: devel
    image: mock
YAML
  _run_x11_target -t headless -d
  run cat "${XHOST_LOG}"
  assert_output ""
  _run_x11_target -t gui -d
  run cat "${XHOST_LOG}"
  assert_output --partial "+local:"
}

@test "run.sh grants X access to a stage that inherits the X11 mount from devel (base#2665)" {
  _seed_x11_compose <<'YAML'
services:
  devel:
    image: mock
    volumes:
      - /tmp/.X11-unix:/tmp/.X11-unix:ro
  viewer:
    extends:
      service: devel
    image: mock
YAML
  _run_x11_target -t viewer -d
  run cat "${XHOST_LOG}"
  assert_output --partial "+local:"
}

@test "run.sh keeps granting X access when compose.yaml does not describe the target (base#2665)" {
  _seed_x11_compose <<'YAML'
services:
  devel:
    image: mock
YAML
  _run_x11_target -t elsewhere -d
  run cat "${XHOST_LOG}"
  assert_output --partial "+local:"
}

@test "_x11_service_uses_display reads the mount of the service and of what it extends, nothing else (base#2665)" {
  local _file="${TEMP_DIR}/x11-compose.yaml" _case
  cat > "${_file}" <<'YAML'
x-common:
  devel:
    volumes:
      - /tmp/.X11-unix:/tmp/.X11-unix:ro
services:
  devel:
    image: mock
    # - /tmp/.X11-unix:/tmp/.X11-unix:ro
    labels:
      service: gui
  "gui":
    volumes:
      - /tmp/.X11-unix:/tmp/.X11-unix:ro
  viewer:
    extends:
      service: "middle"
  middle:
    extends:
      service: 'gui'
  loop-a:
    extends:
      service: loop-b
  loop-b:
    extends:
      service: loop-a
  headless:
    image: mock
  "quoted":
    image: mock
  quoted-child:
    extends:
      service: 'quoted'
volumes:
  headless:
    driver_opts:
      device: /tmp/.X11-unix
YAML
  for _case in "gui 0" "viewer 0" "middle 0" "undescribed 0" \
      "devel 1" "headless 1" "loop-a 1" "quoted 1" "quoted-child 1"; do
    run timeout 10 bash -c '
      source /source/dist/script/docker/lib/x11_access.sh
      _x11_service_uses_display "$1" "$2"
    ' _ "${_file}" "${_case% *}"
    assert_equal "${_case% *} ${status}" "${_case}"
  done
  run bash -c '
    source /source/dist/script/docker/lib/x11_access.sh
    _x11_service_uses_display "$1" devel
  ' _ "${TEMP_DIR}/absent.yaml"
  assert_success
  assert_output ""
}

_owner_fixture() {
  printf '%s\n' USER_NAME=tester IMAGE_NAME=mockimg DOCKER_HUB_USER=mockuser \
    > "${SANDBOX}/.env.generated"
  : > "${SANDBOX}/setup.toml"
  : > "${SANDBOX}/compose.yaml"
  mkdir -p "${TEMP_DIR}/other"
  export OWNER_ROWS="${TEMP_DIR}/owner_rows" DOCKER_LOG="${TEMP_DIR}/docker_calls"
  : > "${OWNER_ROWS}"
  : > "${DOCKER_LOG}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
case "$1" in
  ps) cat "${OWNER_ROWS}" ;;
  image) [[ -z "${IMAGE_ABSENT:-}" ]] ;;
  compose)
    [[ -z "${OTHER_ROW_ON:-}" || " $* " != *" ${OTHER_ROW_ON} "* ]] || printf '%b\n' "${OTHER_ROW}" >> "${OWNER_ROWS}"
    case " $* " in
      *" exec "*) [[ -z "${OTHER_ROW_ON_EXEC:-}" ]] || printf '%b\n' "${OTHER_ROW_ON_EXEC}" >> "${OWNER_ROWS}" ;;
    esac
    ;;
esac
EOS
  touch "${TEMP_DIR}/other/justfile"
  export OTHER_ROW="cid-other\t${TEMP_DIR}/other"
}

@test "run.sh refuses a project another checkout holds and changes nothing (base#1550)" {
  _owner_fixture
  printf 'cid-other\t%s\n' "${TEMP_DIR}/other" > "${OWNER_ROWS}"
  local _args
  for _args in "" "-d" "--build -d" "-t runtime" "-t test -- true"; do
    : > "${DOCKER_LOG}"
    # shellcheck disable=SC2086
    run bash "${SANDBOX}/run.sh" ${_args}
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    assert_output --partial "just docker setup set --local project.name mockuser-mockimg-2"
    assert_line --regexp "cd ${TEMP_DIR}/other && just docker stop\$"
    run grep -E ' (up|down|run|exec|build|pull)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh -d still restarts this checkout's own containers (base#1550)" {
  _owner_fixture
  ln -s "${SANDBOX}" "${TEMP_DIR}/link"
  printf '%s\t%s\n' cid-own "${SANDBOX}" cid-moved "${TEMP_DIR}/moved-away" \
    cid-link "${TEMP_DIR}/link" cid-unlabelled "" > "${OWNER_ROWS}"
  run bash "${SANDBOX}/run.sh" -d
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "label=com.docker.compose.project=mockuser-mockimg "
  assert_output --partial " down"
  assert_output --partial " up -d devel"
}

@test "run.sh starts nothing when it cannot ask who owns the containers (base#1550)" {
  _owner_fixture
  sed -i 's/^  ps) .*/  ps) echo "daemon says no" >\&2; exit 1 ;;/' "${BIN_DIR}/docker"
  run bash "${SANDBOX}/run.sh" -d
  assert_failure
  assert_output --partial "daemon says no"
  run grep -E ' (up|down|run|exec) ' "${DOCKER_LOG}"
  assert_failure
}

@test "run.sh --dry-run still previews while another checkout holds the project (base#1550)" {
  _owner_fixture
  printf 'cid-other\t%s\n' "${TEMP_DIR}/other" > "${OWNER_ROWS}"
  run bash "${SANDBOX}/run.sh" --dry-run -d
  assert_success
  assert_output --partial " up -d devel"
  run grep -E ' (up|down|run|exec|build|pull)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
  assert_failure
}

@test "run.sh foreground exit spares a checkout that joined the project meanwhile (base#1550)" {
  _owner_fixture
  printf 'cid-own\t%s\n' "${SANDBOX}" > "${OWNER_ROWS}"
  export OTHER_ROW_ON_EXEC="cid-other\t${TEMP_DIR}/other"
  run bash "${SANDBOX}/run.sh" -- true
  assert_success
  assert_output --partial "${TEMP_DIR}/other"
  run cat "${DOCKER_LOG}"
  assert_output --partial "rm cid-own"
  refute_output --partial " down"
  refute_output --regexp '(stop|rm) .*cid-other'
}

@test "run.sh looks again after the pre-run hook (base#1550)" {
  _owner_fixture
  mkdir -p "${SANDBOX}/script/hooks/pre"
  printf '#!/usr/bin/env bash\nprintf "%%b\\n" "${OTHER_ROW}" >> "${OWNER_ROWS}"\n' > "${SANDBOX}/script/hooks/pre/run.sh"
  chmod +x "${SANDBOX}/script/hooks/pre/run.sh"
  local _args
  for _args in "-d" "-- true"; do
    : > "${OWNER_ROWS}"
    : > "${DOCKER_LOG}"
    # shellcheck disable=SC2086
    run bash "${SANDBOX}/run.sh" ${_args}
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    run grep -E ' (up|down|run|exec|build|pull)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh builds a missing image first, then looks again before it starts anything (base#1550)" {
  _owner_fixture
  export IMAGE_ABSENT=1 OTHER_ROW_ON=build
  local _args
  for _args in "-d" "-- true" "-t runtime" "--build -d"; do
    : > "${OWNER_ROWS}"
    : > "${DOCKER_LOG}"
    # shellcheck disable=SC2086
    run bash "${SANDBOX}/run.sh" ${_args}
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    run grep -E ' (up|down|run|exec)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh -d looks again after taking its own containers down (base#1550)" {
  _owner_fixture
  OTHER_ROW_ON=down run bash "${SANDBOX}/run.sh" -d
  assert_failure
  assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
  run grep -E ' up ' "${DOCKER_LOG}"
  assert_failure
}

@test "run.sh tries to pull a missing image and builds only when it is still missing (base#1550)" {
  _owner_fixture
  sed -i 's/^  compose)$/  compose)\n    [[ -z "${PULLED:-}" || " $* " != *" pull "* ]] || touch "${OWNER_ROWS}.pulled"/; s/^  image) .*/  image) [[ -e "${OWNER_ROWS}.pulled" ]] ;;/' "${BIN_DIR}/docker"
  run bash "${SANDBOX}/run.sh" -d
  assert_success
  run grep -nE ' (pull|build|up) ' "${DOCKER_LOG}"
  assert_line --index 0 --regexp ' pull --ignore-pull-failures devel$'
  assert_line --index 1 --regexp ' build devel$'
  assert_line --index 2 --regexp ' up -d devel$'
  : > "${DOCKER_LOG}"
  PULLED=1 run bash "${SANDBOX}/run.sh" -d
  assert_success
  run grep -nE ' (pull|build|up) ' "${DOCKER_LOG}"
  assert_line --index 0 --regexp ' pull --ignore-pull-failures devel$'
  assert_line --index 1 --regexp ' up -d devel$'
  : > "${DOCKER_LOG}"
  run bash "${SANDBOX}/run.sh" -d
  assert_success
  run grep -E ' (pull|build) ' "${DOCKER_LOG}"
  assert_failure
}

@test "run.sh starts normally after it built a missing image, and stops when that build fails (base#1550)" {
  _owner_fixture
  IMAGE_ABSENT=1 run bash "${SANDBOX}/run.sh" -d
  assert_success
  run grep -nE ' (build|up)' "${DOCKER_LOG}"
  assert_line --index 0 --regexp ' build devel$'
  assert_line --index 1 --regexp ' up -d devel$'
  : > "${DOCKER_LOG}"
  run bash "${SANDBOX}/run.sh" -d
  assert_success
  run grep -E ' build' "${DOCKER_LOG}"
  assert_failure
  sed -i 's/^  compose)$/  compose)\n    [[ " $* " != *" build "* ]] || exit 3/' "${BIN_DIR}/docker"
  : > "${DOCKER_LOG}"
  IMAGE_ABSENT=1 run bash "${SANDBOX}/run.sh" -d
  assert_failure
  run grep -E ' (up|down) ' "${DOCKER_LOG}"
  assert_failure
}

_build_sh_fixture() {
  export BUILD_LOG="${TEMP_DIR}/build_calls"
  : > "${BUILD_LOG}"
  cat > "${SANDBOX}/build.sh" <<'EOS'
#!/usr/bin/env bash
printf 'build.sh %s\n' "$*" >> "${BUILD_LOG}"
[[ -z "${OTHER_ROW_ON_BUILD_SH:-}" ]] || printf '%b\n' "${OTHER_ROW_ON_BUILD_SH}" >> "${OWNER_ROWS}"
EOS
  chmod +x "${SANDBOX}/build.sh"
}

@test "run.sh refuses before it pulls or builds a missing image (base#1550)" {
  _owner_fixture
  _build_sh_fixture
  export IMAGE_ABSENT=1
  printf 'cid-other\t%s\n' "${TEMP_DIR}/other" > "${OWNER_ROWS}"
  local _args
  for _args in "-d" "--build -d" "-- true" "-t runtime"; do
    : > "${DOCKER_LOG}"
    : > "${BUILD_LOG}"
    # shellcheck disable=SC2086
    run bash "${SANDBOX}/run.sh" ${_args}
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    run cat "${BUILD_LOG}"
    assert_output ""
    run grep -E ' (up|down|run|exec|build|pull)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh starts nothing once another checkout joins while build.sh runs (base#1550)" {
  _owner_fixture
  _build_sh_fixture
  export IMAGE_ABSENT=1 OTHER_ROW_ON_BUILD_SH="${OTHER_ROW}"
  local _args
  for _args in "-d" "--build -d" "-- true" "-t runtime"; do
    : > "${OWNER_ROWS}"
    : > "${DOCKER_LOG}"
    : > "${BUILD_LOG}"
    # shellcheck disable=SC2086
    run bash "${SANDBOX}/run.sh" ${_args}
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    run cat "${BUILD_LOG}"
    assert_output --partial "build.sh "
    run grep -E ' (up|down|run|exec)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "run.sh starts nothing once another checkout joins while compose pulls or builds the image (base#1550)" {
  _owner_fixture
  export IMAGE_ABSENT=1
  local _step _args
  for _step in pull build; do
    for _args in "-d" "-- true" "-t runtime"; do
      : > "${OWNER_ROWS}"
      : > "${DOCKER_LOG}"
      # shellcheck disable=SC2086
      OTHER_ROW_ON="${_step}" run bash "${SANDBOX}/run.sh" ${_args}
      assert_failure
      assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
      run grep -E "^compose .* ${_step} " "${DOCKER_LOG}"
      assert_success
      run grep -E ' (up|down|run|exec)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
      assert_failure
    done
  done
}

@test "run.sh foreground exit removes nothing when it can no longer ask who owns the containers (base#1550)" {
  _owner_fixture
  printf 'cid-own\t%s\n' "${SANDBOX}" > "${OWNER_ROWS}"
  sed -i 's/^  ps) .*/  ps) if grep -q " exec " "${DOCKER_LOG}"; then echo "daemon says no" >\&2; exit 1; fi; cat "${OWNER_ROWS}" ;;/' "${BIN_DIR}/docker"
  run bash "${SANDBOX}/run.sh" -- true
  assert_output --partial "daemon says no"
  run grep -E ' exec devel true$' "${DOCKER_LOG}"
  assert_success
  run grep -E ' down( |$)|^(stop|rm) ' "${DOCKER_LOG}"
  assert_failure
}

@test "run.sh names the other checkout and both commands in every language (base#1550)" {
  _owner_fixture
  printf 'cid-other\t%s\n' "${TEMP_DIR}/other" > "${OWNER_ROWS}"
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/run.sh" --lang "${_lang}" -d
    assert_failure
    assert_output --partial ": ${TEMP_DIR}/other"
    assert_line --regexp 'just docker setup set --local project.name mockuser-mockimg-2$'
    assert_line --regexp "cd ${TEMP_DIR}/other && just docker stop\$"
    case "${_lang}" in
      en) assert_output --partial "belong to another checkout" ;;
      zh-TW) assert_output --partial "屬於另一個 checkout" ;;
      zh-CN) assert_output --partial "属于另一个 checkout" ;;
      ja) assert_output --partial "別の checkout" ;;
    esac
  done
}

_downstream_fixture() {
  DOWNSTREAM="${TEMP_DIR}/downstream"
  mkdir -p "${DOWNSTREAM}/.base/dist/script/docker/lib" \
           "${DOWNSTREAM}/.base/dist/script/docker/wrapper" \
           "${DOWNSTREAM}/.base/dockerfile" \
           "${DOWNSTREAM}/script" \
           "${DOWNSTREAM}/config/docker"
  cp /source/dist/script/docker/lib/* "${DOWNSTREAM}/.base/dist/script/docker/lib/"
  cp "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" \
     "${DOWNSTREAM}/.base/dist/script/docker/wrapper/setup.sh"
  chmod +x "${DOWNSTREAM}/.base/dist/script/docker/wrapper/setup.sh"
  ln -s /source/dist/script/docker/wrapper/run.sh "${DOWNSTREAM}/script/run.sh"
  printf '%s\n' USER_NAME=tester IMAGE_NAME=mockimg DOCKER_HUB_USER=mockuser \
    > "${DOWNSTREAM}/.env.generated"
  : > "${DOWNSTREAM}/setup.toml"
  : > "${DOWNSTREAM}/compose.yaml"
  printf 'v0.43.0\n' > "${DOWNSTREAM}/.base/.version"
  printf 'FROM alpine:3.20\n' > "${DOWNSTREAM}/.base/dockerfile/Dockerfile.test-tools"
  export DOWNSTREAM
  export IMAGE_STATE_DIR="${TEMP_DIR}/images"
  export BUILD_LOG="${TEMP_DIR}/downstream_build.log"
  export DOCKER_LOG="${TEMP_DIR}/downstream_docker.log"
  export OWNER_ROWS="${TEMP_DIR}/downstream_owners"
  mkdir -p "${IMAGE_STATE_DIR}" "${TEMP_DIR}/other"
  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  : > "${OWNER_ROWS}"
  touch "${TEMP_DIR}/other/justfile"
  export OTHER_ROW="cid-other\t${TEMP_DIR}/other"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
case "$1" in
  ps) cat "${OWNER_ROWS}" ;;
  image)
    [[ "$2" == "inspect" ]] || exit 0
    _tag=""
    for _a in "${@:3}"; do
      case "${_a}" in
        -*|*'{{'*) continue ;;
        *:*) _tag="${_a##*:}"; break ;;
      esac
    done
    [[ -n "${_tag}" && -e "${IMAGE_STATE_DIR}/${_tag}" ]]
    ;;
  compose)
    if [[ " $* " == *" pull "* ]]; then
      if [[ -n "${PULL_SUCCEEDS_FOR:-}" && " $* " == *" ${PULL_SUCCEEDS_FOR}"* ]]; then
        : > "${IMAGE_STATE_DIR}/${PULL_SUCCEEDS_FOR}"
      fi
      exit 0
    fi
    if [[ " $* " == *" build "* ]]; then
      if [[ " $* " != *" --build-arg TEST_TOOLS_IMAGE=test-tools:v0.43.0 "* \
         && " $* " != *" --build-arg=TEST_TOOLS_IMAGE=test-tools:v0.43.0 "* ]]; then
        printf 'failed to solve: base name (${TEST_TOOLS_IMAGE}) should not be blank\n' >&2
        exit 1
      fi
      : > "${IMAGE_STATE_DIR}/${!#}"
      exit 0
    fi
    exit 0
    ;;
esac
EOS
  chmod +x "${BIN_DIR}/docker"
}

_downstream_build_stub() {
  cat > "${DOWNSTREAM}/script/build.sh" <<'EOS'
#!/usr/bin/env bash
printf 'script/build.sh %s\n' "$*" >> "${BUILD_LOG}"
[[ -z "${OTHER_ROW_ON_BUILD_SH:-}" ]] || printf '%b\n' "${OTHER_ROW_ON_BUILD_SH}" >> "${OWNER_ROWS}"
_tgt="${!#}"
[[ -z "${_tgt}" || "${_tgt}" == -* ]] || : > "${IMAGE_STATE_DIR}/${_tgt}"
EOS
  chmod +x "${DOWNSTREAM}/script/build.sh"
}

@test "run.sh delegates missing image builds to script/build.sh in downstream layout across -d, foreground, and -t (base#2165)" {
  _downstream_fixture
  _downstream_build_stub
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]

  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -d
  assert_success
  run grep -E '^script/build\.sh (.* )?devel$' "${BUILD_LOG}"
  assert_success
  run grep -E '^compose .* pull --ignore-pull-failures devel$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success

  rm -f "${IMAGE_STATE_DIR}/devel"
  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -- true
  assert_success
  run grep -E '^script/build\.sh (.* )?devel$' "${BUILD_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* exec devel true$' "${DOCKER_LOG}"
  assert_success

  rm -f "${IMAGE_STATE_DIR}/runtime"
  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -t runtime
  assert_success
  run grep -E '^script/build\.sh (.* )?runtime$' "${BUILD_LOG}"
  assert_success
  run grep -E '^compose .* pull --ignore-pull-failures runtime$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up runtime$' "${DOCKER_LOG}"
  assert_success

  rm -f "${IMAGE_STATE_DIR}/devel"
  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  PULL_SUCCEEDS_FOR=devel run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -d
  assert_success
  run cat "${BUILD_LOG}"
  assert_output ""
  run grep -E '^compose .* pull --ignore-pull-failures devel$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success

  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -d
  assert_success
  run cat "${BUILD_LOG}"
  assert_output ""
  run grep -E '^compose .* (pull|build) ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success
}

@test "run.sh in downstream layout passes TEST_TOOLS_IMAGE through script/build.sh on first run (base#2165)" {
  _downstream_fixture
  ln -s /source/dist/script/docker/wrapper/build.sh "${DOWNSTREAM}/script/build.sh"
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]

  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -d
  assert_success
  run grep -E '^build (.* )?-t test-tools:v0\.43\.0 ' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* build .*--build-arg[= ]TEST_TOOLS_IMAGE=test-tools:v0\.43\.0 devel$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success
}

@test "run.sh --build invokes script/build.sh in downstream layout with or without cached image (base#2165)" {
  _downstream_fixture
  _downstream_build_stub
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]

  : > "${IMAGE_STATE_DIR}/devel"
  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" --build -d
  assert_success
  run grep -E '^script/build\.sh (.* )?test$' "${BUILD_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success

  rm -f "${IMAGE_STATE_DIR}/devel" "${IMAGE_STATE_DIR}/test"
  : > "${BUILD_LOG}"
  : > "${DOCKER_LOG}"
  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" --build -d
  assert_success
  run grep -E '^script/build\.sh (.* )?test$' "${BUILD_LOG}"
  assert_success
  run grep -E '^script/build\.sh (.* )?devel$' "${BUILD_LOG}"
  assert_success
  run grep -E '^compose .* build ' "${DOCKER_LOG}"
  assert_failure
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success
}

_assert_build_script_missing_msg() {
  local _lang="$1"
  local _msg="$2"
  run printf '%s\n' "${_msg}"
  assert_output --partial "script/build.sh"
  assert_output --partial "just base init"
  case "${_lang}" in
    en)
      assert_output --regexp '([Nn]ot found|[Mm]issing|[Dd]oes not exist)'
      assert_output --regexp '[Nn]ot executable'
      assert_output --regexp '([Ss]ymlink|[Ll]ink|[Rr]ecreate|[Rr]ebuild|[Rr]estore|[Rr]e-?wire)'
      ;;
    zh-TW)
      assert_output --partial "不存在"
      assert_output --partial "不可執行"
      assert_output --regexp '(連結|重建)'
      ;;
    zh-CN)
      assert_output --partial "不存在"
      assert_output --partial "不可执行"
      assert_output --regexp '(链接|重建)'
      ;;
    ja)
      assert_output --regexp '(存在しない|存在しません|見つかりません|見つからない)'
      assert_output --regexp '(実行不可|実行でき|実行可能では|実行権限)'
      assert_output --regexp '(リンク|再作成|再構築|再生成)'
      ;;
  esac
}

@test "run.sh --build fails with an error when no build script exists (base#2165)" {
  _downstream_fixture
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]
  assert [ ! -e "${DOWNSTREAM}/script/build.sh" ]

  local _lang _state _run_stderr
  for _state in cached missing nonexec; do
    case "${_state}" in
      cached)
        rm -f "${DOWNSTREAM}/script/build.sh"
        : > "${IMAGE_STATE_DIR}/devel"
        ;;
      missing)
        rm -f "${DOWNSTREAM}/script/build.sh" "${IMAGE_STATE_DIR}/devel"
        ;;
      nonexec)
        rm -f "${IMAGE_STATE_DIR}/devel"
        printf '#!/usr/bin/env bash\nexit 0\n' > "${DOWNSTREAM}/script/build.sh"
        chmod 644 "${DOWNSTREAM}/script/build.sh"
        assert [ -e "${DOWNSTREAM}/script/build.sh" ]
        assert [ ! -x "${DOWNSTREAM}/script/build.sh" ]
        ;;
    esac
    for _lang in en zh-TW zh-CN ja; do
      : > "${DOCKER_LOG}"
      run --separate-stderr env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" --lang "${_lang}" --build -d
      assert_failure
      _run_stderr="${stderr}"
      _assert_build_script_missing_msg "${_lang}" "${_run_stderr}"
      run grep -E ' (up|down|run|exec|build)( |$)' "${DOCKER_LOG}"
      assert_failure
    done
  done
}

@test "run.sh without a build script never runs compose build with a blank TEST_TOOLS_IMAGE (base#2165)" {
  _downstream_fixture
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]
  assert [ ! -e "${DOWNSTREAM}/script/build.sh" ]

  local _state _lang _run_status _run_stderr
  for _state in missing nonexec; do
    if [[ "${_state}" == "nonexec" ]]; then
      printf '#!/usr/bin/env bash\nexit 0\n' > "${DOWNSTREAM}/script/build.sh"
      chmod 644 "${DOWNSTREAM}/script/build.sh"
      assert [ -e "${DOWNSTREAM}/script/build.sh" ]
      assert [ ! -x "${DOWNSTREAM}/script/build.sh" ]
    fi
    for _lang in en zh-TW zh-CN ja; do
      : > "${DOCKER_LOG}"
      run --separate-stderr env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" --lang "${_lang}" -d
      _run_status="${status}"
      _run_stderr="${stderr}"
      if grep -E '^compose .* build ' "${DOCKER_LOG}" >/dev/null; then
        assert_equal "${_run_status}" 0
        run grep -E '^compose .* build .*--build-arg[= ]TEST_TOOLS_IMAGE=test-tools:v0\.43\.0 devel$' "${DOCKER_LOG}"
        assert_success
      else
        assert [ "${_run_status}" -ne 0 ]
        _assert_build_script_missing_msg "${_lang}" "${_run_stderr}"
        run grep -E ' (up|down|run|exec)( |$)' "${DOCKER_LOG}"
        assert_failure
      fi
    done
  done
}

@test "run.sh refuses to start when another checkout joins during script/build.sh in downstream layout (base#2165)" {
  _downstream_fixture
  _downstream_build_stub
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]
  export OTHER_ROW_ON_BUILD_SH="${OTHER_ROW}"

  local _case
  local -a _cmd
  for _case in "-d" "-- true" "-t runtime" "--build -d"; do
    rm -f "${IMAGE_STATE_DIR}/devel" "${IMAGE_STATE_DIR}/runtime" "${IMAGE_STATE_DIR}/test"
    : > "${OWNER_ROWS}"
    : > "${DOCKER_LOG}"
    : > "${BUILD_LOG}"
    read -r -a _cmd <<< "${_case}"
    run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" "${_cmd[@]}"
    assert_failure
    assert_output --partial "belong to another checkout: ${TEMP_DIR}/other"
    run cat "${BUILD_LOG}"
    assert_output --partial "script/build.sh "
    run grep -E ' (up|down|run|exec)( |$)|^(stop|rm) ' "${DOCKER_LOG}"
    assert_failure
  done
}

@test "just docker run -d as the first command builds with TEST_TOOLS_IMAGE and starts in downstream layout (base#2165)" {
  command -v just > /dev/null 2>&1 \
    || skip "this test-tools image has no just (older pinned TEST_TOOLS_IMAGE)"
  _downstream_fixture
  mkdir -p "${DOWNSTREAM}/script/docker"
  cp /source/dist/script/justfile "${DOWNSTREAM}/justfile"
  cp /source/dist/script/docker/justfile.docker "${DOWNSTREAM}/script/docker/justfile.docker"
  ln -s /source/dist/script/docker/wrapper/build.sh "${DOWNSTREAM}/script/build.sh"
  assert [ ! -e "${DOWNSTREAM}/build.sh" ]

  run env -u TEST_TOOLS_IMAGE just --justfile "${DOWNSTREAM}/justfile" \
    --working-directory "${DOWNSTREAM}" docker run -d
  assert_success
  run grep -E '^compose .* build .*--build-arg[= ]TEST_TOOLS_IMAGE=test-tools:v0\.43\.0 devel$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^compose .* up -d devel$' "${DOCKER_LOG}"
  assert_success
}

@test "run.sh -C builds the missing image of the repo it points at in downstream layout (base#2165)" {
  _downstream_fixture
  ln -s /source/dist/script/docker/wrapper/build.sh "${DOWNSTREAM}/script/build.sh"
  local _target="${TEMP_DIR}/target"
  cp -a "${DOWNSTREAM}" "${_target}"
  assert [ ! -e "${_target}/build.sh" ]

  run env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" -C "${_target}" -d
  assert_success
  run grep -E "^build .* ${_target}/\.base$" "${DOCKER_LOG}"
  assert_success
  run grep -E "^compose .*-f ${_target}/compose\.yaml .* build .*--build-arg[= ]TEST_TOOLS_IMAGE=test-tools:v0\.43\.0 devel$" "${DOCKER_LOG}"
  assert_success
  run grep -E "^compose .*-f ${_target}/compose\.yaml .* up -d devel$" "${DOCKER_LOG}"
  assert_success
  run grep -F -- "${DOWNSTREAM}/" "${DOCKER_LOG}"
  assert_failure
}

_assert_build_image_unresolved_msg() {
  local _lang="$1"
  local _msg="$2"
  local _tag="$3"
  local _err_line
  _err_line="$(printf '%s\n' "${_msg}" | grep '\[run\] ERROR:' || true)"
  run printf '%s\n' "${_err_line}"
  assert_output --partial "${_tag}"
  assert_output --partial "compose.yaml"
  refute_output --partial "just docker build"
  refute_output --partial "should not be blank"
  case "${_lang}" in
    en)
      assert_output --regexp '([Ff]inished|[Cc]ompleted|[Ss]ucceeded)'
      assert_output --regexp '(not produced|did not produce|without producing|not created|still missing|not found)'
      assert_output --regexp '([Cc]heck|[Vv]erify)'
      assert_output --regexp 'image[[:space:]]+name'
      assert_output --regexp '[Tt]arget'
      ;;
    zh-TW)
      assert_output --regexp '(建置已完成|建置完成|建置成功)'
      assert_output --regexp '(沒有產生|未產生|仍不存在)'
      assert_output --partial "檢查"
      assert_output --regexp '(映像名稱|映像名)'
      assert_output --partial "目標"
      ;;
    zh-CN)
      assert_output --regexp '(构建已完成|构建完成|构建成功)'
      assert_output --regexp '(没有生成|未生成|没有产生|未产生|仍不存在)'
      assert_output --partial "检查"
      assert_output --regexp '(镜像名称|镜像名)'
      assert_output --partial "目标"
      ;;
    ja)
      assert_output --regexp '(ビルド.*(完了|成功)|ビルド後)'
      assert_output --regexp '(生成され|作成され|見つかりません|存在しません|ありません)'
      assert_output --regexp '(確認|チェック)'
      assert_output --partial "イメージ名"
      assert_output --regexp '(ターゲット|対象)'
      ;;
  esac
}

@test "run.sh never runs compose build with a blank TEST_TOOLS_IMAGE when script/build.sh leaves no image (base#2165)" {
  _downstream_fixture
  printf '#!/usr/bin/env bash\nprintf "script/build.sh %%s\\n" "$*" >> "${BUILD_LOG}"\n' \
    > "${DOWNSTREAM}/script/build.sh"
  chmod +x "${DOWNSTREAM}/script/build.sh"

  local _lang _run_status _run_stderr
  for _lang in en zh-TW zh-CN ja; do
    : > "${BUILD_LOG}"
    : > "${DOCKER_LOG}"
    run --separate-stderr env -u TEST_TOOLS_IMAGE bash "${DOWNSTREAM}/script/run.sh" --lang "${_lang}" -d
    _run_status="${status}"
    _run_stderr="${stderr}"
    refute_output --partial "should not be blank"
    run cat "${BUILD_LOG}"
    assert_output "script/build.sh devel"
    if grep -E '^compose .* build ' "${DOCKER_LOG}" > /dev/null; then
      assert_equal "${_run_status}" 0
      run grep -E '^compose .* build .*--build-arg[= ]TEST_TOOLS_IMAGE=test-tools:v0\.43\.0 devel$' "${DOCKER_LOG}"
      assert_success
    else
      assert [ "${_run_status}" -ne 0 ]
      _assert_build_image_unresolved_msg "${_lang}" "${_run_stderr}" "mockuser/mockimg:devel"
      run grep -E ' (up|down|run|exec)( |$)' "${DOCKER_LOG}"
      assert_failure
    fi
  done
}

_seed_unreachable_docker() {
  export DOCKER_ACCESS_LOG="${TEMP_DIR}/docker-access.log"
  export DOCKER_ACCESS_ERR="${TEMP_DIR}/docker-error.txt"
  export SUDO_LOG="${TEMP_DIR}/sudo.log"
  rm -f "${DOCKER_ACCESS_LOG}" "${SUDO_LOG}"
  printf '%s\n' "$1" > "${DOCKER_ACCESS_ERR}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "${DOCKER_ACCESS_LOG}"
cat "${DOCKER_ACCESS_ERR}" >&2
exit 1
EOS
  chmod +x "${BIN_DIR}/docker"
  cat > "${BIN_DIR}/sudo" <<'EOS'
#!/usr/bin/env bash
printf 'sudo %s\n' "$*" >> "${SUDO_LOG}"
exit 99
EOS
  chmod +x "${BIN_DIR}/sudo"
}

@test "run.sh --help and --dry-run succeed without a reachable docker (base#2700)" {
  local _err
  for _err in \
    "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock" \
    "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"; do
    _seed_unreachable_docker "${_err}"
    run bash "${SANDBOX}/run.sh" --help
    assert_success
    assert_output --partial "run.sh"
    assert [ ! -e "${DOCKER_ACCESS_LOG}" ]
    run bash "${SANDBOX}/run.sh" --dry-run
    assert_success
    assert_output --partial "[dry-run] docker compose"
    refute_output --regexp 'docker group|start Docker|DOCKER_HOST'
  done
}

@test "run.sh continues past an unrecognised docker error without a new access refusal (base#2700)" {
  _seed_unreachable_docker "Error response from daemon: unexpected backend state"
  run bash "${SANDBOX}/run.sh" -d
  assert_failure
  refute_output --regexp 'docker group|start Docker|DOCKER_HOST'
  assert [ -f "${MOCK_SETUP_LOG}" ]
  run grep -F 'docker ps ' "${DOCKER_ACCESS_LOG}"
  assert_success
}

@test "run.sh keeps going when permission denied is not about the docker socket (base#2700)" {
  local _err
  for _err in \
    "open /root/.docker/config.json: permission denied" \
    "Permission denied (publickey)."; do
    rm -f "${MOCK_SETUP_LOG}" "${SANDBOX}/.env.generated" "${SANDBOX}/compose.yaml"
    _seed_unreachable_docker "${_err}"
    run bash "${SANDBOX}/run.sh" -d
    assert_failure
    assert_line --index 0 --partial "First run"
    assert [ -f "${MOCK_SETUP_LOG}" ]
    run grep -F 'docker ps ' "${DOCKER_ACCESS_LOG}"
    assert_success
  done
}

@test "run.sh -d rejects a CMD with exit 2 before asking docker (base#2700)" {
  _seed_unreachable_docker "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  run bash "${SANDBOX}/run.sh" -d ls /tmp
  assert_failure 2
  assert_line --index 0 --partial "does not accept a CMD"
  assert [ ! -e "${DOCKER_ACCESS_LOG}" ]
  assert [ ! -f "${MOCK_SETUP_LOG}" ]
}

_strip_log_ts() {
  sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z //' <<< "$1"
}

_strip_log_header() {
  sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z \[(build|run)\] [A-Z]+ *: //' <<< "$1"
}

_assert_docker_permission_line() {
  local _lang="$1" _line="$2"
  case "${_lang}" in
    en)
      assert_regex "${_line}" '([Pp]ermission|[Nn]ot allowed|[Cc]annot access)'
      assert_regex "${_line}" '[Dd]ocker'
      assert_regex "${_line}" '(docker.*group|group.*docker|usermod)'
      assert_regex "${_line}" '(log out|log back in|re-?login|sign out|new login|log in again)'
      ;;
    zh-TW)
      assert_regex "${_line}" '權限'
      assert_regex "${_line}" 'docker.*群組|群組.*docker'
      assert_regex "${_line}" '重新登入'
      ;;
    zh-CN)
      assert_regex "${_line}" '权限'
      assert_regex "${_line}" 'docker.*组|组.*docker'
      assert_regex "${_line}" '重新登录'
      ;;
    ja)
      assert_regex "${_line}" '(権限|パーミッション)'
      assert_regex "${_line}" 'docker.*グループ|グループ.*docker'
      assert_regex "${_line}" '(再ログイン|ログインし直)'
      ;;
  esac
}

_assert_docker_daemon_line() {
  local _lang="$1" _line="$2"
  assert_regex "${_line}" 'DOCKER_HOST'
  case "${_lang}" in
    en)
      assert_regex "${_line}" '(not running|[Cc]annot connect|[Cc]ould not connect|unreachable|failed to connect|cannot reach|unable to connect)'
      assert_regex "${_line}" '[Ss]tart( the)? [Dd]ocker'
      ;;
    zh-TW)
      assert_regex "${_line}" '(沒有啟動|未啟動|連不到|無法連線|無法連接)'
      assert_regex "${_line}" '啟動[[:space:]]*[Dd]ocker'
      ;;
    zh-CN)
      assert_regex "${_line}" '(没有启动|未启动|连不到|无法连接)'
      assert_regex "${_line}" '启动[[:space:]]*[Dd]ocker'
      ;;
    ja)
      assert_regex "${_line}" '(起動してい|接続でき|到達でき)'
      assert_regex "${_line}" '([Dd]ocker.*起動|起動.*[Dd]ocker)'
      ;;
  esac
}

@test "run.sh reports missing docker permission and fix on the first line before touching config (base#2700)" {
  local _err
  for _err in \
    "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock" \
    "Got permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock: dial unix /var/run/docker.sock: connect: permission denied"; do
    rm -f "${MOCK_SETUP_LOG}" "${SANDBOX}/.env" "${SANDBOX}/.env.generated" \
      "${SANDBOX}/compose.yaml" "${SANDBOX}/setup.toml"
    _seed_unreachable_docker "${_err}"
    run bash "${SANDBOX}/run.sh"
    assert_failure
    _assert_docker_permission_line en "${lines[0]}"
    refute_output --partial "TOML_BRIDGE_IMAGE"
    refute_output --partial "toml_bridge"
    assert [ ! -f "${MOCK_SETUP_LOG}" ]
    assert [ ! -e "${SANDBOX}/.env" ]
    assert [ ! -e "${SANDBOX}/.env.generated" ]
    assert [ ! -e "${SANDBOX}/compose.yaml" ]
    assert [ ! -e "${SANDBOX}/setup.toml" ]
    assert [ ! -e "${SUDO_LOG}" ]
    assert_equal "$(wc -l < "${DOCKER_ACCESS_LOG}")" "1"
  done

  printf 'OLD_ENV=1\n' > "${SANDBOX}/.env.generated"
  printf 'old compose\n' > "${SANDBOX}/compose.yaml"
  printf 'old_conf = true\n' > "${SANDBOX}/setup.toml"
  _seed_unreachable_docker "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  run bash "${SANDBOX}/run.sh" --setup
  assert_failure
  _assert_docker_permission_line en "${lines[0]}"
  assert [ ! -f "${MOCK_SETUP_LOG}" ]
  assert_equal "$(cat "${SANDBOX}/.env.generated")" "OLD_ENV=1"
  assert_equal "$(cat "${SANDBOX}/compose.yaml")" "old compose"
  assert_equal "$(cat "${SANDBOX}/setup.toml")" "old_conf = true"
}

@test "run.sh reports unreachable docker daemon and fix on the first line, distinct from permission error (base#2700)" {
  _seed_unreachable_docker "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  run bash "${SANDBOX}/run.sh"
  assert_failure
  local _perm_line
  _perm_line="$(_strip_log_ts "${lines[0]}")"

  local _err
  for _err in \
    "failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct and if the daemon is running: dial unix /var/run/docker.sock: connect: no such file or directory" \
    "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"; do
    rm -f "${MOCK_SETUP_LOG}" "${SANDBOX}/.env" "${SANDBOX}/.env.generated" \
      "${SANDBOX}/compose.yaml" "${SANDBOX}/setup.toml"
    _seed_unreachable_docker "${_err}"
    run bash "${SANDBOX}/run.sh"
    assert_failure
    _assert_docker_daemon_line en "${lines[0]}"
    refute_line --index 0 --regexp 'docker.*group|usermod'
    assert [ "$(_strip_log_ts "${lines[0]}")" != "${_perm_line}" ]
    refute_output --partial "TOML_BRIDGE_IMAGE"
    refute_output --partial "toml_bridge"
    assert [ ! -f "${MOCK_SETUP_LOG}" ]
    assert [ ! -e "${SANDBOX}/.env" ]
    assert [ ! -e "${SANDBOX}/.env.generated" ]
    assert [ ! -e "${SANDBOX}/compose.yaml" ]
    assert [ ! -e "${SANDBOX}/setup.toml" ]
    assert [ ! -e "${SUDO_LOG}" ]
    assert_equal "$(wc -l < "${DOCKER_ACCESS_LOG}")" "1"
  done

  printf 'OLD_ENV=1\n' > "${SANDBOX}/.env.generated"
  printf 'old compose\n' > "${SANDBOX}/compose.yaml"
  printf 'old_conf = true\n' > "${SANDBOX}/setup.toml"
  _seed_unreachable_docker "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"
  run bash "${SANDBOX}/run.sh" --setup
  assert_failure
  _assert_docker_daemon_line en "${lines[0]}"
  assert [ ! -f "${MOCK_SETUP_LOG}" ]
  assert_equal "$(cat "${SANDBOX}/.env.generated")" "OLD_ENV=1"
  assert_equal "$(cat "${SANDBOX}/compose.yaml")" "old compose"
  assert_equal "$(cat "${SANDBOX}/setup.toml")" "old_conf = true"
}

@test "run.sh localises docker permission and daemon errors distinctly across all four locales and matches build.sh (base#2700)" {
  ln -sf /source/dist/script/docker/wrapper/build.sh "${SANDBOX}/build.sh"
  local _kind _lang _run_body _build_body
  local -a _seen=()
  for _kind in permission daemon; do
    _seen=()
    if [[ "${_kind}" == "permission" ]]; then
      _seed_unreachable_docker "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
    else
      _seed_unreachable_docker "failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct and if the daemon is running"
    fi
    for _lang in en zh-TW zh-CN ja; do
      run bash "${SANDBOX}/run.sh" --lang "${_lang}"
      assert_failure
      if [[ "${_kind}" == "permission" ]]; then
        _assert_docker_permission_line "${_lang}" "${lines[0]}"
      else
        _assert_docker_daemon_line "${_lang}" "${lines[0]}"
      fi
      _seen+=("$(_strip_log_ts "${lines[0]}")")
      _run_body="$(_strip_log_header "${lines[0]}")"
      run bash "${SANDBOX}/build.sh" --lang "${_lang}"
      assert_failure
      _build_body="$(_strip_log_header "${lines[0]}")"
      assert_equal "${_run_body}" "${_build_body}"
    done
    assert_equal "$(printf '%s\n' "${_seen[@]}" | sort -u | wc -l)" "4"
  done
}
