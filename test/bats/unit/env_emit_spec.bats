#!/usr/bin/env bats
#
# why: Mirrors `lib/env_emit.sh`. `write_env` (.env contents + SETUP_*
# metadata, SSH X11 `XAUTHORITY` override #321) and `_scaffold_env_overlay`
# idempotency.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

# ════════════════════════════════════════════════════════════════════
# write_env: SSH X11 XAUTHORITY override
# ════════════════════════════════════════════════════════════════════
@test "write_env emits XAUTHORITY=<rewritten> when _ssh_x11_xauth arg is set (#321)" {
  local _env="${TEMP_DIR}/.env.generated"
  # Pass all positional args incl. the new trailing _ssh_x11_xauth.
  write_env "${_env}" \
    alice alice 1000 1000 \
    x86_64 alice false myrepo /tmp/ws \
    tw.archive.ubuntu.com mirror.twds.com.tw Asia/Taipei \
    bridge host private false all "gpu compute" \
    true confhash dockerhash \
    "" "" "" "" \
    "/path/to/.docker.xauth"
  assert [ -f "${_env}" ]
  run grep -F 'XAUTHORITY=/path/to/.docker.xauth' "${_env}"
  assert_success
  run grep -F 'SSH X11 forwarding cookie override' "${_env}"
  assert_success
}

@test "write_env does NOT emit XAUTHORITY override when _ssh_x11_xauth arg is empty (#321)" {
  local _env="${TEMP_DIR}/.env.generated"
  write_env "${_env}" \
    alice alice 1000 1000 \
    x86_64 alice false myrepo /tmp/ws \
    tw.archive.ubuntu.com mirror.twds.com.tw Asia/Taipei \
    bridge host private false all "gpu compute" \
    true confhash dockerhash \
    "" "" "" "" \
    ""
  assert [ -f "${_env}" ]
  run cat "${_env}"
  refute_output --partial "SSH X11 forwarding cookie override"
  refute_output --partial $'\nXAUTHORITY='
}

# ════════════════════════════════════════════════════════════════════
# write_env
# ════════════════════════════════════════════════════════════════════
@test "write_env creates .env with all required variables and SETUP_* metadata" {
  local _env="${TEMP_DIR}/.env.generated"
  write_env "${_env}" \
    "testuser" "testgroup" "1001" "1001" \
    "x86_64" "dockerhub" "true" \
    "ros_noetic" "/workspace" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" \
    "all" "gpu" \
    "true" "abc123" "df456"

  assert [ -f "${_env}" ]
  run grep 'USER_NAME=testuser' "${_env}"; assert_success
  run grep 'USER_UID=1001'      "${_env}"; assert_success
  run grep 'GPU_ENABLED=true'   "${_env}"; assert_success
  run grep 'IMAGE_NAME=ros_noetic' "${_env}"; assert_success
  run grep 'NETWORK_MODE=host'  "${_env}"; assert_success
  run grep 'IPC_MODE=host'      "${_env}"; assert_success
  run grep 'PID_MODE=private'   "${_env}"; assert_success
  run grep 'PRIVILEGED=true'    "${_env}"; assert_success
  run grep 'GPU_COUNT=all'      "${_env}"; assert_success
  run grep -F 'GPU_CAPABILITIES="gpu"' "${_env}"; assert_success
  run grep 'SETUP_CONF_HASH=abc123' "${_env}"; assert_success
  run grep 'SETUP_DOCKERFILE_HASH=df456' "${_env}"; assert_success
  run grep 'SETUP_GUI_DETECTED=true' "${_env}"; assert_success
  run grep -E '^SETUP_TIMESTAMP=' "${_env}"; assert_success
  run grep 'APT_MIRROR_UBUNTU=tw.archive.ubuntu.com' "${_env}"; assert_success
  run grep 'APT_MIRROR_DEBIAN=mirror.twds.com.tw' "${_env}"; assert_success
  run grep 'TZ=Asia/Taipei' "${_env}"; assert_success
  # bash-source round-trip: re-loading the file must not raise a
  # "command not found" on any multi-word value (regression: previously
  # GPU_CAPABILITIES="gpu compute utility graphics" was unquoted).
  run bash -c "set -o allexport; source '${_env}'"
  assert_success
  refute_output --partial "command not found"
}

# ════════════════════════════════════════════════════════════════════
# write_env: the population is the EMITTED compose document's, not a roster
# ════════════════════════════════════════════════════════════════════

# why: Every USER_GID / USER_GROUP assertion in the tree is a CONSUMER
# carrying its own hand-written fixture (lib_spec writes its own .env,
# gen_spec asserts the compose text), so expectation and subject never share
# the producer and the producer was free to stop producing. Deleting both
# lines from write_env's heredoc left the whole unit and integration tiers
# green, while a real consumer gets USER_GID="" overriding the Dockerfile's
# ARG default and `groupadd: invalid group ID ''`, exit 3. The one gate that
# does catch it is the dual-arch acceptance job, the most expensive in CI
@test "write_env writes every key the emitted compose.yaml interpolates with no fallback (#1115)" {
  # The population is DERIVED from the emitter's own output rather than
  # written down here, so it moves when the emitter moves instead of rotting.
  #
  # The split is the emitter's own and needs no list: `${KEY}` has nowhere
  # else to come from, so .env.generated must carry it; `${KEY:-default}`
  # states its own fallback and legitimately comes from the host environment
  # (DISPLAY, XAUTHORITY, XDG_RUNTIME_DIR, WAYLAND_DISPLAY) or from the
  # default itself (PORT_n, TZ, the apt mirrors, DOCKER_HUB_USER).
  local _compose="${TEMP_DIR}/compose.yaml"
  local _env="${TEMP_DIR}/.env.generated"
  # generate_compose_yaml reads the Dockerfile beside its output path to
  # discover the stages it emits services for.
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS sys
FROM sys AS devel-base
FROM devel-base AS devel
FROM devel AS devel-test
EOF
  # The WIDEST shape the emitter has -- GUI on, GPU on, a bridge network, a
  # published port -- so every fallback-carrying key is actually in the
  # document. On a narrow fixture the exclusion below would pass by absence
  # rather than by doing anything, and the premise assertion further down is
  # what says so.
  local _extras=()
  generate_compose_yaml "${_compose}" "myrepo" \
    true true all "gpu compute" _extras \
    "" "" "" "" "8080:80" "" bridge host host

  write_env "${_env}" \
    "testuser" "testgroup" "1001" "1001" \
    "x86_64" "dockerhub" "true" \
    "myrepo" "/workspace" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "bridge" "host" "host" "true" \
    "all" "gpu compute" \
    "true" "abc123" "df456" \
    "mynet" "" "" "" "" "local-myrepo"

  local -a _required=() _defaulted=()
  mapfile -t _required < <(grep -oE '\$\{[A-Z_][A-Z0-9_]*\}' "${_compose}" \
    | tr -d '${}' | sort -u)
  mapfile -t _defaulted < <(grep -oE '\$\{[A-Z_][A-Z0-9_]*:-' "${_compose}" \
    | sed -E 's/^\$\{//; s/:-$//' | sort -u)

  # Two premises, because a derived population that silently became empty
  # would turn the loop below into a pass that observed nothing -- a derived
  # guard's own failure mode, and the one a sibling audit was filed about.
  (( ${#_required[@]} > 0 )) || fail \
    "the emitted compose.yaml interpolates no key without a fallback, so this case asserts nothing about what write_env must write. Either the emitter stopped interpolating or the scan stopped matching it"
  (( ${#_defaulted[@]} > 0 )) || fail \
    "the emitted compose.yaml carries no \${KEY:-default} at all, so the fallback exclusion is untested by this fixture and the rule it rests on is unobserved"

  local _k _excluded=0
  for _k in "${_defaulted[@]}"; do
    printf '%s\n' "${_required[@]}" | grep -qxF "${_k}" || _excluded=$(( _excluded + 1 ))
  done
  # The third premise: the fallback split EXCLUDED something. Without this,
  # a scan that happened to collapse into "every key in the document" would
  # read as a stricter guard while being an unsatisfiable one.
  (( _excluded > 0 )) || fail \
    "every \${KEY:-default} in the document is also interpolated bare somewhere, so the fallback rule excluded nothing and this case cannot distinguish the two halves it is built on"

  for _k in "${_required[@]}"; do
    grep -qE "^${_k}=" "${_env}" || fail \
      "the emitted compose.yaml interpolates \${${_k}} with no fallback and .env.generated does not write it, so compose resolves it to the empty string and silently OVERRIDES the Dockerfile ARG default. write_env is the only producer: add it to the heredoc. Required: ${_required[*]}"
  done
}

# ════════════════════════════════════════════════════════════════════
# .env.local -- the operator's override file (never touched by tooling)
# ════════════════════════════════════════════════════════════════════
@test "_scaffold_env_local is idempotent (never overwrites) (#868)" {
  printf 'USER_KEY=keep\n' > "${TEMP_DIR}/.env.local"
  run _scaffold_env_local "${TEMP_DIR}/.env.local"
  assert_success
  run cat "${TEMP_DIR}/.env.local"
  assert_output "USER_KEY=keep"
}

# ════════════════════════════════════════════════════════════════════
# write_env: the deferred project rename
# ════════════════════════════════════════════════════════════════════
@test "write_env emits PROJECT_NAME_PENDING only when a rename is deferred (#920)" {
  # PROJECT_NAME is the name the checkout RUNS under; the pending one is
  # what its configuration now resolves to but cannot take effect as until
  # the old project is empty. An ordinary file carries no such line.
  local _env="${TEMP_DIR}/.env.generated"
  write_env "${_env}" \
    alice alice 1000 1000 \
    x86_64 alice false myrepo /tmp/ws \
    tw.archive.ubuntu.com mirror.twds.com.tw Asia/Taipei \
    bridge host private false all "gpu compute" \
    true confhash dockerhash \
    "" "" "" "" \
    "" "local-myrepo" "alice-myrepo"
  run grep -Fx 'PROJECT_NAME=local-myrepo' "${_env}"
  assert_success
  run grep -Fx 'PROJECT_NAME_PENDING=alice-myrepo' "${_env}"
  assert_success

  write_env "${_env}" \
    alice alice 1000 1000 \
    x86_64 alice false myrepo /tmp/ws \
    tw.archive.ubuntu.com mirror.twds.com.tw Asia/Taipei \
    bridge host private false all "gpu compute" \
    true confhash dockerhash \
    "" "" "" "" \
    "" "alice-myrepo"
  run grep -Fx 'PROJECT_NAME=alice-myrepo' "${_env}"
  assert_success
  run grep -c '^PROJECT_NAME_PENDING=' "${_env}"
  assert_failure
}

# why: Both files are GUIDANCE an operator follows, and the only authority
# on which override file compose actually reads is
# `_emit_env_file_block` -- the function that writes the `env_file:` list
# into the generated compose. It lists `.env` and `.env.local`; nothing
# reads `env.local.toml`, which init.sh states where it declines to call
# the converter (base#1163, readers on base#1168). Both files named it
# anyway, and the scaffold went further and put a TOML `[environment]`
# table into the dotenv file compose parses -- measured against compose
# 2.x, that does not refuse, it improvises: the header line is skipped,
# `KEY = "42"` arrives as `42`, and a second header such as
# `[stage:headless]` arrives as a variable literally named `[stage`. So an
# operator following the shipped instructions either edits a file nothing
# reads or puts junk in the container, with no error either way. The
# loaded set is DERIVED here, so moving the `env_file:` list moves what
# the guidance is allowed to say rather than stranding this assertion --
# which is what the previous `--partial ".env.local"` check did, since
# the old `.env.local.toml` spelling satisfies it.
# And the generated `.env` is now written WITH a service-env entry, which is
# the arm that was missing. The section header carries the name of the file
# the block came from, and it is emitted only when `<service_env_str>` is
# non-empty -- so passing "" asked this rule about every line of the
# artifact except the one line that names another file. Under the dotted
# spelling base#1167 retired, that header advertised `.env.toml` inside a
# file compose parses as dotenv, which is precisely what this test forbids
# and could not see.
@test "_scaffold_env_local / write_container_env: the guidance names only files the env_file block loads" {
  local -a _loaded=()
  mapfile -t _loaded < <(_emit_env_file_block | sed -n 's/^[[:space:]]*-[[:space:]]*//p')
  [ "${#_loaded[@]}" -ge 2 ] \
    || fail "the env_file block yielded ${#_loaded[@]} files; it did not parse"
  printf '%s\n' "${_loaded[@]}" | grep -qx -- '.env.local' \
    || fail "the env_file block does not list .env.local; the files below are guidance for something else now"

  _scaffold_env_local "${TEMP_DIR}/.env.local"
  write_container_env "${TEMP_DIR}/.env" "" "" "" 'ROS_DOMAIN_ID=7'

  # Every `.env*` path either file mentions must be one compose loads.
  local _f _named _bad=""
  for _f in "${TEMP_DIR}/.env.local" "${TEMP_DIR}/.env"; do
    while IFS= read -r _named; do
      printf '%s\n' "${_loaded[@]}" | grep -qx -- "${_named}" \
        || _bad+=" ${_f##*/}:${_named}"
    done < <(grep -oE '\.env[.a-z]*' "${_f}" | sort -u)
  done
  [ -z "${_bad}" ] \
    || fail "guidance names env file(s) the env_file block does not load:${_bad}"

  # And the override file's example is in the format compose parses: a
  # TOML table header is not one.
  run grep -c '\[environment\]' "${TEMP_DIR}/.env.local"
  assert_output "0"
  run grep -cE '^#   [A-Z_][A-Z0-9_]*=' "${TEMP_DIR}/.env.local"
  refute_output "0"
}

# why: Both generated files tell the consumer how `.env` is rewritten, and the
# consumer's entry justfile has no top-level `setup` recipe (ADR-00000011), so
# `just setup` in either answers itself with `error: justfile does not contain
# recipe`; the command they can type is `just docker setup apply` (base#1355)
@test "_scaffold_env_local / write_container_env: the regenerate command named is one the consumer can run (base#1349)" {
  _scaffold_env_local "${TEMP_DIR}/.env.local"
  write_container_env "${TEMP_DIR}/.env" "" ""
  local _f
  for _f in "${TEMP_DIR}/.env" "${TEMP_DIR}/.env.local"; do
    run grep -nE '`just (setup|build|run)`' "${_f}"
    assert_failure
    run grep -F '`just docker setup apply`' "${_f}"
    assert_success
  done
}

# _comment_prose <file> -- the `#` lines of <file> as one line of prose: the
# comment marker stripped and the wrapping undone, so a pin reads the
# sentence a consumer reads rather than where it happens to break.
_comment_prose() {
  sed -n 's/^#[[:space:]]*//p' "$1" | tr '\n' ' ' | tr -s ' '
}

# why: A bare `just docker setup` prints the setup help and exits 0 without
# writing anything (wrapper/setup.sh main: no argument -> usage), so a header
# that says it rewrites `.env` sends the consumer to a command that leaves
# the file exactly as it was. The command that regenerates is `just docker
# setup apply`; the whole header is pinned so the promise and the command
# that keeps it are read together
@test "write_container_env: the .env header names the command that regenerates it (base#1355)" {
  write_container_env "${TEMP_DIR}/.env" "" ""
  # Line 1 is the dated auto-gen stamp; everything after it is the header,
  # and with no entries given the header is the whole remaining file, so
  # the comparison is exact rather than a substring a cut could still meet.
  run grep -cE '^# Auto-generated by setup\.sh on ' "${TEMP_DIR}/.env"
  assert_output "1"
  tail -n +2 "${TEMP_DIR}/.env" > "${TEMP_DIR}/env_header"
  run _comment_prose "${TEMP_DIR}/env_header"
  assert_output 'Container env defaults -- OURS. `just docker setup apply` rewrites this file from setup.toml, so an edit here is lost on the next apply. To change a value for THIS machine / site, put it in `.env.local` instead, one KEY=VALUE per line: compose loads that file after this one, so its keys win and nothing in the toolchain ever rewrites it. '
  run grep -F '`just docker setup`' "${TEMP_DIR}/.env"
  assert_failure
}

# why: The .env.local seed repeats the same promise about `.env`, and it is
# the file a consumer opens to decide where an edit belongs (base#1355)
@test "_scaffold_env_local: the .env.local seed names the command that regenerates .env (base#1355)" {
  _scaffold_env_local "${TEMP_DIR}/.env.local"
  # The whole seed, not only the regeneration paragraph: ownership and
  # gitignore, the override examples, precedence and the README pointer
  # are what the consumer reads to decide where an edit belongs, so a seed
  # missing any of them fails here.
  run _comment_prose "${TEMP_DIR}/.env.local"
  assert_output 'Your overrides -- yours. No part of the toolchain ever rewrites this file, and it is gitignored, so it never leaves this machine. One KEY=VALUE per line -- compose reads this file as a dotenv file: ROS_DOMAIN_ID=42 LOG_LEVEL=debug compose loads the generated `.env` first and this file second, so a key named in both resolves to the value here. `.env` is OURS: `just docker setup apply` regenerates it from setup.toml and an edit there is lost. Machine-bound / set-once params (GPU, privileged, mounts, IMAGE_NAME, APT mirror) belong in setup.toml instead. See .base/doc/guide/env-vs-workload.md. '
  run grep -F '`just docker setup`' "${TEMP_DIR}/.env.local"
  assert_failure
}

@test "_scaffold_env_local creates a comment-only override file naming .env (#868)" {
  run _scaffold_env_local "${TEMP_DIR}/.env.local"
  assert_success
  assert [ -f "${TEMP_DIR}/.env.local" ]
  run cat "${TEMP_DIR}/.env.local"
  assert_output --partial ".env"
  # Comment-only: nothing here may look like a setting the user did not write.
  run grep -cE '^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*=' "${TEMP_DIR}/.env.local"
  assert_output "0"
}

# ════════════════════════════════════════════════════════════════════
# write_container_env -- the generated, shipped `.env`
# ════════════════════════════════════════════════════════════════════
@test "write_container_env emits the [environment] defaults it is given (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" $'ROS_DOMAIN_ID=42\nLOG_LEVEL=debug' ""
  assert [ -f "${_out}" ]
  run grep -xF "ROS_DOMAIN_ID='42'" "${_out}"; assert_success
  run grep -xF "LOG_LEVEL='debug'"  "${_out}"; assert_success
}

@test "write_container_env emits the WATCHDOG_* block into .env, not compose (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "" \
    $'WATCHDOG_CHECK=pgrep -f my_node\nWATCHDOG_INTERVAL=30'
  run grep -xF "WATCHDOG_CHECK='pgrep -f my_node'" "${_out}"; assert_success
  run grep -xF "WATCHDOG_INTERVAL='30'"            "${_out}"; assert_success
}

@test "write_container_env marks the file as ours and names .env.local (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "" ""
  assert [ -f "${_out}" ]
  run cat "${_out}"
  assert_output --partial "Auto-generated"
  assert_output --partial ".env.local"
}

@test "write_container_env rewrites the file on every call (it is ours) (#868)" {
  local _out="${TEMP_DIR}/.env"
  printf 'STALE=yes\n' > "${_out}"
  write_container_env "${_out}" "FRESH=yes" ""
  run grep -qxF 'STALE=yes' "${_out}"; assert_failure
  run grep -xF "FRESH='yes'" "${_out}"; assert_success
}

@test "write_container_env expands cross-references against the interpolation cache (#868)" {
  local _cache="${TEMP_DIR}/.env.generated"
  printf 'WS_PATH=/home/dev/ws\n' > "${_cache}"
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'ROS_LOG_DIR=${WS_PATH}/log' "" "${_cache}"
  run grep -xF "ROS_LOG_DIR='/home/dev/ws/log'" "${_out}"
  assert_success
}

# `${VAR}` cross-reference expansion. Moved here from gen_spec.bats with
# the code: compose's own substitution layer never saw sibling environment
# entries, and now that the list is written to an env_file -- whose values
# compose takes LITERALLY -- expanding at write time is the only chance.
@test "write_container_env expands a cross-reference to an earlier sibling (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" \
    $'BUILD_TARGET=production\nLD_LIBRARY_PATH=/foo/${BUILD_TARGET}/lib' ""
  run grep -xF "LD_LIBRARY_PATH='/foo/production/lib'" "${_out}"
  assert_success
  run grep -F 'BUILD_TARGET}' "${_out}"
  assert_failure
}

@test "write_container_env leaves a forward reference literal (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" \
    $'LD_LIBRARY_PATH=/foo/${BUILD_TARGET}/lib\nBUILD_TARGET=production' ""
  run grep -xF 'LD_LIBRARY_PATH=${BUILD_TARGET}' "${_out}"
  assert_failure
  run grep -xF "LD_LIBRARY_PATH='/foo/\${BUILD_TARGET}/lib'" "${_out}"
  assert_success
  run grep -xF "BUILD_TARGET='production'" "${_out}"
  assert_success
}

@test "write_container_env leaves an unknown reference literal (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'PATH_PREFIX=/foo/${UNDEFINED_VAR}/bar' ""
  run grep -xF "PATH_PREFIX='/foo/\${UNDEFINED_VAR}/bar'" "${_out}"
  assert_success
}

@test "write_container_env expands multiple references in one value (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" \
    $'BUILD_TARGET=production\nARCH=aarch64\nPLUGIN_PATH=/opt/${BUILD_TARGET}/lib/${ARCH}' ""
  run grep -xF "PLUGIN_PATH='/opt/production/lib/aarch64'" "${_out}"
  assert_success
}

@test "write_container_env resolves a transitive reference chain (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" \
    $'ROOT=/opt\nBASE=${ROOT}/lib\nINCLUDE=${BASE}/include' ""
  run grep -xF "BASE='/opt/lib'" "${_out}"
  assert_success
  run grep -xF "INCLUDE='/opt/lib/include'" "${_out}"
  assert_success
}

# Env-file quoting. The values used to land in a compose `environment:`
# list, where a YAML double-quoted scalar protected them. An env_file is a
# different parser with its own hazards -- an unquoted value is truncated
# at an inline ` #`, and a double-quoted one has its `${VAR}` expanded --
# so every value is emitted as a quoted scalar with `\`, `"` and `$`
# escaped. Silent truncation of a token or a check command is exactly the
# class of failure a field operator cannot diagnose.
@test "write_container_env quotes a value carrying an inline ' #' (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'NOTE=a #b' ""
  run grep -xF "NOTE='a #b'" "${_out}"
  assert_success
}

@test "write_container_env quotes a value carrying a colon-space (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'MSG=a: b' ""
  run grep -xF "MSG='a: b'" "${_out}"
  assert_success
}

@test "write_container_env passes a double quote and a backslash through (#868)" {
  # Neither is special to the single-quoted form, and the parser does NOT
  # unescape a doubled backslash -- doubling one would ADD a character.
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'Q=a"b\c' ""
  run grep -xF "Q='a\"b\\c'" "${_out}"
  assert_success
}

@test "write_container_env escapes the delimiter inside a value (#868)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "NOTE=it's fine" ""
  run grep -xF "NOTE='it\\'s fine'" "${_out}"
  assert_success
}

@test "write_container_env keeps \$ literal, unexpanded (#868)" {
  # A double-quoted env_file value is variable-expanded and `\$` does not
  # stop it, so the single-quoted form is what keeps the reference intact.
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "" 'WATCHDOG_NOTIFY=echo $HOSTNAME'
  run grep -xF "WATCHDOG_NOTIFY='echo \$HOSTNAME'" "${_out}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# write_container_env -- service env from env.toml (ADR-37 D6)
# ════════════════════════════════════════════════════════════════════
# why: ADR-37 splits service runtime env into env.toml. The emitter
# must produce a headed section so the operator can see which file each
# block came from, and each key must land single-quoted (the same
# format _emit_env_file_line uses for setup.toml entries).
@test "write_container_env emits env.toml [environment] entries under a service env header (#1135)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "" "" "" $'ROS_DOMAIN_ID=42\nLOG_LEVEL=debug'
  run grep -F '# ── [environment] (from env.toml) ──' "${_out}"
  assert_success
  run grep -xF "ROS_DOMAIN_ID='42'" "${_out}"
  assert_success
  run grep -xF "LOG_LEVEL='debug'" "${_out}"
  assert_success
}

# why: An empty service_env_str means the repo carries no env.toml
# entries. The section header must not appear -- a headed empty block
# misleads the operator into thinking the file was read but had nothing.
@test "write_container_env omits the service env section when the parameter is empty (#1135)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" "" "" "" ""
  run grep -F 'env.toml' "${_out}"
  assert_failure
}

# why: The two env sources (setup.toml infra + env.toml service) and
# the watchdog block must coexist in one .env file. A merge bug would
# drop one source or intermingle their headers.
@test "write_container_env emits both infra and service env sections (#1135)" {
  local _out="${TEMP_DIR}/.env"
  write_container_env "${_out}" 'BUILD_TARGET=release' 'WATCHDOG_ENABLED=true' "" 'ROS_DOMAIN_ID=7'
  # Infra env from setup.toml
  run grep -xF "BUILD_TARGET='release'" "${_out}"
  assert_success
  # Watchdog
  run grep -xF "WATCHDOG_ENABLED='true'" "${_out}"
  assert_success
  # Service env from env.toml
  run grep -xF "ROS_DOMAIN_ID='7'" "${_out}"
  assert_success
}

@test "write_env keeps ordinary .env.generated output byte-identical except timestamps (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _expected="${TEMP_DIR}/expected.env"
  local _actual="${TEMP_DIR}/actual.env"
  _LANG=en
  write_env "${_env}" \
    "alice" "alice" "1000" "1000" \
    "x86_64" "alicehub" "false" \
    "myrepo" "/w/plain" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "bridge" "host" "private" "false" \
    "all" "gpu compute" \
    "true" "confhash" "dockerhash" \
    "mynet" $'PLAIN_ARG=plain_val\nURL_ARG=https://example.com/a-b_c.tar.gz' \
    "amd64" "host" "/w/.docker.xauth" "alicehub-myrepo" "next-myrepo"
  sed -e '1s/^# Auto-generated by setup\.sh on .*/# Auto-generated by setup.sh on <TS>/' \
      -e 's/^SETUP_TIMESTAMP=.*/SETUP_TIMESTAMP=<TS>/' "${_env}" > "${_actual}"
  cat > "${_expected}" <<'EOF'
# Auto-generated by setup.sh on <TS>
# Auto-detected fields, do not edit manually. Edit WS_PATH if needed

# ── User / hardware (auto-detected) ──────────
USER_NAME=alice
USER_GROUP=alice
USER_UID=1000
USER_GID=1000
HARDWARE=x86_64
DOCKER_HUB_USER=alicehub
GPU_ENABLED=false
IMAGE_NAME=myrepo

# ── Compose project (from [project] name; empty = derived) ──
PROJECT_NAME=alicehub-myrepo

# ── Workspace ────────────────────────────────
WS_PATH=/w/plain

# ── APT Mirror ───────────────────────────────
APT_MIRROR_UBUNTU=tw.archive.ubuntu.com
APT_MIRROR_DEBIAN=mirror.twds.com.tw

# ── Timezone ─────────────────────────────────
TZ=Asia/Taipei

# ── Runtime config (from setup.toml) ─────────
NETWORK_MODE=bridge
NETWORK_NAME=mynet
IPC_MODE=host
PID_MODE=private
PRIVILEGED=false
GPU_COUNT=all
GPU_CAPABILITIES="gpu compute"

# ── Setup metadata (drift detection — do not edit) ──
SETUP_CONF_HASH=confhash
SETUP_DOCKERFILE_HASH=dockerhash
SETUP_GUI_DETECTED=true
SETUP_TIMESTAMP=<TS>

# -- Deferred project rename (adopted once the old project is empty) --
PROJECT_NAME_PENDING=next-myrepo

EOF
  printf '# ── SSH X11 forwarding cookie override (%s%s) ──\n' '#' '321' >> "${_expected}"
  cat >> "${_expected}" <<'EOF'
XAUTHORITY=/w/.docker.xauth

# ── Extra build args (from [[build.args]]) ──
PLAIN_ARG=plain_val
URL_ARG=https://example.com/a-b_c.tar.gz

# ── TARGETARCH override (from [build] target_arch) ──
TARGET_ARCH=amd64

# ── BUILD_NETWORK override (from [build] network) ──
BUILD_NETWORK=host
EOF
  run diff -u "${_expected}" "${_actual}"
  assert_success
}

@test "write_env and _load_env round-trip spaces, backticks, command substitution and Chinese without execution (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _marker="${TEMP_DIR}/ran-marker"
  local _val _loaded
  for _val in \
    '/w/my work' \
    '/w/中文' \
    "/w/a\`touch ${_marker}\`b" \
    "/w/a\$(touch ${_marker})b"; do
    rm -f "${_marker}"
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    if [[ "${_val}" == '/w/中文' ]]; then
      run grep -Fx 'WS_PATH=/w/中文' "${_env}"
      assert_success
    fi
    _loaded="$(bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s." "${WS_PATH}"' bash "${_env}")"
    assert_equal "${_loaded%.}" "${_val}"
    assert [ ! -e "${_marker}" ]
  done
}

@test "write_env round-trips WS_PATH with quotes, dollar, hash, backslash, tilde and trailing space via _load_env (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _marker="${TEMP_DIR}/ran-marker"
  local _val _raw
  local -a _cases=(
    "/w/it's"
    '/w/say "hi"'
    '/w/a$HOME'
    '/w/a${HOME}b'
    '/w/a #b'
    '/w/a\b'
    '/w/a\\b'
    '/w/a\'
    '/w/a\nb'
    '~/ws'
    'a:~/ws'
    '/w/trail '
    "/w/it's \"a\" \$HOME \`touch ${_marker}\` \$(touch ${_marker}) \\ #b "
  )
  for _val in "${_cases[@]}"; do
    rm -f "${_marker}"
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    run env HOME=/w/other-home bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s." "${WS_PATH}"' bash "${_env}"
    assert_success
    assert_output "${_val}."
    assert [ ! -e "${_marker}" ]
    _raw="$(grep '^WS_PATH=' "${_env}")"
    [[ "${_raw}" == 'WS_PATH="'*'"' ]] || fail "expected double-quoted WS_PATH for <${_val}>, got: ${_raw}"
    if [[ "${_val}" == *'`'* ]]; then
      [[ "${_raw}" != *'\`'* ]] || fail "backtick must not be escaped in .env.generated, got: ${_raw}"
    fi
  done
}

@test "write_env round-trips custom values with special characters across user and build settings (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _img="img's \"v1\""
  local _ub='mirror.example/a"b"'
  local _deb='mirror.example/a #b'
  local _tz='UTC+0\b'
  local _net="net's \"one\""
  local _xauth="/w/it's/a\$HOME/.docker.xauth"
  local _arch="arch's \"one\""
  local _bnet='net$HOME'
  local _bargs
  printf -v _bargs '%s\n' \
    "ARG_SQUOTE=it's" \
    'ARG_DQUOTE=say "hi"' \
    'ARG_DOLLAR=a$HOME' \
    'ARG_HASH=a #b' \
    'ARG_BSLASH=a\b\' \
    'ARG_TILDE=~/dir' \
    'ARG_COLON_TILDE=a:~/dir' \
    'ARG_TRAIL=val ' \
    'ARG_SPACE=/w/my work'
  write_env "${_env}" \
    "alice" "alice" "1000" "1000" \
    "x86_64" "alicehub" "false" \
    "${_img}" "/w/plain" \
    "${_ub}" "${_deb}" "${_tz}" \
    "bridge" "host" "private" "false" \
    "all" "gpu" \
    "true" "confhash" "dockerhash" \
    "${_net}" "${_bargs}" "${_arch}" "${_bnet}" "${_xauth}"
  run env HOME=/w/other-home bash -e -c '
    source /source/dist/script/docker/lib/_lib.sh
    _load_env "$1"
    shift
    while (( $# >= 2 )); do
      k="$1"; want="$2"; shift 2
      got="${!k-<unset>}"
      [[ "${got}" == "${want}" ]] || printf "MISMATCH %s want=<%s> got=<%s>\n" "${k}" "${want}" "${got}"
    done
  ' bash "${_env}" \
    IMAGE_NAME "${_img}" \
    APT_MIRROR_UBUNTU "${_ub}" \
    APT_MIRROR_DEBIAN "${_deb}" \
    TZ "${_tz}" \
    NETWORK_NAME "${_net}" \
    XAUTHORITY "${_xauth}" \
    TARGET_ARCH "${_arch}" \
    BUILD_NETWORK "${_bnet}" \
    ARG_SQUOTE "it's" \
    ARG_DQUOTE 'say "hi"' \
    ARG_DOLLAR 'a$HOME' \
    ARG_HASH 'a #b' \
    ARG_BSLASH 'a\b\' \
    ARG_TILDE '~/dir' \
    ARG_COLON_TILDE 'a:~/dir' \
    ARG_TRAIL 'val ' \
    ARG_SPACE '/w/my work'
  assert_success
  assert_output ""
}

@test "write_container_env expands double-quoted .env.generated values without extra quotes or escapes (#2960)" {
  local _cache="${TEMP_DIR}/.env.generated"
  local _out="${TEMP_DIR}/.env"
  local -a _pairs=(
    $'WS_PATH="/w/it\'s"\tROS_LOG_DIR=\'/w/it\\\'s/log\''
    $'WS_PATH="/w/say \\"hi\\" \\\\ \\$HOME"\tROS_LOG_DIR=\'/w/say "hi" \\ $HOME/log\''
    $'WS_PATH="/w/a #b"\tROS_LOG_DIR=\'/w/a #b/log\''
    $'WS_PATH="/w/trail "\tROS_LOG_DIR=\'/w/trail /log\''
    $'WS_PATH="~/ws"\tROS_LOG_DIR=\'~/ws/log\''
    $'WS_PATH="/w/a`echo hi`b"\tROS_LOG_DIR=\'/w/a`echo hi`b/log\''
  )
  local _entry _line _want
  for _entry in "${_pairs[@]}"; do
    _line="${_entry%%$'\t'*}"
    _want="${_entry#*$'\t'}"
    printf '%s\n' "${_line}" > "${_cache}"
    write_container_env "${_out}" 'ROS_LOG_DIR=${WS_PATH}/log' "" "${_cache}"
    run grep -Fx "${_want}" "${_out}"
    assert_success
  done
}

@test "write_env keeps empty values and ordinary punctuation unquoted (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _line
  write_env "${_env}" \
    "alice" "alice" "1000" "1000" \
    "x86_64" "alicehub" "false" \
    "team/my_repo-1.0" "/w/a-b_c.d/repo_ws" \
    "mirror.example:8080/ubuntu" "http://mirror.example/debian" "Etc/GMT-8" \
    "host" "host" "private" "false" \
    "all" "gpu" \
    "false" "confhash" "dockerhash"
  for _line in \
    'IMAGE_NAME=team/my_repo-1.0' \
    'PROJECT_NAME=' \
    'WS_PATH=/w/a-b_c.d/repo_ws' \
    'APT_MIRROR_UBUNTU=mirror.example:8080/ubuntu' \
    'APT_MIRROR_DEBIAN=http://mirror.example/debian' \
    'TZ=Etc/GMT-8' \
    'NETWORK_NAME=' \
    'GPU_CAPABILITIES="gpu"'; do
    run grep -Fx -- "${_line}" "${_env}"
    assert_success
  done
}

@test "write_container_env inserts WS_PATH verbatim when the path holds references, double backslashes or ampersands (#2960)" {
  local _env="${TEMP_DIR}/.env.generated"
  local _out="${TEMP_DIR}/.env"
  local _val _got _bad=""
  for _val in \
    '/w/a${USER_NAME}b' \
    '/w/a${TZ}b' \
    '/w/a\\b' \
    '/w/R&D'; do
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    write_container_env "${_out}" 'ROS_LOG_DIR=${WS_PATH}/log' "" "${_env}"
    _got="$(grep '^ROS_LOG_DIR=' "${_out}")"
    [[ "${_got}" == "ROS_LOG_DIR='${_val}/log'" ]] \
      || _bad+="MISMATCH want=<${_val}/log> got=<${_got}>"$'\n'
  done
  assert_equal "${_bad}" ""
}

@test "write_container_env resolves unquoted mirror references from earlier cache entries" {
  local _cache="${TEMP_DIR}/.env.generated" _out="${TEMP_DIR}/.env"
  unset APT_MIRROR_UBUNTU APT_MIRROR_DEBIAN
  printf '%s\n' 'APT_MIRROR_UBUNTU=mirror.example' 'APT_MIRROR_DEBIAN=${APT_MIRROR_UBUNTU}' > "${_cache}"
  write_container_env "${_out}" 'COPY=${APT_MIRROR_DEBIAN}' "" "${_cache}"
  assert_equal "$(grep '^COPY=' "${_out}")" "COPY='mirror.example'"
}

@test "write_container_env keeps multiline shell values from adding container variables" {
  local _cache="${TEMP_DIR}/.env.generated" _out="${TEMP_DIR}/.env"
  export HOST_TZ=$'UTC\nEXTRA=1'
  printf '%s\n' 'TZ=${HOST_TZ}' > "${_cache}"
  write_container_env "${_out}" 'COPY=ok' "" "${_cache}"
  assert_equal "$(grep -vE '^(#|$)' "${_out}")" "COPY='ok'"
}

@test "write_container_env resolves dotted and hyphenated environment keys" {
  local _out="${TEMP_DIR}/.env" _entries
  _entries="$(printf '%s\n' 'my.var=ok' 'K=${my.var}' 'a-b=foo' 'B=${a-b}')"
  write_container_env "${_out}" "${_entries}" "" ""
  assert_equal "$(grep -E '^(K|B)=' "${_out}")" "K='ok'
B='foo'"
}

@test "write_container_env ignores exported shell values when resolving unquoted cache entries" {
  local _cache="${TEMP_DIR}/.env.generated" _out="${TEMP_DIR}/.env" _entries
  export APT_MIRROR_UBUNTU=shell.example HOST_TZ=UTC
  unset APT_MIRROR_DEBIAN TZ
  printf '%s\n' 'APT_MIRROR_UBUNTU=mirror.example' 'APT_MIRROR_DEBIAN=${APT_MIRROR_UBUNTU}' 'TZ=${HOST_TZ}' > "${_cache}"
  _entries="$(printf '%s\n' 'COPY=${APT_MIRROR_DEBIAN}' 'ZONE=${TZ}')"
  write_container_env "${_out}" "${_entries}" "" "${_cache}"
  assert_equal "$(grep -E '^(COPY|ZONE)=' "${_out}")" "COPY='mirror.example'
ZONE='\${HOST_TZ}'"
}

@test "write_env writes TZ and APT values holding both a reference and a space verbatim" {
  local _env="${TEMP_DIR}/.env.generated" _loaded
  export REGION=Paris
  unset TZ APT_MIRROR_UBUNTU APT_MIRROR_DEBIAN
  write_env "${_env}" alice alice 1000 1000 x86_64 alice false myrepo /w/plain \
    'mirror/$REGION/a b' 'mirror/${REGION}/c d' 'Europe/${REGION} x' \
    bridge host private false all gpu false confhash dockerhash
  assert_equal "$(grep -E '^(TZ|APT_MIRROR_UBUNTU|APT_MIRROR_DEBIAN)=' "${_env}")" 'APT_MIRROR_UBUNTU=mirror/$REGION/a b
APT_MIRROR_DEBIAN=mirror/${REGION}/c d
TZ=Europe/${REGION} x'
  _loaded="$(bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s" "$TZ|$APT_MIRROR_UBUNTU|$APT_MIRROR_DEBIAN"' bash "${_env}")"
  assert_equal "${_loaded}" 'Europe/Paris x|mirror/Paris/a b|mirror/Paris/c d'
}

@test "write_container_env expands unescaped references inside quoted cache values" {
  local _cache="${TEMP_DIR}/.env.generated" _out="${TEMP_DIR}/.env"
  export USER_NAME=bob
  printf '%s\n' 'USER_NAME=alice' 'TZ="${USER_NAME}"' > "${_cache}"
  write_container_env "${_out}" 'COPY=${TZ}' "" "${_cache}"
  assert_equal "$(grep '^COPY=' "${_out}")" "COPY='\"alice\"'"
}

@test "write_container_env keeps outer quotes of cache values holding unescaped quotes or backslashes" {
  local _cache="${TEMP_DIR}/.env.generated" _out="${TEMP_DIR}/.env"
  local _i _got _bad=""
  local -a _pairs=(
    '"a"b"' "COPY='\"a\"b\"'"
    '"a\b"' "COPY='\"a\\b\"'"
    '"a\"' "COPY='\"a\\\"'"
    '"\"${USER_NAME}"' "COPY='\"\\\"alice\"'"
  )
  for (( _i = 0; _i < ${#_pairs[@]}; _i += 2 )); do
    printf '%s\n' 'USER_NAME=alice' "TZ=${_pairs[_i]}" > "${_cache}"
    write_container_env "${_out}" 'COPY=${TZ}' "" "${_cache}"
    _got="$(grep '^COPY=' "${_out}")"
    [[ "${_got}" == "${_pairs[_i+1]}" ]] \
      || _bad+="MISMATCH want=<${_pairs[_i+1]}> got=<${_got}>"$'\n'
  done
  assert_equal "${_bad}" ""
}
