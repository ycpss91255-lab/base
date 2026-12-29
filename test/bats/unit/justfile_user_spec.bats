#!/usr/bin/env bats
#
# Executable tests for the user-facing justfile at
# dist/script/justfile (entry) + dist/script/docker/justfile.docker (symlinked from downstream repo root as
# `justfile`). ADR-00000005`just` replaces the GNU make wrapper.
# Each recipe is a 1:1 forward to ./script/<name>.sh with `{{args}}`
# passthrough -- no MAKEOVERRIDES guard / `--` separator / EXEC_ARGS shim.
#
# These RUN `just` for real (parity with the retired makefile_user_spec).
# They skip when the pinned TEST_TOOLS_IMAGE predates `just` being baked
# into the tooling image -- a capability of the image, not of this repo.
# The repo-side half is pinned fail-closed in template_spec (the
# pinned fetch of `just`) plus the release-test-tools smoke check, which
# now compares the image's version string rather than its exit status, so
# a removal OR a stale version fails there instead of silently emptying
# this file. Static
# content lives in justfile_spec.bats.
#
# Strategy mirrors the old makefile_user_spec: sandbox a repo with the
# justfile symlinked at root and the wrapper scripts stubbed under
# script/, each recording `<name> <args...>` to ${TMP_REPO}/.invocation_log.
#
# why: Executable tests for the user-facing layered entry + namespaces (#546
# / ADR-00000005; ADR-00000011: docker is a namespace, `just docker build`).
# Parity with the removed `makefile_user_spec`: sandboxes a repo with the
# entry + module symlink chain at root + stub `script/*.sh` recorders, and
# RUNS `just <ns> <verb>` to assert 1:1 forwarding with `{{args}}`
# passthrough. Skips when `just` is not yet in the test-tools image
# (pre-release GHCR pull -- see template_spec for the pinned-fetch guard +
# the release smoke check, which compares the version string rather than the
# exit status).

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # Optional on purpose: `just` is a capability of the TOOLING IMAGE,
  # not an artifact of this repo, and TEST_TOOLS_IMAGE can be pinned to
  # a published test-tools tag older than the one that first shipped it.
  # Dropping it from the image is NOT what this skip covers -- the
  # pinned fetch of `just` is asserted unconditionally by template_spec,
  # so a removal fails there rather than going quiet here. Staleness is a
  # different question and is NOT skipped: just_runner_version_spec
  # compares the image's version against the declaration, fail-closed.
  command -v just >/dev/null 2>&1 \
    || skip "this test-tools image has no just (older pinned TEST_TOOLS_IMAGE); the pinned fetch itself is asserted in template_spec"

  # shellcheck disable=SC2154
  TMP_REPO="$(mktemp -d)"
  export TMP_REPO
  mkdir -p "${TMP_REPO}/.base/dist/script/docker" "${TMP_REPO}/script/docker"

  # Layered entry chain (ADR-00000010): <repo>/justfile -> script/justfile
  # -> .base/dist/script/justfile (entry), which imports
  # script/docker/justfile.docker (the top-level docker recipes).
  cp /source/dist/script/justfile "${TMP_REPO}/.base/dist/script/justfile"
  cp /source/dist/script/docker/justfile.docker "${TMP_REPO}/.base/dist/script/docker/justfile.docker"
  ln -s "script/justfile" "${TMP_REPO}/justfile"
  ln -s "../.base/dist/script/justfile" "${TMP_REPO}/script/justfile"
  ln -s "../../.base/dist/script/docker/justfile.docker" "${TMP_REPO}/script/docker/justfile.docker"

  # `template` namespace: the entry mod?s script/template/justfile.template.
  mkdir -p "${TMP_REPO}/.base/dist/script/template/skel" "${TMP_REPO}/script/template"
  # new.sh sources ../docker/lib/i18n.sh for --lang; mirror it. The
  # namespace `help` recipes invoke the shared i18n renderer
  # (docker/lib/help.sh), which sources i18n.sh from the same lib dir.
  mkdir -p "${TMP_REPO}/.base/dist/script/docker/lib"
  cp /source/dist/script/docker/lib/i18n.sh "${TMP_REPO}/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/help.sh "${TMP_REPO}/.base/dist/script/docker/lib/help.sh"
  chmod +x "${TMP_REPO}/.base/dist/script/docker/lib/help.sh"
  cp /source/dist/script/template/justfile.template "${TMP_REPO}/.base/dist/script/template/justfile.template"
  cp /source/dist/script/template/new.sh "${TMP_REPO}/.base/dist/script/template/new.sh"
  cp /source/dist/script/template/skel/justfile.skel "${TMP_REPO}/.base/dist/script/template/skel/justfile.skel"
  cp /source/dist/script/template/skel/skel.sh "${TMP_REPO}/.base/dist/script/template/skel/skel.sh"
  chmod +x "${TMP_REPO}/.base/dist/script/template/new.sh"
  ln -s "../../.base/dist/script/template/justfile.template" "${TMP_REPO}/script/template/justfile.template"
  ln -s "../../.base/dist/script/template/new.sh" "${TMP_REPO}/script/template/new.sh"
  ln -s "../../.base/dist/script/template/skel" "${TMP_REPO}/script/template/skel"

  # `base` namespace: the entry mod?s script/base/justfile.base
  # (just base upgrade / update / init / completions).
  mkdir -p "${TMP_REPO}/.base/dist/script/base" "${TMP_REPO}/script/base"
  cp /source/dist/script/base/justfile.base "${TMP_REPO}/.base/dist/script/base/justfile.base"
  ln -s "../../.base/dist/script/base/justfile.base" "${TMP_REPO}/script/base/justfile.base"
  # completions.sh is reached via the consumer symlink script/base/completions.sh;
  # stub it as a recorder so `just base completions` forwarding is observable.
  cat > "${TMP_REPO}/.base/dist/script/base/completions.sh" <<'EOS'
#!/usr/bin/env bash
printf 'completions'
for _arg in "$@"; do printf ' %s' "${_arg}"; done
printf '\n'
EOS
  chmod +x "${TMP_REPO}/.base/dist/script/base/completions.sh"
  ln -s "../../.base/dist/script/base/completions.sh" "${TMP_REPO}/script/base/completions.sh"
  # `just base init` forwards to ./.base/dist/script/base/init.sh
  # (relocated in) -- stub it as a recorder.
  cat > "${TMP_REPO}/.base/dist/script/base/init.sh" <<'EOS'
#!/usr/bin/env bash
printf 'init'
for _arg in "$@"; do printf ' %s' "${_arg}"; done
printf '\n'
EOS
  chmod +x "${TMP_REPO}/.base/dist/script/base/init.sh"

  local _name
  for _name in build run exec stop prune setup setup_tui; do
    cat > "${TMP_REPO}/script/${_name}.sh" <<EOS
#!/usr/bin/env bash
printf '${_name}'
for _arg in "\$@"; do printf ' %s' "\${_arg}"; done
printf '\n'
EOS
    chmod +x "${TMP_REPO}/script/${_name}.sh"
  done
  # upgrade wrapper lives under .base/dist/script/base/
  cat > "${TMP_REPO}/.base/dist/script/base/upgrade.sh" <<'EOS'
#!/usr/bin/env bash
printf 'upgrade'
for _arg in "$@"; do printf ' %s' "${_arg}"; done
printf '\n'
EOS
  chmod +x "${TMP_REPO}/.base/dist/script/base/upgrade.sh"
}

teardown() {
  # Guard with an if-block (not `[ ] && rm`): when setup skips before
  # TMP_REPO is set (e.g. `just` absent in the kcov runner image), the
  # `&&` chain exits non-zero and bats turns the clean skip into a
  # teardown failure.
  if [ -n "${TMP_REPO:-}" ]; then
    rm -rf "${TMP_REPO}"
  fi
}

# why: `just docker build test` -> build.sh test
@test "just docker build forwards positional args to ./script/build.sh" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker build test
  assert_success
  assert_output --partial "build test"
}

# why: no `--` separator needed
@test "just docker build passes flags through verbatim (no -- separator needed)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker build --no-cache test
  assert_success
  assert_output --partial "build --no-cache test"
}

# why: no EXEC_ARGS shim (#469)
@test "just docker exec passes = -bearing Kit-style args through (no EXEC_ARGS shim, #469)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker exec -t cli --/app/k=v
  assert_success
  assert_output --partial "exec -t cli --/app/k=v"
}

# why: wrapper dispatch
@test "just docker run / stop / prune / setup forward to their wrappers" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker run -d
  assert_success
  assert_output --partial "run -d"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker stop
  assert_success
  assert_output --partial "stop"
}

@test "just docker setup-tui forwards to ./script/setup_tui.sh" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker setup-tui
  assert_success
  assert_output --partial "setup_tui"
}

@test "just docker start --help prints composite usage and does NOT build or run (#779)" {
  # The composite `start` verb runs build.sh then run.sh. `--help` must
  # short-circuit with the composite usage and exit BEFORE either step --
  # previously build.sh's --help printed help (exit 0) and then run.sh ran
  # a real container anyway. The stub build.sh would emit `build --help`
  # and stub run.sh a bare `run` line iff the steps executed.
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --help
  assert_success
  assert_output --partial "Usage: just docker start"
  refute_line "build --help"
  refute_line "run"
}

@test "just docker start -h short-circuits like --help (#779)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -h
  assert_success
  assert_output --partial "Usage: just docker start"
  refute_line "build -h"
  refute_line "run"
}

# why: `start --dry-run` previewed the build and then really ran the
# container -- the run stage got no args (base#2537)
@test "just docker start --dry-run previews BOTH stages: run.sh also gets --dry-run (base#2537)" {
  # The stub run.sh prints a bare `run` line when called with no args --
  # exactly the call that does `docker compose up` + an interactive shell
  # for real. Under --dry-run the run stage must preview too.
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --dry-run
  assert_success
  assert_line "build --dry-run"
  assert_line "run --dry-run"
  refute_line "run"

  # Mixed with a build-only flag: --dry-run still reaches run, the build
  # flag does not.
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --no-cache --dry-run
  assert_success
  assert_line "build --no-cache --dry-run"
  assert_line "run --dry-run"
  refute_line "run"
  refute_line --partial "run --no-cache"
}

# why: regression guard for the plain composite (base#2537)
@test "just docker start with no args still builds, then runs, in that order (base#2537)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start
  assert_success
  assert_output "build"$'\n'"run"
}

# why: regression guard -- build flags stay with build (base#2537)
@test "just docker start --no-cache forwards --no-cache to build only (base#2537)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --no-cache
  assert_success
  assert_output "build --no-cache"$'\n'"run"
}

# why: the help said the run stage takes no args, which --dry-run now
# contradicts (base#2537)
@test "just docker start --help documents --dry-run as previewing both stages (base#2537)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --help
  assert_success
  assert_output --partial "just docker start --dry-run"
  refute_output --partial "takes no extra args here"
}

@test "just docker start hands -t/--target to build and run (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -t runtime
  assert_success
  assert_output "build -t runtime"$'\n'"run -t runtime"

  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --target runtime
  assert_success
  assert_output "build --target runtime"$'\n'"run --target runtime"
}

@test "just docker start hands -C/--chdir to build and run (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -C ../other
  assert_success
  assert_output "build -C ../other"$'\n'"run -C ../other"

  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --chdir ../other
  assert_success
  assert_output "build --chdir ../other"$'\n'"run --chdir ../other"
}

@test "just docker start hands --lang to build and run (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --lang zh-TW
  assert_success
  assert_output "build --lang zh-TW"$'\n'"run --lang zh-TW"
}

@test "just docker start hands -v and -vv to build and run (base#2538)" {
  local _flag
  for _flag in -v --verbose -vv --very-verbose; do
    run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start "${_flag}"
    assert_success
    assert_output "build ${_flag}"$'\n'"run ${_flag}"
  done
}

@test "just docker start runs the positional TARGET it built, last one wins (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start runtime
  assert_success
  assert_output "build runtime"$'\n'"run -t runtime"

  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -t devel runtime
  assert_success
  assert_output "build -t devel runtime"$'\n'"run -t devel -t runtime"
}

@test "just docker start keeps build-only flags and their values from run (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --setup --reset-conf -y --no-cache --no-prune --clean-tools --gui off --gui=off --no-x11-cookie
  assert_success
  assert_output "build --setup --reset-conf -y --no-cache --no-prune --clean-tools --gui off --gui=off --no-x11-cookie"$'\n'"run"
}

@test "just docker start splits mixed shared and build-only flags in order (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -C ../other --no-cache --lang ja --gui off -t runtime --dry-run
  assert_success
  assert_output "build -C ../other --no-cache --lang ja --gui off -t runtime --dry-run"$'\n'"run -C ../other --lang ja -t runtime --dry-run"
}

@test "just docker start does not run when the build stage fails (base#2538)" {
  printf '#!/usr/bin/env bash\nexit 2\n' > "${TMP_REPO}/script/build.sh"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start -t runtime
  assert_failure 2
  refute_line --partial "run -t"
  refute_line "run"
}

@test "just docker start --help lists which flags reach both stages and which only build (base#2538)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker start --help
  assert_success
  assert_line --regexp '^ *Both stages: +-t/--target, -C/--chdir, --lang, --dry-run,$'
  assert_line --regexp '^ *Build only: +--no-cache, --no-prune, --clean-tools,$'
  refute_output --partial "Build flags forward to the build stage"
}

@test "just base upgrade forwards to ./.base/dist/script/base/upgrade.sh (#652, #654, ADR-00000011)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base upgrade v0.30.0
  assert_success
  assert_output --partial "upgrade v0.30.0"
}

# why: #652 -- apt-aligned check
@test "just base update runs upgrade.sh --check (apt-aligned, #652)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base update
  assert_success
  assert_output --partial "upgrade --check"
}

@test "just base init forwards to ./.base/dist/script/base/init.sh (#653, #654, ADR-00000011)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base init --force
  assert_success
  assert_output --partial "init --force"
}

# why: #653 -- opt-in completions installer dispatch
@test "just base completions forwards to script/base/completions.sh (#653, ADR-00000011)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base completions install --shell bash
  assert_success
  assert_output --partial "completions install --shell bash"
}

# why: replaces `make help`; lists `docker`/`base`/...
@test "bare just lists namespaces (replaces make help)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}"
  assert_success
  # docker verbs now live under the `docker` namespace (ADR-00000011), so the
  # entry lists `docker ...` rather than top-level build/run.
  assert_output --partial "docker"
}

# ──namespace bare help + recipe --help/--lang forwarding ───────────────

# why: #655 -- namespace help via module default (source_file() --list)
@test "bare just docker lists the docker verbs (namespace help, #655)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker
  assert_success
  assert_output --partial "build"
}

# why: #655 -- namespace help via module default
@test "bare just base lists the base verbs (namespace help, #655)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base
  assert_success
  assert_output --partial "upgrade"
}

# why: #655 -- recipe `--help` reaches the script as an arg
@test "just docker build --help forwards --help to the backing script (#655)" {
  # The docker recipe is `build *args:` -> ./script/build.sh {{args}}, so
  # --help reaches the script as an arg (just 1.52 forwards recipe flags).
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker build --help
  assert_success
  assert_output --partial "build --help"
}

# why: #655 -- recipe `--lang` forwarded
@test "just docker build --lang ja forwards --lang to the backing script (#655)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker build --lang ja
  assert_success
  assert_output --partial "build --lang ja"
}

# why: #655 -- base ns recipe `--lang` forwarded
@test "just base completions --lang forwards --lang to completions.sh (#655)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base completions install --lang zh-TW
  assert_success
  assert_output --partial "completions install --lang zh-TW"
}

# ── help coverage: recipe --help shim + namespace help recipe ──────────

@test "just base update --help reaches upgrade.sh usage, not the check (#789)" {
  # `update` is check-only; the *args --help shim must forward --help (usage)
  # and must NOT run --check (the stub echoes its args, so we can tell them
  # apart).
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base update --help
  assert_success
  assert_output --partial "upgrade --help"
  refute_output --partial "--check"
}

@test "just base update -h reaches upgrade.sh usage (#789)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base update -h
  assert_success
  assert_output --partial "upgrade --help"
}

@test "just docker help + h alias list the docker verbs (#789)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker help
  assert_success
  assert_output --partial "build"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker h
  assert_success
  assert_output --partial "build"
}

@test "just base help + h alias list the base verbs (#789)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base help
  assert_success
  assert_output --partial "upgrade"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base h
  assert_success
  assert_output --partial "upgrade"
}

@test "just template help + h alias print the template usage (#789)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template help
  assert_success
  assert_output --partial "just template new"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template h
  assert_success
  assert_output --partial "just template new"
}

# ── language-aware `just <ns> help` (i18n via _msg help) ───────────────
# The namespace `help` recipe renders each recipe's one-line summary in
# the caller's language through the shared _msg help renderer
# (dist/script/docker/lib/help.sh). `just --list` / bare `just <ns>`
# stay English (native listing cannot be intercepted); `just <ns> help`
# is the rich translated entry point.

@test "just docker help renders zh-TW recipe summaries under LANG=zh-TW (i18n)" {
  LANG=zh_TW.UTF-8 run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker help
  assert_success
  assert_output --partial "建置 devel 映像"
  assert_output --partial "just docker build"
  assert_output --partial "互動式啟動容器"
}

@test "just docker help renders Japanese recipe summaries under LANG=ja (i18n)" {
  LANG=ja_JP.UTF-8 run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker help
  assert_success
  assert_output --partial "devel イメージをビルド"
}

@test "just docker help --lang overrides LANG for the listing (i18n)" {
  LANG=C run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker help --lang zh-CN
  assert_success
  assert_output --partial "构建 devel 镜像"
}

@test "just docker help English default still renders the translated listing (i18n)" {
  LANG=C run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker help
  assert_success
  assert_output --partial "Build the devel image"
  assert_output --partial "just docker build"
}

@test "just base help renders zh-TW recipe summaries under LANG=zh-TW (i18n)" {
  LANG=zh_TW.UTF-8 run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" base help
  assert_success
  assert_output --partial "拉取 .base subtree"
  assert_output --partial "just base upgrade"
}

@test "just template help renders zh-TW recipe summary under LANG=zh-TW (i18n)" {
  LANG=zh_TW.UTF-8 run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template help
  assert_success
  assert_output --partial "just template new"
  assert_output --partial "命令群組"
}

# ── `just --list` descriptions (base#1326) ─────────────────────────────
# _just_list <ns>: the namespace listing the user sees from the repo root.
_just_list() {
  just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" --list "$1"
}

# just takes a recipe's --list description from the LAST comment line above
# it, so a multi-line rationale comment ending mid-sentence surfaces as a
# fragment ("(honours $LANG ...", "which satisfies the validator ...").
# Every description must open a sentence: a capital letter, or a `just ...`
# usage line. Prints each offending `<ns>: <line>` so the failure names it.
_list_description_offenders() {
  local _ns _line _desc
  for _ns in docker base template; do
    while IFS= read -r _line; do
      [[ "${_line}" == *"# "* ]] || continue
      _desc="${_line#*# }"
      if [[ ! "${_desc}" =~ ^[A-Z] ]] && [[ "${_desc}" != "just "* ]]; then
        printf '%s: %s\n' "${_ns}" "${_line}"
      fi
    done < <(_just_list "${_ns}")
  done
}

@test "just --list descriptions are whole sentences, never a mid-comment fragment (base#1326)" {
  run _list_description_offenders
  assert_success
  assert_output ""
}

# _list_description <ns> <recipe>: the --list description of one recipe,
# empty when the listing shows the recipe without one.
# Reads the listing to EOF rather than returning at the match: just writes
# --list one line per write, and closing the pipe early made it panic on
# a broken pipe into the captured output (base#1344).
_list_description() {
  local _line _name _found=0
  while IFS= read -r _line; do
    (( _found )) && continue
    read -r _name _ <<<"${_line}"
    [[ "${_name}" == "$2" ]] || continue
    _found=1
    [[ "${_line}" == *"# "* ]] && printf '%s\n' "${_line#*# }"
  done < <(_just_list "$1")
  return 0
}

@test "just --list shows the summary each base#1326 recipe was given (base#1326)" {
  # The prefix rule above passes a capitalised fragment and skips a recipe
  # with no description at all; pin the exact summary of every recipe whose
  # listing base#1326 repaired, so neither weaker fix passes.
  local _ns _recipe _want
  while IFS='|' read -r _ns _recipe _want; do
    run _list_description "${_ns}" "${_recipe}"
    assert_success
    assert_output "${_want}"
  done <<'ROWS'
docker|start|Build + run in one step (e.g. just docker start  |  just docker start --no-cache)
docker|help|List the docker recipes in your language (--lang / $LANG) [alias: h]
docker|setup|Print the setup subcommands (just docker setup apply regenerates .env / .env.generated / compose.yaml from setup.toml)
docker|setup-tui|Interactive TUI to edit setup.toml
base|help|List the base recipes in your language (--lang / $LANG) [alias: h]
base|completions|just base completions install|uninstall [--shell bash|zsh|fish|all]
template|default|Print the template help (same as `just template help`)
template|help|List the template recipes in your language (--lang / $LANG) [alias: h]
template|new|Scaffold a new repo-local command group in script/local/<name>/
ROWS
}

@test "no just --list description names the retired setup.conf (base#1326)" {
  local _ns
  for _ns in docker base template; do
    run _just_list "${_ns}"
    assert_success
    refute_output --partial "setup.conf"
  done
}

@test "dashed just <ns> --help errors but hints 'help' (documented just limit, #789)" {
  # A dashed name cannot be a just recipe/alias, so `just <ns> --help` cannot be
  # intercepted; with a `help` recipe present just emits a 'Did you mean help?'
  # hint instead of a bare error. This is the documented namespace-help contract.
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" docker --help
  assert_failure
  assert_output --partial "help"
}

@test "just template new --help shows the recipe usage (recipe-level help, #789)" {
  # A required-positional recipe still surfaces --help: just passes it through
  # and new.sh prints its usage.
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template new --help
  assert_success
  assert_output --partial "Usage: just template new"
}

# why: #632 `import?` registry + `mod?` group
@test "repo-local group via script/local/justfile.local resolves as a top-level namespace (#632)" {
  # The entry imports script/local/justfile.local (`import?`); a group
  # registered there with a `mod?` line (path relative to script/local)
  # becomes a top-level sub-command `just <group> <recipe>`.
  mkdir -p "${TMP_REPO}/script/local/greet"
  printf "mod? greet 'greet/justfile.greet'\n" > "${TMP_REPO}/script/local/justfile.local"
  printf 'hi:\n    @echo "greet-hi"\n' > "${TMP_REPO}/script/local/greet/justfile.greet"
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" greet hi
  assert_success
  assert_output --partial "greet-hi"
}

# why: #633 / closes #594 -- scaffold + immediately usable
@test "just template new <name> scaffolds a working repo-local group (#633, closes #594)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template new deploy
  assert_success
  assert [ -f "${TMP_REPO}/script/local/deploy/justfile.deploy" ]
  # the new group is immediately usable as a top-level namespace
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" deploy hello
  assert_success
  assert_output --partial "hello from the deploy group"
}

# why: #633 -- module default recipe
@test "bare just template prints help (#633)" {
  run just --justfile "${TMP_REPO}/justfile" --working-directory "${TMP_REPO}" template
  assert_success
  assert_output --partial "just template new"
}

_setup_base_prefix_repo() {
  local _repo="${1}" _prefix="${2}"
  mkdir -p "${_repo}/${_prefix}/dist/script/base" \
    "${_repo}/script/base" \
    "${_repo}/sub"
  cp /source/dist/script/justfile "${_repo}/${_prefix}/dist/script/justfile"
  cp /source/dist/script/base/justfile.base "${_repo}/${_prefix}/dist/script/base/justfile.base"
  ln -s "script/justfile" "${_repo}/justfile"
  ln -s "../${_prefix}/dist/script/justfile" "${_repo}/script/justfile"
  ln -s "../../${_prefix}/dist/script/base/justfile.base" "${_repo}/script/base/justfile.base"

  local _log_q
  printf -v _log_q '%q' "${_repo}/.base_dispatch_log"
  local _script
  for _script in init.sh upgrade.sh; do
    cat > "${_repo}/${_prefix}/dist/script/base/${_script}" <<EOS
#!/usr/bin/env bash
_self="\$(cd -- "\$(dirname -- "\$0")" && pwd -P)/\$(basename -- "\$0")"
{
  printf 'script=%s\n' "\${_self}"
  printf 'cwd=%s\n' "\$(pwd -P)"
  printf 'n=%s\n' "\$#"
  for _arg in "\$@"; do
    printf 'ARG[%s]\n' "\${_arg}"
  done
} > ${_log_q}
exit "\${STUB_BASE_EXIT:-0}"
EOS
    chmod +x "${_repo}/${_prefix}/dist/script/base/${_script}"
  done
}

_assert_base_dispatch() {
  local _repo="${1}" _script="${2}" _cwd="${3}"
  shift 3
  local _want
  _want="$(printf 'script=%s\ncwd=%s\nn=%s\n' "${_script}" "${_cwd}" "$#")"
  local _arg
  for _arg in "$@"; do
    _want+=$'\n'"ARG[${_arg}]"
  done
  assert [ -f "${_repo}/.base_dispatch_log" ]
  assert_equal "$(cat "${_repo}/.base_dispatch_log")" "${_want}"
}

@test "just base init resolves init.sh from a custom subtree prefix and runs in repo root (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/custom-init"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base init --force 'two words'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/init.sh" "${_root}" --force 'two words'
}

@test "just base upgrade resolves upgrade.sh from a custom subtree prefix and runs in repo root (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/custom-upgrade"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base upgrade --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'
}

@test "just base update resolves upgrade.sh from a custom subtree prefix for help and check (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/custom-update"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update -h
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=0 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=2 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_failure 2
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update work under a nested .base prefix (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/nested-base"
  _setup_base_prefix_repo "${_repo}" "docker/.base"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/.base/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base upgrade --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/.base/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/.base/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/.base/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update keep args and repo-root cwd under standard .base prefix (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/standard-base"
  _setup_base_prefix_repo "${_repo}" ".base"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base init --force 'two words'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/init.sh" "${_root}" --force 'two words'

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=2 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_failure 2
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update work when repo path and subtree prefix contain spaces (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/repo with space"
  _setup_base_prefix_repo "${_repo}" "docker/my vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/my vendor/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/my vendor/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/my vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/my vendor/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update fall back to .base when script/base/justfile.base is a regular copy (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/copied-module"
  _setup_base_prefix_repo "${_repo}" ".base"
  rm -f "${_repo}/script/base/justfile.base"
  cp /source/dist/script/base/justfile.base "${_repo}/script/base/justfile.base"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ -f "${_repo}/script/base/justfile.base" ]
  assert [ ! -L "${_repo}/script/base/justfile.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base init --force 'two words'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/init.sh" "${_root}" --force 'two words'

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=2 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_failure 2
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update work when repo path contains a single quote (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/repo's-dir"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=2 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_failure 2
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init, upgrade, and update fall back to .base and skip repo-root scripts when readlink fails (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/readlink-fail"
  _setup_base_prefix_repo "${_repo}" ".base"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  local _fake_bin="${BATS_TEST_TMPDIR}/readlink-fail-bin"
  mkdir -p "${_fake_bin}"
  printf '#!/usr/bin/env bash\nexit 1\n' > "${_fake_bin}/readlink"
  chmod +x "${_fake_bin}/readlink"
  local _decoy_q _s
  printf -v _decoy_q '%q' "${_repo}/.root_script_ran"
  for _s in init.sh upgrade.sh; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" %s >> %s\n' "${_s}" "${_decoy_q}" > "${_repo}/${_s}"
    chmod +x "${_repo}/${_s}"
  done

  rm -f "${_repo}/.base_dispatch_log" "${_repo}/.root_script_ran"
  run env PATH="${_fake_bin}:${PATH}" just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_success
  assert [ ! -e "${_repo}/.root_script_ran" ]
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log" "${_repo}/.root_script_ran"
  run env PATH="${_fake_bin}:${PATH}" bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_success
  assert [ ! -e "${_repo}/.root_script_ran" ]
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'

  rm -f "${_repo}/.base_dispatch_log" "${_repo}/.root_script_ran"
  run env PATH="${_fake_bin}:${PATH}" just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help
  assert_success
  assert [ ! -e "${_repo}/.root_script_ran" ]
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log" "${_repo}/.root_script_ran"
  run env PATH="${_fake_bin}:${PATH}" STUB_BASE_EXIT=1 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base update
  assert_success
  assert [ ! -e "${_repo}/.root_script_ran" ]
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check

  rm -f "${_repo}/.base_dispatch_log" "${_repo}/.root_script_ran"
  run env PATH="${_fake_bin}:${PATH}" STUB_BASE_EXIT=2 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update
  assert_failure 2
  assert [ ! -e "${_repo}/.root_script_ran" ]
  _assert_base_dispatch "${_repo}" "${_root}/.base/dist/script/base/upgrade.sh" "${_root}" --check
}

@test "just base init and upgrade propagate non-zero exit codes under a custom subtree prefix (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/custom-exit"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  local _root
  _root="$(cd -- "${_repo}" && pwd -P)"
  assert [ ! -e "${_repo}/.base" ]

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base init --help
  assert_failure 1
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/init.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=3 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base init --force
  assert_failure 3
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/init.sh" "${_root}" --force

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=1 just --justfile "${_repo}/justfile" --working-directory "${_repo}" base upgrade --help
  assert_failure 1
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --help

  rm -f "${_repo}/.base_dispatch_log"
  run env STUB_BASE_EXIT=4 bash -c 'cd "$1" && shift && exec just "$@"' _ "${_repo}/sub" base upgrade --to 'v1 2'
  assert_failure 4
  _assert_base_dispatch "${_repo}" "${_root}/docker/vendor/dist/script/base/upgrade.sh" "${_root}" --to 'v1 2'
}

@test "just base update refuses unknown arguments under a custom subtree prefix (#2548)" {
  local _repo="${BATS_TEST_TMPDIR}/custom-update-bad-arg"
  _setup_base_prefix_repo "${_repo}" "docker/vendor"
  assert [ ! -e "${_repo}/.base" ]

  local _bad
  for _bad in unknown-arg 'x -h'; do
    rm -f "${_repo}/.base_dispatch_log"
    run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update "${_bad}"
    assert_failure 1
    assert_output --partial "${_bad}"
    assert [ ! -e "${_repo}/.base_dispatch_log" ]
  done

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update --help extra
  assert_failure 1
  assert_output --partial "extra"
  assert [ ! -e "${_repo}/.base_dispatch_log" ]

  rm -f "${_repo}/.base_dispatch_log"
  run just --justfile "${_repo}/justfile" --working-directory "${_repo}" base update extra --help
  assert_failure 1
  assert_output --partial "extra"
  assert [ ! -e "${_repo}/.base_dispatch_log" ]
}
