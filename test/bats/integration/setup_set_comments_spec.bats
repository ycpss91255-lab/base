#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "${CONFIG_GEN_BIN}" ]]; then
    fail "ci_config_gen_unprovisioned: CONFIG_GEN_BIN='${CONFIG_GEN_BIN:-}' is not an executable config-gen binary"
  fi
  export CONFIG_GEN_BIN
  BRIDGE_PY="/source/dockerfile/toml_bridge.py"
  SETUP_SH="/source/dist/script/docker/wrapper/setup.sh"
  S="${BATS_TEST_TMPDIR}"
}

_assert_parity_layers() {
  local -a _cg_args=()
  local _f
  for _f in "$@"; do
    _cg_args+=(--layers "${_f}")
  done
  run python3 "${BRIDGE_PY}" --merge "$@"
  assert_success
  local _bridge_json="${output}"

  run "${CONFIG_GEN_BIN}" query "${_cg_args[@]}" effective --format json
  assert_success
  assert_equal "${output}" "${_bridge_json}"
}

@test "setup set with inline comments and hash values matches between config-gen and toml_bridge (#2982)" {
  mkdir -p "${S}/repo"
  cat > "${S}/repo/setup.toml" <<'EOF'
[network]
mode = "host" # why host
ipc = "host"#tight

[environment]
env_1 = "COLOR=#fff" # white
env_2 = 'TAG=#raw' # single

[lifecycle]
watchdog_check = "echo # inside" # outside

[[build.args]]
# in A
key = "A" # ka
value = "1" # va

[[volumes]]
source = "/a" # sa
target = "/b" # ta

[[volumes]]
source = "/c" # sc
target = "/d" # td
mode = "rw" # mc
EOF

  run bash "${SETUP_SH}" set network.mode bridge --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set network.ipc private --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set environment.env_1 'COLOR=#000' --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set environment.env_2 'TAG=#new' --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set lifecycle.watchdog_check 'say # x' --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set build.arg_1 'A=2#v' --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set volumes.mount_1 /x:/y:ro --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set volumes.mount_2 /u:/v --base-path "${S}/repo" -q
  assert_success

  _assert_parity_layers "${S}/repo/setup.toml"

  run python3 "${BRIDGE_PY}" --merge --kv "${S}/repo/setup.toml"
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\tprivate'
  assert_line $'environment\tenv_1\tCOLOR=#000'
  assert_line $'environment\tenv_2\tTAG=#new'
  assert_line $'lifecycle\twatchdog_check\tsay # x'
  assert_line $'build\targ_1\tA=2#v'
  assert_line $'volumes\tmount_1\t/x:/y:ro'
  assert_line $'volumes\tmount_2\t/u:/v'

  run grep -Fx 'mode = "bridge" # why host' "${S}/repo/setup.toml"
  assert_success
  run grep -Ex 'ipc = "private"[[:space:]]*#tight' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'env_1 = "COLOR=#000" # white' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'env_2 = "TAG=#new" # single' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'watchdog_check = "say # x" # outside' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'key = "A" # ka' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'value = "2#v" # va' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'source = "/x" # sa' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx 'target = "/y" # ta' "${S}/repo/setup.toml"
  assert_success
  run grep -Fx '# mc' "${S}/repo/setup.toml"
  assert_success
}

@test "setup set --local with inline comments matches across merged layers in config-gen and toml_bridge (#2982)" {
  mkdir -p "${S}/repo"
  cat > "${S}/repo/setup.toml" <<'EOF'
[network]
mode = "host" # shared mode
ipc = "host" # shared ipc

[[build.args]]
key = "BASE" # base key
value = "1" # base val
EOF
  cp "${S}/repo/setup.toml" "${S}/setup.before.toml"
  cat > "${S}/repo/setup.local.toml" <<'EOF'
[network]
mode = "host" # local mode

[environment]
env_1 = "COLOR=#fff" # local white

[[build.args]]
key = "LOCAL" # lka
value = "1" # lva
EOF

  run bash "${SETUP_SH}" set --local network.mode bridge --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set --local environment.env_1 'COLOR=#000' --base-path "${S}/repo" -q
  assert_success
  run bash "${SETUP_SH}" set --local build.arg_1 'LOCAL=2#z' --base-path "${S}/repo" -q
  assert_success

  _assert_parity_layers "${S}/repo/setup.toml" "${S}/repo/setup.local.toml"

  run python3 "${BRIDGE_PY}" --merge --kv "${S}/repo/setup.toml" "${S}/repo/setup.local.toml"
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\thost'
  assert_line $'environment\tenv_1\tCOLOR=#000'
  assert_line $'build\targ_1\tLOCAL=2#z'

  run diff -u "${S}/setup.before.toml" "${S}/repo/setup.toml"
  assert_success
  assert_output ""
  run grep -Fx 'mode = "bridge" # local mode' "${S}/repo/setup.local.toml"
  assert_success
  run grep -Fx 'env_1 = "COLOR=#000" # local white' "${S}/repo/setup.local.toml"
  assert_success
  run grep -Fx 'key = "LOCAL" # lka' "${S}/repo/setup.local.toml"
  assert_success
  run grep -Fx 'value = "2#z" # lva' "${S}/repo/setup.local.toml"
  assert_success
}

@test "TUI _write_setup_conf with inline comments matches between config-gen and toml_bridge (#2982)" {
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/conf.sh
  mkdir -p "${S}/tui"
  cat > "${S}/tui/setup.toml" <<'EOF'
[network]
mode = "host" # tui mode
ipc = 'host'#tui-tight

[environment]
env_1 = "COLOR=#fff" # tui white

[[build.args]]
# in A
key = "A" # tka
value = "1" # tva

[[volumes]]
source = "/a" # tsa
target = "/b" # tta
mode = "rw" # tma
EOF

  local -a _keys=(network.mode network.ipc environment.env_1 build.arg_1 volumes.mount_1)
  local -a _vals=(bridge private 'COLOR=#000' 'A=2#t' '/x:/y')
  run _write_setup_conf "${S}/tui/setup.toml" "${S}/tui/setup.toml" _keys _vals
  assert_success

  _assert_parity_layers "${S}/tui/setup.toml"

  run python3 "${BRIDGE_PY}" --merge --kv "${S}/tui/setup.toml"
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\tprivate'
  assert_line $'environment\tenv_1\tCOLOR=#000'
  assert_line $'build\targ_1\tA=2#t'
  assert_line $'volumes\tmount_1\t/x:/y'

  run grep -Fx 'mode = "bridge" # tui mode' "${S}/tui/setup.toml"
  assert_success
  run grep -Ex 'ipc = "private"[[:space:]]*#tui-tight' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx 'env_1 = "COLOR=#000" # tui white' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx 'key = "A" # tka' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx 'value = "2#t" # tva' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx 'source = "/x" # tsa' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx 'target = "/y" # tta' "${S}/tui/setup.toml"
  assert_success
  run grep -Fx '# tma' "${S}/tui/setup.toml"
  assert_success
}
