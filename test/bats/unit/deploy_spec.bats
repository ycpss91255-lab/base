#!/usr/bin/env bats
#
# Tests for the self-contained field-deploy generator in
# dist/script/docker/lib/deploy.sh. The deploy model produces an output
# FOLDER run via a fully-resolved, self-contained docker compose (ADR-3
# amended by ADR-00000023): _resolve_deploy_version (image-identity stamp),
# _resolve_deploy_context (the conf-resolution shared with apply),
# _generate_resolved_compose (the resolved compose.yaml -- no variable
# interpolation, no setup.conf/.env dep, dev-host binds stripped, restart
# added, tunable-manifest paths bound, per-stage params carried),
# _generate_deploy_launcher (the thin up/down/logs deploy.sh), and
# _generate_deploy_bundle (the folder orchestrator; docker steps mocked via
# _dry_run_cmd, no real daemon). The tunable-manifest parser lives in its
# sibling deploy_manifest_spec.bats.
#
# why: With deploy_compose_spec.bats, covers the self-contained
# field-deploy generator (#832; ADR-3 amended by ADR-00000023). Deploy
# produces an output FOLDER run via a fully-resolved,
# self-contained `docker compose` (superseding the #497 raw
# `docker run` tar.xz): `_resolve_deploy_version` (the
# `<repo>:<stage>-<version>` image stamp), `_resolve_deploy_context` (the
# conf-resolution shared with apply), `_generate_resolved_compose` (the
# resolved `compose.yaml` -- no variable interpolation, no
# `setup.conf`/`.env` dependency, dev-host workspace bind stripped,
# `restart: unless-stopped` added, tunable-manifest paths bound, per-stage
# params carried, follows the stage for GUI/X11),
# `_generate_deploy_launcher` (the thin up/down/logs `deploy.sh`), and
# `_generate_deploy_bundle` (the folder orchestrator; docker/xz/cp steps
# mocked via `_dry_run_cmd`, no real daemon). Also covers `_setup_deploy`'s
# stage-eligibility guard (#841): the `--stage` a user names must satisfy
# `_is_deployable_stage` (PRD invariant 8 / ADR-00000023 sec.4), so the
# template-managed baseline, the legacy aliases and any `*-test` stage are
# refused before any build or bundle step.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/deploy_helper"

# ════════════════════════════════════════════════════════════════════
# _resolve_deploy_version -- the version-iteration-safe stamp for the
# image identity <repo>:<stage>-<version> (git describe --tags --always
# --dirty; `unknown` outside a git tree).
# ════════════════════════════════════════════════════════════════════

# why: version tag
@test "_resolve_deploy_version: returns the tag in a tagged git tree (field-deploy)" {
  local _d; _d="$(mktemp -d)"
  git -C "${_d}" init -q
  git -C "${_d}" config user.email t@t; git -C "${_d}" config user.name t
  : > "${_d}/f"; git -C "${_d}" add f; git -C "${_d}" commit -qm init
  git -C "${_d}" tag v1.2.3
  run _resolve_deploy_version "${_d}"
  assert_success
  assert_output "v1.2.3"
  rm -rf "${_d}"
}

# why: dirty stamp
@test "_resolve_deploy_version: appends -dirty when the tree has uncommitted changes (field-deploy)" {
  local _d; _d="$(mktemp -d)"
  git -C "${_d}" init -q
  git -C "${_d}" config user.email t@t; git -C "${_d}" config user.name t
  : > "${_d}/f"; git -C "${_d}" add f; git -C "${_d}" commit -qm init
  git -C "${_d}" tag v1.2.3
  echo change >> "${_d}/f"
  run _resolve_deploy_version "${_d}"
  assert_success
  assert_output "v1.2.3-dirty"
  rm -rf "${_d}"
}

# why: tagless `--always` fallback
@test "_resolve_deploy_version: falls back to the short commit SHA in a tagless clone (#844)" {
  # The middle branch of `git describe --tags --always --dirty`: a real repo
  # with commits but no tags, where --always is what keeps the stamp
  # meaningful. Without it describe fails and every untagged repo silently
  # deploys as 'unknown', collapsing the version-collision avoidance.
  local _d; _d="$(mktemp -d)"
  git -C "${_d}" init -q
  git -C "${_d}" config user.email t@t; git -C "${_d}" config user.name t
  : > "${_d}/f"; git -C "${_d}" add f; git -C "${_d}" commit -qm init
  run _resolve_deploy_version "${_d}"
  assert_success
  refute_output "unknown"
  refute_output ""
  assert_output --regexp '^[0-9a-f]{7,}$'
  rm -rf "${_d}"
}

# why: non-git fallback
@test "_resolve_deploy_version: degrades to 'unknown' outside a git tree (field-deploy)" {
  local _d; _d="$(mktemp -d)"
  run _resolve_deploy_version "${_d}"
  assert_success
  assert_output "unknown"
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _resolve_deploy_context -- the conf-resolution layer shared by both apply
# and the deploy generator. Loads setup.conf sections and resolves the
# docker/build scalars + list strings into one record.
# ════════════════════════════════════════════════════════════════════

# why: full resolution
@test "_resolve_deploy_context: resolves scalars + list strings from setup.conf (#506)" {
  local _d; _d="$(mktemp -d)"
  # Array-of-tables blocks ([[network.ports]], [[devices]]) must come last:
  # in TOML every key after such a header belongs to that block, not to the
  # [table] it replaced.
  _write_conf "${_d}" \
    "[deploy]" 'gpu_mode = "force"' "gpu_count = 2" \
    'gpu_capabilities = "gpu compute"' 'gpu_runtime = "nvidia"' \
    "[network]" 'mode = "bridge"' 'ipc = "private"' 'network_name = "mynet"' \
    "[security]" "privileged = true" \
    "[environment]" 'env_1 = "FOO=bar"' \
    "[resources]" 'shm_size = "256m"' \
    "[lifecycle]" 'restart = "on-failure"' \
    "[[network.ports]]" 'host = "8080"' 'container = "80"' \
    "[[devices]]" 'path = "/dev/ttyUSB0"'
  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[gpu_mode]}" "force"
  assert_equal "${_ctx[gpu_count]}" "2"
  assert_equal "${_ctx[gpu_caps]}" "gpu compute"
  assert_equal "${_ctx[gpu_runtime_mode]}" "nvidia"
  assert_equal "${_ctx[net_mode]}" "bridge"
  assert_equal "${_ctx[ipc_mode]}" "private"
  assert_equal "${_ctx[network_name]}" "mynet"
  assert_equal "${_ctx[privileged]}" "true"
  assert_equal "${_ctx[devices_str]}" "/dev/ttyUSB0"
  assert_equal "${_ctx[env_str]}" "FOO=bar"
  assert_equal "${_ctx[ports_str]}" "8080:80"
  assert_equal "${_ctx[shm_size]}" "256m"
  assert_equal "${_ctx[restart_policy]}" "on-failure"
  rm -rf "${_d}"
}

# why: template-merged defaults
@test "_resolve_deploy_context: applies effective defaults for a minimal repo conf (#506)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[image_name]" 'name = "placeholder"'
  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[gpu_mode]}" "auto"
  assert_equal "${_ctx[gpu_count]}" "all"
  assert_equal "${_ctx[gpu_runtime_mode]}" "auto"
  assert_equal "${_ctx[gui_mode]}" "auto"
  assert_equal "${_ctx[net_mode]}" "host"
  assert_equal "${_ctx[ipc_mode]}" "host"
  assert_equal "${_ctx[pid_mode]}" "private"
  assert_equal "${_ctx[privileged]}" "false"
  # The template ships `restart = unless-stopped`; a conf hand-stripped of
  # the key still resolves to that same default.
  assert_equal "${_ctx[restart_policy]}" "unless-stopped"
  rm -rf "${_d}"
}

@test "_resolve_deploy_context: a missing [lifecycle] restart falls back to the shipped default (#840)" {
  local _d; _d="$(mktemp -d)"
  # Hand-stripped conf -> the template's own default, not an empty policy.
  _write_conf "${_d}" "[image_name]" 'name = "placeholder"'
  local -A _absent=()
  _resolve_deploy_context "${_d}" _absent
  assert_equal "${_absent[restart_policy]}" "unless-stopped"
  # An explicitly configured value is honoured verbatim.
  # `no` is a docker restart-policy literal, not a TOML boolean, so it is a
  # quoted string.
  _write_conf "${_d}" "[lifecycle]" 'restart = "no"'
  local -A _explicit=()
  _resolve_deploy_context "${_d}" _explicit
  assert_equal "${_explicit[restart_policy]}" "no"
  rm -rf "${_d}"
}

@test "_resolve_deploy_context: builds the WATCHDOG_* env block from [lifecycle] watchdog_* (#840)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[lifecycle]" 'watchdog_check = "pgrep -f my_node"' \
    "watchdog_interval = 30" 'watchdog_on_fail = "restart"'
  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[watchdog_env_str]}" \
    $'WATCHDOG_CHECK=pgrep -f my_node\nWATCHDOG_INTERVAL=30\nWATCHDOG_ON_FAIL=restart'
  rm -rf "${_d}"
}

# why: legacy alias
@test "_resolve_deploy_context: legacy [deploy] runtime alias resolves gpu_runtime_mode (#506/#481)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'runtime = "nvidia"'
  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[gpu_runtime_mode]}" "nvidia"
  rm -rf "${_d}"
}

# why: dri auto
@test "_resolve_deploy_context: dri_groups auto resolves host GIDs via the SETUP_DETECT_DRI_GROUPS operator override (#506/#496)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'dri_groups = "auto"'
  local -A _ctx=()
  SETUP_DETECT_DRI_GROUPS="44 110" _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[dri_groups_str]}" "44 110"
  rm -rf "${_d}"
}

# why: dri off
@test "_resolve_deploy_context: dri_groups off yields empty (#506/#496)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'dri_groups = "off"'
  local -A _ctx=()
  SETUP_DETECT_DRI_GROUPS="44 110" _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[dri_groups_str]}" ""
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _generate_deploy_launcher -- the thin up/down/logs deploy.sh.
# No inlined docker flags; loads the image + drives compose. chmod +x,
# ShellCheck-clean.
# ════════════════════════════════════════════════════════════════════

# why: launcher shape
@test "_generate_deploy_launcher: writes an executable up/down/logs launcher (#832)" {
  local _d; _d="$(mktemp -d)"
  local _out="${_d}/deploy.sh"
  _generate_deploy_launcher "${_out}" runtime
  [ -x "${_out}" ]
  run cat "${_out}"
  assert_output --partial "/usr/bin/env bash"
  assert_output --partial "set -euo pipefail"
  assert_output --partial "docker load"
  assert_output --partial "docker compose up -d"
  assert_output --partial "docker compose down"
  assert_output --partial "docker compose logs"
  # No inlined docker run flags (the compose carries everything).
  refute_output --partial "docker run"
  rm -rf "${_d}"
}

# why: no-arg default up
@test "_generate_deploy_launcher: a no-arg invocation defaults to up without a set -e early exit (#832)" {
  # Regression: the launcher runs under `set -euo pipefail`; a `[[ $# -gt 0 ]]
  # && shift` guard returns non-zero on the no-arg (default `up`) path and
  # would abort before compose. Prove no-arg reaches `compose up -d`.
  local _d; _d="$(mktemp -d)"
  local _bundle="${_d}/bundle"; mkdir -p "${_bundle}"
  _generate_deploy_launcher "${_bundle}/deploy.sh" runtime
  local _shim="${_d}/bin"; mkdir -p "${_shim}"
  cat > "${_shim}/docker" <<'SH'
#!/usr/bin/env bash
printf 'docker %s\n' "$*" >> "${DOCKER_LOG}"
exit 0
SH
  chmod +x "${_shim}/docker"
  export DOCKER_LOG="${_d}/log"
  export PATH="${_shim}:${PATH}"
  # No image.tar.xz -> load is skipped; no args -> defaults to up.
  run bash "${_bundle}/deploy.sh"
  assert_success
  run cat "${_d}/log"
  assert_output --partial "docker compose up -d"
  rm -rf "${_d}"
}

# why: shellcheck-clean output
@test "_generate_deploy_launcher: generated launcher is ShellCheck-clean (#832)" {
  # Optional on purpose: shellcheck is a capability of the TOOLING
  # IMAGE, not an artifact of this repo, so a pinned TEST_TOOLS_IMAGE
  # without it can only decline to look. Losing it from the image is
  # covered fail-closed instead: template_spec asserts the final stage
  # COPYs the binary in.
  command -v shellcheck >/dev/null 2>&1 \
    || skip "this test-tools image has no shellcheck (older pinned TEST_TOOLS_IMAGE); the COPY that installs it is pinned in template_spec"
  local _d; _d="$(mktemp -d)"
  local _out="${_d}/deploy.sh"
  _generate_deploy_launcher "${_out}" runtime
  run shellcheck "${_out}"
  assert_success
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _collect_config_components / _bake_config_copy -- the deploy half of
# the config/<component>/ channel, generalised over the component name.
#
# One derivation feeds BOTH halves: the dev bind in setup_cmd.sh and the
# COPY bake here read the same `config/*/` glob, so a repo can never be
# mounted in dev and left unbaked at deploy (PRD invariant 8's "opposite
# means" only holds if the two agree on the population).
# ════════════════════════════════════════════════════════════════════

# why: component population
@test "_collect_config_components: names every config/*/ dir, sorted" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/ros1_bridge" "${_d}/config/realsense" "${_d}/config/shell"
  local -a _got=()
  _collect_config_components "${_d}" _got
  [[ "${_got[*]}" == "realsense ros1_bridge shell" ]]
  rm -rf "${_d}"
}

# why: dir-only discriminator
@test "_collect_config_components: skips files and hidden entries" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense"
  : > "${_d}/config/params_ether.yaml"
  : > "${_d}/config/.gitkeep"
  mkdir -p "${_d}/config/.hidden"
  local -a _got=()
  _collect_config_components "${_d}" _got
  [[ "${_got[*]}" == "realsense" ]]
  rm -rf "${_d}"
}

# why: empty population
@test "_collect_config_components: empty result on a repo with no config/" {
  local _d; _d="$(mktemp -d)"
  local -a _got=(stale)
  _collect_config_components "${_d}" _got
  (( ${#_got[@]} == 0 ))
  rm -rf "${_d}"
}

# why: config COPY bake
@test "_bake_config_copy: splices COPY config/<component> into the target stage (#506/#504/#1000)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense"
  cat > "${_d}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM devel AS runtime
CMD ["/app"]
DOCK
  _bake_config_copy "${_d}/Dockerfile" "runtime" "${_d}/out" "${_d}"
  run cat "${_d}/out"
  assert_output --partial "COPY config/realsense /opt/app/config/realsense"
  local _from _copy _cmd
  _from="$(grep -n 'AS runtime' "${_d}/out" | head -1 | cut -d: -f1)"
  _copy="$(grep -n 'COPY config/realsense' "${_d}/out" | head -1 | cut -d: -f1)"
  _cmd="$(grep -n 'CMD' "${_d}/out" | head -1 | cut -d: -f1)"
  (( _from < _copy )) && (( _copy < _cmd ))
  rm -rf "${_d}"
}

# why: in-place bake
@test "_bake_config_copy: handles src == out in place (#506/#504/#1000)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense"
  cat > "${_d}/Dockerfile" <<'DOCK'
FROM scratch AS runtime
CMD ["/app"]
DOCK
  _bake_config_copy "${_d}/Dockerfile" "runtime" "${_d}/Dockerfile" "${_d}"
  run cat "${_d}/Dockerfile"
  assert_output --partial "COPY config/realsense /opt/app/config/realsense"
  assert_output --partial "FROM scratch AS runtime"
  rm -rf "${_d}"
}

# why: per-component target
@test "_bake_config_copy: bakes every component to its own destination (#1000)" {
  # Two components, two COPY lines, two distinct targets. The old code
  # had ONE hardcoded COPY into ONE destination, so a second component
  # had nowhere to go; the derivation <root>/<dirname> gives each its own
  # and, being a function of a sibling's name, can never collide.
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense" "${_d}/config/ros1_bridge"
  printf 'FROM scratch AS runtime\nCMD ["/app"]\n' > "${_d}/Dockerfile"
  _bake_config_copy "${_d}/Dockerfile" "runtime" "${_d}/out" "${_d}"
  run cat "${_d}/out"
  assert_output --partial "COPY config/realsense /opt/app/config/realsense"
  assert_output --partial "COPY config/ros1_bridge /opt/app/config/ros1_bridge"
  rm -rf "${_d}"
}

# why: no name list
@test "_bake_config_copy: bakes config/shell and config/pip too (#1000)" {
  # Same decision as the dev-bind half, pinned on the deploy side so the
  # two cannot drift apart: no name list, so the two build-time dirs come
  # along. They land at /opt/app/config/<x>, which nothing in the image
  # reads, and their build-time use (/tmp/config, deleted in the same RUN)
  # is over before the field container exists.
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/shell" "${_d}/config/pip"
  printf 'FROM scratch AS runtime\nCMD ["/app"]\n' > "${_d}/Dockerfile"
  _bake_config_copy "${_d}/Dockerfile" "runtime" "${_d}/out" "${_d}"
  run cat "${_d}/out"
  assert_output --partial "COPY config/shell /opt/app/config/shell"
  assert_output --partial "COPY config/pip /opt/app/config/pip"
  rm -rf "${_d}"
}

# why: nothing-to-bake
@test "_bake_config_copy: returns 1 and writes nothing when no component dir exists (#1000)" {
  # The "nothing to bake" non-result, matching its sibling
  # _generate_runtime_dockerfile: return 1, leave <out> alone, and let the
  # caller keep building from the plain Dockerfile. The guard is not
  # widened to fail-open -- the caller reports the empty case out loud.
  local _d; _d="$(mktemp -d)"
  printf 'FROM scratch AS runtime\nCMD ["/app"]\n' > "${_d}/Dockerfile"
  run _bake_config_copy "${_d}/Dockerfile" "runtime" "${_d}/out" "${_d}"
  assert_failure
  refute [ -e "${_d}/out" ]
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _collect_preset_selectors / the selector half of _report_config_components
# -- how a repo says WHICH of its curated presets is the one it bakes
# (ADR-00000030).
#
# The population is derived, never listed: a selector is a repo-root
# SYMLINK whose link text names a path under config/. That is what
# separates it from base's own root symlinks (justfile, .hadolint.yaml ->
# .base/...), and it needs no filename convention to do it. The collector
# reports what the tree claims; deciding whether the claim resolves is the
# reporter's job, because a dangling selector is a docker build that dies
# on COPY with a message naming neither the symlink nor the preset.
# ════════════════════════════════════════════════════════════════════

# why: selector derivation
@test "_collect_preset_selectors: a root symlink into config/ is a selector, other root symlinks are not (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense/yaml" "${_d}/.base/script/docker"
  : > "${_d}/config/realsense/yaml/none.yaml"
  : > "${_d}/.base/script/docker/justfile"
  ln -s config/realsense/yaml/none.yaml "${_d}/camera.yaml"
  ln -s .base/script/docker/justfile "${_d}/justfile"
  : > "${_d}/README.md"
  local -a _names=() _targets=()
  _collect_preset_selectors "${_d}" _names _targets
  [[ "${_names[*]}" == "camera.yaml" ]]
  [[ "${_targets[*]}" == "config/realsense/yaml/none.yaml" ]]
  rm -rf "${_d}"
}

# why: dangling is collected, not hidden
@test "_collect_preset_selectors: collects a selector whose target does not exist (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense/yaml"
  ln -s config/realsense/yaml/gone.yaml "${_d}/camera.yaml"
  local -a _names=() _targets=()
  _collect_preset_selectors "${_d}" _names _targets
  [[ "${_names[*]}" == "camera.yaml" ]]
  rm -rf "${_d}"
}

# why: link-text normalisation
@test "_collect_preset_selectors: a ./-prefixed link text is the same selector (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/jetson"
  : > "${_d}/config/jetson/agx-orin-emmc.yaml"
  ln -s ./config/jetson/agx-orin-emmc.yaml "${_d}/jetson.yaml"
  local -a _names=() _targets=()
  _collect_preset_selectors "${_d}" _names _targets
  [[ "${_targets[*]}" == "config/jetson/agx-orin-emmc.yaml" ]]
  rm -rf "${_d}"
}

# why: empty population
@test "_collect_preset_selectors: a repo with no selector yields nothing (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/ros1_bridge"
  : > "${_d}/config/ros1_bridge/demo_bridge.yaml"
  local -a _names=(stale) _targets=(stale)
  _collect_preset_selectors "${_d}" _names _targets
  (( ${#_names[@]} == 0 ))
  (( ${#_targets[@]} == 0 ))
  rm -rf "${_d}"
}

# why: which preset is live
@test "_report_config_components: states which preset each selector currently selects (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense/yaml"
  : > "${_d}/config/realsense/yaml/none.yaml"
  ln -s config/realsense/yaml/none.yaml "${_d}/camera.yaml"
  LOG_FORMAT=json run _report_config_components "${_d}" realsense
  assert_output --partial '"body":"config_preset_selected"'
  assert_output --partial 'camera.yaml -> config/realsense/yaml/none.yaml'
  rm -rf "${_d}"
}

# why: dangling selector named
@test "_report_config_components: WARNs a selector whose preset is missing (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense/yaml"
  ln -s config/realsense/yaml/gone.yaml "${_d}/camera.yaml"
  LOG_FORMAT=json run _report_config_components "${_d}" realsense
  assert_output --partial '"body":"config_preset_dangling"'
  assert_output --partial 'camera.yaml'
  rm -rf "${_d}"
}

# why: silence when there is no selector
@test "_report_config_components: says nothing about presets when the repo has no selector (#826)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}/config/realsense"
  LOG_FORMAT=json run _report_config_components "${_d}" realsense
  refute_output --partial 'config_preset_selected'
  refute_output --partial 'config_preset_dangling'
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _generate_deploy_bundle -- the folder orchestrator. Docker / xz /
# cp steps run through _dry_run_cmd, so DRY_RUN=true asserts the plan
# without a real daemon.
# ════════════════════════════════════════════════════════════════════

_write_deploy_repo() {
  local _dir="${1}"
  mkdir -p "${_dir}"
  printf '%s\n' "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[environment]" 'env_1 = "ROS_DOMAIN_ID=42"' \
    "[security]" "privileged = true" > "${_dir}/setup.toml"
  cat > "${_dir}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM devel AS runtime
CMD ["/app"]
DOCK
}

# why: bundle plan
@test "_generate_deploy_bundle: dry-run plans build (versioned image) + save + xz + install (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  local _out_dir="${_d}/deploy/out"
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_d}" "runtime" "${_out_dir}"
  unset DRY_RUN
  assert_success
  # Image tagged <repo>:<stage>-<version> (version from git describe;
  # `unknown` outside a git tree here).
  assert_output --partial "docker build --target runtime"
  assert_output --partial ":runtime-"
  assert_output --partial "docker save"
  assert_output --partial "xz -f"
  assert_output --partial "mkdir -p ${_out_dir}"
  assert_output --partial "cp -a"
  # No tar.xz single-file bundle anymore.
  refute_output --partial "-cJf"
  rm -rf "${_d}"
}

# Run _generate_deploy_bundle for repo ${1} with mktemp stubbed to give no
# usable directory (${2}: `fail` = non-zero exit, `empty` = exit 0 and no
# output). Call it only after the test's own _write_deploy_repo, so the
# stubs cover the bundle step alone; right after `run`, mktemp and mkdir
# are removed and the original _dry_run_cmd is restored.
# mkdir records its arguments one per line in ${3}; at the first argument
# under /config it stops and returns 0 without creating anything (never
# create under /), otherwise it runs for real.
# _dry_run_cmd runs only mkdir (docker/xz/cp are no-ops), so a success
# creates the output dir and a regressed empty work dir never copies `/.`.
# No DRY_RUN: a dry run never creates the output dir, so its absence would
# not tell an abort from a success.
_mktemp_abort_case() {
  local _repo="${1}" _mode="${2}" _calls="${3}"
  local _orig_dry_run; _orig_dry_run="$(declare -f _dry_run_cmd)"
  : > "${_calls}"
  case "${_mode}" in
    fail)  mktemp() { return 1; } ;;
    empty) mktemp() { return 0; } ;;
  esac
  mkdir() {
    local _a
    for _a in "$@"; do
      printf '%s\n' "${_a}" >> "${_calls}"
      [[ "${_a}" == /config* ]] && return 0
    done
    command mkdir "$@"
  }
  _dry_run_cmd() {
    [[ "${1}" == mkdir ]] || return 0
    "$@"
  }
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_repo}" "runtime" "${_repo}/deploy/out"
  unset -f mktemp mkdir _dry_run_cmd
  eval "${_orig_dry_run}"
}

# Assert the abort contract after _mktemp_abort_case for repo ${1} with
# mkdir log ${2}. It checks the safety property, not a call count: a failed
# run with the logged reason, no mkdir argument under /config, and the
# output dir never created.
_assert_mktemp_aborted() {
  local _repo="${1}" _calls="${2}"
  assert_failure
  assert_output --partial "cannot create a temporary directory"
  run grep -c '^/config' "${_calls}"
  assert_output "0"
  [[ ! -e "${_repo}/deploy/out" ]]
}

# why: a failed mktemp must abort before any path is built from an empty dir
@test "_generate_deploy_bundle: aborts and writes nothing when mktemp -d fails (base#1652)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  local _calls="${_d}.mkdir-calls"
  _mktemp_abort_case "${_d}" fail "${_calls}"
  _assert_mktemp_aborted "${_d}" "${_calls}"
  rm -rf "${_d}" "${_calls}"
}

# why: mktemp can exit 0 yet print nothing; an empty work dir must abort too
@test "_generate_deploy_bundle: aborts and writes nothing when mktemp -d prints nothing (base#1657)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  local _calls="${_d}.mkdir-calls"
  _mktemp_abort_case "${_d}" empty "${_calls}"
  _assert_mktemp_aborted "${_d}" "${_calls}"
  rm -rf "${_d}" "${_calls}"
}

# why: a signal must not leak the bundle work dir
@test "_generate_deploy_bundle: SIGTERM mid-build removes the work dir (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/tmp"
  local _marker="${_d}/building"
  # Child bash so the signal is real and bats' own trap stays untouched.
  MARKER="${_marker}" TMPDIR="${_d}/tmp" bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    _dry_run_cmd() {
      if [[ "$1 $2" == "docker build" ]]; then
        : > "$MARKER"
        sleep 30
      fi
    }
    SETUP_DETECT_DRI_GROUPS="" _generate_deploy_bundle "$1" runtime "$1/deploy/out"
  ' _ "${_d}" >/dev/null 2>&1 &
  local _pid=$!
  # Dependency-free wait for the build step to start (bounded, 10s).
  local _i
  for _i in $(seq 1 100); do
    [[ -e "${_marker}" ]] && break
    sleep 0.1
  done
  [[ -e "${_marker}" ]]
  kill -TERM "${_pid}"
  local _status=0
  wait "${_pid}" || _status=$?
  assert_equal "${_status}" "143"
  # Nothing left in the isolated TMPDIR.
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

# why: env-bake build
@test "_generate_deploy_bundle: dry-run builds from the baked Dockerfile when [environment] is set (#832/#503)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_d}" "runtime" "${_d}/deploy/out"
  unset DRY_RUN
  assert_success
  assert_output --partial "Dockerfile.deploy"
  rm -rf "${_d}"
}

# why: tunable extract
@test "_generate_deploy_bundle: dry-run plans a docker cp per tunable-manifest path (#833)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/config/camera"
  printf '%s\n' "[runtime]" "/camera_config.yaml" > "${_d}/config/camera/deploy.manifest"
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_d}" "runtime" "${_d}/deploy/out"
  unset DRY_RUN
  assert_success
  assert_output --partial "docker create"
  assert_output --partial "docker cp"
  assert_output --partial ":/camera_config.yaml"
  rm -rf "${_d}"
}

# why: fail-loud guard
@test "_generate_deploy_bundle: a malformed manifest fails loud before building (#833)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/config/camera"
  printf '%s\n' "[runtime]" "not-absolute" > "${_d}/config/camera/deploy.manifest"
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_d}" "runtime" "${_d}/deploy/out"
  unset DRY_RUN
  assert_failure
  refute_output --partial "docker build"
  rm -rf "${_d}"
}

# why: missing baked default
@test "_generate_deploy_bundle: fails loud when the image bakes no file at a declared tunable path (#833)" {
  # The baked-default + mount-wins model requires the image to bake a FILE at
  # each manifest path; a bind whose target is missing fails at up with a
  # cryptic runc mount error. Prove the generator catches it at build time
  # with a clear message. docker cp is shimmed to fail (image lacks the path).
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/config/camera"
  printf '%s\n' "[runtime]" "/etc/app/missing.yaml" \
    > "${_d}/config/camera/deploy.manifest"
  local _shim="${_d}/bin"; mkdir -p "${_shim}"
  cat > "${_shim}/docker" <<'SH'
#!/usr/bin/env bash
case "$1" in
  save) shift; while [[ $# -gt 0 ]]; do [[ "$1" == "-o" ]] && : > "$2"; shift; done; exit 0 ;;
  cp) exit 1 ;;   # image bakes no file at the declared path
  *) exit 0 ;;
esac
SH
  chmod +x "${_shim}/docker"
  cat > "${_shim}/xz" <<'SH'
#!/usr/bin/env bash
_f=""; for _a in "$@"; do _f="${_a}"; done
[[ -f "${_f}" ]] && mv "${_f}" "${_f}.xz"; exit 0
SH
  chmod +x "${_shim}/xz"
  export PATH="${_shim}:${PATH}"
  # Real run (not DRY_RUN) so the extraction + existence check actually fire.
  SETUP_DETECT_DRI_GROUPS="" run _generate_deploy_bundle "${_d}" "runtime" "${_d}/deploy/out"
  assert_failure
  assert_output --partial "bakes no file"
  assert_output --partial "/etc/app/missing.yaml"
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _setup_deploy -- the `setup.sh deploy` subcommand: resolved-compose
# preview + confirmation + _generate_deploy_bundle (folder output).
# ════════════════════════════════════════════════════════════════════

# why: deploy dry-run
@test "_setup_deploy: --dry-run previews the resolved compose + prints the build plan (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_success
  assert_output --partial "deploy plan: stage=runtime"
  assert_output --partial "resolved compose.yaml to be generated"
  assert_output --partial "restart: unless-stopped"
  assert_output --partial "docker build --target runtime"
  assert_output --partial "docker save"
  rm -rf "${_d}"
}

# why: preview matches the bundle
@test "_setup_deploy: the preview shows each tunable bind at its declared access (#870)" {
  # The preview is what the operator reviews before agreeing to build, so it
  # has to carry the same access modes the generated bundle will.
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/config/app_cfg"
  printf '%s\n' "[runtime]" "/etc/app/host.yaml" "/var/lib/app/calib.yaml rw" \
    > "${_d}/config/app_cfg/deploy.manifest"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_success
  assert_output --partial "- ./config/host.yaml:/etc/app/host.yaml:ro"
  assert_output --partial "- ./config/calib.yaml:/var/lib/app/calib.yaml:rw"
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# setup.local.toml and the field bundle (PRD invariant: an artifact
# built for the field must not silently depend on a config layer that is
# not under version control)
#
# The refusal is the default because the failure it prevents is silent and
# remote: a bundle whose values came from a gitignored file cannot be
# reproduced from a clean checkout, and nothing about the bundle would say
# so. The escape hatch exists because there are legitimate one-off field
# builds; what it must never be is quiet.
# ════════════════════════════════════════════════════════════════════

@test "_setup_deploy: refuses while setup.local.toml is present (#893)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  printf '[gui]\nmode = "force"\n' > "${_d}/setup.local.toml"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_failure
  assert_output --partial "setup.local.toml"
  assert_output --partial "gui"
  assert_output --partial "--allow-local-override"
  rm -rf "${_d}"
}

@test "_setup_deploy: --allow-local-override proceeds and says what it accepted (#893)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  printf '[gui]\nmode = "force"\n' > "${_d}/setup.local.toml"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run \
    --allow-local-override
  assert_success
  assert_output --partial "deploy plan: stage=runtime"
  assert_output --partial "setup.local.toml"
  rm -rf "${_d}"
}

# why: The refusal reads `_setup_conf_local_sections`, and a local layer
# whose ONLY contribution is an array declared with no entries emits no
# `--kv` row -- there is no entry to emit. It still changes the effective
# configuration: `args = []` replaces the lower layer's list with nothing
# (ADR-00000037's zero-entry amendment), so the template's three build
# args resolve to zero. The refusal therefore did not fire, and a bundle
# built from that clear came from untracked configuration with nothing in
# its README naming the section -- the exact failure this gate exists to
# prevent, reached by the one spelling the gate could not see. Driven
# through the real `_setup_deploy`, because the accessor's answer is only
# a defect at this caller.
@test "_setup_deploy: refuses while the local layer's only entry is an emptied array (base#1148)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  printf '[build]\nargs = []\n' > "${_d}/setup.local.toml"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_failure
  assert_output --partial "setup.local.toml"
  assert_output --partial "build"
  assert_output --partial "--allow-local-override"
  rm -rf "${_d}"
}

@test "_setup_deploy: no refusal when there is no local override (#893)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_success
  refute_output --partial "setup.local.toml"
  rm -rf "${_d}"
}

@test "_render_deploy_readme: records the untracked sections a bundle was built from (#893)" {
  local _d; _d="$(mktemp -d)"
  _render_deploy_readme "${_d}/README" myrepo runtime myrepo:runtime-v1 "gui network"
  run cat "${_d}/README"
  assert_success
  assert_output --partial "setup.local.toml"
  assert_output --partial "gui, network"
  rm -rf "${_d}"
}

@test "_render_deploy_readme: says nothing about local overrides when there were none (#893)" {
  local _d; _d="$(mktemp -d)"
  _render_deploy_readme "${_d}/README" myrepo runtime myrepo:runtime-v1 ""
  run cat "${_d}/README"
  assert_success
  refute_output --partial "setup.local.toml"
  rm -rf "${_d}"
}

@test "_generate_deploy_bundle: hands the untracked sections to the bundle README (#893)" {
  # The generator, not the subcommand, is what puts the record in the
  # artifact -- so the record survives any other entry point into a bundle.
  # Probed at the seam because the bundle is only assembled for real when
  # docker runs, and this suite never invokes a daemon.
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  printf '[gui]\nmode = "force"\n[network]\nmode = "bridge"\n' \
    > "${_d}/setup.local.toml"
  README_PROBE="${_d}/readme-sections"
  _render_deploy_readme() { printf '%s\n' "${5-}" > "${README_PROBE}"; : > "${1}"; }
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" _generate_deploy_bundle "${_d}" "runtime" "${_d}/out"
  unset DRY_RUN
  run cat "${README_PROBE}"
  assert_success
  assert_output "gui network"
  rm -rf "${_d}"
}

# why: non-tty refuse
@test "_setup_deploy: refuses in a non-interactive shell without -y (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}"
  assert_failure
  assert_output --partial "non-interactive shell"
  rm -rf "${_d}"
}

# why: no-Dockerfile guard
@test "_setup_deploy: errors when the repo has no Dockerfile (#832)" {
  local _d; _d="$(mktemp -d)"
  mkdir -p "${_d}"
  printf '%s\n' "[deploy]" 'gpu_mode = "off"' > "${_d}/setup.toml"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --dry-run
  assert_failure
  assert_output --partial "no Dockerfile"
  rm -rf "${_d}"
}

# why: arg validation
@test "_setup_deploy: rejects an unknown flag (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --bogus
  assert_failure
  rm -rf "${_d}"
}

# why: stage select
@test "_setup_deploy: --stage selects the target stage (#832/#841)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  # A second deployable stage, so the assertion proves --stage steers the
  # build target rather than re-asserting the `runtime` default.
  printf '%s\n' "FROM runtime AS field" 'CMD ["/app"]' >> "${_d}/Dockerfile"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --stage field --dry-run
  assert_success
  assert_output --partial "deploy plan: stage=field"
  assert_output --partial "docker build --target field"
  rm -rf "${_d}"
}

# ── Stage eligibility: `deployable = not devel and not *-test` ──────────
# (ADR-00000023 sec.4 / PRD invariant 8), enforced in _setup_deploy via
# the shared _is_deployable_stage predicate.

# why: stage eligibility (baseline)
@test "_setup_deploy: refuses a template-baseline stage (#841)" {
  local _d _s
  for _s in sys devel-base devel devel-test runtime-test test-tools-stage; do
    _d="$(mktemp -d)"
    _write_deploy_repo "${_d}"
    SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --stage "${_s}" --dry-run
    assert_failure
    assert_output --partial "not a deployable stage"
    assert_output --partial "${_s}"
    refute_output --partial "docker build"
    rm -rf "${_d}"
  done
}

# why: stage eligibility (legacy alias)
@test "_setup_deploy: refuses a legacy baseline alias (#841)" {
  local _d _s
  for _s in base test; do
    _d="$(mktemp -d)"
    _write_deploy_repo "${_d}"
    SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --stage "${_s}" --dry-run
    assert_failure
    assert_output --partial "not a deployable stage"
    refute_output --partial "docker build"
    rm -rf "${_d}"
  done
}

# why: stage eligibility (*-test)
@test "_setup_deploy: refuses a downstream-shaped <x>-test stage (#841)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  printf '%s\n' "FROM runtime AS field-test" 'CMD ["/run-tests"]' >> "${_d}/Dockerfile"
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --stage field-test --dry-run
  assert_failure
  assert_output --partial "not a deployable stage"
  refute_output --partial "docker build"
  rm -rf "${_d}"
}

# why: guard fires before build
@test "_setup_deploy: a refused stage writes no bundle even with -y (#841)" {
  # -y skips the confirmation prompt, so this is the shape that would have
  # produced a real field bundle from a devel image. The guard must fire
  # before any build / bundle step.
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  export DRY_RUN=true
  SETUP_DETECT_DRI_GROUPS="" run _setup_deploy --base-path "${_d}" --stage devel -y
  unset DRY_RUN
  assert_failure
  refute_output --partial "docker build"
  refute_output --partial "docker save"
  refute [ -d "${_d}/deploy" ]
  rm -rf "${_d}"
}

# why: dispatch wiring
@test "main deploy routes to _setup_deploy (#832 dispatch)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  SETUP_DETECT_DRI_GROUPS="" run main deploy --base-path "${_d}" --dry-run
  assert_success
  assert_output --partial "deploy plan: stage=runtime"
  rm -rf "${_d}"
}

@test "_resolve_deploy_context: warns when the legacy [deploy] runtime key is present but shadowed (#876)" {
  # Same rule the per-stage layer follows: gpu_runtime is authoritative,
  # and the deprecated key is reported whenever it is still in the conf
  # -- otherwise a half-finished migration is invisible on both paths.
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_runtime = "off"' 'runtime = "nvidia"'
  local -A _ctx=()
  LOG_FORMAT=json run _resolve_deploy_context "${_d}" _ctx
  assert_success
  assert_output --partial '"body":"conf_runtime_key_deprecated"'
  _resolve_deploy_context "${_d}" _ctx
  assert_equal "${_ctx[gpu_runtime_mode]}" "off"
  rm -rf "${_d}"
}

# ════════════════════════════════════════════════════════════════════
# _deploy_work_dir_safe -- the work-dir rm guard (base#1661)
# ════════════════════════════════════════════════════════════════════

# why: guard accepts only a real child of the temp root
@test "_deploy_work_dir_safe: a child of TMPDIR is accepted (base#1661)" {
  TMPDIR=/var/tmpx run _deploy_work_dir_safe /var/tmpx/deploy.abc
  assert_success
}

# why: empty value must never reach rm
@test "_deploy_work_dir_safe: an empty path is refused (base#1661)" {
  TMPDIR=/var/tmpx run _deploy_work_dir_safe ""
  assert_failure
  TMPDIR=/var/tmpx run _deploy_work_dir_safe
  assert_failure
}

# why: the temp root itself is not a work dir
@test "_deploy_work_dir_safe: the temp root itself is refused, with or without slashes (base#1661)" {
  local _p
  for _p in /var/tmpx /var/tmpx/ /var/tmpx// ; do
    TMPDIR=/var/tmpx run _deploy_work_dir_safe "${_p}"
    assert_failure
  done
}

# why: dot-dot escapes the root
@test "_deploy_work_dir_safe: a '..' segment is refused (base#1661)" {
  local _p
  for _p in /var/tmpx/a/../b /var/tmpx/.. /var/tmpx/../etc ; do
    TMPDIR=/var/tmpx run _deploy_work_dir_safe "${_p}"
    assert_failure
  done
}

# why: prefix must match on a path boundary and TMPDIR may end in '/'
@test "_deploy_work_dir_safe: sibling prefix and relative paths are refused; trailing-slash TMPDIR works (base#1661)" {
  TMPDIR=/var/tmpx run _deploy_work_dir_safe /var/tmpx-other/d
  assert_failure
  TMPDIR=/var/tmpx run _deploy_work_dir_safe relative/dir
  assert_failure
  TMPDIR=/var/tmpx/// run _deploy_work_dir_safe /var/tmpx/deploy.abc
  assert_success
}

# base#1662 helper: run _generate_deploy_bundle in a child bash with an isolated
# TMPDIR. $1 = repo dir, $2 = child preamble (traps, set -e, stubs).
_run_deploy_child_1662() {
  local _d="$1" _pre="$2"
  mkdir -p "${_d}/tmp"
  PRE="${_pre}" POST="${3:-}" TMPDIR="${_d}/tmp" bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    _dry_run_cmd() { return 0; }
    eval "$PRE"
    SETUP_DETECT_DRI_GROUPS="" _generate_deploy_bundle "$1" runtime "$1/deploy/out"
    echo "AFTER_CALL"
    eval "$POST"
  ' _ "${_d}" 2>&1
}

# why: errexit abort is not a signal; a TERM-only trap would leak here
@test "_generate_deploy_bundle: errexit abort mid-build removes the work dir (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  local _s=0
  run _run_deploy_child_1662 "${_d}" 'set -e; _generate_deploy_launcher() { return 1; }'
  assert_failure 1
  refute_output --partial "AFTER_CALL"
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

# why: the caller's EXIT handler must still see the original status
@test "_generate_deploy_bundle: caller EXIT trap sees the original status after cleanup (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  run _run_deploy_child_1662 "${_d}" 'trap "echo CALLER_RC=\$?" EXIT; set -e; _generate_deploy_launcher() { return 1; }'
  assert_failure 1
  assert_output --partial "CALLER_RC=1"
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

# why: a caller handler that exits must not be able to skip the cleanup
@test "_generate_deploy_bundle: caller EXIT trap that exits still runs after cleanup (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  run _run_deploy_child_1662 "${_d}" 'trap "echo CALLER_RAN; exit 7" EXIT; set -e; _generate_deploy_launcher() { return 1; }'
  assert_failure 7
  assert_output --partial "CALLER_RAN"
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

# why: the trap is scoped to the call; the caller's own trap comes back
@test "_generate_deploy_bundle: restores the caller EXIT trap on a normal return (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  run _run_deploy_child_1662 "${_d}" 'trap "echo CALLER_ONCE" EXIT; _before="$(trap -p EXIT)"; export DRY_RUN=true' \
    '[[ "$(trap -p EXIT)" == "${_before}" ]] && echo TRAP_RESTORED'
  assert_success
  assert_output --partial "TRAP_RESTORED"
  # restored trap prints exactly once at exit
  [[ "$(grep -c CALLER_ONCE <<<"${output}")" == "1" ]]
  rm -rf "${_d}"
}

# why: with no caller trap there must be none left behind either
@test "_generate_deploy_bundle: leaves no EXIT trap when the caller had none (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  mkdir -p "${_d}/tmp"
  run env TMPDIR="${_d}/tmp" DRY_RUN=true bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    SETUP_DETECT_DRI_GROUPS="" _generate_deploy_bundle "$1" runtime "$1/deploy/out" >/dev/null
    printf "TRAP=[%s]\n" "$(trap -p EXIT)"
  ' _ "${_d}"
  assert_success
  assert_output --partial "TRAP=[]"
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

# why: normal return and a failing build both leave the work dir removed
@test "_generate_deploy_bundle: success and failing-build returns leave no work dir (base#1662)" {
  local _d; _d="$(mktemp -d)"
  _write_deploy_repo "${_d}"
  run _run_deploy_child_1662 "${_d}" 'export DRY_RUN=true'
  assert_success
  run ls -A "${_d}/tmp"
  assert_output ""
  run _run_deploy_child_1662 "${_d}" '_dry_run_cmd() { return 3; }'
  assert_success
  run ls -A "${_d}/tmp"
  assert_output ""
  rm -rf "${_d}"
}

_deploy_fixture() {
  export TMPDIR="$BATS_TEST_TMPDIR/tmp"
  mkdir "$TMPDIR"
  _write_deploy_repo "$BATS_TEST_TMPDIR"
}

_deploy_attempt() {
  bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    umask 022
    export DRY_RUN=false SETUP_DETECT_DRI_GROUPS=""
    _dry_run_cmd() {
      if [[ $DRY_RUN == true ]]; then return 0; fi
      case "$1 $2" in
        "docker save") touch "$4" ;;
        "docker build")
          touch "$root/built"
          if [[ $mode == live ]]; then
            local current
            for current in "$TMPDIR"/*; do
              [[ -d "$current" ]] || return 1
              (mode=normal; _generate_deploy_bundle "$root" runtime "$root/other") || return 1
              [[ -d "$current" ]] || return 1
            done
          fi ;;
        "xz -f")
          if [[ $mode == kill ]]; then
            echo "$BASHPID" > "$root/pid"
            kill -KILL "$BASHPID"
          fi
          mv "$3" "$3.xz" ;;
        *) "$@" ;;
      esac
    }
    root=$1 mode=$2
    case $mode in
      dry) DRY_RUN=true ;;
      fail) mkdir() { echo "cannot create $*" >&2; return 1; } ;;
    esac
    _generate_deploy_bundle "$root" runtime "$root/out"
  ' _ "$BATS_TEST_TMPDIR" "$1"
}

_killed_deploy() {
  _deploy_fixture
  run _deploy_attempt kill
  assert_failure 137
  local image
  image="$(find "$TMPDIR" -name image.tar -type f)"
  [[ -f "$image" ]]
  work="${image%/*}"
  while [[ ${work%/*} != "$TMPDIR" ]]; do work="${work%/*}"; done
}

# why: SIGKILL skips the exit trap and leaves the saved image behind
@test "_generate_deploy_bundle: next deploy reclaims and reports the killed owner's directory" {
  _killed_deploy
  touch "$BATS_TEST_TMPDIR/keep"
  ln -s "$BATS_TEST_TMPDIR/keep" "$work/link"
  run _deploy_attempt normal
  assert_success
  [[ ! -e "$work" ]]
  assert_output --partial "$work"
  [[ -f "$BATS_TEST_TMPDIR/keep" ]]
}

# why: A preview must leave even a proven orphan alone
@test "_generate_deploy_bundle: dry run preserves a killed deploy" {
  _killed_deploy
  run _deploy_attempt dry
  assert_success
  [[ -d "$work" ]]
}

# why: A matching link cannot turn an unrelated directory into a deletion target
@test "_generate_deploy_bundle: ignores links, near matches, legacy and empty directories" {
  _killed_deploy
  local target="$TMPDIR/base-deploy.0123456789x" empty="$TMPDIR/base-deploy.abcdefghij"
  mv "$work" "$target"
  cp -a "$target" "$TMPDIR/tmp.0123456789"
  ln -s "$target" "$TMPDIR/base-deploy.0123456789"
  mkdir "$empty"
  run _deploy_attempt normal
  assert_success
  [[ -L "$TMPDIR/base-deploy.0123456789" && -d "$target" && -d "$TMPDIR/tmp.0123456789" ]]
  [[ -d "$empty" && $output != *"$empty"* ]]
}

# why: Nonempty directories without readable ownership evidence need manual review
@test "_generate_deploy_bundle: preserves and reports missing and corrupt records" {
  _killed_deploy
  local missing="$TMPDIR/base-deploy.0123456789"
  mkdir "$missing"
  touch "$missing/image.tar"
  find "$work" -maxdepth 1 -type f -exec sh -c 'echo invalid > "$1"' _ {} \;
  run _deploy_attempt normal
  assert_success
  [[ -d "$missing" && -d "$work" ]]
  assert_output --partial "$missing"
  assert_output --partial "$work"
}

# why: Only the field artifacts may travel with the private directory mode
@test "_generate_deploy_bundle: installed bundle has mode 700 and no owner metadata" {
  _deploy_fixture
  run _deploy_attempt normal
  assert_success
  local out="$BATS_TEST_TMPDIR/out"
  [[ $(stat -c %a "$out") == 700 ]]
  run bash -c 'cd "$1" && find . -mindepth 1 | LC_ALL=C sort' _ "$out"
  assert_output $'./.env\n./.env.local\n./Dockerfile.deploy\n./README\n./compose.yaml\n./config\n./deploy.sh\n./image.tar.xz'
}

# why: A partial workspace cannot safely receive a build
@test "_generate_deploy_bundle: failed subdirectory creation stops before docker build" {
  _deploy_fixture
  run _deploy_attempt fail
  assert_failure
  assert_output --partial "cannot create"
  [[ ! -e "$BATS_TEST_TMPDIR/built" ]]
}

# why: A concurrent deploy can begin while another build is still running
@test "_generate_deploy_bundle: a live owner keeps its directory" {
  _deploy_fixture
  run _deploy_attempt live
  assert_success
}

# why: A live PID with a different start time cannot own the saved image
@test "_generate_deploy_bundle: a reused PID does not protect an orphan" {
  _killed_deploy
  [[ ${work##*/} =~ ^base-deploy\.[a-zA-Z0-9]{10}$ ]]
  local record pid
  pid="$(cat "$BATS_TEST_TMPDIR/pid")"
  record="$(find "$work" -maxdepth 1 -type f -exec grep -lw "$pid" {} \;)"
  [[ -f "$record" ]]
  sed "s/\\b$pid\\b/$$/g" "$record" > "$work/reused"
  cat "$work/reused" > "$record"
  rm "$work/reused"
  grep -qw "$$" "$record"
  run _deploy_attempt normal
  assert_success
  [[ ! -e "$work" ]]
  assert_output --partial "$work"
}

@test "_generate_deploy_bundle: keeps and reports another host with a cloned machine id" {
  _killed_deploy_record
  grep -qF "$(cat /etc/machine-id)" "$record"
  _replace_in_record "$record" "$boot" 00000000-0000-4000-8000-000000000000
  _replace_in_record "$record" "$(uname -n)" "other-node"
  _next_deploy_keeps_and_reports "$work"
}

# why: A dead process does not grant ownership of another user's files
@test "_generate_deploy_bundle: leaves another user's directory alone" {
  _killed_deploy
  chown 12345 "$work" || skip "requires chown"
  run _deploy_attempt normal
  assert_success
  [[ -d "$work" ]]
}

_deploy_killed_at_build() {
  touch() {
    [[ "$1" != */built ]] || kill -KILL "$BASHPID"
    command touch "$@"
  }
  export -f touch
  run _deploy_attempt normal
  unset -f touch
  assert_failure 137
}

# why: A build can be killed long before the image is saved, and its leftovers must not wait for a later deploy to finish
@test "_generate_deploy_bundle: a deploy killed during docker build is reclaimed before the next build" {
  _deploy_fixture
  _deploy_killed_at_build
  local first
  first="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -type d)"
  [[ -d "$first" ]]
  _deploy_killed_at_build
  [[ ! -e "$first" ]]
  assert_output --partial "$first"
}

setup_file() {
  [[ ! -e /etc/machine-id ]] || return 0
  echo 0123456789abcdef0123456789abcdef > /etc/machine-id || return 0
  touch "$BATS_FILE_TMPDIR/machine-id-added"
}

teardown_file() {
  [[ ! -e "$BATS_FILE_TMPDIR/machine-id-added" ]] || rm /etc/machine-id
}

_killed_deploy_record() {
  _killed_deploy
  boot="$(cat /proc/sys/kernel/random/boot_id)"
  record="$(find "$work" -maxdepth 1 -type f -exec grep -lF "$boot" {} \;)"
  [[ -f "$record" ]]
}

_replace_in_record() {
  local content
  content="$(cat "$1")"
  [[ "$content" == *"$2"* ]]
  printf '%s\n' "${content//"$2"/$3}" > "$1"
}

_next_deploy_keeps_and_reports() {
  run _deploy_attempt normal
  assert_success
  [[ -d "$1" ]]
  assert_output --partial "$1"
}

# why: The same PID number means nothing in another container, so a missing process proves nothing there
@test "_generate_deploy_bundle: keeps and reports a directory recorded in another PID namespace" {
  _killed_deploy_record
  local ns
  ns="$(readlink /proc/self/ns/pid)"
  ns="${ns//[!0-9]/}"
  _replace_in_record "$record" "$ns" "1$ns"
  _next_deploy_keeps_and_reports "$work"
}

# why: A power cut can leave half a record, which must not read as a dead owner
@test "_generate_deploy_bundle: keeps and reports a directory whose record is cut short" {
  _killed_deploy_record
  local content
  content="$(cat "$record")"
  printf '%s' "${content:0:${#content}/2}" > "$record"
  _next_deploy_keeps_and_reports "$work"
}

# why: Anyone can point a link at a valid record, so only a regular file counts as evidence
@test "_generate_deploy_bundle: keeps and reports a directory whose record is a symlink" {
  _killed_deploy_record
  mv "$record" "$BATS_TEST_TMPDIR/record"
  ln -s "$BATS_TEST_TMPDIR/record" "$record"
  _next_deploy_keeps_and_reports "$work"
}

# why: A record written by another user cannot authorize a deletion
@test "_generate_deploy_bundle: keeps and reports a directory whose record belongs to another user" {
  _killed_deploy_record
  chown 12345 "$record" || skip "requires chown"
  _next_deploy_keeps_and_reports "$work"
}

# why: A power cut always changes the boot id, but on a shared directory the owner may still run on another machine
@test "_generate_deploy_bundle: after a reboot only this machine's directory is reclaimed" {
  [[ -s /etc/machine-id ]] || skip "requires a machine id"
  _killed_deploy_record
  _replace_in_record "$record" "$boot" 00000000-0000-4000-8000-000000000000
  local other="$TMPDIR/base-deploy.0123456789" id replaced=0
  cp -a "$work" "$other"
  for id in "$(cat /etc/machine-id)" "$(uname -n)"; do
    if grep -qF "$id" "$other/${record##*/}"; then
      _replace_in_record "$other/${record##*/}" "$id" fedcba9876543210fedcba9876543210
      replaced=1
    fi
  done
  [[ $replaced == 1 ]]
  _next_deploy_keeps_and_reports "$other"
  [[ ! -e "$work" ]]
  assert_output --partial "$work"
}

@test "_deploy_owner_gone: a caller IFS containing zero preserves the live owner's start time" {
  local pid="$BASHPID" record start
  record="$(_deploy_owner_record "$pid")"
  start="$(_deploy_proc_start "$pid")"
  run bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    IFS=" 0"
    _deploy_proc_start "$1" || exit 3
    _deploy_owner_gone "$2" "$2"
  ' _ "$pid" "$record"
  assert_failure 1
  assert_output "$start"
}

_deploy_during_mkdir() {
  bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    export DRY_RUN=false SETUP_DETECT_DRI_GROUPS=""
    root=$1 mode=$2
    trap "echo caller" EXIT
    before=$(trap -p EXIT)
    mkdir() {
      case "${!#}" in
        "$TMPDIR"/base-deploy.*/*)
          printf "%s\n" "${!#}" > "$root/child"
          if [[ $mode == term ]]; then kill -TERM "$BASHPID"; fi
          return 1 ;;
        *) command mkdir "$@" ;;
      esac
    }
    _generate_deploy_bundle "$root" runtime "$root/out" && exit 2
    [[ $(trap -p EXIT) == "$before" ]] || exit 3
  ' _ "$BATS_TEST_TMPDIR" "$1"
}

@test "_generate_deploy_bundle: TERM during subdirectory creation removes the workspace and exits 143" {
  _deploy_fixture
  run _deploy_during_mkdir term
  assert_failure 143
  local child
  child="$(cat "$BATS_TEST_TMPDIR/child")"
  [[ ! -e ${child%/*} ]]
}

@test "_generate_deploy_bundle: subdirectory failure restores the caller EXIT trap" {
  _deploy_fixture
  run _deploy_during_mkdir fail
  assert_success
  [[ -s "$BATS_TEST_TMPDIR/child" ]]
  assert_output --partial caller
}

@test "_generate_deploy_bundle: subdirectory failure removes the workspace" {
  _deploy_fixture
  run _deploy_during_mkdir fail
  assert_success
  local child
  child="$(cat "$BATS_TEST_TMPDIR/child")"
  [[ ${child%/*} == "$TMPDIR"/base-deploy.* && ! -e ${child%/*} ]]
}
