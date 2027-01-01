#!/usr/bin/env bats
#
# Unit tests for dist/script/docker/wrapper/stop.sh argument handling and i18n log lines.
# Sandbox tree mirrors build_sh_spec.bats. A PATH-shimmed `docker` stub
# lets tests control `docker ps -a` output without a real docker daemon.
#
# why: Unit tests for `stop.sh` argument parsing, the single-project
# teardown, and i18n. `docker ps -a` output is PATH-shimmed via
# `${DOCKER_PS_A_FILE}` so tests can seed the project container list for the
# verbose listing.
#
# Covers: `--help` (en/zh/zh-CN/ja), `--lang` value validation, teardown via
# `docker compose down` (base is single-instance, #600), fallback
# `_detect_lang` branches, **`-C` / `--chdir` flag** (docker_harness#53:
# redirect FILE_PATH so .env / project name come from the alt repo, short +
# long form, value-required and directory guards, usage help mention), and
# **`-v` / `--verbose` / `-vv` / `--very-verbose` flag** (#311: parity
# across wrappers; flag is a no-op for `docker compose down` but `-vv` still
# enables wrapper trace; the verbose path lists the project containers
# before tearing them down), and **`--prune` flag** (#319: opt-in
# lightweight cleanup after compose down — `docker network prune --filter
# until=10m` + `docker image prune --filter until=24h`; usage help mentions
# `--prune` with the two grace windows; the plain `stop.sh --dry-run` path
# emits no `docker prune` commands), and **#690 pre-stop hook abort** (a
# failing `script/hooks/pre/stop.sh` aborts with the hook's rc before
# `compose down` runs).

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
  ln -s /source/dist/script/docker/wrapper/stop.sh "${SANDBOX}/stop.sh"

  # Seed .env so _load_env succeeds.
  {
    echo "USER_NAME=tester"
    echo "IMAGE_NAME=mockimg"
    echo "DOCKER_HUB_USER=mockuser"
  } > "${SANDBOX}/.env.generated"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"

  DOCKER_PS_A_FILE="${TEMP_DIR}/docker_ps_a.out"
  export DOCKER_PS_A_FILE
  : > "${DOCKER_PS_A_FILE}"

  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == "ps" ]]; then
  cat "${DOCKER_PS_A_FILE}"
  exit 0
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

@test "stop.sh --help exits 0 and shows usage" {
  run bash "${SANDBOX}/stop.sh" --help
  assert_success
  assert_output --partial "stop.sh"
}

# why: Both Chinese usage heredocs open with the same two characters
# meaning "Usage", so asserting that shared token could not tell
# Traditional from Simplified: pointing the zh-CN arm at the Traditional
# block left every locale test green. The token asserted here is the
# help-flag description line in its Traditional spelling, which the
# Simplified block cannot contain, and the refute names the Simplified
# spelling that must not appear -- so the pair is red in both directions.
@test "stop.sh --lang zh-TW prints Traditional Chinese usage text" {
  run bash "${SANDBOX}/stop.sh" --lang zh-TW --help
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
}

# why: The Simplified half of the same decision. The shared "Usage" token
# this used to assert is byte-identical in both Chinese heredocs, so a
# zh-CN arm rendering the Traditional block read green. The token asserted
# here is the help-flag description line in its Simplified spelling, which
# the Traditional block cannot contain.
@test "stop.sh --lang zh-CN prints Simplified Chinese usage text" {
  run bash "${SANDBOX}/stop.sh" --lang zh-CN --help
  assert_success
  assert_output --partial "显示此说明"
  refute_output --partial "顯示此說明"
}

@test "stop.sh --lang ja prints Japanese usage text" {
  run bash "${SANDBOX}/stop.sh" --lang ja --help
  assert_success
  assert_output --partial "使用法"
}

@test "stop.sh --lang requires a value" {
  run bash "${SANDBOX}/stop.sh" --lang
  assert_failure
}

@test "stop.sh stops the single project via docker compose down" {
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_output --partial "down"
}

# ── --remove-orphans + COMPOSE_PROFILES='*' for profile-gated services ─

@test "stop.sh passes --remove-orphans to compose down (#341)" {
  # Profile-gated services (auto-emitted headless / gui / test stages)
  # are silently skipped by a bare `compose down`. --remove-orphans catches
  # containers from prior compose.yaml shapes the current file no longer
  # declares; COMPOSE_PROFILES='*' (env, not argv) activates every profile.
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_output --partial "--remove-orphans"
}

# ── -v / --verbose lists project containers before down ────────────────

@test "stop.sh -v lists project containers before down (#345)" {
  # Seed the docker stub so _down_project's ps filter returns a non-empty list.
  printf 'mockuser-mockimg (running)\n' > "${DOCKER_PS_A_FILE}"
  run bash "${SANDBOX}/stop.sh" -v --dry-run
  assert_success
  assert_output --partial "Tearing down containers in project"
  assert_output --partial "mockuser-mockimg (running)"
}

@test "stop.sh -v with no matching containers prints empty-project hint (#345)" {
  : > "${DOCKER_PS_A_FILE}"
  run bash "${SANDBOX}/stop.sh" -v --dry-run
  assert_success
  assert_output --partial "No containers found for project"
  refute_output --partial "Tearing down containers in project"
}

@test "stop.sh without -v does NOT emit the verbose container listing (#345 default)" {
  printf 'mockuser-mockimg (running)\n' > "${DOCKER_PS_A_FILE}"
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  refute_output --partial "Tearing down containers in project"
  refute_output --partial "No containers found for project"
}

@test "stop.sh: an ambient VERBOSE does not reach the flag's behaviour (#895)" {
  # Every sibling flag in the wrapper family is declared `local` in the arg
  # parser; this one was assigned bare, which made the environment a second,
  # undeclared way to switch the listing on. The flag is the only input
  # surface: an inherited VERBOSE from some unrelated tool must not change
  # what the teardown prints.
  printf 'mockuser-mockimg (running)\n' > "${DOCKER_PS_A_FILE}"
  VERBOSE=true run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  refute_output --partial "Tearing down containers in project"
  refute_output --partial "No containers found for project"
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
@test "stop.sh in /lint/ layout maps zh_TW.UTF-8 to zh-TW" {
  local _tmp
  _tmp="$(mktemp -d)"
  ln -s /source/dist/script/docker/wrapper/stop.sh "${_tmp}/stop.sh"
  mkdir -p "${_tmp}/lib"
  cp /source/dist/script/docker/lib/* "${_tmp}/lib/"
  LANG=zh_TW.UTF-8 run bash "${_tmp}/stop.sh" -h
  assert_success
  assert_output --partial "顯示此說明"
  refute_output --partial "显示此说明"
  rm -rf "${_tmp}"
}

# ════════════════════════════════════════════════════════════════════
# -C / --chdir flag (issue docker_harness#53) — see build_sh_spec.
# ════════════════════════════════════════════════════════════════════

@test "stop.sh -C <dir> redirects FILE_PATH to <dir>" {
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

  run bash "${SANDBOX}/stop.sh" -C "${ALT}" --dry-run
  assert_success
  # docker compose down's project name comes from .env; alt path proves
  # FILE_PATH was redirected to ALT.
  assert_output --partial "altuser-altimg"
  refute_output --partial "mockuser-mockimg"
}

@test "stop.sh --chdir <dir> long form is equivalent to -C" {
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

  run bash "${SANDBOX}/stop.sh" --chdir "${ALT}" --dry-run
  assert_success
  assert_output --partial "altuser2-altimg2"
}

@test "stop.sh -C without a value exits 2" {
  run bash "${SANDBOX}/stop.sh" -C
  assert_failure 2
  assert_output --partial "requires a value"
}

@test "stop.sh -C with a non-existent directory exits 2" {
  run bash "${SANDBOX}/stop.sh" -C /definitely/does/not/exist
  assert_failure 2
  assert_output --partial "not a directory"
}

@test "stop.sh -C is mentioned in usage help" {
  run bash "${SANDBOX}/stop.sh" --help
  assert_success
  assert_output --partial "-C"
  assert_output --partial "--chdir"
}

# ════════════════════════════════════════════════════════════════════
# -v / --verbose / -vv / --very-verbose (BUILDKIT_PROGRESS=plain,)
# ════════════════════════════════════════════════════════════════════

@test "stop.sh -v / --verbose / -vv / --very-verbose are mentioned in usage help (#311)" {
  run bash "${SANDBOX}/stop.sh" --help
  assert_success
  assert_output --partial "-v, --verbose"
  assert_output --partial "-vv, --very-verbose"
  assert_output --partial "BUILDKIT_PROGRESS=plain"
}

@test "stop.sh -v --dry-run is accepted and exits 0 (#311)" {
  run bash "${SANDBOX}/stop.sh" -v --dry-run
  assert_success
}

@test "stop.sh --verbose long form is accepted (#311)" {
  run bash "${SANDBOX}/stop.sh" --verbose --dry-run
  assert_success
}

# bats test_tags=kcov-fragile
@test "stop.sh -vv --dry-run enables bash trace (set -x output on stderr) (#311)" {
  run --separate-stderr bash "${SANDBOX}/stop.sh" -vv --dry-run
  assert_success
  # kcov instruments bash (set -x/PS4), so the wrapper's `-vv` trace
  # prefix `+ ` does not reach stderr under coverage; the real -vv
  # behaviour is covered by the normal (non-kcov) job. Skip the fragile
  # observation under kcov.
  [ "${COVERAGE:-0}" = 1 ] && skip "set -x trace not observable under kcov instrumentation (#613)"
  [[ "${stderr}" == *"+ "* ]]
}

# ════════════════════════════════════════════════════════════════════
# --prune flag (lightweight opt-in cleanup after down,)
# ════════════════════════════════════════════════════════════════════

@test "stop.sh --prune is mentioned in usage help (#319)" {
  run bash "${SANDBOX}/stop.sh" --help
  assert_success
  assert_output --partial "--prune"
  assert_output --partial "until=10m"
  assert_output --partial "until=24h"
}

@test "stop.sh --prune --dry-run prints down + network prune + image prune (#319)" {
  run bash "${SANDBOX}/stop.sh" --prune --dry-run
  assert_success
  assert_output --partial "down"
  assert_output --partial "docker network prune -f --filter until=10m"
  assert_output --partial "docker image prune -f --filter until=24h"
}

@test "stop.sh without --prune does NOT emit prune commands (#319)" {
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  refute_output --partial "docker network prune"
  refute_output --partial "docker image prune"
}

@test "stop.sh --prune --dry-run runs prune after compose down (#319)" {
  run bash "${SANDBOX}/stop.sh" --prune --dry-run
  assert_success
  assert_output --partial "docker network prune -f --filter until=10m"
}

# ════════════════════════════════════════════════════════════════════
# Pre-stop hook abort
#
# stop.sh guards its teardown with `_run_pre_hook stop "${ORIG_ARGV[@]}" || exit $?`
# (after env load, before `_down_project` → `docker compose down`). A
# failing pre-hook must abort with the hook's rc AND must NOT run
# compose down. Locked here so a refactor that drops/reorders the
# `|| exit $?` cannot silently tear the project down after a pre-hook
# said 'do not proceed'. Real mode (the hook no-ops under --dry-run).
@test "stop.sh aborts on a failing pre-stop hook and skips compose down (#690)" {
  mkdir -p "${SANDBOX}/script/hooks/pre"
  cat > "${SANDBOX}/script/hooks/pre/stop.sh" <<'HOOK'
#!/usr/bin/env bash
echo "PRE_STOP_HOOK_FIRED"
exit 7
HOOK
  chmod +x "${SANDBOX}/script/hooks/pre/stop.sh"
  run -7 bash "${SANDBOX}/stop.sh"
  assert_output --partial "PRE_STOP_HOOK_FIRED"
  refute_output --partial "docker compose"
  refute_output --partial "down --remove-orphans"
}

@test "stop.sh pre/post hooks receive the wrapper's original argv (base#2540)" {
  seed_argv_hooks "${SANDBOX}" stop
  run bash "${SANDBOX}/stop.sh" --prune -v
  assert_success
  assert_hook_argv pre --prune -v
  assert_hook_argv post --prune -v
}

# ── a checkout with no .env.generated is a checkout stop still has to end ─
#
# `.env.generated` is a CONFIGURED CONSUMER's interpolation cache. base
# itself has none -- `just docker build` in a base checkout mints the
# `local-<dir>` project from the hand-authored compose.yaml and never
# writes one -- so `stop` was the one verb in that flow that could not run:
# it sourced the file unconditionally and died on `No such file or
# directory` before reaching compose at all. build.sh and prune.sh already
# treated the file as optional; stop / run / exec did not, and the flow
# they make together is build -> run -> exec -> stop.
#
# The name it stops under is deliberately unchanged: with no recorded
# PROJECT_NAME, _compute_project_name derives the same `local-<basename>`
# the build used, so stop ends exactly the project build created.

# _self_managed_sandbox <dir>
#   A checkout that owns its own compose.yaml: no `.base/` subtree, no
#   `setup.toml`, and therefore no `.env.generated` anyone could have
#   written. base's own shape.
_self_managed_sandbox() {
  local _dir="${1:?_self_managed_sandbox requires a dir}"
  mkdir -p "${_dir}/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/* "${_dir}/dist/script/docker/lib/"
  ln -s /source/dist/script/docker/wrapper/stop.sh "${_dir}/stop.sh"
  assert [ ! -e "${_dir}/.base" ]
  assert [ ! -e "${_dir}/setup.toml" ]
  assert [ ! -e "${_dir}/.env.generated" ]
}

# why: the defect in its smallest form: the wrapper died on a missing file before
# it reached compose at all. The checkout is self-managed, which is the
# shape in which that file's absence is normal rather than a question.
@test "stop.sh ends the project when a self-managed checkout has no .env.generated (#1015)" {
  local _sm="${TEMP_DIR}/self-managed"
  _self_managed_sandbox "${_sm}"
  run bash "${_sm}/stop.sh" --dry-run
  assert_success
  assert_output --partial "down"
  refute_output --partial "No such file or directory"
}

# why: the other half of that shape, and the destructive one. A CONFIGURED
# checkout records its project name in the cache; with the cache gone and
# no name handed in, the derived `local-<basename>` is a name this checkout
# never ran under and, on a shared host, one another checkout may be
# running under right now -- so `down --remove-orphans` against it reports
# success having ended the wrong thing, or nothing.
@test "stop.sh refuses a derived name when a configured checkout lost its cache (#1015)" {
  rm -f "${SANDBOX}/.env.generated"
  assert [ -d "${SANDBOX}/.base" ]
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_failure
  assert_output --partial ".env.generated"
  refute_output --partial "down --remove-orphans"
}

# why: the seam `just test stop` uses -- the caller that already knows the name
# hands it over, so no second derivation exists to drift.
@test "stop.sh honours an ambient PROJECT_NAME with no .env.generated to read (#1015)" {
  # The seam `just test stop` uses: base's self-test project name is
  # derived from the checkout PATH, not from a consumer's env cache, so the
  # caller that already knows it hands it over and stop does not compute a
  # second one.
  rm -f "${SANDBOX}/.env.generated"
  PROJECT_NAME=base-0123456789ab run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_output --partial "base-0123456789ab"
}

# ── --lang pre-pass stops at `--` (base#2568) ─────────────────────────────
#
# stop.sh has no container CMD, but `--` still ends the wrapper's own
# options -- the same boundary the -C pre-scan honours (base#2534). The
# --help exit happens before the main parser reaches `--`, so the usage
# locale shows exactly what the --lang pre-pass decided.

# why: AC4 -- a --lang after `--` is not the wrapper's.
@test "stop.sh --help -- --lang zh-TW: --lang after -- does not localise usage (base#2568)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/stop.sh" --help -- --lang zh-TW
  assert_success
  assert_output --partial "Show this help"
  refute_output --partial "顯示此說明"
}

# why: AC3 -- --help before the wrapper's own --lang still localises usage.
@test "stop.sh --help --lang zh-TW: wrapper --lang still localises usage (base#2568 regression)" {
  LANG=en_US.UTF-8 run bash "${SANDBOX}/stop.sh" --help --lang zh-TW
  assert_success
  assert_output --partial "顯示此說明"
}

_row() { printf '%s\t%s\n' "$1" "$2" >> "${DOCKER_PS_A_FILE}"; }

@test "stop.sh leaves another checkout's containers alone and names its path (base#1550)" {
  mkdir -p "${TEMP_DIR}/other checkout"
  touch "${TEMP_DIR}/other checkout/justfile"
  _row cid-other "${TEMP_DIR}/other checkout"
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_output --partial "belong to another checkout: ${TEMP_DIR}/other checkout"
  assert_output --partial "just docker setup set --local project.name mockuser-mockimg-2"
  assert_output --partial "cd ${TEMP_DIR}/other\\ checkout && just docker stop"
  refute_output --partial "down --remove-orphans"
  refute_line --regexp '^docker (stop|rm)'
}

@test "stop.sh removes only its own containers when another checkout shares the project (base#1550)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-other "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-plain ""
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_output --partial "docker stop cid-own"
  assert_output --partial "docker rm cid-own"
  refute_output --partial "down --remove-orphans"
  refute_output --regexp 'docker (stop|rm).*cid-(other|plain)'
}

@test "stop.sh tears the whole project down when every container is this checkout's (base#1550)" {
  ln -s "${SANDBOX}" "${TEMP_DIR}/link"
  _row cid-own "${SANDBOX}"
  _row cid-link "${TEMP_DIR}/link"
  _row cid-moved "${TEMP_DIR}/moved-away"
  _row cid-plain ""
  _row cid-relative .
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_output --partial "down --remove-orphans"
  refute_output --partial "another checkout"
}

@test "stop.sh removes nothing when it cannot ask who owns the containers (base#1550)" {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == ps ]]; then echo "daemon says no" >&2; exit 1; fi
echo "docker $*"
EOS
  run bash "${SANDBOX}/stop.sh"
  assert_failure
  assert_output --partial "daemon says no"
  refute_output --partial "down --remove-orphans"
}

@test "stop.sh --dry-run only previews, whoever owns the containers (base#1550)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_line "[dry-run] docker stop cid-own"
  assert_line "[dry-run] docker rm cid-own"
  refute_line --regexp '^docker '
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == ps ]]; then exit 1; fi
echo "docker $*"
EOS
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_output --partial "down --remove-orphans"
  refute_line --regexp '^docker '
}

@test "stop.sh keeps a container it failed to stop and reports the failure (base#1550)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == ps ]]; then cat "${DOCKER_PS_A_FILE}"; exit 0; fi
echo "docker $*"
[[ "$1" != stop ]]
EOS
  run bash "${SANDBOX}/stop.sh"
  assert_failure
  assert_line "docker stop cid-own"
  refute_line --regexp '^docker rm'
}

@test "stop.sh names the other checkout and both commands in every language (base#1550)" {
  mkdir -p "${TEMP_DIR}/other one"
  touch "${TEMP_DIR}/other one/justfile"
  _row cid-other "${TEMP_DIR}/other one"
  local _lang
  for _lang in en zh-TW zh-CN ja; do
    run bash "${SANDBOX}/stop.sh" --lang "${_lang}"
    assert_success
    assert_output --partial ": ${TEMP_DIR}/other one"
    assert_line --regexp 'just docker setup set --local project.name mockuser-mockimg-2$'
    assert_line --partial "cd ${TEMP_DIR}/other\\ one && just docker stop"
    case "${_lang}" in
      en) assert_output --partial "belong to another checkout" ;;
      zh-TW) assert_output --partial "屬於另一個 checkout" ;;
      zh-CN) assert_output --partial "属于另一个 checkout" ;;
      ja) assert_output --partial "別の checkout" ;;
    esac
  done
}

@test "stop.sh treats a checkout it may not enter as another one, not as gone (base#1550)" {
  local -a _cmd=(bash "${SANDBOX}/stop.sh")
  if [[ "$(id -u)" -eq 0 ]]; then
    chmod 755 "${TEMP_DIR}"
    chown -R nobody "${SANDBOX}"
    _cmd=(su -s /bin/bash nobody -c "bash '${SANDBOX}/stop.sh'")
  fi
  mkdir -p "${TEMP_DIR}/private/deep/other"
  _row cid-other "${TEMP_DIR}/private/deep/other"
  _row cid-own "${SANDBOX}"
  chmod 000 "${TEMP_DIR}/private"
  run "${_cmd[@]}"
  chmod 700 "${TEMP_DIR}/private"
  assert_success
  assert_output --partial "belong to another checkout: ${TEMP_DIR}/private/deep/other"
  assert_line "docker rm cid-own"
  refute_output --partial "down --remove-orphans"
  refute_line --regexp '^docker (stop|rm) .*cid-other'
}

@test "stop.sh treats a path that became a file as gone (base#1550)" {
  : > "${TEMP_DIR}/file"
  _row cid-file "${TEMP_DIR}/file"
  _row cid-below "${TEMP_DIR}/file/repo"
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_output --partial "down --remove-orphans"
}

@test "stop.sh prints a command that works when the other checkout has no justfile (base#1550)" {
  mkdir -p "${TEMP_DIR}/empty dir"
  _row cid-other "${TEMP_DIR}/empty dir"
  run bash "${SANDBOX}/stop.sh"
  assert_success
  refute_output --partial "cd ${TEMP_DIR}"
  local _cmd
  _cmd="$(grep -E '^  docker ps ' <<< "${output}")"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
if [[ "$1" == ps ]]; then printf '%s\n' "$@" > "${DOCKER_PS_A_FILE}"; echo cid-other; else echo "docker $*"; fi
EOS
  run bash -c "${_cmd}"
  assert_success
  assert_output "docker rm -f cid-other"
  run cat "${DOCKER_PS_A_FILE}"
  assert_line "label=com.docker.compose.project=mockuser-mockimg"
  assert_line "label=com.docker.compose.project.working_dir=${TEMP_DIR}/empty dir"
}

@test "stop.sh refuses extra arguments it cannot apply to its own containers only (base#1550)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  local _arg
  for _arg in --dry-run=true devel; do
    run bash "${SANDBOX}/stop.sh" "${_arg}"
    assert_failure
    assert_output --partial "${_arg}"
    refute_line --regexp '^docker '
  done
}

@test "stop.sh refuses -- -v when another checkout shares the project (base#2573)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  run bash "${SANDBOX}/stop.sh" -- -v
  assert_failure
  assert_output --partial "'-v'"
  refute_output --partial "Tearing down containers"
  refute_line --regexp '^docker '
}

@test "stop.sh forwards -v --prune -- --help directly to compose on a shared project and preserves exit code (base#2573)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  seed_argv_hooks "${SANDBOX}" stop
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOS'
_reclaim_orphan_projects() {
  touch "${TEMP_DIR}/reclaimed"
}
EOS
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'docker' >> "${TEMP_DIR}/docker.log"
printf ' %q' "$@" >> "${TEMP_DIR}/docker.log"
printf '\n' >> "${TEMP_DIR}/docker.log"
if [[ "$1" == "ps" ]]; then
  cat "${DOCKER_PS_A_FILE}"
  exit 0
fi
printf 'docker'
printf ' %q' "$@"
printf '\n'
if [[ "$1" == "compose" && -n "${COMPOSE_EXIT:-}" ]]; then
  exit "${COMPOSE_EXIT}"
fi
EOS
  chmod +x "${BIN_DIR}/docker"

  local _rc
  for _rc in 0 42; do
    rm -f "${HOOK_ARGV_DIR}/pre" "${HOOK_ARGV_DIR}/post" "${TEMP_DIR}/reclaimed"
    : > "${TEMP_DIR}/docker.log"
    printf 'compose_exit=%s\n' "${_rc}"
    COMPOSE_EXIT="${_rc}" run bash "${SANDBOX}/stop.sh" -v --prune -- --help
    assert_equal "${status}" "${_rc}"
    assert_output --partial "compose"
    assert_output --partial "down"
    assert_output --partial "--help"
    refute_output --partial "Tearing down containers"
    refute_output --partial "No containers found"
    refute_output --partial "another checkout"
    refute_output --partial "cannot be applied"
    grep -Eq '^docker compose (.* )?down (.* )?--help$' "${TEMP_DIR}/docker.log"
    run grep -E '^docker (ps|network|image|stop|rm) ' "${TEMP_DIR}/docker.log"
    assert_equal "${status}" 1
    [[ ! -e "${HOOK_ARGV_DIR}/pre" && ! -e "${HOOK_ARGV_DIR}/post" ]]
    [[ ! -e "${TEMP_DIR}/reclaimed" ]]
  done
}

@test "stop.sh calls only compose for forwarded help on a shared project (base#2573)" {
  mkdir -p "${TEMP_DIR}/other"
  _row cid-own "${SANDBOX}"
  _row cid-other "${TEMP_DIR}/other"
  seed_argv_hooks "${SANDBOX}" stop
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOS'
_reclaim_orphan_projects() {
  touch "${TEMP_DIR}/reclaimed"
}
EOS
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "${TEMP_DIR}/docker.log"
if [[ "$1" == "ps" ]]; then
  cat "${DOCKER_PS_A_FILE}"
fi
EOS
  chmod +x "${BIN_DIR}/docker"

  run bash "${SANDBOX}/stop.sh" -v --prune
  assert_success
  grep -q '^docker ps ' "${TEMP_DIR}/docker.log"
  grep -q '^docker stop cid-own$' "${TEMP_DIR}/docker.log"
  grep -q '^docker network prune ' "${TEMP_DIR}/docker.log"
  grep -q '^docker image prune ' "${TEMP_DIR}/docker.log"
  [[ -e "${HOOK_ARGV_DIR}/pre" && -e "${HOOK_ARGV_DIR}/post" ]]
  [[ -e "${TEMP_DIR}/reclaimed" ]]

  local _arg _stop_status
  for _arg in --help -h -vh --help=true; do
    rm -f "${HOOK_ARGV_DIR}/pre" "${HOOK_ARGV_DIR}/post" "${TEMP_DIR}/reclaimed"
    : > "${TEMP_DIR}/docker.log"
    printf 'input: -v --prune -- %s\n' "${_arg}"
    run bash "${SANDBOX}/stop.sh" -v --prune -- "${_arg}"
    _stop_status="${status}"
    run grep -Ev '^docker compose ' "${TEMP_DIR}/docker.log"
    assert_output ""
    assert_equal "${_stop_status}" 0
    run grep -Ec "^docker compose .* down --remove-orphans ${_arg}\$" "${TEMP_DIR}/docker.log"
    assert_output 1
    [[ ! -e "${HOOK_ARGV_DIR}/pre" && ! -e "${HOOK_ARGV_DIR}/post" ]]
    [[ ! -e "${TEMP_DIR}/reclaimed" ]]
  done
}

@test "stop.sh removes every container of its own, however its path was reached, and spares the other (base#1550)" {
  mkdir -p "${TEMP_DIR}/other"
  ln -s "${SANDBOX}" "${TEMP_DIR}/link"
  _row cid-own "${SANDBOX}"
  _row cid-link "${TEMP_DIR}/link"
  _row cid-other "${TEMP_DIR}/other"
  _row cid-moved "${TEMP_DIR}/moved-away"
  run bash "${SANDBOX}/stop.sh"
  assert_success
  local _id
  for _id in cid-own cid-link cid-moved; do
    assert_line --regexp "^docker stop (.* )?${_id}( |\$)"
    assert_line --regexp "^docker rm (.* )?${_id}( |\$)"
  done
  refute_line --regexp '^docker (stop|rm) .*cid-other'
  refute_output --partial "down --remove-orphans"
}

@test "stop.sh handles unquoted group names and rejects unparseable env lines without executing commands (#2958)" {
  local marker="${TEMP_DIR}/ran"
  printf '#!/usr/bin/env bash\ntouch %q\n' "${marker}" > "${BIN_DIR}/admins"
  chmod +x "${BIN_DIR}/admins"
  printf 'USER_NAME=tester\nIMAGE_NAME=mockimg\nDOCKER_HUB_USER=mockuser\nPROJECT_NAME=mockuser-mockimg\nUSER_GROUP=domain admins\nUSER_GID=5678\n' \
    > "${SANDBOX}/.env.generated"
  run bash "${SANDBOX}/stop.sh" --dry-run
  assert_success
  assert_output --partial "mockuser-mockimg"
  assert_output --partial "down --remove-orphans"
  assert [ ! -e "${marker}" ]

  local line
  for line in "USER_GROUP=dom'users" 'USER_GROUP=corp$1' \
    "USER_GROUP=dom'\$(touch '${marker}')" "USER_GROUP=corp\$1 \$(touch '${marker}')"; do
    printf 'USER_NAME=tester\nIMAGE_NAME=mockimg\nDOCKER_HUB_USER=mockuser\nPROJECT_NAME=mockuser-mockimg\n%s\nUSER_GID=5678\n' \
      "${line}" > "${SANDBOX}/.env.generated"
    LOG_FORMAT=json run bash "${SANDBOX}/stop.sh" --dry-run
    assert_failure
    assert_output --partial "env_line_invalid"
    refute_output --partial "down --remove-orphans"
    assert [ ! -e "${marker}" ]
  done
}
