#!/usr/bin/env bats
#
# why: The `setup.sh` orchestrator spec. `main` subcommand dispatch (`set` /
# `show` / `remove` for `[logging]` #328 and `[lifecycle]` #478, `reset`,
# `--lang` / error paths), `usage`, `_setup_msg` / `_msg` i18n, and the
# `apply` pipeline integration tests that drive detect → resolve → write_env
# → compose emit end-to-end: template-shipped defaults and emitted blocks
# for `[lifecycle]` restart (#478), `[deploy]` `dri_groups` (#496) and
# `gpu_runtime` alias (#481), `[additional_contexts]` (#199), `[build]`
# `arg_N` / `target_arch` / `network`, `[security]` opt-in (#466),
# `config/<component>/` bind (#504/#1000), `.env.generated` cache + `.env`
# overlay (#502),
# workspace writeback (#174/#201), `--gui` / `--no-x11-cookie` /
# `--print-resolved` flags (#338), `--quiet` confirmation lines (#285), #450
# propagation + duplicate-target guards, and S7 `runtime.env` retirement
# (#507).

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

# ════════════════════════════════════════════════════════════════════
# detect_gpu_count
# ════════════════════════════════════════════════════════════════════
@test "template setup.toml devices opt-in (#466): /dev:/dev is a commented example, not a default" {
  # F2: /dev:/dev is no longer bound by default -- repos that need
  # device access uncomment it or add via `setup.sh add devices.device`.
  #
  # In TOML a device entry is a `[[devices.bindings]]` block, so "not a
  # default" means the template declares no real block of either family,
  # and the examples it documents are the commented pairs. `devices` is a
  # namespace of two lists, so the cgroup-rule example is checked here
  # too: either one declared live would bind or allow something the repo
  # never asked for.
  run grep -E '^\[\[devices\.(bindings|cgroup_rules)\]\]$' /source/dist/setup.toml
  assert_failure
  run grep -E '^# \[\[devices\.bindings\]\]$' /source/dist/setup.toml
  assert_success
  run grep -E '^# path = "/dev:/dev"$' /source/dist/setup.toml
  assert_success
  run grep -E '^# \[\[devices\.cgroup_rules\]\]$' /source/dist/setup.toml
  assert_success
  run grep -E '^# rule = "c 189:\* rwm"$' /source/dist/setup.toml
  assert_success
}

@test "[devices] opt-in (#466): empty section + slim template emits no devices block" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[devices]
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    devices:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "template setup.toml [deploy] enables ALL GPU capabilities by default" {
  # Dev-friendly: reserve every GPU capability so new repos get
  # compute + utility + graphics out of the box (no need to tick boxes
  # in TUI). Users narrow it down via ./setup_tui.sh deploy if they want
  # a minimal reservation.
  run grep -E '^gpu_capabilities = "gpu compute utility graphics"$' /source/dist/setup.toml
  assert_success
}

@test "setup.sh apply emits top-level name: in compose.yaml (#472)" {
  # End-to-end: apply renders a top-level name: interpolating the same
  # PROJECT_NAME it just resolved into .env.generated, so non-wrapper tools
  # resolve the wrapper's project name from the same value.
  printf '[security]\nprivileged = false\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F 'name: ${PROJECT_NAME}' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -E '^PROJECT_NAME=.+$' "${TEMP_DIR}/.env.generated"
  assert_success
}

# ── [lifecycle] restart policy ─────────────────────────────────────────
#
# The key is DEPLOY-scoped: a devel container is the interactive shell
# itself, so a restart policy on it relaunches the shell on every `exit`.
# Only deployable stages (ADR-00000023 sec.4) carry `restart:`.

# A minimal Dockerfile carrying one deployable stage next to devel, so
# apply has somewhere legitimate to emit the policy.
_write_deployable_dockerfile() {
  cat > "${TEMP_DIR}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM devel AS runtime
DOCK
}

@test "[lifecycle] restart = always lands on the deployable stage, never on devel (#478, #840)" {
  printf '[lifecycle]\nrestart = "always"\n' > "${TEMP_DIR}/setup.toml"
  _write_deployable_dockerfile
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -cE '^    restart: always$' "${TEMP_DIR}/compose.yaml"
  assert_output "1"
  # The single occurrence belongs to the runtime service; devel carries
  # none for `extends: devel` to inherit.
  run bash -c "
    sed -n '/^  devel:/,/^  runtime:/p' '${TEMP_DIR}/compose.yaml' \
      | grep -cE '^    restart:'
  "
  assert_output "0"
}

@test "[lifecycle] restart = always emits nothing when no stage is deployable (#840)" {
  printf '[lifecycle]\nrestart = "always"\n' > "${TEMP_DIR}/setup.toml"
  cat > "${TEMP_DIR}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM devel AS devel-test
DOCK
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    restart:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[lifecycle] restart = no emits no restart: field (#478)" {
  printf '[lifecycle]\nrestart = "no"\n' > "${TEMP_DIR}/setup.toml"
  _write_deployable_dockerfile
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    restart:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[lifecycle] restart = on-failure:3 emits quoted value (#478)" {
  printf '[lifecycle]\nrestart = "on-failure:3"\n' > "${TEMP_DIR}/setup.toml"
  _write_deployable_dockerfile
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '    restart: "on-failure:3"' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "template setup.toml ships [lifecycle] restart = unless-stopped (#478, #840)" {
  # The default is ON and written LITERALLY so an operator can see it:
  # a deployable stage / field bundle is meant to run forever, including
  # across a host reboot. Scoping (never devel, never *-test) is what
  # keeps the default safe, not an absent key.
  run grep -E '^restart = "unless-stopped"$' /source/dist/setup.toml
  assert_success
}

@test "setup.sh set lifecycle.restart rejects an invalid policy (#478)" {
  printf '[lifecycle]\nrestart = "no"\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set lifecycle.restart bogus --base-path '${TEMP_DIR}' 2>&1
  "
  assert_failure
}

# ── [lifecycle] init (PID1 reaper) ─────────────────────────────────────
@test "[lifecycle] init defaults ON: emits init: true under devel (#792)" {
  # conf has no [lifecycle] init key -> code default true -> init: true.
  printf '[lifecycle]\nrestart = "no"\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    init: true$' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[lifecycle] init = false omits init: field (#792)" {
  printf '[lifecycle]\ninit = false\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    init:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "template setup.conf ships [lifecycle] init = true (#792)" {
  run grep -E '^init = true$' /source/dist/setup.toml
  assert_success
}

@test "setup.sh set lifecycle.init rejects a non-boolean (#792)" {
  printf '[lifecycle]\ninit = true\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set lifecycle.init maybe --base-path '${TEMP_DIR}' 2>&1
  "
  assert_failure
}

@test "setup.sh set lifecycle.restart accepts the 5 canonical values (#478)" {
  printf '[lifecycle]\nrestart = "no"\n' > "${TEMP_DIR}/setup.toml"
  local _v
  for _v in no always unless-stopped on-failure on-failure:3; do
    run bash -c "
      source /source/dist/script/docker/wrapper/setup.sh
      main set lifecycle.restart '${_v}' --base-path '${TEMP_DIR}' 2>&1
    "
    assert_success
  done
}

# ── [deploy] dri_groups (non-NVIDIA iGPU /dev/dri access) ───────────────
@test "[deploy] dri_groups = auto + GUI emits group_add with numeric GIDs (#496)" {
  printf '[deploy]\ndri_groups = "auto"\n[gui]\nmode = "force"\n' \
    > "${TEMP_DIR}/setup.toml"
  run bash -c "
    export SETUP_DETECT_DRI_GROUPS='44 992'
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    group_add:$' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F -- '- "44"' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F -- '- "992"' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[deploy] dri_groups = auto with no /dev/dri emits no group_add (#496)" {
  printf '[deploy]\ndri_groups = "auto"\n[gui]\nmode = "force"\n' \
    > "${TEMP_DIR}/setup.toml"
  run bash -c "
    export SETUP_DETECT_DRI_GROUPS=''
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    group_add:$' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[deploy] dri_groups = off emits no group_add even with GUI (#496)" {
  printf '[deploy]\ndri_groups = "off"\n[gui]\nmode = "force"\n' \
    > "${TEMP_DIR}/setup.toml"
  run bash -c "
    export SETUP_DETECT_DRI_GROUPS='44 992'
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    group_add:$' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[deploy] dri_groups = auto without GUI emits no group_add (GUI-gated) (#496)" {
  printf '[deploy]\ndri_groups = "auto"\n[gui]\nmode = "off"\n' \
    > "${TEMP_DIR}/setup.toml"
  run bash -c "
    export SETUP_DETECT_DRI_GROUPS='44 992'
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    group_add:$' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "template setup.toml ships [deploy] dri_groups = auto (#496)" {
  run grep -E '^dri_groups = "auto"$' /source/dist/setup.toml
  assert_success
}

# ── [deploy] runtime -> gpu_runtime (W3 permanent alias) ────────────────
@test "[deploy] gpu_runtime primary key emits runtime: nvidia (#481)" {
  printf '[deploy]\ngpu_runtime = "nvidia"\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    runtime: nvidia$' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[deploy] legacy runtime key still works + warns (#481 W3 alias)" {
  printf '[deploy]\nruntime = "nvidia"\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    runtime: nvidia$' "${TEMP_DIR}/compose.yaml"
  assert_success
  # the legacy alias is consumed but a deprecation is surfaced
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_output --partial "gpu_runtime"
}

@test "[deploy] gpu_runtime wins when both keys present (#481)" {
  printf '[deploy]\ngpu_runtime = "nvidia"\nruntime = "off"\n' \
    > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^    runtime: nvidia$' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "template setup.toml ships [deploy] gpu_runtime = auto (#481)" {
  run grep -E '^gpu_runtime = "auto"$' /source/dist/setup.toml
  assert_success
  run grep -E '^runtime = ' /source/dist/setup.toml
  assert_failure
}

@test "per-stage override accepts deploy.gpu_runtime (#481)" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    _validate_stage_override_key deploy.gpu_runtime
  "
  assert_success
}

@test "per-stage override still accepts legacy deploy.runtime (#481 alias)" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    _validate_stage_override_key deploy.runtime
  "
  assert_success
}

@test "[security] cap_add opt-in (#466): empty section + slim template emits no cap_add" {
  # F2: the template no longer ships cap_add_* defaults, so a repo
  # with an empty [security] section (the omniverse case) falls back to a
  # SLIM template and gets NO cap_add block -- privileges are opt-in, not
  # silently inherited. Repos that need caps declare them explicitly
  # (covered by the regression test below).
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[security]
privileged = false
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '- SYS_ADMIN' "${TEMP_DIR}/compose.yaml"
  assert_failure
  run grep -E '^    cap_add:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[security] security_opt opt-in (#466): empty section + slim template emits no security_opt" {
  # F2: template no longer ships security_opt_1 = seccomp:unconfined,
  # so an empty [security] section yields no security_opt block.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[security]
privileged = false
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '- seccomp:unconfined' "${TEMP_DIR}/compose.yaml"
  assert_failure
  run grep -E '^    security_opt:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[security] opt-in via wrapper: setup.sh add security.cap_add then apply emits cap_add (#466)" {
  # The slim template makes caps opt-in; the opt-in path is the wrapper,
  # not hand-editing commented lines. `setup.sh add` writes the entry into
  # the per-repo setup.conf, and the next apply emits it.
  printf '[security]\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main add security.cap_add SYS_ADMIN --base-path '${TEMP_DIR}' 2>&1
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '- SYS_ADMIN' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[security] privileged defaults to false when key absent (#466 opt-in)" {
  # A repo that declares [security] (e.g. for cap_add) but omits the
  # privileged key must NOT silently get privileged=true. flips the
  # default to false so privilege is opt-in across the board.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[security]

[[security.cap_add]]
cap = "SYS_ADMIN"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -E '^PRIVILEGED=false$' "${TEMP_DIR}/.env.generated"
  assert_success
}

@test "[security] opt-in still works via explicit declaration (#466 regression)" {
  # Repos that need privileges declare them (e.g. via `setup.sh add
  # security.cap_add SYS_ADMIN` or the TUI). The slim template only
  # changes the DEFAULT -- an explicit cap_add must still emit.
  #
  # The entries carry `cap =` / `opt =` -- the field names the shipped
  # template documents, both writers emit and the INI-to-TOML converter
  # produces, which is what the bridge's array spec reads them back by.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[security]
privileged = false

[[security.cap_add]]
cap = "SYS_ADMIN"

[[security.security_opt]]
opt = "seccomp:unconfined"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '- SYS_ADMIN' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F -- '- seccomp:unconfined' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[additional_contexts] omitted by default (back-compat: no block in compose.yaml)" {
  # Default template setup.conf has [additional_contexts] section but no
  # entries. Generated compose.yaml must NOT contain `additional_contexts:`
  # so existing repos see zero diff.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- 'additional_contexts:' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "[additional_contexts] context_1 = NAME=PATH emits block under devel/test build" {
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS sys
FROM sys AS devel-base
FROM devel-base AS devel
FROM devel AS devel-test
EOF
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[additional_contexts]]
name = "repo"
source = ".."

[[additional_contexts]]
name = "vendor"
source = "../third_party"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  # Block appears at least once (devel + test, runtime is conditional on
  # Dockerfile having `AS runtime` which TEMP_DIR doesn't ship).
  run grep -c -F -- '      additional_contexts:' "${TEMP_DIR}/compose.yaml"
  assert_success
  [ "${output}" -ge 2 ]
  run grep -F -- '        repo: ..' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F -- '        vendor: ../third_party' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "[additional_contexts] runtime service inherits the block when Dockerfile declares AS runtime" {
  # Stub a Dockerfile with `AS runtime` so generate_compose_yaml emits
  # the runtime service. Then assert additional_contexts: appears 3 times
  # (once under each of devel / runtime / test). The `test` service comes
  # from the devel-test stage, so the fixture must declare it.
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS sys
FROM sys AS runtime
FROM sys AS devel-test
EOF
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[additional_contexts]]
name = "repo"
source = ".."
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -c -F -- '      additional_contexts:' "${TEMP_DIR}/compose.yaml"
  assert_success
  assert_output "3"
}

@test "[additional_contexts] entries sort by numeric suffix (context_2 / context_10)" {
  # TOML numbers an array of tables by POSITION, so the scrambled
  # suffixes this fixture used to spell out (context_10 / context_2 /
  # context_1) cannot be written down any more -- the bridge hands the
  # blocks back as context_1..context_N in file order. Ten entries keep
  # the same defect under test: the numbering now reaches context_10, so
  # a lexicographic sort of the prefix keys would order the block
  # one / ten / two / three ... instead of one / two / three ... / ten.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[additional_contexts]]
name = "one"
source = "../one"

[[additional_contexts]]
name = "two"
source = "../two"

[[additional_contexts]]
name = "three"
source = "../three"

[[additional_contexts]]
name = "four"
source = "../four"

[[additional_contexts]]
name = "five"
source = "../five"

[[additional_contexts]]
name = "six"
source = "../six"

[[additional_contexts]]
name = "seven"
source = "../seven"

[[additional_contexts]]
name = "eight"
source = "../eight"

[[additional_contexts]]
name = "nine"
source = "../nine"

[[additional_contexts]]
name = "ten"
source = "../ten"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  # Extract first occurrence of the additional_contexts block (devel
  # service) and check the order of name lines within it.
  local _block
  _block="$(awk '
    /^      additional_contexts:$/ { in_block=1; next }
    in_block && /^[^ ]/             { exit }
    in_block && /^      [^ ]/       { exit }
    in_block                         { print }
  ' "${TEMP_DIR}/compose.yaml")"
  local _first _second _third _tenth
  _first="$(printf '%s\n'  "${_block}" | sed -n '1p')"
  _second="$(printf '%s\n' "${_block}" | sed -n '2p')"
  _third="$(printf '%s\n'  "${_block}" | sed -n '3p')"
  _tenth="$(printf '%s\n'  "${_block}" | sed -n '10p')"
  assert_equal "${_first}"  "        one: ../one"
  assert_equal "${_second}" "        two: ../two"
  assert_equal "${_third}"  "        three: ../three"
  assert_equal "${_tenth}"  "        ten: ../ten"
}

@test "[additional_contexts] empty value (cleared slot) is skipped" {
  # A cleared slot is a `[[additional_contexts]]` block with no fields:
  # the bridge's array spec has no `name` to serialise, so the entry
  # reads back as context_2 with an empty value -- which is exactly the
  # cleared slot the reader must skip.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[additional_contexts]]
name = "repo"
source = ".."

[[additional_contexts]]

[[additional_contexts]]
name = "vendor"
source = "../third_party"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- 'repo: ..' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F -- 'vendor: ../third_party' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "set logging.driver round-trips via show (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.driver journald --base-path "${TEMP_DIR}"
  assert_success
  run main show logging.driver --base-path "${TEMP_DIR}"
  assert_success
  assert_output "journald"
}

@test "set logging.compress accepts true/false; rejects others (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.compress true --base-path "${TEMP_DIR}"
  assert_success
  run main set logging.compress maybe --base-path "${TEMP_DIR}"
  assert_failure
  assert_output --partial "Invalid value"
}

@test "set logging.max_file rejects non-positive integers (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.max_file 5 --base-path "${TEMP_DIR}"
  assert_success
  run main set logging.max_file 0 --base-path "${TEMP_DIR}"
  assert_failure
  run main set logging.max_file -1 --base-path "${TEMP_DIR}"
  assert_failure
  run main set logging.max_file abc --base-path "${TEMP_DIR}"
  assert_failure
}

@test "set logging.max_size accepts num+unit; rejects malformed (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.max_size 50m --base-path "${TEMP_DIR}"
  assert_success
  run main set logging.max_size 1g --base-path "${TEMP_DIR}"
  assert_success
  run main set logging.max_size 10X --base-path "${TEMP_DIR}"
  assert_failure
  run main set logging.max_size abc --base-path "${TEMP_DIR}"
  assert_failure
}

@test "set logging.driver rejects whitespace/empty-shape names (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.driver "bad name" --base-path "${TEMP_DIR}"
  assert_failure
  run main set logging.driver "1starts-with-digit" --base-path "${TEMP_DIR}"
  assert_failure
}

@test "set logging.<svc>.<key> writes to per-service section (#328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[logging]
driver = "json-file"
EOF
  run main set logging.runtime.driver journald --base-path "${TEMP_DIR}"
  assert_success
  # Per-service section now exists with the override.
  run grep -F "[logging.runtime]" "${TEMP_DIR}/setup.toml"
  assert_success
  run main show logging.runtime.driver --base-path "${TEMP_DIR}"
  assert_success
  assert_output "journald"
}

@test "remove logging.<svc>.<key> deletes the per-service key (#328)" {
  # The per-service header is spelled as ONE quoted key,
  # `["logging.runtime"]`, because this fixture is READER input and that
  # is the shape the bridge reads back as the section `logging.runtime`
  # -- the name the shell's `<section>.<key>` namespace speaks. A nested
  # `[logging.runtime]` sub-table is what the WRITER emits
  # (`_conf_toml_header`), and the bridge's `--kv` mode does not flatten
  # a sub-table yet: it reports it as one opaque `logging runtime <dict>`
  # line, so `logging.runtime.driver` is not a key any reader can see.
  # The two sibling `set logging.<svc>.*` tests go through the writer and
  # keep that gap under test; this one asserts what `remove` does to the
  # per-service key, so it feeds the reader the shape the reader speaks.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[logging]
driver = "json-file"

["logging.runtime"]
driver = "journald"
max_file = 7
EOF
  run main remove logging.runtime.driver --base-path "${TEMP_DIR}"
  assert_success
  run grep -F 'driver = "journald"' "${TEMP_DIR}/setup.toml"
  assert_failure
  # Sibling key untouched.
  run grep -F "max_file = 7" "${TEMP_DIR}/setup.toml"
  assert_success
}

@test "show logging prints the whole resolved [logging] section (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main show logging --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "driver"
  assert_output --partial "max_size"
  assert_output --partial "max_file"
  assert_output --partial "compress"
}

@test "set logging.local_path accepts relative path (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.local_path ./logs/ --base-path "${TEMP_DIR}"
  assert_success
  run main show logging.local_path --base-path "${TEMP_DIR}"
  assert_success
  assert_output "./logs/"
}

@test "set logging.local_path accepts absolute path (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.local_path /srv/app-logs --base-path "${TEMP_DIR}"
  assert_success
  run main show logging.local_path --base-path "${TEMP_DIR}"
  assert_success
  assert_output "/srv/app-logs"
}

@test "set logging.local_path rejects whitespace-only value (#328)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main set logging.local_path "   " --base-path "${TEMP_DIR}"
  assert_failure
  assert_output --partial "Invalid value"
}

@test "set logging.<svc>.local_path writes to per-service section (#328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[logging]
driver = "json-file"
EOF
  run main set logging.devel.local_path ./devel-logs/ --base-path "${TEMP_DIR}"
  assert_success
  run grep -F "[logging.devel]" "${TEMP_DIR}/setup.toml"
  assert_success
  run main show logging.devel.local_path --base-path "${TEMP_DIR}"
  assert_success
  assert_output "./devel-logs/"
}

@test "[security] cap_add_* explicit override: user-provided list is honored (no template fallback)" {
  # User set cap_add_1=ALL explicitly: compose should use THAT, not the
  # template's SYS_ADMIN/NET_ADMIN/MKNOD.
  # `cap =` is the field name the shipped template documents and both
  # writers emit, and the one the bridge's array spec reads back.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[security]
privileged = false

[[security.cap_add]]
cap = "ALL"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  run grep -F -- '- ALL' "${TEMP_DIR}/compose.yaml"
  assert_success
  # Template's SYS_ADMIN/NET_ADMIN/MKNOD should NOT appear.
  run grep -F -- '- SYS_ADMIN' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

# ════════════════════════════════════════════════════════════════════
# main --lang + error paths (unchanged behaviour)
# ════════════════════════════════════════════════════════════════════
@test "main rejects bare flag without subcommand (#49 Phase B-4 BREAKING)" {
  # Pre-B-4 the legacy fall-through aliased flag-only invocation to
  # `apply`. B-4 removes that — the user must now type the subcommand
  # explicitly. Hits the unknown-subcommand path of the dispatcher.
  run main --bogus
  assert_failure
  assert_output --partial "Unknown subcommand"
}

# why: apply writes into the base path, so a dropped value has to stop the
# run and say which flag lost it.
@test "apply subcommand returns error when --base-path value is missing" {
  run -2 bash /source/dist/script/docker/wrapper/setup.sh apply --base-path
  assert_line "[setup] ERROR: --base-path requires a value"
}

# why: --lang is parsed by its own arm, so the --base-path case does not
# cover it.
@test "apply subcommand returns error when --lang value is missing" {
  run -2 bash /source/dist/script/docker/wrapper/setup.sh apply --lang
  assert_line "[setup] ERROR: --lang requires a value"
}

@test "apply --lang zh-TW sets Chinese messages for full run" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --lang zh-TW 2>&1
  "
  assert_success
  assert_output --partial "更新完成"
}

# ── Per-repo setup.toml missing / empty INFO ────────────────
@test "apply prints WARN when per-repo setup.toml is missing (#186)" {
  # No TEMP_DIR/setup.toml created — apply should fall back to template
  # default and announce it once on stderr at WARN level.
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "[setup] WARN :"
  assert_output --partial "no per-repo setup.toml"
  # regression guard: the heads-up must NOT be demoted to INFO
  # (where it would scroll past). The env_done line legitimately uses
  # INFO level, so scope the refute to the warning's body.
  refute_output --partial "[setup] INFO: no per-repo setup.toml"
}

@test "apply prints WARN when per-repo setup.toml has no section headers (#186)" {
  # Comments-only file counts as effectively empty: nothing to override.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
# only comments, no [section] headers
# template defaults apply for every section
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "[setup] WARN :"
  assert_output --partial "per-repo setup.toml has no section overrides"
}

@test "apply stays silent when per-repo setup.toml has at least one section" {
  # Partial override is normal usage — don't INFO-spam users who edited
  # only one section.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "auto"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  refute_output --partial "no per-repo setup.toml"
  refute_output --partial "per-repo setup.toml has no section overrides"
}

@test "apply --lang zh-TW prints WARN in Traditional Chinese when setup.toml missing (#186)" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --lang zh-TW 2>&1
  "
  assert_success
  assert_output --partial "[setup] WARN :"
  assert_output --partial "未找到"
}

@test "apply resolves default _base_path via BASH_SOURCE when --base-path omitted" {
  # apply without --base-path walks 3 levels up from its own location
  # (script/docker/../../.. = repo root).
  mkdir -p "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/lib" \
           "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/wrapper" \
           "${TEMP_DIR}/sandbox_repo/.base/dist/config/docker"
  cp /source/dist/script/docker/wrapper/setup.sh \
    "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/wrapper/setup.sh"
  cp /source/dist/script/docker/lib/i18n.sh \
    "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/_tui_conf.sh \
    "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/lib/_tui_conf.sh"
  # setup.sh sources _lib.sh for the _log_* helpers; _lib.sh
  # is an umbrella that sources lib/*.sh sub-libs
  cp /source/dist/script/docker/lib/_lib.sh \
    "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/* \
    "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/lib/"
  cp /source/dist/setup.toml "${TEMP_DIR}/sandbox_repo/.base/dist/setup.toml"

  run bash "${TEMP_DIR}/sandbox_repo/.base/dist/script/docker/wrapper/setup.sh" apply
  assert_success
  assert [ -f "${TEMP_DIR}/sandbox_repo/.env.generated" ]
}

# ════════════════════════════════════════════════════════════════════
# .env.generated cache + .env workload overlay (A2 file roles,)
# ════════════════════════════════════════════════════════════════════
@test "apply writes the derived cache to .env.generated (not .env)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert [ -f "${TEMP_DIR}/.env.generated" ]
  run grep -E '^SETUP_CONF_HASH=' "${TEMP_DIR}/.env.generated"
  assert_success
}

@test "apply scaffolds .env.local when absent (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  refute [ -f "${TEMP_DIR}/.env.local" ]
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert [ -f "${TEMP_DIR}/.env.local" ]
  # Scaffold carries guidance, not derived values (no SETUP_* metadata).
  run grep -E '^SETUP_CONF_HASH=' "${TEMP_DIR}/.env.local"
  assert_failure
}

@test "apply does NOT overwrite an existing .env.local (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  printf 'ROS_DOMAIN_ID=42\n' > "${TEMP_DIR}/.env.local"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run cat "${TEMP_DIR}/.env.local"
  assert_output "ROS_DOMAIN_ID=42"
}

@test "apply migrates a legacy .env cache to .env.generated + backs it up" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  # layout: .env IS the cache (carries the auto-gen marker) and
  # .env.generated does not exist yet.
  cat > "${TEMP_DIR}/.env" <<'EOF'
IMAGE_NAME=legacycache
SETUP_CONF_HASH=deadbeef
EOF
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  # The stale cache is backed up and a fresh derived cache is written.
  assert [ -f "${TEMP_DIR}/.env.bak" ]
  run grep -E '^IMAGE_NAME=legacycache$' "${TEMP_DIR}/.env.bak"
  assert_success
  assert [ -f "${TEMP_DIR}/.env.generated" ]
  # .env is no longer the cache: it is the scaffolded overlay (no marker).
  run grep -E '^SETUP_CONF_HASH=' "${TEMP_DIR}/.env"
  assert_failure
}

@test "apply emits env_file: .env then .env.local on the devel service (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run grep -A2 -E '^    env_file:' "${TEMP_DIR}/compose.yaml"
  assert_success
  assert_output --partial "- .env"
  assert_output --partial "- .env.local"
}

@test "apply generates .env and scaffolds .env.local (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert [ -f "${TEMP_DIR}/.env" ]
  assert [ -f "${TEMP_DIR}/.env.local" ]
  run grep -F 'Auto-generated' "${TEMP_DIR}/.env"
  assert_success
}

@test "apply rewrites .env but never rewrites .env.local (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  printf 'OPERATOR=mine\n' > "${TEMP_DIR}/.env.local"
  printf 'HAND_EDIT=lost\n' > "${TEMP_DIR}/.env"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run cat "${TEMP_DIR}/.env.local"
  assert_output "OPERATOR=mine"
  run grep -qxF 'HAND_EDIT=lost' "${TEMP_DIR}/.env"
  assert_failure
}

@test "apply routes [environment] env_N into .env, not the compose environment: block (#868)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  # The template already declares [environment] and TOML refuses a table
  # declared twice, so the entry goes in through the writer, which lands
  # it inside the existing table rather than under a second header.
  # `env_N` has no array-of-tables home in the bridge's array spec, so it
  # stays a quoted scalar key -- which is what the writer emits here.
  _upsert_conf_value "${TEMP_DIR}/setup.toml" environment env_1 \
    "ROS_DOMAIN_ID=42"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run grep -xF "ROS_DOMAIN_ID='42'" "${TEMP_DIR}/.env"
  assert_success
  run grep -F 'ROS_DOMAIN_ID' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

# ════════════════════════════════════════════════════════════════════
# config/<component>/ structured app-config dev bind-mount (S4),
# generalised over the component name.
#
# The population is the glob `config/*/` -- every directory that is an
# immediate child of the repo's config/ -- the SAME population
# _collect_deploy_binds already globs for deploy.manifest. There is no
# name list: `app` was never a real shape (no repo in the org has one)
# and a hand-kept list of component names would decay the moment a repo
# invented a new one. Each component derives its own destination,
# /opt/app/config/<name>, so N components no longer contend for one path.
# ════════════════════════════════════════════════════════════════════
@test "apply dev-binds each config/<component>/ into the devel service (#504/#1000)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config/realsense"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run grep -F './config/realsense:/opt/app/config/realsense' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "apply dev-binds two component dirs to two distinct destinations (#1000)" {
  # The destination derivation is <root>/<dirname>, and the sources are
  # siblings of ONE directory -- the filesystem already guarantees their
  # names are unique, so two components can never derive the same target.
  # That is why there is no tie-break rule here, unlike
  # _collect_deploy_binds (which keys by basename ACROSS parents and
  # therefore does need a duplicate-basename error).
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config/realsense" "${TEMP_DIR}/config/ros1_bridge"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  run grep -F './config/realsense:/opt/app/config/realsense' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F './config/ros1_bridge:/opt/app/config/ros1_bridge' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "apply dev-binds config/shell and config/pip too, and says which (#1000)" {
  # The decision, pinned: EVERY config/<x>/ qualifies, including the two
  # build-time ones. config/shell (bashrc / bashrc.d / terminator / tmux)
  # and config/pip (requirements.txt) are consumed by a DIFFERENT channel
  # with a disjoint destination and a disjoint lifetime -- the Dockerfile's
  # layered `COPY config "${CONFIG_DIR}"` into /tmp/config, read by
  # build-time RUNs and then `sudo rm -rf`'d in the same RUN. /tmp/config
  # does not exist when the container starts, so a bind at
  # /opt/app/config/<x> cannot shadow it: not at a path, not at a moment.
  # Including them costs two inert mounts; excluding them would cost a
  # name list in the code, which decays.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config/shell" "${TEMP_DIR}/config/pip"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "config components provisioned"
  assert_output --partial "pip"
  assert_output --partial "shell"
  run grep -F './config/shell:/opt/app/config/shell' "${TEMP_DIR}/compose.yaml"
  assert_success
  run grep -F './config/pip:/opt/app/config/pip' "${TEMP_DIR}/compose.yaml"
  assert_success
}

@test "apply omits the config bind when no component dir exists, and SAYS so (#504/#1000)" {
  # The defect closed here was not only the wrong directory name -- it
  # was that the miss was silent. Mounting nothing stays the behaviour
  # (there is nothing to mount); being quiet about it does not.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "no config/<component>/ directory"
  run grep -F '/opt/app/config' "${TEMP_DIR}/compose.yaml"
  assert_failure
}

@test "apply WARNs about config files sitting directly under config/ (#1000)" {
  # urg_node_humble (config/params_*.yaml) and seggpt
  # (config/phase0_driver.yaml) are live examples: real config that
  # NEITHER half provisions, because provisioning is per-component-DIR.
  # The discriminator for "content" vs "placeholder" is the leading dot,
  # a property of the entry -- config/.gitkeep, which init.sh seeds into
  # every new repo, must not trip this.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config"
  : > "${TEMP_DIR}/config/params_ether.yaml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "[setup] WARN :"
  assert_output --partial "params_ether.yaml"
}

@test "apply stays quiet about the config/.gitkeep placeholder (#1000)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config"
  : > "${TEMP_DIR}/config/.gitkeep"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  refute_output --partial ".gitkeep"
}

# why: the selector reaches the real apply path
@test "apply names the preset selector and the file it resolves to (#826)" {
  # Wired through _report_config_components rather than at a second call
  # site, so both halves of the config channel report it -- but "covered
  # by construction" is exactly the claim base#1000 falsified (a hardcoded
  # directory name meant the dev bind was never taken and nothing said
  # so). So this asserts through the command a user actually runs.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config/realsense/yaml"
  : > "${TEMP_DIR}/config/realsense/yaml/none.yaml"
  ln -s config/realsense/yaml/none.yaml "${TEMP_DIR}/camera.yaml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "camera.yaml -> config/realsense/yaml/none.yaml"
}

# why: a broken selector reaches the real apply path
@test "apply WARNs when the preset selector resolves to nothing (#826)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  mkdir -p "${TEMP_DIR}/config/realsense/yaml"
  ln -s config/realsense/yaml/gone.yaml "${TEMP_DIR}/camera.yaml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  assert_output --partial "[setup] WARN :"
  assert_output --partial "camera.yaml -> config/realsense/yaml/gone.yaml"
}

@test "main reset --yes works on first-time bootstrap (no prior .local or setup.conf) (#174)" {
  rm -f "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/setup.toml"
  run main reset --yes --base-path "${TEMP_DIR}"
  assert_success
  # First-time bootstrap is a no-op: no override existed, no snapshot
  # existed, so nothing to clear and no .bak files written.
  refute [ -f "${TEMP_DIR}/setup.toml.bak" ]
  refute [ -f "${TEMP_DIR}/setup.toml.bak" ]
}

# ════════════════════════════════════════════════════════════════════
# i18n
# ════════════════════════════════════════════════════════════════════
@test "_setup_msg returns English messages by default" {
  _LANG="en"
  [[ "$(_setup_msg env "done")" =~ updated ]]
}

@test "_setup_msg returns Traditional Chinese messages when _LANG=zh-TW" {
  _LANG="zh-TW"
  [[ "$(_setup_msg env "done")" =~ 更新完成 ]]
}

@test "_setup_msg returns Simplified Chinese messages when _LANG=zh-CN" {
  _LANG="zh-CN"
  [[ "$(_setup_msg env "done")" =~ 更新完成 ]]
}

@test "_setup_msg returns Japanese messages when _LANG=ja" {
  _LANG="ja"
  [[ "$(_setup_msg env "done")" =~ 更新完了 ]]
}

@test "_setup_msg env_comment and unknown_arg are defined in zh" {
  _LANG="zh-TW"
  [[ "$(_setup_msg env comment)" =~ 自動偵測 ]]
  [[ "$(_setup_msg errors unknown_arg)" =~ 未知參數 ]]
}

@test "_setup_msg env_comment and unknown_arg are defined in zh-CN" {
  _LANG="zh-CN"
  [[ "$(_setup_msg env comment)" =~ 自动检测 ]]
  [[ "$(_setup_msg errors unknown_arg)" =~ 未知参数 ]]
}

@test "_setup_msg env_comment and unknown_arg are defined in ja" {
  _LANG="ja"
  [[ "$(_setup_msg env comment)" =~ 自動検出 ]]
  [[ "$(_setup_msg errors unknown_arg)" =~ 不明な引数 ]]
}

@test "_msg falls back to English when _LANG is unknown" {
  _LANG="xx"
  [[ "$(_setup_msg env "done")" =~ updated ]]
  [[ "$(_setup_msg env comment)" =~ Auto-detected ]]
  [[ "$(_setup_msg errors unknown_arg)" =~ "Unknown argument" ]]
}

# ════════════════════════════════════════════════════════════════════
# [build] section (arg_N KEY=VALUE schema)
# ════════════════════════════════════════════════════════════════════
@test "[build] template defaults ship TW mirrors via arg_N" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
    grep '^APT_MIRROR_UBUNTU=' '${TEMP_DIR}/.env.generated'
    grep '^APT_MIRROR_DEBIAN=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "APT_MIRROR_UBUNTU=tw.archive.ubuntu.com"
  assert_output --partial "APT_MIRROR_DEBIAN=mirror.twds.com.tw"
}

@test "[build] arg_N override replaces TW default when set" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build arg_1 \
    "APT_MIRROR_UBUNTU=archive.ubuntu.com"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build arg_2 \
    "APT_MIRROR_DEBIAN=deb.debian.org"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
    grep '^APT_MIRROR_UBUNTU=' '${TEMP_DIR}/.env.generated'
    grep '^APT_MIRROR_DEBIAN=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "APT_MIRROR_UBUNTU=archive.ubuntu.com"
  assert_output --partial "APT_MIRROR_DEBIAN=deb.debian.org"
}

@test "[build] the apt_mirror_* named keys lose to any layer's [[build.args]]" {
  # The pre-arg_N named keys have NO published compatibility promise --
  # doc/deprecations.md schedules only `[deploy] runtime`. The lift in
  # _apply_setup fires only when the whole layer chain supplies no arg_N,
  # and the shipped template always supplies [[build.args]], so a repo
  # setup.toml still carrying the named keys is overridden by the
  # template's values rather than read. This records that, so the next
  # reader does not take the lift for a contract it is not.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[build]
apt_mirror_ubuntu = "mirror.example.com"
tz = "Asia/Tokyo"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
    grep '^APT_MIRROR_UBUNTU=' '${TEMP_DIR}/.env.generated'
    grep '^TZ=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "APT_MIRROR_UBUNTU=tw.archive.ubuntu.com"
  assert_output --partial "TZ=Asia/Taipei"
  refute_output --partial "mirror.example.com"
}

@test "[build] user-added arg_N propagates to .env" {
  # Dockerfile with `ARG PYTHON_VERSION` can pick up a user-added
  # build arg. Extra args land in .env so compose build.args can
  # reference them.
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build arg_9 \
    "PYTHON_VERSION=3.12"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
    grep '^PYTHON_VERSION=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "PYTHON_VERSION=3.12"
}

# why: setup.toml spells extra build args as [[build.args]] entries; the
# generated comment must not name the old INI key arg_N
@test "[build] extra-args comment in .env.generated names [[build.args]] (base#1365)" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build arg_9 \
    "PYTHON_VERSION=3.12"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' >/dev/null 2>&1
    grep '^# .*Extra build args' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "[[build.args]]"
  refute_output --partial "arg_N"
}

@test "[build] target_arch = arm64 writes TARGET_ARCH to .env" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build target_arch arm64
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' >/dev/null 2>&1
    grep '^TARGET_ARCH=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "TARGET_ARCH=arm64"
}

@test "[build] target_arch empty omits TARGET_ARCH from .env" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  # Explicit empty value (the template's default)
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build target_arch ""
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' >/dev/null 2>&1
    grep -c '^TARGET_ARCH=' '${TEMP_DIR}/.env.generated'
  "
  # grep -c prints "0" and exits 1 when pattern missing; we want exactly that.
  assert_failure
  assert_output "0"
}

@test "[build] network = host writes BUILD_NETWORK to .env" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build network host
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' >/dev/null 2>&1
    grep '^BUILD_NETWORK=' '${TEMP_DIR}/.env.generated'
  "
  assert_success
  assert_output --partial "BUILD_NETWORK=host"
}

@test "[build] network empty omits BUILD_NETWORK from .env" {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  _upsert_conf_value "${TEMP_DIR}/setup.toml" build network ""
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' >/dev/null 2>&1
    grep -c '^BUILD_NETWORK=' '${TEMP_DIR}/.env.generated'
  "
  assert_failure
  assert_output "0"
}

# ════════════════════════════════════════════════════════════════════
# Workspace writeback (first-time / user edit / opt-out)
# ════════════════════════════════════════════════════════════════════
@test "workspace first-time: writes \${WS_PATH} variable form (portable)" {
  # Regression (v0.9.4): writeback used to bake the absolute host path
  # into setup.conf. Committing that file broke other machines whose
  # filesystem layout differed. Now we write the \${WS_PATH} variable
  # form so docker-compose resolves it per-machine from .env.
  local _repo="${TEMP_DIR}/repo"
  mkdir -p "${_repo}"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${_repo}' 2>&1
  "
  assert_success
  assert [ -f "${_repo}/setup.toml" ]
  # The write is a `[[volumes]]` entry; the bridge numbers it back.
  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
}

@test "workspace second-run: \${WS_PATH} form re-detects per machine" {
  # Round-trip: first-time writes \${WS_PATH} form → second run reads
  # setup.conf, sees the variable reference, and re-runs detect_ws_path
  # so WS_PATH in .env reflects THIS machine (not the one that first
  # committed the file).
  local _repo="${TEMP_DIR}/repo"
  mkdir -p "${_repo}"
  bash -c "source /source/dist/script/docker/wrapper/setup.sh; main apply --base-path '${_repo}'" \
    >/dev/null 2>&1
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${_repo}' 2>&1
    grep '^WS_PATH=' '${_repo}/.env.generated'
    toml_bridge_parse '${_repo}/setup.toml' --kv | grep 'mount_1'
  "
  assert_success
  # WS_PATH is a non-empty absolute path — exact value depends on the
  # sandbox, but it must not be the literal variable string.
  refute_output --partial 'WS_PATH=${WS_PATH}'
  assert_output --regexp 'WS_PATH=/[^[:space:]]+'
  # mount_1 stays as the portable variable form (read back through the
  # bridge: the file carries it as a `[[volumes]]` entry).
  assert_output --partial 'mount_1	${WS_PATH}:/home/${USER_NAME}/work'
}

@test "workspace second-run: respects user-pinned absolute path via setup.conf (#174)" {
  local _repo="${TEMP_DIR}/repo"
  local _pin="${TEMP_DIR}/custom_ws"
  mkdir -p "${_repo}" "${_pin}"
  bash -c "source /source/dist/script/docker/wrapper/setup.sh; main apply --base-path '${_repo}'" \
    >/dev/null 2>&1
  # user pins go into the override file (.local), not the
  # materialized snapshot.
  # printf rather than a heredoc: the target has to carry a LITERAL
  # ${USER_NAME} for compose to interpolate, and only a single-quoted
  # format keeps it out of the shell's hands while %s still takes the pin.
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_pin}" > "${_repo}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${_repo}' 2>&1
    grep '^WS_PATH=' '${_repo}/.env.generated'
    toml_bridge_parse '${_repo}/setup.toml' --kv | grep 'mount_1'
  "
  assert_success
  # Effective WS_PATH on this machine is the user-pinned absolute path.
  assert_output --partial "WS_PATH=${_pin}"
  # The override file (.local) keeps the pinned form verbatim — apply
  # doesn't rewrite user intent. The pin is a `[[volumes]]` entry now, so
  # it is read back through the bridge, which numbers it mount_1.
  assert_output --partial "mount_1	${_pin}:"
}

@test "workspace second-run: stale setup.conf path is harmlessly overwritten (#174)" {
  # setup.conf was tracked → cross-machine clones inherited
  # alice's absolute path on bob's checkout, forcing setup.sh to
  # detect-and-rewrite. setup.conf is gitignored + a derived
  # snapshot, so the only way a "stale" path lands is a manual edit
  # between applies. Apply now silently regenerates setup.conf from
  # template + .local (which contain the portable form) — no warning
  # needed, the stale value is gone after one apply.
  local _repo="${TEMP_DIR}/repo"
  mkdir -p "${_repo}"
  bash -c "source /source/dist/script/docker/wrapper/setup.sh; main apply --base-path '${_repo}'" \
    >/dev/null 2>&1
  sed -i 's|^mount_1.*|mount_1 = /nonexistent/stale/ws:/home/${USER_NAME}/work|' \
    "${_repo}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${_repo}' 2>&1
    grep '^WS_PATH=' '${_repo}/.env.generated'
  "
  assert_success
  # Stale path does not leak into .env (apply regenerates from .local +
  # template + fresh ws_path detection, ignoring the manually-mutated
  # setup.conf entry for [volumes]).
  refute_output --partial "WS_PATH=/nonexistent/stale/ws"
}

@test "fresh bootstrap: empty dir + main apply emits workspace mount in compose.yaml (#201 regression)" {
  # bug: bootstrap wrote mount_1 to <repo>/setup.toml, then
  # immediately reloaded via _load_setup_conf which only consulted
  # setup.local.toml (empty) + template (empty mount_1). The just-written
  # value was lost and compose.yaml omitted the workspace mount.
  # (2-file model): bootstrap writes to <repo>/setup.toml and
  # _load_setup_conf reads from the same file, so the reload picks up
  # the freshly-written mount_1.
  local _repo="${TEMP_DIR}/fresh"
  mkdir -p "${_repo}"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${_repo}' 2>&1
  "
  assert_success
  # compose.yaml contains the workspace mount line (portable form)
  run grep -F -- '${WS_PATH}:/home/${USER_NAME}/work' "${_repo}/compose.yaml"
  assert_success
}

@test "workspace opt-out: cleared mount_1 means no workspace mount in compose" {
  local _repo="${TEMP_DIR}/repo"
  mkdir -p "${_repo}"
  bash -c "source /source/dist/script/docker/wrapper/setup.sh; main apply --base-path '${_repo}'" \
    >/dev/null 2>&1
  # User clears mount_1 (opt-out): the bootstrap wrote it as a
  # `[[volumes]]` block, so clearing it is emptying that block's fields.
  sed -i 's|^source = .*|source = ""|; s|^target = .*|target = ""|' "${_repo}/setup.toml"
  bash -c "source /source/dist/script/docker/wrapper/setup.sh; main apply --base-path '${_repo}'" \
    >/dev/null 2>&1
  # mount_1 stays empty (not re-populated)
  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	'
  # compose.yaml has no workspace mount
  run grep ':/home/${USER_NAME}/work' "${_repo}/compose.yaml"
  assert_failure
}

# why: base#1148. Removing an entry of a `[[volumes]]` array COMPACTS the
# ones after it, and slot 1 is the workspace bind -- by POSITION and
# nothing else. So `setup.sh remove volumes.mount_1` promoted the
# operator's next bind into the workspace position. Measured on this
# fixture: the removal reported success and exit 0, no warning was
# emitted, and `_reconcile_workspace_path` read the promoted absolute
# source as a deliberately pinned workspace -- WS_PATH resolved to the
# data directory, so the container's workspace bound there instead of the
# repo. The removal is refused now, which is asked here of the
# reconciliation and of the real merge rather than of the file text.
@test "setup.sh remove: slot 1 of [volumes] is refused, so WS_PATH is not redirected into a surviving bind" {
  local _repo="${TEMP_DIR}/wsrepo"
  local _data="${TEMP_DIR}/wsdata"
  mkdir -p "${_repo}" "${_data}"
  # shellcheck disable=SC2016  # literal ${WS_PATH} / ${USER_NAME} is the portable form stored in setup.toml
  printf '[[volumes]]\nsource = "${WS_PATH}"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "%s"\ntarget = "/data"\n' \
    "${_data}" > "${_repo}/setup.toml"

  run main remove volumes.mount_1 --base-path "${_repo}"
  assert_failure
  assert_output --partial 'setup.sh set volumes.mount_1'

  # detect_ws_path has no `*_ws` ancestor on the fixture path, so its
  # fallback is the repo root -- which is the answer only while the
  # portable mount_1 is still slot 1.
  local -a _vk=() _vv=()
  _load_setup_conf "${_repo}" volumes _vk _vv
  local _ws=""
  _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
  assert_equal "${_ws}" "$(cd "${_repo}" && pwd -P)"

  run toml_bridge_merge --kv /source/dist/setup.toml "${_repo}/setup.toml"
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
  assert_line "volumes	mount_2	${_data}:/data"
}

# why: base#1148, the other face of the same promotion.
# With the removal refused there is nothing in slot 1 but the
# workspace bind, so the reconciliation says nothing and writes nothing.
@test "setup.sh remove: a refused slot-1 removal leaves no bind for the stale-path rewrite to overwrite" {
  local _repo="${TEMP_DIR}/wsrepo"
  mkdir -p "${_repo}"
  # shellcheck disable=SC2016  # literal ${WS_PATH} / ${USER_NAME} is the portable form stored in setup.toml
  printf '[[volumes]]\nsource = "${WS_PATH}"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "/absent/data"\ntarget = "/data"\n' \
    > "${_repo}/setup.toml"

  run main remove volumes.mount_1 --base-path "${_repo}"
  assert_failure

  local -a _vk=() _vv=()
  _load_setup_conf "${_repo}" volumes _vk _vv
  local _ws=""
  run _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
  assert_success
  refute_output --partial 'was not found on this machine'

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
  assert_line 'volumes	mount_2	/absent/data:/data'
}

# why: Clearing is not removing, and only the removal is contained.
# README publishes "clear it to opt out of mounting a workspace" and
# v0.9 rules that setup.sh does not re-populate it, so the command the
# refusal above names has to keep working on the very fixture that
# refusal fires on -- including leaving the extra bind in slot 2 where
# the operator put it. The cleared branch of the reconciliation is the
# silent one that touches no file, which is what the second parse pins.
@test "setup.sh set: clearing mount_1 still opts out with an extra bind present" {
  local _repo="${TEMP_DIR}/wsrepo"
  local _data="${TEMP_DIR}/wsdata"
  mkdir -p "${_repo}" "${_data}"
  # shellcheck disable=SC2016  # literal ${WS_PATH} / ${USER_NAME} is the portable form stored in setup.toml
  printf '[[volumes]]\nsource = "${WS_PATH}"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "%s"\ntarget = "/data"\n' \
    "${_data}" > "${_repo}/setup.toml"

  run main set volumes.mount_1 '' --base-path "${_repo}"
  assert_success

  local -a _vk=() _vv=()
  _load_setup_conf "${_repo}" volumes _vk _vv
  local _ws=""
  _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
  assert_equal "${_ws}" "$(cd "${_repo}" && pwd -P)"

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	'
  assert_line "volumes	mount_2	${_data}:/data"
}

# ════════════════════════════════════════════════════════════════════
# — --quiet flag + success confirmation output
# ════════════════════════════════════════════════════════════════════
@test "setup.sh set: prints 3-line confirmation by default" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set --base-path '${TEMP_DIR}' build.arg_4 ROS2_DISTRO=jazzy
  "
  assert_success
  assert_output --partial "[setup] set [build] arg_4 = ROS2_DISTRO=jazzy"
  assert_output --partial "[setup] file:"
  assert_output --partial "[setup] next: run 'just docker build' (auto-applies) or 'just docker setup apply'"
}

@test "setup.sh set --quiet: produces empty stdout" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set --quiet --base-path '${TEMP_DIR}' build.arg_4 ROS2_DISTRO=jazzy
  "
  assert_success
  assert_output ""
}

@test "setup.sh set -q: short form also suppresses output" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set -q --base-path '${TEMP_DIR}' build.arg_4 ROS2_DISTRO=jazzy
  "
  assert_success
  assert_output ""
}

@test "setup.sh set --quiet: still writes the value (mutation not skipped)" {
  bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set --quiet --base-path '${TEMP_DIR}' build.arg_4 ROS2_DISTRO=jazzy
  "
  # A numbered key is a `[[build.args]]` entry, and index N of the array
  # IS the key `arg_N`: this file had no block before, so the positions
  # below the one named are padded field-less and the value lands at the
  # index the command asked for. This assertion used to read `arg_1`,
  # which was the writer handing the entry a name the operator never
  # typed -- the WS_PATH-hijack shape when the family is `[volumes]`.
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line 'build	arg_4	ROS2_DISTRO=jazzy'
  refute_line --regexp '^build	arg_1	.'
}

@test "setup.sh add: prints 3-line confirmation by default" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main add --base-path '${TEMP_DIR}' build.arg HARDWARE=arm64
  "
  assert_success
  # The entry as setup.toml spells it, not an INI `arg_N` key (base#1354).
  assert_output --partial '[setup] add [[build.args]] key = "HARDWARE", value = "arm64"'
  assert_output --partial "[setup] file:"
  assert_output --partial "[setup] next: run 'just docker build' (auto-applies) or 'just docker setup apply'"
}

@test "setup.sh add --quiet: produces empty stdout" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main add --quiet --base-path '${TEMP_DIR}' build.arg HARDWARE=arm64
  "
  assert_success
  assert_output ""
}

@test "setup.sh remove: prints 3-line confirmation by default" {
  # `build.arg_1` is the first `[[build.args]]` block; the bridge numbers
  # it back as arg_1, which is the name `remove` is given below. The
  # confirmation names the entry as setup.toml spells it (base#1354).
  cat > "${TEMP_DIR}/setup.toml" <<EOC
[[build.args]]
key = "HARDWARE"
value = "arm64"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main remove --base-path '${TEMP_DIR}' build.arg_1
  "
  assert_success
  assert_output --partial '[setup] remove [[build.args]] key = "HARDWARE", value = "arm64"'
  assert_output --partial "[setup] file:"
  assert_output --partial "[setup] next: run 'just docker build' (auto-applies) or 'just docker setup apply'"
}

@test "setup.sh remove --quiet: produces empty stdout" {
  cat > "${TEMP_DIR}/setup.toml" <<EOC
[[build.args]]
key = "HARDWARE"
value = "arm64"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main remove --quiet --base-path '${TEMP_DIR}' build.arg_1
  "
  assert_success
  assert_output ""
}

@test "setup.sh reset --yes: prints next: hint and file: by default" {
  : > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main reset --yes --base-path '${TEMP_DIR}'
  "
  assert_success
  assert_output --partial "[setup]"
  assert_output --partial "[setup] file:"
  assert_output --partial "[setup] next: run 'just docker build' (auto-applies) or 'just docker setup apply'"
}

@test "setup.sh reset --yes backs up .env as well as setup.toml and .env.generated (base#2541)" {
  printf '# old conf\n' > "${TEMP_DIR}/setup.toml"
  printf 'OLD_ENV=1\n' > "${TEMP_DIR}/.env"
  printf 'IMAGE_NAME=oldimg\n' > "${TEMP_DIR}/.env.generated"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main reset --yes --quiet --base-path '${TEMP_DIR}'
  "
  assert_success
  assert [ -f "${TEMP_DIR}/setup.toml.bak" ]
  assert [ -f "${TEMP_DIR}/.env.generated.bak" ]
  assert [ -f "${TEMP_DIR}/.env.bak" ]
  run grep -x 'OLD_ENV=1' "${TEMP_DIR}/.env.bak"
  assert_success
}

@test "setup.sh reset confirm prompt + help name every backup in every locale (base#2541)" {
  local _lang _msg
  for _lang in en zh-TW zh-CN ja; do
    _msg="$(bash -c "
      source /source/dist/script/docker/wrapper/setup.sh
      _LANG='${_lang}'
      _setup_msg reset confirm
    ")"
    [[ "${_msg}" == *"setup.toml.bak"* ]] || fail "${_lang} confirm lacks setup.toml.bak: ${_msg}"
    [[ "${_msg}" == *".env.bak"* ]] || fail "${_lang} confirm lacks .env.bak: ${_msg}"
    [[ "${_msg}" == *".env.generated.bak"* ]] || fail "${_lang} confirm lacks .env.generated.bak: ${_msg}"
  done
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    usage
  "
  local _reset_help
  _reset_help="$(printf '%s\n' "${output}" | sed -n '/^  reset \[-y|--yes\]/,/^  deploy /p')"
  [[ -n "${_reset_help}" ]] || fail "no reset entry in usage: ${output}"
  [[ "${_reset_help}" == *"setup.toml.bak"* ]] || fail "reset help lacks setup.toml.bak: ${_reset_help}"
  [[ "${_reset_help}" == *".env.bak"* ]] || fail "reset help lacks .env.bak: ${_reset_help}"
  [[ "${_reset_help}" == *".env.generated.bak"* ]] || fail "reset help lacks .env.generated.bak: ${_reset_help}"
}

@test "setup.sh reset --yes --quiet: produces empty stdout" {
  : > "${TEMP_DIR}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main reset --yes --quiet --base-path '${TEMP_DIR}'
  "
  assert_success
  assert_output ""
}

@test "setup.sh apply --quiet: suppresses the env_done + USER=... summary" {
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --quiet --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  refute_output --partial "[setup] USER="
}

# ════════════════════════════════════════════════════════════════════
# setup.sh apply CLI flags (--gui / --no-x11-cookie / --print-resolved)
# ════════════════════════════════════════════════════════════════════
@test "apply --gui off overrides [gui] mode via print-resolved (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "force"
EOF
  # Baseline: mode=force resolves GUI_ENABLED=true regardless of host
  # GUI detection.
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "GUI_MODE=force"
  assert_output --partial "GUI_ENABLED=true"
  # CLI override flips GUI to off, ignoring setup.conf.
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --gui off --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "GUI_MODE=off"
  assert_output --partial "GUI_ENABLED=false"
}

@test "apply --gui=force enables GUI even when setup.conf says off (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "off"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --gui=force --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "GUI_MODE=force"
  assert_output --partial "GUI_ENABLED=true"
}

@test "apply --gui rejects values outside auto|force|off (#338)" {
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --gui bogus 2>&1
  "
  assert_failure
  assert_output --partial "Invalid value"
}

@test "apply --print-resolved prints KEY=VALUE state without writing .env (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "off"

[deploy]
gpu_mode = "off"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>/dev/null
  "
  assert_success
  # Expected resolved lines
  assert_output --partial "GUI_MODE=off"
  assert_output --partial "GUI_ENABLED=false"
  assert_output --partial "GPU_MODE=off"
  assert_output --partial "GPU_ENABLED=false"
  # And NO file was written.
  [[ ! -f "${TEMP_DIR}/.env.generated" ]]
  [[ ! -f "${TEMP_DIR}/compose.yaml" ]]
}

@test "apply --print-resolved respects --gui override in the dump (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "auto"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    SETUP_DETECT_JETSON=false main apply --base-path '${TEMP_DIR}' --gui force --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "GUI_MODE=force"
  assert_output --partial "GUI_ENABLED=true"
}

@test "apply --no-x11-cookie records X11_COOKIE_SKIP=1 in print-resolved (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "auto"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --no-x11-cookie --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "X11_COOKIE_SKIP=1"
}

@test "apply without --no-x11-cookie records X11_COOKIE_SKIP=0 (default) (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "auto"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "X11_COOKIE_SKIP=0"
}

@test "apply SETUP_GUI env var overrides setup.conf when --gui not passed (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "force"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    SETUP_GUI=off main apply --base-path '${TEMP_DIR}' --print-resolved 2>/dev/null
  "
  assert_success
  assert_output --partial "GUI_MODE=off"
  assert_output --partial "GUI_ENABLED=false"
}

@test "apply --gui CLI wins over SETUP_GUI env var (resolution order CLI > env) (#338)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "auto"
EOF
  cat > "${TEMP_DIR}/Dockerfile" <<'EOC'
FROM scratch AS sys
FROM sys AS base
FROM base AS devel
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    SETUP_GUI=off main apply --base-path '${TEMP_DIR}' --gui force --print-resolved 2>/dev/null
  "
  assert_success
  # CLI --gui force wins
  assert_output --partial "GUI_MODE=force"
}

# ════════════════════════════════════════════════════════════════════
# P2: propagation + non-privileged guard
# ════════════════════════════════════════════════════════════════════
@test "apply warns when device propagation used without privileged (#450 P2)" {
  mkdir -p "${TEMP_DIR}"
  cat > "${TEMP_DIR}/setup.toml" <<'EOC'
[security]
privileged = false

[[devices]]
path = "/dev:/dev:rslave"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>&1
  "
  assert_success
  assert_output --partial "propagation"
  assert_output --partial "privileged"
}

@test "apply suppresses propagation warning when privileged is true (#450 P2)" {
  mkdir -p "${TEMP_DIR}"
  cat > "${TEMP_DIR}/setup.toml" <<'EOC'
[security]
privileged = true

[[devices]]
path = "/dev:/dev:rslave"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>&1
  "
  assert_success
  refute_output --partial "propagation"
}

# ════════════════════════════════════════════════════════════════════
# P4: duplicate device/volume target path detection
# ════════════════════════════════════════════════════════════════════
@test "apply warns when device and volume have same target path (#450 P4)" {
  mkdir -p "${TEMP_DIR}"
  # The mount used to be numbered mount_5 to show the slot number is not
  # what pairs it with the device; a TOML array of tables is numbered by
  # POSITION, so the sole entry is mount_1 here. The pairing is still the
  # target path, which is what the warning is about.
  cat > "${TEMP_DIR}/setup.toml" <<'EOC'
[[devices]]
path = "/dev:/dev:rslave"

[[volumes]]
source = "/dev"
target = "/dev"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>&1
  "
  assert_success
  assert_output --partial "duplicate"
}

@test "apply does NOT warn duplicate when device and volume targets differ (#450 P4)" {
  mkdir -p "${TEMP_DIR}"
  cat > "${TEMP_DIR}/setup.toml" <<'EOC'
[[devices]]
path = "/dev:/dev:rslave"

[[volumes]]
source = "/data"
target = "/data"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' --print-resolved 2>&1
  "
  assert_success
  refute_output --partial "duplicate"
}

# ════════════════════════════════════════════════════════════════════
# S7: runtime.env retired. apply no longer emits it; [environment]
# still reaches compose.yaml (and is baked as ENV for the field via S3).
# ════════════════════════════════════════════════════════════════════
@test "apply no longer emits runtime.env; [environment] still reaches the container (#868)" {
  # `env_N` has no array-of-tables home in the bridge's array spec, so the
  # entries stay quoted scalar keys under [environment].
  cat > "${TEMP_DIR}/setup.toml" <<'EOC'
[environment]
env_1 = "FOO=bar"
env_2 = "BAR=${FOO}_x"
EOC
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  # runtime.env is retired -- it must NOT be created.
  assert [ ! -f "${TEMP_DIR}/runtime.env" ]
  # The resolved (cross-ref expanded) values still reach the container --
  # through the generated .env now, not the compose environment: list.
  run grep -xF "BAR='bar_x'" "${TEMP_DIR}/.env"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# apply refuses an unknown table or a misspelt key (base#1328)
#
# PRD invariant 2: a table no reader knows, or a key in a known table no
# reader reads, used to pass apply with rc=0 and no WARN/ERROR -- the
# operator's setting was dropped and the default applied (`gpu_cuont = "1"`
# generated `count: all`). apply now refuses it after the chain is merged
# and before anything is generated: ERROR, the layer file, the table and
# the key, non-zero exit, `.env` and `compose.yaml` untouched.
#
# The `--config` layer of the issue is apply's `--local-conf` address
# (ADR-00000036), the one caller-named layer of the chain.
# ════════════════════════════════════════════════════════════════════

# Seed .env and compose.yaml with sentinels and keep a copy of each, so
# "untouched" is checked byte for byte with cmp. `run cat` + assert_output
# would not do: command substitution strips trailing newlines, so a
# rewrite that dropped or added one would still compare equal.
_seed_generated_sentinels() {
  printf 'SENTINEL_ENV=untouched\n' > "${TEMP_DIR}/.env"
  printf '# sentinel compose untouched\n' > "${TEMP_DIR}/compose.yaml"
  cp "${TEMP_DIR}/.env" "${TEMP_DIR}/.env.orig"
  cp "${TEMP_DIR}/compose.yaml" "${TEMP_DIR}/compose.yaml.orig"
}

_assert_generated_untouched() {
  run cmp "${TEMP_DIR}/.env.orig" "${TEMP_DIR}/.env"
  assert_success
  run cmp "${TEMP_DIR}/compose.yaml.orig" "${TEMP_DIR}/compose.yaml"
  assert_success
}

# Run apply over TEMP_DIR with JSON logs and stdout/stderr apart, so a
# refusal is judged by assert_refusal: exit status, empty stdout, event id
# and its file/table/key attributes (base#1400). Extra args go to apply.
_run_apply_refusal() {
  run --separate-stderr env LOG_FORMAT=json bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path "$@"
  ' _ "${TEMP_DIR}" "$@"
}

@test "apply refuses an unknown table in setup.toml, naming the file and the table (base#1328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy2]
x = "1"
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_table "file=${TEMP_DIR}/setup.toml" "table=deploy2"
  _assert_generated_untouched
}

@test "apply refuses an unknown table that carries no key, naming the file and the table (base#1328)" {
  # An empty table projects no key/value row, so a check that walks only
  # the rows never sees it: the table itself has to be judged.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy2]
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_table "file=${TEMP_DIR}/setup.toml" "table=deploy2"
  _assert_generated_untouched
}

@test "apply refuses an unknown table whose only key is an empty array (base#1328)" {
  # `args = []` is a zero-entry declaration: the KV view emits no row for
  # it, so the table is invisible to a row walk here too.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy2]
args = []
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_table "file=${TEMP_DIR}/setup.toml" "table=deploy2"
  _assert_generated_untouched
}

@test "apply refuses an empty array no reader reads in a known table (base#1328)" {
  # `args = []` declares the `args` family of [deploy] with no entry, so
  # the KV view emits no row and the table itself is known: a row walk and
  # a table walk both passed it with rc=0, though no reader consumes
  # deploy.args -- a populated [[deploy.args]] is refused as deploy.arg_1.
  # The empty declaration has to be judged against its table's families.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy]
gpu_count = "1"
args = []
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_key "file=${TEMP_DIR}/setup.toml" "table=deploy" "key=args"
  _assert_generated_untouched
}

@test "apply refuses a misspelt key in a known table of setup.toml (base#1328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy]
gpu_cuont = "1"
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_key "file=${TEMP_DIR}/setup.toml" "table=deploy" "key=gpu_cuont"
  _assert_generated_untouched
}

@test "apply refuses a misspelt key in setup.local.toml, naming that layer (base#1328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy]
gpu_count = "1"
EOF
  cat > "${TEMP_DIR}/setup.local.toml" <<'EOF'
[deploy]
gpu_cuont = "1"
EOF
  _seed_generated_sentinels
  _run_apply_refusal
  assert_refusal 1 apply_unknown_key "file=${TEMP_DIR}/setup.local.toml" "table=deploy" "key=gpu_cuont"
  _assert_generated_untouched
}

@test "apply refuses a misspelt key in a --local-conf layer, naming that layer (base#1328)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[deploy]
gpu_count = "1"
EOF
  cat > "${TEMP_DIR}/override.toml" <<'EOF'
[deploy]
gpu_cuont = "1"
EOF
  _seed_generated_sentinels
  _run_apply_refusal --local-conf "${TEMP_DIR}/override.toml"
  assert_refusal 1 apply_unknown_key "file=${TEMP_DIR}/override.toml" "table=deploy" "key=gpu_cuont"
  _assert_generated_untouched
}

@test "apply still accepts a per-stage key, [logging.<svc>] and a free-form reader key (base#1328)" {
  # Regression guard for the refusal above: these are all read by a
  # reader, so none of them may be refused.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gui]
mode = "off"

[deploy]
gpu_count = "1"

["stage:dev"]
"deploy.gpu_mode" = "off"

[logging.devel]
max_size = "50m"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  refute_output --partial "ERROR"
}

@test "apply still accepts the free-form [build] named keys and lifts them into build args (base#1328)" {
  # apt_mirror_ubuntu / apt_mirror_debian / tz have no SCHEMA_VALIDATOR
  # entry; _setup_apply reads them through _conf_get_into when no layer
  # supplies [[build.args]] -- the shipped template always does, so the
  # layer clears the array with `args = []` to make the lift fire. They
  # are known only by the free-form exemption in _setup_known_key, so
  # this is the test that guards it.
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[build]
args = []
apt_mirror_ubuntu = "mirror.example.org"
apt_mirror_debian = "deb.example.org"
tz = "Europe/Berlin"
EOF
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path '${TEMP_DIR}' 2>&1
  "
  assert_success
  refute_output --partial "ERROR"
  run grep -x 'APT_MIRROR_UBUNTU=mirror.example.org' "${TEMP_DIR}/.env.generated"
  assert_success
  run grep -x 'APT_MIRROR_DEBIAN=deb.example.org' "${TEMP_DIR}/.env.generated"
  assert_success
  run grep -x 'TZ=Europe/Berlin' "${TEMP_DIR}/.env.generated"
  assert_success
}

# why: `remove` on a layer that is there but cannot be parsed must say the
#      file is broken, not that the key is missing. _load_setup_conf_full
#      used to answer zero over zero keys on a failed parse, so the key
#      search ran over nothing and the operator was told `gui.mode` does
#      not exist in a file that names it (base#1398). The file must also be
#      left exactly as it was.
@test "remove on an unparsable setup.toml reports the parse failure, not a missing key (base#1398)" {
  # toml-fixture-lint: allow the parser's refusal of this layer IS the assertion
  printf '[gui]\nmode = "off\n' > "${TEMP_DIR}/setup.toml"
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before.toml"
  export LOG_FORMAT=json
  run --separate-stderr main remove gui.mode --base-path "${TEMP_DIR}"
  assert_refusal 1 conf_toml_parse_failed "path=${TEMP_DIR}/setup.toml"
  [[ "${stderr}" != *'"body":"conf_key_not_found"'* ]] \
    || fail "a parse failure was reported as a missing key: ${stderr}"
  run cmp "${TEMP_DIR}/before.toml" "${TEMP_DIR}/setup.toml"
  assert_success
}

_run_setup_apply_in() {
  local _repo="$1"
  run bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    main apply --base-path "$1" 2>&1
  ' _ "${_repo}"
}

_assert_local_stale_warn() {
  local _out="$1" _mount="$2" _warn_line=""
  _warn_line="$(printf '%s\n' "${_out}" | grep 'WARN' | grep -F 'setup.local.toml' | grep -F -- "${_mount}" || true)"
  [[ -n "${_warn_line}" ]] || fail "expected WARN line naming setup.local.toml and '${_mount}', got: ${_out}"
  [[ "${_out}" != *"Replaced it in"* ]] || fail "unexpected rewrite claim in output: ${_out}"
  [[ "${_out}" != *"Commit the updated setup.toml"* ]] || fail "unexpected commit hint in output: ${_out}"
}

@test "apply keeps setup.toml and setup.local.toml untouched when stale workspace mount comes from setup.local.toml (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = "/srv/mine"
target = "/workspace"
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo}/setup.local.toml"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"

  _run_setup_apply_in "${_repo}"
  assert_success
  _assert_local_stale_warn "${output}" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success
  assert [ ! -e "${_repo}/setup.toml.bak" ]

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	/srv/mine:/workspace'

  run grep '^WS_PATH=' "${_repo}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"

  run grep -F -- "- ${_mount}" "${_repo}/compose.yaml"
  assert_success
}

@test "apply keeps setup.toml untouched when setup.local.toml has stale /work mount (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/work"
  mkdir -p "${_repo}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = "/srv/mine"
target = "/workspace"
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/work"\n' \
    "${_absent}" > "${_repo}/setup.local.toml"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"

  _run_setup_apply_in "${_repo}"
  assert_success
  _assert_local_stale_warn "${output}" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success

  run grep '^WS_PATH=' "${_repo}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"

  run grep -F -- "- ${_mount}" "${_repo}/compose.yaml"
  assert_success
}

@test "apply still rewrites stale workspace mount in setup.toml when setup.local.toml does not define volumes (#3139)" {
  local _repo_plain="${TEMP_DIR}/repo_plain"
  local _repo_local="${TEMP_DIR}/repo_local"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo_plain}" "${_repo_local}"
  local _plain_real _local_real
  _plain_real="$(cd "${_repo_plain}" && pwd -P)"
  _local_real="$(cd "${_repo_local}" && pwd -P)"

  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo_plain}/setup.toml"
  _run_setup_apply_in "${_repo_plain}"
  assert_success
  assert_output --partial "Replaced it in ${_repo_plain}/setup.toml"
  assert_output --partial "'${_mount}'"
  run toml_bridge_parse "${_repo_plain}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
  run grep '^WS_PATH=' "${_repo_plain}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_plain_real}"
  run grep -F -- '- ${WS_PATH}:/home/${USER_NAME}/work' "${_repo_plain}/compose.yaml"
  assert_success
  run grep -F -- "${_absent}" "${_repo_plain}/compose.yaml"
  assert_failure

  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo_local}/setup.toml"
  cat > "${_repo_local}/setup.local.toml" <<'EOF'
[gui]
mode = "off"
EOF
  cp "${_repo_local}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  _run_setup_apply_in "${_repo_local}"
  assert_success
  assert_output --partial "Replaced it in ${_repo_local}/setup.toml"
  assert_output --partial "'${_mount}'"
  run cmp "${_repo_local}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success
  run toml_bridge_parse "${_repo_local}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
  run grep '^WS_PATH=' "${_repo_local}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_local_real}"
  run grep -F -- '- ${WS_PATH}:/home/${USER_NAME}/work' "${_repo_local}/compose.yaml"
  assert_success
  run grep -F -- "${_absent}" "${_repo_local}/compose.yaml"
  assert_failure
}

@test "_reconcile_workspace_path keeps cleared slot 1 in setup.toml when setup.local.toml has stale workspace mount (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = ""
target = ""

[[volumes]]
source = "/data"
target = "/data"
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo}/setup.local.toml"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"

  local -a _vk=() _vv=()
  _load_setup_conf "${_repo}" "volumes" _vk _vv
  local _ws="" _warn="${TEMP_DIR}/reconcile_cleared.warn" _got=""
  _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws >"${_warn}" 2>&1
  assert_equal "${_ws}" "${_repo_real}"
  _assert_local_stale_warn "$(cat "${_warn}")" "${_mount}"
  _get_conf_value _vk _vv "mount_1" "" _got
  assert_equal "${_got}" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	'
  assert_line 'volumes	mount_2	/data:/data'

  _run_setup_apply_in "${_repo}"
  assert_success
  _assert_local_stale_warn "${output}" "${_mount}"
  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success
  run grep '^WS_PATH=' "${_repo}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"
  run grep -F -- "- ${_mount}" "${_repo}/compose.yaml"
  assert_success
}

@test "_reconcile_workspace_path keeps setup.toml without volumes untouched when setup.local.toml has stale workspace mount (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[network]
mode = "host"
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo}/setup.local.toml"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"

  local -a _vk=() _vv=()
  _load_setup_conf "${_repo}" "volumes" _vk _vv
  local _ws="" _warn="${TEMP_DIR}/reconcile_novol.warn"
  _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws >"${_warn}" 2>&1
  assert_equal "${_ws}" "${_repo_real}"
  _assert_local_stale_warn "$(cat "${_warn}")" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  refute_output --partial 'volumes	'
}

@test "apply and _reconcile_workspace_path keep both files untouched when both setup.toml and setup.local.toml have stale workspace paths (#3139)" {
  local _case _repo _repo_real _shared_absent _local_absent _local_mount
  for _case in diff same; do
    _repo="${TEMP_DIR}/repo_${_case}"
    mkdir -p "${_repo}"
    _repo_real="$(cd "${_repo}" && pwd -P)"
    _shared_absent="${TEMP_DIR}/absent/shared-${_case}"
    if [[ "${_case}" == same ]]; then
      _local_absent="${_shared_absent}"
    else
      _local_absent="${TEMP_DIR}/absent/local-${_case}"
    fi
    _local_mount="${_local_absent}:/home/\${USER_NAME}/work"

    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${_shared_absent}" > "${_repo}/setup.toml"
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${_local_absent}" > "${_repo}/setup.local.toml"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup_local_${_case}.before"

    local -a _vk=() _vv=()
    _load_setup_conf "${_repo}" "volumes" _vk _vv
    local _ws="" _warn="${TEMP_DIR}/reconcile_${_case}.warn"
    _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws >"${_warn}" 2>&1
    assert_equal "${_ws}" "${_repo_real}"
    _assert_local_stale_warn "$(cat "${_warn}")" "${_local_mount}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup_local_${_case}.before"
    assert_success

    _run_setup_apply_in "${_repo}"
    assert_success
    _assert_local_stale_warn "${output}" "${_local_mount}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup_local_${_case}.before"
    assert_success
    run grep '^WS_PATH=' "${_repo}/.env.generated"
    assert_success
    assert_output "WS_PATH=${_repo_real}"
    run grep -F -- "- ${_local_mount}" "${_repo}/compose.yaml"
    assert_success
  done
}

_run_setup_apply_args() {
  run bash -c '
    source /source/dist/script/docker/wrapper/setup.sh
    main apply "$@" 2>&1
  ' _ "$@"
}

_assert_override_stale_warn() {
  local _out="$1" _file_label="$2" _mount="$3" _warn_line=""
  _warn_line="$(printf '%s\n' "${_out}" | grep 'WARN' | grep -F -- "${_file_label}" | grep -F -- "${_mount}" || true)"
  [[ -n "${_warn_line}" ]] || fail "expected WARN line naming ${_file_label} and '${_mount}', got: ${_out}"
  [[ "${_warn_line}" != *"setup.local.toml"* ]] || fail "expected WARN line to name ${_file_label} rather than setup.local.toml: ${_warn_line}"
  [[ "${_out}" != *"Replaced it in"* ]] || fail "unexpected rewrite claim in output: ${_out}"
  [[ "${_out}" != *"Commit the updated setup.toml"* ]] || fail "unexpected commit hint in output: ${_out}"
}

@test "apply --local-conf keeps setup.toml and override file untouched when stale workspace mount comes from --local-conf (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _override="${TEMP_DIR}/override.toml"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = "/srv/mine"
target = "/workspace"
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_override}"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_override}" "${TEMP_DIR}/override.toml.before"

  _run_setup_apply_args --base-path "${_repo}" --local-conf "${_override}"
  assert_success
  _assert_override_stale_warn "${output}" "override.toml" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_override}" "${TEMP_DIR}/override.toml.before"
  assert_success

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	/srv/mine:/workspace'

  run grep '^WS_PATH=' "${_repo}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"

  run grep -F -- "- ${_mount}" "${_repo}/compose.yaml"
  assert_success
}

@test "apply --local-conf with --output succeeds without mutating setup.toml when --local-conf has stale workspace mount (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _out_dir="${TEMP_DIR}/out"
  local _override="${TEMP_DIR}/override.toml"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}" "${_out_dir}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = ""
target = ""
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_override}"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_override}" "${TEMP_DIR}/override.toml.before"

  _run_setup_apply_args --base-path "${_repo}" --local-conf "${_override}" --output "${_out_dir}"
  assert_success
  _assert_override_stale_warn "${output}" "override.toml" "${_mount}"

  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_override}" "${TEMP_DIR}/override.toml.before"
  assert_success

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	'

  run grep '^WS_PATH=' "${_out_dir}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"

  run grep -F -- "- ${_mount}" "${_out_dir}/compose.yaml"
  assert_success
}

@test "apply --local-conf keeps both files untouched when both setup.toml and --local-conf have stale workspace paths (#3139)" {
  local _repo_both="${TEMP_DIR}/repo_both"
  local _repo_ctrl="${TEMP_DIR}/repo_ctrl"
  local _override_both="${TEMP_DIR}/override_both.toml"
  local _override_ctrl="${TEMP_DIR}/override_ctrl.toml"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo_both}" "${_repo_ctrl}"
  local _both_real _ctrl_real
  _both_real="$(cd "${_repo_both}" && pwd -P)"
  _ctrl_real="$(cd "${_repo_ctrl}" && pwd -P)"

  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo_both}/setup.toml"
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_override_both}"
  cp "${_repo_both}/setup.toml" "${TEMP_DIR}/setup_both.before"
  cp "${_override_both}" "${TEMP_DIR}/override_both.before"

  _run_setup_apply_args --base-path "${_repo_both}" --local-conf "${_override_both}"
  assert_success
  _assert_override_stale_warn "${output}" "override_both.toml" "${_mount}"
  run cmp "${_repo_both}/setup.toml" "${TEMP_DIR}/setup_both.before"
  assert_success
  run cmp "${_override_both}" "${TEMP_DIR}/override_both.before"
  assert_success
  run grep '^WS_PATH=' "${_repo_both}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_both_real}"
  run grep -F -- "- ${_mount}" "${_repo_both}/compose.yaml"
  assert_success

  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo_ctrl}/setup.toml"
  cat > "${_override_ctrl}" <<'EOF'
[gui]
mode = "off"
EOF
  cp "${_override_ctrl}" "${TEMP_DIR}/override_ctrl.before"

  _run_setup_apply_args --base-path "${_repo_ctrl}" --local-conf "${_override_ctrl}"
  assert_success
  assert_output --partial "Replaced it in ${_repo_ctrl}/setup.toml"
  assert_output --partial "'${_mount}'"
  run cmp "${_override_ctrl}" "${TEMP_DIR}/override_ctrl.before"
  assert_success
  run toml_bridge_parse "${_repo_ctrl}/setup.toml" --kv
  assert_success
  assert_line 'volumes	mount_1	${WS_PATH}:/home/${USER_NAME}/work'
  run grep '^WS_PATH=' "${_repo_ctrl}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_ctrl_real}"
}

@test "apply re-detects WS_PATH over an inherited value when setup.local.toml has a stale workspace mount (#3139)" {
  local _repo="${TEMP_DIR}/repo"
  local _inherited="${TEMP_DIR}/inherited"
  local _absent="${TEMP_DIR}/absent/other-work"
  local _mount="${_absent}:/home/\${USER_NAME}/work"
  mkdir -p "${_repo}" "${_inherited}"
  local _repo_real
  _repo_real="$(cd "${_repo}" && pwd -P)"
  cat > "${_repo}/setup.toml" <<'EOF'
[[volumes]]
source = ""
target = ""
EOF
  printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
    "${_absent}" > "${_repo}/setup.local.toml"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"

  WS_PATH="${_inherited}" _run_setup_apply_args --base-path "${_repo}"
  assert_success
  local _apply_output="${output}"
  run grep '^WS_PATH=' "${_repo}/.env.generated"
  assert_success
  assert_output "WS_PATH=${_repo_real}"

  _assert_local_stale_warn "${_apply_output}" "${_mount}"
  run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup.toml.before"
  assert_success
  run cmp "${_repo}/setup.local.toml" "${TEMP_DIR}/setup.local.toml.before"
  assert_success
}

@test "_reconcile_workspace_path fails without rewriting files when reading local conf fails on second read (#3139)" {
  local _case _repo _local_file _absent _ws _reconcile_out _expect_mount
  for _case in default override; do
    _repo="${TEMP_DIR}/repo_${_case}"
    _absent="${TEMP_DIR}/absent/${_case}-work"
    mkdir -p "${_repo}"
    if [[ "${_case}" == default ]]; then
      _local_file="${_repo}/setup.local.toml"
      _expect_mount='/srv/mine:/workspace'
      printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    else
      _local_file="${TEMP_DIR}/override.toml"
      _expect_mount=''
      printf '[[volumes]]\nsource = ""\ntarget = ""\n' > "${_repo}/setup.toml"
    fi
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${_absent}" > "${_local_file}"
    local -a _vk=() _vv=()
    if [[ "${_case}" == override ]]; then
      _SETUP_CONF_LOCAL="${_local_file}" _load_setup_conf "${_repo}" "volumes" _vk _vv
    else
      _load_setup_conf "${_repo}" "volumes" _vk _vv
    fi
    # toml-fixture-lint: allow broken TOML forces the second personal-conf read to fail
    printf '[[volumes]]\nsource = "unterminated\n' > "${_local_file}"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    _ws=""
    if [[ "${_case}" == override ]]; then
      _SETUP_CONF_LOCAL="${_local_file}" run _reconcile_workspace_path \
        "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    else
      run _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    fi
    assert_failure
    _reconcile_out="${output}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    assert_success
    [[ "${_reconcile_out}" != *"Replaced it in"* ]] \
      || fail "unexpected rewrite claim in output: ${_reconcile_out}"
    run toml_bridge_parse "${_repo}/setup.toml" --kv
    assert_success
    assert_line "volumes	mount_1	${_expect_mount}"
  done
}

@test "apply stops without rewriting files or generating output when the personal conf becomes unreadable mid-run (#3139)" {
  local _case _repo _personal _apply_output _real_stat
  local -a _args=()
  _real_stat="$(command -v stat)"
  # toml-fixture-lint: allow broken TOML makes the personal conf unreadable mid-run
  printf '[[volumes]]\nsource = "unterminated\n' > "${TEMP_DIR}/broken.toml"
  for _case in default override; do
    _repo="${TEMP_DIR}/repo_${_case}"
    mkdir -p "${_repo}"
    printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    _args=(--base-path "${_repo}")
    _personal="${_repo}/setup.local.toml"
    if [[ "${_case}" == override ]]; then
      _personal="${TEMP_DIR}/override.toml"
      _args+=(--local-conf "${_personal}")
    fi
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${TEMP_DIR}/absent/${_case}-work" > "${_personal}"
    mock_cmd stat "if [[ \"\$*\" == *'/dev/dri/'* ]]; then
  cat '${TEMP_DIR}/broken.toml' > '${_personal}'
  : > '${TEMP_DIR}/broken_${_case}'
fi
exec '${_real_stat}' \"\$@\""

    SETUP_DETECT_DRI_GROUPS="" _run_setup_apply_args "${_args[@]}"
    _apply_output="${output}"
    assert_failure
    assert [ -e "${TEMP_DIR}/broken_${_case}" ]
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_personal}" "${TEMP_DIR}/broken.toml"
    assert_success
    [[ "${_apply_output}" != *"Replaced it in"* ]] \
      || fail "unexpected rewrite claim in output: ${_apply_output}"
    assert [ ! -e "${_repo}/compose.yaml" ]
    assert [ ! -e "${_repo}/.env.generated" ]
  done
}

@test "direct setup.sh apply stops without generating output when bootstrapping setup.toml fails (#3139)" {
  local _mode _repo_link _repo_write _real_mktemp
  _real_mktemp="$(command -v mktemp)"
  for _mode in direct sourced; do
    _repo_link="${TEMP_DIR}/repo_link_${_mode}"
    mkdir -p "${_repo_link}"
    ln -s "${TEMP_DIR}/missing/setup.toml" "${_repo_link}/setup.toml"
    if [[ "${_mode}" == direct ]]; then
      run bash /source/dist/script/docker/wrapper/setup.sh apply --base-path "${_repo_link}"
    else
      _run_setup_apply_args --base-path "${_repo_link}"
    fi
    assert_failure
    assert [ ! -e "${_repo_link}/compose.yaml" ]
    assert [ ! -e "${_repo_link}/.env.generated" ]
  done

  mock_cmd mktemp "case \"\${1-}\" in
  *setup.toml.*)
    : > '${TEMP_DIR}/mktemp_hit'
    exit 1
    ;;
esac
exec '${_real_mktemp}' \"\$@\""

  for _mode in direct sourced; do
    _repo_write="${TEMP_DIR}/repo_write_${_mode}"
    mkdir -p "${_repo_write}"
    rm -f "${TEMP_DIR}/mktemp_hit"
    if [[ "${_mode}" == direct ]]; then
      run bash /source/dist/script/docker/wrapper/setup.sh apply --base-path "${_repo_write}"
    else
      _run_setup_apply_args --base-path "${_repo_write}"
    fi
    assert_failure
    assert [ -e "${TEMP_DIR}/mktemp_hit" ]
    assert [ ! -e "${_repo_write}/compose.yaml" ]
    assert [ ! -e "${_repo_write}/.env.generated" ]
  done
}

@test "_reconcile_workspace_path reports which file changed mid-run and leaves both files untouched (#3139)" {
  local _case _repo _local_file _changed_file _absent _ws _reconcile_out _err_line _lc_err
  local _re_mount='volumes\.mount_1|mount_1|\[\[volumes\]\]'
  local _re_changed='changed|modified|mutated'
  local _re_nowrite='nothing was written|no files? (were |was )?(written|changed|modified)|not written|unchanged|untouched'
  for _case in local_default local_override repo; do
    _repo="${TEMP_DIR}/repo_${_case}"
    _absent="${TEMP_DIR}/absent/${_case}-work"
    mkdir -p "${_repo}"
    if [[ "${_case}" == local_default ]]; then
      _local_file="${_repo}/setup.local.toml"
      _changed_file="${_local_file}"
      printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
        "${_absent}" > "${_local_file}"
    elif [[ "${_case}" == local_override ]]; then
      _local_file="${TEMP_DIR}/override_${_case}.toml"
      _changed_file="${_local_file}"
      printf '[[volumes]]\nsource = ""\ntarget = ""\n' > "${_repo}/setup.toml"
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
        "${_absent}" > "${_local_file}"
    else
      _local_file="${_repo}/setup.local.toml"
      _changed_file="${_repo}/setup.toml"
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
        "${_absent}" > "${_repo}/setup.toml"
      printf '[gui]\nmode = "off"\n' > "${_local_file}"
    fi
    local -a _vk=() _vv=()
    if [[ "${_case}" == local_override ]]; then
      _SETUP_CONF_LOCAL="${_local_file}" _load_setup_conf "${_repo}" "volumes" _vk _vv
    else
      _load_setup_conf "${_repo}" "volumes" _vk _vv
    fi
    printf '[[volumes]]\nsource = "/srv/changed"\ntarget = "/home/${USER_NAME}/work"\n' \
      > "${_changed_file}"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    _ws=""
    if [[ "${_case}" == local_override ]]; then
      _SETUP_CONF_LOCAL="${_local_file}" run _reconcile_workspace_path \
        "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    else
      run _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    fi
    assert_failure
    _reconcile_out="${output}"
    _err_line="$(printf '%s\n' "${_reconcile_out}" | grep 'ERROR' | grep -F -- "${_changed_file}" || true)"
    [[ -n "${_err_line}" ]] \
      || fail "expected ERROR line naming ${_changed_file} (${_case}), got: ${_reconcile_out}"
    _lc_err="${_err_line,,}"
    [[ "${_err_line}" =~ ${_re_mount} ]] \
      || fail "expected ERROR line to name first mount (${_case}), got: ${_err_line}"
    [[ "${_lc_err}" =~ ${_re_changed} ]] \
      || fail "expected ERROR line to note mid-run change (${_case}), got: ${_err_line}"
    [[ "${_lc_err}" =~ ${_re_nowrite} ]] \
      || fail "expected ERROR line to state no file was written (${_case}), got: ${_err_line}"
    [[ "${_reconcile_out}" != *"Replaced it in"* ]] \
      || fail "unexpected rewrite claim in output: ${_reconcile_out}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    assert_success
  done
}

@test "direct setup.sh apply keeps setup.toml intact when rewriting its stale workspace mount fails partway (#3139)" {
  local _case _repo _source _pad _i _apply_status _apply_output
  printf -v _pad '%1000s' ''
  _pad="${_pad// /x}"
  for _case in portable stale; do
    _repo="${TEMP_DIR}/repo_${_case}"
    mkdir -p "${_repo}"
    _source='${WS_PATH}'
    [[ "${_case}" == portable ]] || _source="${TEMP_DIR}/absent/other-work"
    {
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n\n' "${_source}"
      for (( _i = 0; _i < 80; _i++ )); do
        printf '# %s\n' "${_pad}"
      done
      printf '\n[network]\nmode = "bridge"\n'
    } > "${_repo}/setup.toml"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"

    run bash -c '
      trap "" XFSZ
      ulimit -f 64
      exec bash /source/dist/script/docker/wrapper/setup.sh apply --base-path "$1" 2>&1
    ' _ "${_repo}"
    _apply_status="${status}"
    _apply_output="${output}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    if [[ "${_case}" == portable ]]; then
      assert_equal "${_apply_status}" 0
      assert [ -e "${_repo}/compose.yaml" ]
      continue
    fi
    [[ "${_apply_status}" != 0 ]] \
      || fail "apply reported success after a failed rewrite: ${_apply_output}"
    [[ "${_apply_output}" != *"Replaced it in"* ]] \
      || fail "unexpected rewrite claim in output: ${_apply_output}"
    assert [ ! -e "${_repo}/compose.yaml" ]
    assert [ ! -e "${_repo}/.env.generated" ]
  done
}

@test "_reconcile_workspace_path error says the first mount changed, not only that the files are unchanged (#3139)" {
  local _case _repo _changed_file _ws _claim
  local _re_denied='(no|not|nothing|neither)( [a-z]+){0,2} (changed|modified|mutated)'
  for _case in local repo; do
    _repo="${TEMP_DIR}/repo_${_case}"
    mkdir -p "${_repo}"
    printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    _changed_file="${_repo}/setup.toml"
    [[ "${_case}" == repo ]] || _changed_file="${_repo}/setup.local.toml"
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${TEMP_DIR}/absent/other-work" > "${_changed_file}"
    local -a _vk=() _vv=()
    _load_setup_conf "${_repo}" "volumes" _vk _vv
    printf '[[volumes]]\nsource = "/srv/other"\ntarget = "/home/${USER_NAME}/work"\n' \
      > "${_changed_file}"
    _ws=""
    run _reconcile_workspace_path "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    assert_failure
    _claim="$(printf '%s\n' "${output}" | grep 'ERROR' | grep -F -- "${_changed_file}" \
      | tr '[:upper:]' '[:lower:]' | sed -E "s/unchanged//g; s/${_re_denied}//g" || true)"
    [[ "${_claim}" =~ changed|modified|mutated ]] \
      || fail "expected ERROR line saying the mount in ${_changed_file} changed, got: ${output}"
  done
}

@test "_reconcile_workspace_path reloads volumes after keeping stale local mount when second mount changes (#3139)" {
  local _case _repo _repo_real _local_file _override _absent _mount _ws _warn _i
  for _case in modify remove; do
    _repo="${TEMP_DIR}/repo_${_case}"
    _absent="${TEMP_DIR}/absent/${_case}-work"
    _mount="${_absent}:/home/\${USER_NAME}/work"
    mkdir -p "${_repo}"
    _repo_real="$(cd "${_repo}" && pwd -P)"
    _local_file="${_repo}/setup.local.toml"
    _override=""
    printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    if [[ "${_case}" == remove ]]; then
      _local_file="${TEMP_DIR}/override_${_case}.toml"
      _override="${_local_file}"
      printf '[[volumes]]\nsource = ""\ntarget = ""\n' > "${_repo}/setup.toml"
    fi
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "/srv/old"\ntarget = "/data"\n' \
      "${_absent}" > "${_local_file}"
    local -a _vk=() _vv=() _disk_vk=() _disk_vv=()
    _SETUP_CONF_LOCAL="${_override}" _load_setup_conf "${_repo}" "volumes" _vk _vv
    if [[ "${_case}" == modify ]]; then
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "/srv/new"\ntarget = "/data"\n' "${_absent}" > "${_local_file}"
    else
      printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' "${_absent}" > "${_local_file}"
    fi
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    _ws=""
    _warn="${TEMP_DIR}/reconcile_${_case}.warn"
    _SETUP_CONF_LOCAL="${_override}" _reconcile_workspace_path \
      "${_repo}" "${_repo}/setup.toml" _vk _vv _ws >"${_warn}" 2>&1
    _SETUP_CONF_LOCAL="${_override}" _load_setup_conf "${_repo}" "volumes" _disk_vk _disk_vv
    assert_equal "${_ws}" "${_repo_real}"
    assert_equal "${#_vk[@]}" "${#_disk_vk[@]}"
    assert_equal "${#_vv[@]}" "${#_disk_vv[@]}"
    for (( _i = 0; _i < ${#_disk_vk[@]}; _i++ )); do
      assert_equal "${_vk[_i]}" "${_disk_vk[_i]}"
      assert_equal "${_vv[_i]}" "${_disk_vv[_i]}"
    done
    if [[ "${_case}" == modify ]]; then
      _assert_local_stale_warn "$(cat "${_warn}")" "${_mount}"
    else
      _assert_override_stale_warn "$(cat "${_warn}")" "override_${_case}.toml" "${_mount}"
    fi
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    assert_success
  done
}

@test "_reconcile_workspace_path succeeds and keeps both files untouched when missing local source appears during re-read (#3139)" {
  local _case _repo _repo_real _local_file _override _absent _marker _mode _script="${TEMP_DIR}/appear.sh"
  cat > "${_script}" <<'EOF'
source /source/dist/script/docker/wrapper/setup.sh
if [[ "$6" == errexit ]]; then set -euo pipefail; else set +e; fi
_SETUP_CONF_LOCAL="$3" _trigger_file="$2" _trigger_dir="$4" _trigger_marker="$5"
local_vk=() local_vv=()
_load_setup_conf "$1" "volumes" local_vk local_vv
_real_merge="$(declare -f toml_bridge_merge)"
eval "${_real_merge/toml_bridge_merge/_orig_toml_bridge_merge}"
toml_bridge_merge() {
  local _arg
  for _arg in "$@"; do
    if [[ "${_arg}" == "${_trigger_file}" ]]; then mkdir -p "${_trigger_dir}"; : > "${_trigger_marker}"; fi
  done
  _orig_toml_bridge_merge "$@"
}
_ws=""
_reconcile_workspace_path "$1" "$1/setup.toml" local_vk local_vv _ws
_rc=$?
(( _rc == 0 )) || exit "${_rc}"
[[ "${_ws}" == "$7" && "${#local_vk[@]}" -eq 2 && "${local_vv[1]}" == "/srv/data:/data" ]]
EOF
  for _case in default override; do
    _repo="${TEMP_DIR}/repo_${_case}" _absent="${TEMP_DIR}/absent/${_case}-work" _marker="${TEMP_DIR}/created_${_case}"
    mkdir -p "${_repo}"
    _repo_real="$(cd "${_repo}" && pwd -P)"
    _local_file="${_repo}/setup.local.toml" _override=""
    printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    if [[ "${_case}" == override ]]; then
      _local_file="${TEMP_DIR}/override_${_case}.toml" _override="${_local_file}"
      printf '[[volumes]]\nsource = ""\ntarget = ""\n' > "${_repo}/setup.toml"
    fi
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n\n[[volumes]]\nsource = "/srv/data"\ntarget = "/data"\n' \
      "${_absent}" > "${_local_file}"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    for _mode in errexit noerrexit; do
      rm -rf "${_absent}" "${_marker}"
      run bash "${_script}" "${_repo}" "${_local_file}" "${_override}" "${_absent}" "${_marker}" "${_mode}" "${_repo_real}"
      assert_success
      assert [ -e "${_marker}" ]
      assert [ -d "${_absent}" ]
      [[ "${output}" != *"Replaced it in"* ]] || fail "unexpected rewrite claim in output: ${output}"
      run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
      assert_success
      run cmp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
      assert_success
    done
  done
}

@test "_reconcile_workspace_path fails when volumes cannot be reloaded after keeping a stale local mount (#3139)" {
  local _case _repo _local_file _override _ws _reconcile_out
  for _case in default override; do
    _repo="${TEMP_DIR}/repo_${_case}"
    mkdir -p "${_repo}"
    _local_file="${_repo}/setup.local.toml" _override=""
    if [[ "${_case}" == override ]]; then
      _local_file="${TEMP_DIR}/override_${_case}.toml" _override="${_local_file}"
    fi
    printf '[[volumes]]\nsource = "/srv/mine"\ntarget = "/workspace"\n' > "${_repo}/setup.toml"
    printf '[[volumes]]\nsource = "%s"\ntarget = "/home/${USER_NAME}/work"\n' \
      "${TEMP_DIR}/absent/${_case}-work" > "${_local_file}"
    local -a _vk=() _vv=()
    _SETUP_CONF_LOCAL="${_override}" _load_setup_conf "${_repo}" "volumes" _vk _vv
    # toml-fixture-lint: allow broken TOML in setup.toml makes only the volumes reload fail
    printf '[[volumes]]\nsource = "unterminated\n' > "${_repo}/setup.toml"
    cp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    cp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    _ws=""
    _SETUP_CONF_LOCAL="${_override}" run _reconcile_workspace_path \
      "${_repo}" "${_repo}/setup.toml" _vk _vv _ws
    assert_failure
    _reconcile_out="${output}"
    printf '%s\n' "${_reconcile_out}" | grep 'ERROR' | grep -qF -- "${_repo}/setup.toml" \
      || fail "expected ERROR line naming ${_repo}/setup.toml, got: ${_reconcile_out}"
    [[ "${_reconcile_out}" != *"Replaced it in"* ]] \
      || fail "unexpected rewrite claim in output: ${_reconcile_out}"
    run cmp "${_repo}/setup.toml" "${TEMP_DIR}/setup_${_case}.before"
    assert_success
    run cmp "${_local_file}" "${TEMP_DIR}/local_${_case}.before"
    assert_success
  done
}
