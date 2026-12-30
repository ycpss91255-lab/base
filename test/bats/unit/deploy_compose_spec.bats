#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/deploy_helper"

# ════════════════════════════════════════════════════════════════════
# _generate_resolved_compose -- the fully-resolved, self-
# contained field compose.yaml. No variable interpolation, no
# setup.conf/.env dependency, no build section, dev-host binds stripped;
# restart: unless-stopped added; tunable-manifest paths bound; per-stage
# resolved params carried; follows the stage (does not blanket-strip GUI).
# ════════════════════════════════════════════════════════════════════

# Deterministic headless conf: no gpu, no dri, gui off -> the resolved
# compose carries only literals (nothing host- or display-dependent).
_write_headless_conf() {
  _write_conf "${1}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"'
}

# why: resolved + self-contained
@test "_generate_resolved_compose: self-contained -- no variable interpolation, restart present, image pinned (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_headless_conf "${_d}"
  local _out="${_d}/compose.yaml"
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "local/myrepo:runtime-v1.2.3" "myrepo-runtime" "${_out}" _binds
  run cat "${_out}"
  assert_success
  # Fully resolved: no compose variable interpolation survives.
  refute_output --partial '${'
  assert_output --partial "image: local/myrepo:runtime-v1.2.3"
  assert_output --partial "container_name: myrepo-runtime"
  assert_output --partial "restart: unless-stopped"
  assert_output --partial "network_mode: host"
  # No build section and no host-side setup.conf / .env.generated dependency.
  refute_output --partial "build:"
  # env_file names only files that travel INSIDE the bundle.
  assert_output --partial "env_file:"
  assert_output --partial "- .env"
  assert_output --partial "- .env.local"
  rm -rf "${_d}"
}

# why: dev-host strip
@test "_generate_resolved_compose: strips the dev-host workspace bind and bakes env (no -v/-e) (#832)" {
  local _d; _d="$(mktemp -d)"
  # SC2016: literal ${WS_PATH} is the portable workspace-bind form in
  # setup.toml, not a shell expansion.
  # shellcheck disable=SC2016
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[environment]" 'env_1 = "FOO=bar"' \
    "[[volumes]]" 'source = "${WS_PATH}"' 'target = "/work"'
  local _out="${_d}/compose.yaml"
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  run cat "${_out}"
  refute_output --partial "WS_PATH"
  refute_output --partial ":/work"
  refute_output --partial "FOO=bar"
  rm -rf "${_d}"
}

# why: tunable binds
@test "_generate_resolved_compose: binds each tunable-manifest file mount-wins over the baked default (#833)" {
  local _d; _d="$(mktemp -d)"
  _write_headless_conf "${_d}"
  local _out="${_d}/compose.yaml"
  local -A _binds=([host.yaml]="/etc/app/host.yaml" [camera.yaml]="/camera_config.yaml")
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  run cat "${_out}"
  assert_output --partial "volumes:"
  assert_output --partial "- ./config/host.yaml:/etc/app/host.yaml:ro"
  assert_output --partial "- ./config/camera.yaml:/camera_config.yaml:ro"
  rm -rf "${_d}"
}

# why: :ro default, :rw when declared
@test "_generate_resolved_compose: a tunable bind is read-only unless the manifest declared rw (#870)" {
  local _d; _d="$(mktemp -d)"
  _write_headless_conf "${_d}"
  local _out="${_d}/compose.yaml"
  local -A _binds=([host.yaml]="/etc/app/host.yaml" [calib.yaml]="/var/lib/app/calib.yaml")
  local -A _modes=([calib.yaml]="rw")
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds "" _modes
  run cat "${_out}"
  assert_output --partial "- ./config/host.yaml:/etc/app/host.yaml:ro"
  assert_output --partial "- ./config/calib.yaml:/var/lib/app/calib.yaml:rw"
  rm -rf "${_d}"
}

# why: per-stage params
@test "_generate_resolved_compose: carries the deployed stage's resolved params (privileged/gpu/devices) (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "force"' "gpu_count = 2" \
    'gpu_capabilities = "gpu compute"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[security]" "privileged = true" \
    "[[devices]]" 'path = "/dev/ttyUSB0"'
  local _out="${_d}/compose.yaml"
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  run cat "${_out}"
  assert_output --partial "privileged: true"
  assert_output --partial "driver: nvidia"
  assert_output --partial "count: 2"
  assert_output --partial "devices:"
  assert_output --partial "- /dev/ttyUSB0"
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: forced GUI omits group_add for whitespace-only dri_groups (base#3008)" {
  local _d="${BATS_TEST_TMPDIR}"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "  "' \
    "[gui]" 'mode = "force"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run cat "${_d}/compose.yaml"
  assert_success
  assert_output --partial "/tmp/.X11-unix:/tmp/.X11-unix:ro"
  refute_output --partial "group_add:"
}

# why: follow-stage GUI
@test "_generate_resolved_compose: follows the stage -- gui off headless, gui force emits X11 (#832)" {
  local _d; _d="$(mktemp -d)"
  # gui off -> no X11.
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/off.yaml" _binds
  run cat "${_d}/off.yaml"
  refute_output --partial "DISPLAY"
  refute_output --partial "X11-unix"
  # gui force -> X11 passthrough travels (a gui stage is not stripped).
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "force"'
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/on.yaml" _binds
  run cat "${_d}/on.yaml"
  assert_output --partial "DISPLAY"
  assert_output --partial "/tmp/.X11-unix:/tmp/.X11-unix:ro"
  rm -rf "${_d}"
}

# why: per-stage override
@test "_generate_resolved_compose: per-stage [stage:runtime] override is applied (#832)" {
  local _d; _d="$(mktemp -d)"
  # A [stage:*] header and its dotted override keys are both quoted: the
  # shell reads back the literal key `network.mode`, so a bare dotted key
  # (which TOML would nest into a `network` sub-table) is the wrong shape.
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "host"' \
    '["stage:runtime"]' '"network.mode" = "bridge"' \
    '"network.network_name" = "fieldnet"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run cat "${_d}/compose.yaml"
  assert_output --partial "- fieldnet"
  assert_output --partial "driver: bridge"
  refute_output --partial "network_mode: host"
  rm -rf "${_d}"
}

# why: ipc/shm literals
@test "_generate_resolved_compose: shm_size + ipc emitted as literals under non-host ipc (#832)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'ipc = "private"' "[resources]" 'shm_size = "256m"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run cat "${_d}/compose.yaml"
  assert_output --partial "shm_size: 256m"
  refute_output --partial '${'
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: the watchdog env leaves environment: for the bundle .env (#868)" {
  # restart: only recovers a container that EXITS; the watchdog is the only
  # thing that recovers a service that is alive but wedged, so the field
  # bundle must carry the same WATCHDOG_* env the dev compose emits -- but
  # via env_file, because environment: outranks env_file and would make the
  # operator's .env.local override silently inert.
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'watchdog_check = "pgrep -f my_node"' "watchdog_interval = 30" \
    'watchdog_on_fail = "restart"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run cat "${_d}/compose.yaml"
  assert_success
  refute_output --partial "WATCHDOG_"
  rm -rf "${_d}"
}

@test "_generate_bundle_env writes the field .env with watchdog + [environment] defaults (#868)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[environment]" 'env_1 = "APP_MODE=default"' \
    "[lifecycle]" 'watchdog_check = "pgrep -f my_node"' "watchdog_interval = 30"
  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  _generate_bundle_env "${_d}/.env" _ctx
  run cat "${_d}/.env"
  assert_success
  assert_output --partial "APP_MODE='default'"
  assert_output --partial "WATCHDOG_CHECK='pgrep -f my_node'"
  assert_output --partial "WATCHDOG_INTERVAL='30'"
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: no environment: block when the watchdog is off and gui is off (#840)" {
  local _d; _d="$(mktemp -d)"
  _write_headless_conf "${_d}"
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run cat "${_d}/compose.yaml"
  assert_success
  refute_output --partial "environment:"
  refute_output --partial "WATCHDOG_"
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: gui X11 still owns the environment: block (#840)" {
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "force"' \
    "[lifecycle]" 'watchdog_check = "pgrep -f my_node"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run grep -c '^    environment:$' "${_d}/compose.yaml"
  assert_success
  assert_output "1"
  run cat "${_d}/compose.yaml"
  assert_output --partial "DISPLAY"
  refute_output --partial "WATCHDOG_CHECK"
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: restart defaults to unless-stopped, an explicit policy wins (#840)" {
  local _d; _d="$(mktemp -d)"
  local -A _binds=()
  # No [lifecycle] restart -> the shipped default (auto-start on reboot).
  _write_headless_conf "${_d}"
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/absent.yaml" _binds
  run grep -E '^    restart:' "${_d}/absent.yaml"
  assert_output "    restart: unless-stopped"
  # Explicit `no` -> honoured instead of silently overridden. `no` is a
  # restart-policy literal, not a TOML boolean, so it stays a quoted string.
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "no"'
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/no.yaml" _binds
  run grep -E '^    restart:' "${_d}/no.yaml"
  assert_output "    restart: no"
  # on-failure:N -> honoured, YAML-quoted (a bare `:` would read as a mapping).
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "on-failure:5"'
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/onfail.yaml" _binds
  run grep -E '^    restart:' "${_d}/onfail.yaml"
  assert_output '    restart: "on-failure:5"'
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: a malformed [lifecycle] restart falls back to the field default (#840)" {
  # apply does no schema revalidation, so a hand-edited conf can feed a
  # bogus policy here; it must not reach `docker compose up`.
  local _d; _d="$(mktemp -d)"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "bogus"'
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_d}/compose.yaml" _binds
  run grep -E '^    restart:' "${_d}/compose.yaml"
  assert_output "    restart: unless-stopped"
  rm -rf "${_d}"
}

@test "_generate_resolved_compose: invalid [lifecycle] restart warns once with bad value and fallback unless-stopped (#2972)" {
  local _d="${BATS_TEST_TMPDIR}/bad-restart"
  local -A _binds=()
  local _bad _out
  export LOG_FORMAT=text NO_COLOR=1 SETUP_LANG=en
  _LANG=en
  for _bad in alwyas "on-failure:0"; do
    _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[lifecycle]" "restart = \"${_bad}\""
    _out="${_d}/compose-${_bad//:/_}.yaml"
    SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
      "${_d}" runtime "img" "name" "${_out}" _binds
    assert_success
    assert_equal "${#stderr_lines[@]}" 1
    [[ "${stderr}" =~ \[(setup|deploy)\][[:space:]]+WARN ]]
    [[ "${stderr}" == *"${_bad}"* ]]
    [[ "${stderr}" == *"unless-stopped"* ]]
    run grep -E '^    restart:' "${_out}"
    assert_success
    assert_output "    restart: unless-stopped"
  done
}

@test "_generate_resolved_compose: valid, empty, and unset [lifecycle] restart stay quiet while invalid warns (#2972)" {
  local _d="${BATS_TEST_TMPDIR}/quiet-restart"
  local -A _binds=()
  local _val _want _out
  export LOG_FORMAT=text NO_COLOR=1 SETUP_LANG=en
  _LANG=en
  for _val in no always unless-stopped on-failure "on-failure:5"; do
    _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[lifecycle]" "restart = \"${_val}\""
    _out="${_d}/compose-${_val//:/_}.yaml"
    SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
      "${_d}" runtime "img" "name" "${_out}" _binds
    assert_success
    assert_equal "${#stderr_lines[@]}" 0
    assert_equal "${stderr}" ""
    if [[ "${_val}" == on-failure:* ]]; then
      _want="    restart: \"${_val}\""
    else
      _want="    restart: ${_val}"
    fi
    run grep -E '^    restart:' "${_out}"
    assert_success
    assert_output "${_want}"
  done

  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = ""'
  _out="${_d}/compose-empty.yaml"
  SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  assert_success
  assert_equal "${#stderr_lines[@]}" 0
  assert_equal "${stderr}" ""
  run grep -E '^    restart:' "${_out}"
  assert_success
  assert_output "    restart: unless-stopped"

  _write_headless_conf "${_d}"
  _out="${_d}/compose-unset.yaml"
  SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  assert_success
  assert_equal "${#stderr_lines[@]}" 0
  assert_equal "${stderr}" ""
  run grep -E '^    restart:' "${_out}"
  assert_success
  assert_output "    restart: unless-stopped"

  local -A _ctx=()
  _resolve_deploy_context "${_d}" _ctx
  _ctx["restart_policy"]=""
  _out="${_d}/compose-ctx-empty.yaml"
  SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds _ctx
  assert_success
  assert_equal "${#stderr_lines[@]}" 0
  assert_equal "${stderr}" ""
  run grep -E '^    restart:' "${_out}"
  assert_success
  assert_output "    restart: unless-stopped"

  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "alwyas"'
  _out="${_d}/compose-guard.yaml"
  SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
  assert_success
  assert_equal "${#stderr_lines[@]}" 1
  [[ "${stderr}" == *"WARN"* ]]
  [[ "${stderr}" == *"alwyas"* ]]
  [[ "${stderr}" == *"unless-stopped"* ]]
}

@test "_generate_resolved_compose: invalid restart warning is localized in four locales and preserves dev message (#2972)" {
  local _d="${BATS_TEST_TMPDIR}/i18n-restart"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "alwyas"'
  local -A _binds=()
  local -A _deploy_msgs=()
  local -A _dev_markers=(
    [en]="omitted"
    [zh-TW]="已略過"
    [zh-CN]="已跳过"
    [ja]="省略"
  )
  export LOG_FORMAT=text NO_COLOR=1
  local _lang _msg _dev_msg
  for _lang in en zh-TW zh-CN ja; do
    _LANG="${_lang}"
    export SETUP_LANG="${_lang}"
    SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
      "${_d}" runtime "img" "name" "${_d}/compose-${_lang}.yaml" _binds
    assert_success
    assert_equal "${#stderr_lines[@]}" 1
    [[ "${stderr}" =~ \[(setup|deploy)\][[:space:]]+WARN ]]
    [[ "${stderr}" == *"alwyas"* ]]
    [[ "${stderr}" == *"unless-stopped"* ]]
    _msg="$(printf '%s\n' "${stderr}" | sed -E 's/^.*\[[^]]+\][[:space:]]+WARN[[:space:]]*:[[:space:]]*//')"
    [[ -n "${_msg}" ]]
    [[ "${_msg}" != *"${_dev_markers[${_lang}]}"* ]]
    _deploy_msgs["${_lang}"]="${_msg}"

    _reset_inert_warnings
    run --separate-stderr _emit_restart_line "alwyas"
    assert_success
    assert_output ""
    assert_equal "${#stderr_lines[@]}" 1
    _dev_msg="$(printf '%s\n' "${stderr}" | sed -E 's/^.*\[[^]]+\][[:space:]]+WARN[[:space:]]*:[[:space:]]*//')"
    [[ "${_dev_msg}" == *"${_dev_markers[${_lang}]}"* ]]
    [[ "${_msg}" != "${_dev_msg}" ]]
  done
  [[ "${_deploy_msgs[en]}" != "${_deploy_msgs[zh-TW]}" ]]
  [[ "${_deploy_msgs[en]}" != "${_deploy_msgs[zh-CN]}" ]]
  [[ "${_deploy_msgs[en]}" != "${_deploy_msgs[ja]}" ]]
  [[ "${_deploy_msgs[zh-TW]}" != "${_deploy_msgs[zh-CN]}" ]]
  [[ "${_deploy_msgs[zh-TW]}" != "${_deploy_msgs[ja]}" ]]
  [[ "${_deploy_msgs[zh-CN]}" != "${_deploy_msgs[ja]}" ]]
}

@test "_generate_resolved_compose: invalid restart warning names the applied unless-stopped apart from any accepted-value list (#2972)" {
  local _d="${BATS_TEST_TMPDIR}/applied-restart"
  _write_conf "${_d}" "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[lifecycle]" 'restart = "alwyas"'
  local -A _binds=()
  local -A _dev_msgs=(
    [en]="setup.toml:[lifecycle] restart is invalid (not one of no/always/unless-stopped/on-failure/on-failure:N), so the restart field is omitted"
    [zh-TW]="setup.toml:[lifecycle] restart 的值無效（需為 no、always、unless-stopped、on-failure 或 on-failure:N），已略過 restart 欄位"
    [zh-CN]="setup.toml:[lifecycle] restart 的值无效（需为 no、always、unless-stopped、on-failure 或 on-failure:N），已跳过 restart 字段"
    [ja]="setup.toml:[lifecycle] restart の値が無効です（no、always、unless-stopped、on-failure、on-failure:N のいずれかにしてください）。restart フィールドは省略されます"
  )
  export LOG_FORMAT=text NO_COLOR=1
  local _lang _applied _listed
  for _lang in en zh-TW zh-CN ja; do
    _LANG="${_lang}"
    export SETUP_LANG="${_lang}"
    run _setup_msg lifecycle restart_invalid
    assert_success
    assert_output "${_dev_msgs[${_lang}]}"
    SETUP_DETECT_DRI_GROUPS="" run --separate-stderr _generate_resolved_compose \
      "${_d}" runtime "img" "name" "${_d}/compose-${_lang}.yaml" _binds
    assert_success
    _applied="$({ grep -o 'unless-stopped' <<< "${stderr}" || true; } | wc -l)"
    _listed="$({ grep -o 'always' <<< "${stderr}" || true; } | wc -l)"
    echo "${_lang}: applied=${_applied} listed=${_listed} stderr=${stderr}"
    [[ "${_applied}" -gt "${_listed}" ]]
  done
}
