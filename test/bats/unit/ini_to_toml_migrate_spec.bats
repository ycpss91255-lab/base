#!/usr/bin/env bats
#
# why: Mirrors `lib/ini_to_toml_migrate.sh`. Downstream repos upgrading to
# the TOML config format (ADR-00000037) need their existing INI files
# (.setup.conf, .setup.conf.local) and flat env (.env.local) converted
# to TOML on the first init.sh resync after the base upgrade. This spec
# pins the converter's:
#   - numbered-key -> array-of-tables mapping (the 8 INI patterns)
#   - scalar key quoting (string/boolean/integer)
#   - idempotency (skip when TOML file already exists)
#   - backup (.bak suffix)
#   - env_N unpack (environment.env_N = K=V -> [environment] K = "V")
#   - .env.local flat KEY=VALUE -> env.local.toml [environment]
#   - refusal: an input it cannot render as parseable TOML leaves the
#     source INI where it was, writes no target, and says so

bats_require_minimum_version 1.5.0

@test "init prints working localized restore commands for both INI layers under a path with a space (#2732)" {
  local dir="$TEMP_DIR/my repo" lang f cmd notice
  local -A seen=()
  mkdir -p "$dir/.base"
  cp -a /source/. "$dir/.base/"
  rm -rf "$dir/.base/.git"
  cp "$dir/.base/dist/dockerfile/Dockerfile" "$dir/Dockerfile"
  cd "$dir"
  for lang in en zh-TW zh-CN ja; do
    rm -f setup.toml setup.local.toml .setup.conf*
    printf '[network]\nmode = host\n' > .setup.conf
    printf '[gui]\nmode = off\n' > .setup.conf.local
    for f in .setup.conf .setup.conf.local; do
      cp "$f" "$TEMP_DIR/$f.original"
      echo '# first' > "$f.bak"
    done
    run bash .base/dist/script/base/init.sh --lang "$lang"
    assert_success
    for f in .setup.conf .setup.conf.local; do
      refute [ -e "$f" ]
      assert_equal "$(cat "$f.bak")" '# first'
      cmd="$(sed -nE "s/^.*(cp -- .*\/${f//./\\.}\.bak\.1['\"]? .*)$/\1/p" <<< "$output")"
      [[ -n "$cmd" ]] || fail "$lang missing restore command for $f: $output"
      bash -c "$cmd"
      cmp "$TEMP_DIR/$f.original" "$f"
      notice="$(grep -F "${f}.bak.1" <<< "$output" | tr -d '0-9')"
      [[ -z "${seen[$f:$notice]:-}" ]] || fail "$lang repeats ${seen[$f:$notice]} for $f: $notice"
      seen[$f:$notice]="$lang"
    done
  done
}

@test "init reuses identical INI backups beyond a numbering gap (#2732)" {
  local f
  cd "$TEMP_DIR"
  mkdir .base
  cp -a /source/. .base/
  rm -rf .base/.git
  cp .base/dist/dockerfile/Dockerfile Dockerfile
  for f in .setup.conf .setup.conf.local; do
    printf '[network]\nmode = host\n' > "$f"
    cp "$f" "$f.original"
    cp "$f" "$f.bak.3"
    echo '# first' > "$f.bak"
  done
  run bash .base/dist/script/base/init.sh
  assert_success
  for f in .setup.conf .setup.conf.local; do
    refute [ -e "$f" ]
    assert_equal "$(cat "$f.bak")" '# first'
    cmp "$f.original" "$f.bak.3"
    run find . -maxdepth 1 -name "$f.bak*"
    assert_success
    assert_equal "${#lines[@]}" 2
  done
}

@test "init keeps both INI layers when their backup destinations are unusable (#2732)" {
  local f
  cd "$TEMP_DIR"
  mkdir .base
  cp -a /source/. .base/
  rm -rf .base/.git
  cp .base/dist/dockerfile/Dockerfile Dockerfile
  for f in .setup.conf .setup.conf.local; do
    printf '[network]\nmode = host\n' > "$f"
    cp "$f" "$f.original"
    mkdir "$f.bak"
  done
  run bash .base/dist/script/base/init.sh
  assert_failure
  for f in .setup.conf .setup.conf.local; do
    cmp "$f.original" "$f"
    assert_equal "$(ls -A "$f.bak")" ''
  done
}

@test "init preserves both INI layers alongside earlier backups (#2732)" {
  local f
  cd "$TEMP_DIR"
  mkdir .base
  cp -a /source/. .base/
  rm -rf .base/.git
  cp .base/dist/dockerfile/Dockerfile Dockerfile
  for f in .setup.conf .setup.conf.local; do
    printf '[network]\nmode = host\n' > "$f"
    cp "$f" "$f.original"
    echo '# first' > "$f.bak"
  done
  run bash .base/dist/script/base/init.sh
  assert_success
  for f in .setup.conf .setup.conf.local; do
    assert_equal "$(cat "$f.bak")" '# first'
    cmp "$f.original" "$f.bak.1"
    refute [ -e "$f" ]
    assert_output --partial "$f.bak.1"
  done
}

LIB="/source/dist/script/docker/lib"

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# _src
#   Source the lib in a fresh shell so each test drives the real function
#   body. _lib.sh brings in _ini_tokenize + _log_* messaging.
_src() {
  printf 'source %s/_lib.sh; source %s/ini_to_toml_migrate.sh' "${LIB}" "${LIB}"
}

# ── .setup.conf -> setup.toml: scalar keys ─────────────────────────────

# why: A plain scalar key becomes a TOML quoted string
@test "_migrate_ini_to_toml converts scalar keys to quoted TOML strings (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
[lifecycle]
restart = unless-stopped
init = true
[logging]
max_file = 3
compress = true
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/setup.toml"
  # Strings are quoted
  assert_output --partial 'mode = "off"'
  assert_output --partial 'restart = "unless-stopped"'
  # Booleans are bare
  assert_output --partial 'init = true'
  assert_output --partial 'compress = true'
  # Integers are bare
  assert_output --partial 'max_file = 3'
}

# why: Empty values become empty TOML strings
@test "_migrate_ini_to_toml emits empty values as empty TOML strings (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[project]
name =
[resources]
shm_size =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial 'name = ""'
  assert_output --partial 'shm_size = ""'
}

# ── .setup.conf -> setup.toml: numbered keys ───────────────────────────

# why: The eight numbered-key patterns each become the right AoT shape
@test "_migrate_ini_to_toml converts image rule_N to [[image.rules]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[image]
rule_1 = prefix:docker_
rule_2 = @basename
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[[image.rules]]'
  assert_output --partial 'rule = "prefix:docker_"'
  assert_output --partial 'rule = "@basename"'
}

# why: build arg_N splits on = and emits key/value AoT; wrong split loses the value
@test "_migrate_ini_to_toml converts build arg_N to [[build.args]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[build]
target_arch =
network = auto
arg_1 = APT_MIRROR_UBUNTU=tw.archive.ubuntu.com
arg_2 = TZ=Asia/Taipei
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  # Scalars under [build]
  assert_output --partial '[build]'
  assert_output --partial 'network = "auto"'
  # Numbered keys as AoT
  assert_output --partial '[[build.args]]'
  assert_output --partial 'key = "APT_MIRROR_UBUNTU"'
  assert_output --partial 'value = "tw.archive.ubuntu.com"'
  assert_output --partial 'key = "TZ"'
  assert_output --partial 'value = "Asia/Taipei"'
}

# why: Volume paths contain colons; the converter must not split on them
@test "_migrate_ini_to_toml converts volumes mount_N to [[volumes]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
mount_1 = /home/user/work:/home/docker/work:rw
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[[volumes]]'
  # source / target / mode, which is what the bridge's array spec reads a
  # `[[volumes]]` entry back from and what the shipped writer emits. A
  # single `path` field reads back as an empty mount.
  assert_output --partial 'source = "/home/user/work"'
  assert_output --partial 'target = "/home/docker/work"'
  assert_output --partial 'mode = "rw"'
}

# why: Two distinct AoT shapes live under one INI section; wrong dispatch conflates them
@test "_migrate_ini_to_toml converts security cap/opt to [[security.*]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
privileged = false
cap_add_1 = SYS_ADMIN
cap_add_2 = NET_ADMIN
security_opt_1 = seccomp:unconfined
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[security]'
  assert_output --partial 'privileged = false'
  assert_output --partial '[[security.cap_add]]'
  assert_output --partial 'cap = "SYS_ADMIN"'
  assert_output --partial 'cap = "NET_ADMIN"'
  assert_output --partial '[[security.security_opt]]'
  assert_output --partial 'opt = "seccomp:unconfined"'
}

# why: Port mappings split into a host and a container half. Both are
# string-typed -- the bridge glues them back with `:` and the compose
# emitter reads the one joined string -- so the converter quotes them
# whatever the INI digits looked like, the same rule every other
# array-of-tables field follows.
@test "_migrate_ini_to_toml converts network port_N to [[network.ports]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
mode = bridge
port_1 = 8080:80
port_2 = 3000:3000
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[network]'
  assert_output --partial 'mode = "bridge"'
  assert_output --partial '[[network.ports]]'
  assert_output --partial 'host = "8080"'
  assert_output --partial 'container = "80"'
}

# why: A numbered INI family is an ordered list, and every reader of one
# sorts it by the numeric suffix (`_conf_list_sorted`) -- so `rule_2`
# written above `rule_1` is still tried second. An array of tables
# carries its order in the file instead, and the bridge numbers the
# blocks as it meets them, so converting in FILE order makes `rule_2`
# block 1: the rule that used to be tried second is now tried first, and
# for [[image.rules]] that is the image name the repo builds under. A
# zero-padded suffix is read with `10#`, or bash reads `08` as an invalid
# octal literal and the ordering dies instead of happening.
@test "_migrate_ini_to_toml emits a numbered family in suffix order, not file order (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[image]
rule_2 = @basename
rule_1 = prefix:docker_
rule_10 = suffix:_ws
rule_8 = @parent
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "grep -A1 -F '[[image.rules]]' '${TEMP_DIR}/setup.toml' | grep '^rule'"
  assert_success
  assert_output - << 'EOF'
rule = "prefix:docker_"
rule = "@basename"
rule = "@parent"
rule = "suffix:_ws"
EOF
}

# why: Device paths look like volume paths; the converter must pick the
# right AoT key. `[devices]` is also the one section with TWO numbered
# families, so each has to land in its own nested array -- a binding and a
# rule in the same INI used to convert into one name used as both an array
# and a table, which TOML refuses and which cost the whole file.
@test "_migrate_ini_to_toml converts devices device_N to [[devices.bindings]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[devices]
device_1 = /dev:/dev
cgroup_rule_1 = c 189:* rwm
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[[devices.bindings]]'
  assert_output --partial 'path = "/dev:/dev"'
  assert_output --partial '[[devices.cgroup_rules]]'
  assert_output --partial 'rule = "c 189:* rwm"'
}

# why: tmpfs entries carry size options after a colon; the value must stay whole
@test "_migrate_ini_to_toml converts tmpfs tmpfs_N to [[tmpfs]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[tmpfs]
tmpfs_1 = /tmp:size=64m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[[tmpfs]]'
  assert_output --partial 'path = "/tmp:size=64m"'
}

# why: Context entries split on = into name/source; wrong split drops the build context path
@test "_migrate_ini_to_toml converts additional_contexts context_N to [[additional_contexts]] (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[additional_contexts]
context_1 = myctx=./path
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[[additional_contexts]]'
  assert_output --partial 'name = "myctx"'
  assert_output --partial 'source = "./path"'
}

# ── environment env_N unpack ───────────────────────────────────────────

# why: `[environment] env_N` has no array-of-tables home, so it is carried
# over as the scalar it was. The direct-key `KEY = "VALUE"` form the
# template documents is where D5 / D6 take the section; until those readers
# land, `_conf_list_sorted ... environment env_` is what reads it, so
# unpacking here drops the variable from `.env` and from the container.
@test "_migrate_ini_to_toml carries environment env_N over as a scalar (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[environment]
env_1 = SIGNALING_SERVER=localhost
env_2 = LOG_LEVEL=debug
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '[environment]'
  assert_output --partial 'env_1 = "SIGNALING_SERVER=localhost"'
  assert_output --partial 'env_2 = "LOG_LEVEL=debug"'
  # Must NOT produce [[environment.*]]
  refute_output --partial '[[environment'
}

# ── empty numbered-key slots keep their position ──────────────────────

# why: An empty `mount_1 =` is an opt-out slot, not a volume to emit --
# and the slot is still a slot. A numbered family is addressed by
# POSITION on both sides, so emitting only the populated slots renumbers
# the survivors: the extra bind became block 1, which every reader of
# `[volumes]` knows as `mount_1`, the workspace bind. The emptied slot is
# emitted as a FIELD-LESS `[[volumes]]` block, which the bridge's array
# spec reads back as an empty `mount_1`. Asserted through the bridge, not
# over the file text: a block carrying `source = ""` would look right in
# the file and read back wrong.
@test "_migrate_ini_to_toml keeps an emptied slot's position (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
mount_1 =
mount_2 = /data:/data
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'volumes	mount_1	'
  assert_line 'volumes	mount_2	/data:/data'
}

# why: The position is kept in the FILE; the runtime still treats the
# emptied slot as an opt-out. `_conf_list_sorted` is the reader every
# ordered list goes through, and it skips an empty value -- so a kept slot
# must not become an entry. This is the half of the retired
# `skips empty numbered-key slots` assertion that was always true, moved
# to the reader that actually decides it.
@test "_migrate_ini_to_toml: an emptied slot is no entry to the list reader (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
port_1 =
port_2 = 8080:80
EOF
  cat > "${TEMP_DIR}/probe.sh" <<PROBE
$(_src)
_migrate_ini_to_toml '${TEMP_DIR}' || exit 1
_conf_load_layers _PROBE '${TEMP_DIR}/setup.toml' || exit 1
declare -a _ports=()
_conf_list_sorted _PROBE network "port_" _ports
printf 'count=%s\n' "\${#_ports[@]}"
printf 'port=%s\n' "\${_ports[@]}"
PROBE
  run bash "${TEMP_DIR}/probe.sh"
  assert_success
  assert_line 'count=1'
  assert_line 'port=8080:80'
}

# why: The field-less block is not cosmetic. Letting the writer render an
# emptied slot's body instead produces `host = ""` / `container = ""`,
# which the bridge's array spec glues back into the NON-EMPTY string
# `":"` -- and `_conf_list_sorted` does not skip that, so a bogus port
# `":"` reaches compose. `build.args` is the same trap spelled `"="`.
# Both are invisible to a grep over the converted file.
@test "_migrate_ini_to_toml: an emptied slot reads back empty, not as a bare separator (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
port_1 =
port_2 = 8080:80
[build]
arg_1 =
arg_2 = TZ=Asia/Taipei
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'network	port_1	'
  assert_line 'network	port_2	8080:80'
  assert_line 'build	arg_1	'
  assert_line 'build	arg_2	TZ=Asia/Taipei'
  refute_line 'network	port_1	:'
  refute_line 'build	arg_1	='
}

# why: A slot BELOW the highest populated one need not exist in the INI at
# all -- `mount_2` alone still makes the extra bind the second entry,
# because that is the key the operator named it by. A present-keys-only
# rule leaves this hole open, so the family is emitted dense from 1 up to
# its highest populated index.
@test "_migrate_ini_to_toml: a slot the INI never names is still a slot (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
mount_2 = /data:/data
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'volumes	mount_1	'
  assert_line 'volumes	mount_2	/data:/data'
}

# why: An INI `[build]` whose only arg slot is empty resolved to ZERO
# build args: the pre-ADR-37 chain merged `[build]` by section-replace
# (ADR-00000025 sec. 3), so the repo's cleared slot replaced the
# template's three args. Dropping the family entirely makes the TOML key
# ABSENT -- the one state that is not a replacement -- and the key-level
# merge hands all three back. An emptied family converts to the writer's
# own `args = []` declaration, which replaces with nothing. Asserted
# through the MERGE, because the file alone cannot show inheritance.
@test "_migrate_ini_to_toml: a family with no populated slot converts to an emptied list (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[build]
arg_1 =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_merge --kv /source/dist/setup.toml '${TEMP_DIR}/setup.toml'"
  assert_success
  refute_line --regexp '^build	arg_'
}

# why: The published contract is that clearing `mount_1` opts the
# workspace bind out and that `setup.sh` does not re-populate it (README
# "Subsequent runs read mount_1 as source of truth"). Renumbering the
# family on conversion silenced that: `_reconcile_workspace_path` read the
# operator's EXTRA bind as `mount_1`, and because its source exists it is
# honoured as a pinned absolute path -- WS_PATH resolves to the data
# directory with no warning, and the container's workspace binds there.
# This is the end-to-end face of the position rule.
@test "_migrate_ini_to_toml: the workspace opt-out survives the conversion (base#1148)" {
  local _base="${TEMP_DIR}/repo"
  mkdir -p "${_base}" "${TEMP_DIR}/data"
  cat > "${_base}/.setup.conf" <<EOF
[volumes]
mount_1 =
mount_2 = ${TEMP_DIR}/data:/data
EOF
  cat > "${TEMP_DIR}/probe.sh" <<PROBE
$(_src)
_migrate_ini_to_toml '${_base}' || exit 1
declare -a _vk=() _vv=()
_load_setup_conf '${_base}' volumes _vk _vv
_ws=""
_reconcile_workspace_path '${_base}' '${_base}/setup.toml' _vk _vv _ws
printf 'ws=%s\n' "\${_ws}"
PROBE
  run bash "${TEMP_DIR}/probe.sh"
  assert_success
  # The cleared branch: best-effort detection only, which with no `*_ws`
  # ancestor on the fixture path is the repo root itself -- NOT the data
  # directory the extra bind names.
  assert_line "ws=$(cd "${_base}" && pwd -P)"
  refute_output --partial "${TEMP_DIR}/data"
  # And the conf is untouched: the opt-out is still an opt-out on the next
  # run.
  run bash -c "$(_src); toml_bridge_parse '${_base}/setup.toml' --kv"
  assert_success
  assert_line 'volumes	mount_1	'
  assert_line "volumes	mount_2	${TEMP_DIR}/data:/data"
}

# ── repeated and unrepresentable numbered slots ───────────────────────

# why: Two keys of one family can reach the same index -- `port_1` twice,
# or `rule_01` beside `rule_1`, which both readers normalise to the same
# sort key -- and that input has no faithful conversion. The LIST readers
# count it as two entries; a lookup of the key reads ONE value. Two
# blocks moves whichever value is not first into position 2, and for
# `[volumes]` position 1 is the workspace bind; one block drops an entry
# the list had. A converter that renames the source away may do neither,
# so it declines and both lines stay on disk.
@test "_migrate_ini_to_toml declines two keys that are the same list entry (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
port_1 = 8080:80
port_1 = 9090:90
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert_output --partial '[network] port_1'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial '8080:80'
  assert_output --partial '9090:90'
}

# why: `rule_01` and `rule_1` are different KEYS that both readers
# normalise to one sort key, so they are the same list entry by two
# names. Keying only on the numeric value would have let one overwrite
# the other silently.
@test "_migrate_ini_to_toml declines a zero-padded twin of an existing entry (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[image]
rule_01 = suffix:_dev
rule_1 = prefix:app_
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
}

# why: The case that reaches the workspace with no duplicate at all. An
# entry of the array IS the key `<name>_N`, so a padded suffix changes
# what a LOOKUP of that key answers even though the LIST is unchanged:
# `[volumes]` whose only entry is `mount_01 = /data:/data` has an EMPTY
# `mount_1` before conversion -- the published opt-out -- and
# `/data:/data` at `mount_1` after it. That source exists, so
# `_reconcile_workspace_path` honours it as a deliberately pinned
# workspace and warns about nothing. Comparing the two LISTS cannot see
# this, which is why the suffix spelling is checked rather than inferred.
@test "_migrate_ini_to_toml declines a padded suffix that would take over a slot (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
mount_01 = /data:/data
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert_output --partial '[volumes] mount_01'
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial '/data:/data'
}

# why: `10#` fixes the BASE, not the range. A suffix past 2^63 wraps
# silently -- `rule_18446744073709551617` arrives as index 1 -- and is
# then emitted ahead of `rule_2`, where both readers sort it last. For
# `[[image.rules]]` that is the image name the repo builds under. The
# suffix is checked against its own arithmetic value and a mismatch is
# refused rather than ordered wrongly.
@test "_migrate_ini_to_toml declines a suffix the arithmetic cannot hold (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[image]
rule_18446744073709551617 = suffix:_dev
rule_2 = prefix:app_
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
}

# why: An EMPTY occurrence is none of those things. It carries no value,
# so it names no position and both sides agree it contributes nothing:
# a `_0` that no 1-based array has a slot for, `port_1 =` twice, and a
# suffix no arithmetic can hold -- with nothing after the `=`, each is an
# opt-out like any other. They still OWN the family, which is what
# decides whether the cleared list owes a declaration.
@test "_migrate_ini_to_toml: an empty occurrence is never unrenderable (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
mode = host
port_0 =
port_1 =
port_1 =
port_18446744073709551617 =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -Fx 'ports = []' "${TEMP_DIR}/setup.toml"
  assert_success
  run bash -c "$(_src); toml_bridge_merge --kv /source/dist/setup.toml '${TEMP_DIR}/setup.toml'"
  assert_success
  assert_line 'network	mode	host'
  refute_line --regexp '^network	port_'
}

# why: Under the INI chain a section was replaced WHOLE by the highest
# layer that put an entry in it, so a `.setup.conf.local` naming
# `[security]` at all left the layer below with NO cap_add entries. The
# TOML merge is key-level, so a converted local file that simply omits
# the array lets that list come back -- the operator's narrowing of the
# container's capabilities undone by the upgrade that converted it. Every
# family a section OWNS and populates nowhere now gets the writer's
# `path = []`. Asserted through the real three-layer merge.
@test "_migrate_ini_to_toml: a section that owned a list and emptied it keeps it empty (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
privileged = true
cap_add_1 = SYS_ADMIN
EOF
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[security]
privileged = false
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_merge --kv /source/dist/setup.toml '${TEMP_DIR}/setup.toml' '${TEMP_DIR}/setup.local.toml'"
  assert_success
  assert_line 'security	privileged	false'
  refute_line --regexp '^security	cap_add_'
}

# why: The same loss one family over, on the family whose entries are
# themselves a restriction. `cap_drop_N` had no `[[array of tables]]`
# home, so the converter carried it over as a quoted SCALAR -- and a
# scalar merges key by key while the LIST it represents used to be
# replaced whole with its section. Under the pre-ADR-37 INI chain a
# `.setup.conf.local` naming `[security]` at all left the layer below
# with NO cap_drop entries, so the chain answered an empty drop list;
# carried as scalars the repo layer's drops survived the replacement
# instead. Mind the direction -- a surviving DROP removes a capability,
# so the converted container is narrower than the layering asked for,
# which breaks a workload rather than exposing one. Either way the
# converted chain has to answer what the INI chain answered. The missing
# home was an omission, not a decision:
# `cap_add` and `security_opt` sit in the same `[security]` section, are
# read by the identical `_conf_list_sorted` call one line over in
# _resolve_docker_conf, and already had theirs. Asserted through the real
# merge, because the file alone cannot show inheritance.
@test "_migrate_ini_to_toml: a narrowed cap_drop list does not come back (base#1235)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
privileged = true
cap_drop_1 = NET_RAW
cap_drop_2 = SYS_ADMIN
EOF
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[security]
privileged = false
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_merge --kv /source/dist/setup.toml '${TEMP_DIR}/setup.toml' '${TEMP_DIR}/setup.local.toml'"
  assert_success
  assert_line 'security	privileged	false'
  refute_line --regexp '^security	cap_drop_'
}

# why: The property the two tests above assert for the array families does
# NOT hold for a scalar, and base#1235's amendment to ADR-00000037 accepts
# that rather than fixing it. Key-level merge resolves a `[table]` scalar
# from the highest layer that DEFINES it; the pre-ADR-37 INI chain resolved
# it from the single layer that OWNED the section, so a local layer naming
# `[security]` at all masked the repo's `privileged = true` AND the
# template's `false` -- the key was ABSENT from the resolved chain and
# `_resolve_docker_conf`'s own `false` default answered it. After
# conversion the repo's `true` is present and wins, so the container comes
# out WIDER than before the upgrade with no edit to either file. This pins
# both answers, the INI chain's beside the converted chain's, so neither
# can move without saying so -- and the asymmetry with the two array tests
# above is the accepted cost, not a gap in them. Measured through the real
# three-layer chain, which is the only place inheritance shows.
@test "_migrate_ini_to_toml: a masked scalar resolves from the repo layer after conversion (base#1235)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
privileged = true
EOF
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[security]
cap_add_1 = NET_ADMIN
EOF
  cat > "${TEMP_DIR}/probe.sh" <<PROBE
$(_src)
_conf_load_layers _INI /source/dist/.setup.conf \
  '${TEMP_DIR}/.setup.conf' '${TEMP_DIR}/.setup.conf.local' || exit 1
_before="\$(_conf_get _INI security privileged)"
_migrate_ini_to_toml '${TEMP_DIR}' || exit 1
_conf_load_layers _TOML /source/dist/setup.toml \
  '${TEMP_DIR}/setup.toml' '${TEMP_DIR}/setup.local.toml' || exit 1
_after="\$(_conf_get _TOML security privileged)"
printf 'before=%s\n' "\${_before}"
printf 'after=%s\n' "\${_after}"
PROBE
  run bash "${TEMP_DIR}/probe.sh"
  assert_success
  local _b _a
  _b="$(printf '%s\n' "${lines[@]}" | sed -n 's/^before=//p')"
  _a="$(printf '%s\n' "${lines[@]}" | sed -n 's/^after=//p')"
  assert_equal "${_b}" ""
  assert_equal "${_a}" "true"
}

# why: The control for the two above, and the proof that the two
# families which ALREADY had array homes were not moved to get the third
# one its own. A local layer that names no `[security]` owns nothing
# there, so the INI chain left the repo's whole section standing -- all
# three lists have to survive the conversion together, each still
# numbered under the `<prefix>_N` names every ordered-list reader
# matches. A fix that cleared cap_drop unconditionally, or that moved
# cap_add out from under its own spelling, passes the regression test
# above and fails here.
@test "_migrate_ini_to_toml: a local layer owning no security section leaves all three lists standing (base#1235)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
privileged = true
cap_add_1 = SYS_ADMIN
cap_drop_1 = NET_RAW
cap_drop_2 = SYS_ADMIN
security_opt_1 = seccomp:unconfined
EOF
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[network]
mode = bridge
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_merge --kv /source/dist/setup.toml '${TEMP_DIR}/setup.toml' '${TEMP_DIR}/setup.local.toml'"
  assert_success
  assert_line 'security	cap_drop_1	NET_RAW'
  assert_line 'security	cap_drop_2	SYS_ADMIN'
  assert_line 'security	cap_add_1	SYS_ADMIN'
  assert_line 'security	security_opt_1	seccomp:unconfined'
  assert_line 'network	mode	bridge'
}

# why: The shipped `.setup.conf` is the only realistic consumer config in
# the repo and the seeded state of every downstream repo, so it is the
# input the migration will actually be run on most often. Every change to
# the numbered-key mapping widens what the converter has to render from
# it -- giving `cap_drop` an array home made `[security]` host three
# families where it hosted two -- and a template the converter cannot
# render is a repo that cannot upgrade. Driven end to end: the conversion
# must succeed AND the result must read back through the bridge, because
# the commit gate only proves the file parses. The assertions are a
# sample, not an equivalence proof -- a scalar on each side of the
# three-family `[security]` section, plus the absence of any capability
# entry the template does not commit to.
@test "_migrate_ini_to_toml: the shipped .setup.conf converts and reads back (base#1235)" {
  assert_spec_subject /source/dist/.setup.conf "the shipped INI template"
  cp /source/dist/.setup.conf "${TEMP_DIR}/.setup.conf"
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.toml" ]
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  # The scalars the template actually sets, on both sides of the
  # three-family [security] section the conversion now walks.
  assert_line 'security	privileged	false'
  assert_line 'network	mode	host'
  assert_line 'logging	driver	json-file'
  # The template commits to no capability list, so the conversion must
  # invent neither an entry nor a clearing declaration for one.
  refute_line --regexp '^security	cap_'
  refute_line --regexp '^security	security_opt_'
}

# why: The gate on that is OWNERSHIP, not the bare header. A section
# header with no entries names no owner in the INI chain either -- the
# shipped template's own empty `[additional_contexts]` is exactly that --
# so it must not clear the layer below.
@test "_migrate_ini_to_toml: a section header with no entries clears nothing (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[build]
arg_1 = KEEP=me
[additional_contexts]
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -c 'additional_contexts = \[\]' "${TEMP_DIR}/setup.toml"
  assert_output "0"
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'build	arg_1	KEEP=me'
}

# why: A POPULATED `_0` is the other half. The INI list readers accept it
# and sort it FIRST, so it reaches the effective config, and a 1-based
# array has no slot for it: emitting it at the front would displace every
# position below it -- `mount_1`, the workspace bind, included -- and
# dropping it would lose a published port outright. A converter that
# renames the source away may do neither, so it declines and says which
# key to renumber.
@test "_migrate_ini_to_toml refuses a populated zero-indexed slot (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
port_0 = 8080:80
port_1 = 9090:90
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert_output --partial 'port_0'
  assert_output --partial 'Renumber'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/.setup.conf.bak" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run bash -c "ls -A '${TEMP_DIR}'"
  assert_output ".setup.conf"
}

# why: A scalar key under one of the three ROOT-level list sections has no
# TOML rendering at all: `volumes` cannot be an empty array and a table in
# one document, and the populated case collides the same way -- the
# `[[volumes]]` blocks against the `[volumes]` table. No schema key of
# this tree is such a scalar, so this pins the end such an input comes to:
# the commit gate refuses the file and the INI survives, which is what the
# containment is for. Pinned rather than worked around, because the
# alternative is dropping either the operator's scalar or the clearing.
@test "_migrate_ini_to_toml refuses a root list section carrying a scalar (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
label = keep
mount_1 =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
}

# ── repeated scalar keys ───────────────────────────────────────────────

# why: An INI may repeat a key, and every chain accessor resolves
# `[gui] mode = off` followed by `mode = auto` to the LAST occurrence
# (`_conf_get` / `_conf_get_into` keep assigning). TOML does not: a key
# written twice is `Cannot overwrite a value`, and the whole file stops
# parsing. The converter emitted every occurrence, so the commit gate
# declined the conversion -- which keeps the INI, loses nothing, and
# declines again on every re-run, leaving such a repo unable to complete
# an upgrade until someone hand-resolved the duplicate.
@test "_migrate_ini_to_toml: a repeated scalar key resolves to its last occurrence (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
mode = auto
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'gui	mode	auto'
  refute_line 'gui	mode	off'
}

# why: The collapse keeps the key where the INI first named it, so a
# repeated key does not reorder the table around it -- and the duplicate
# is gone from the file, not merely shadowed by a later line the way the
# INI allowed.
@test "_migrate_ini_to_toml: a repeated scalar key is written once (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[logging]
driver = json-file
max_file = 3
driver = local
compress = true
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -c '^driver = ' "${TEMP_DIR}/setup.toml"
  assert_output "1"
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'logging	driver	local'
  assert_line 'logging	max_file	3'
  assert_line 'logging	compress	true'
}

# why: The property behind every ordering case here: whatever the INI
# reader returned for a family, the converted file's reader must return
# the same list. Asserted by running `_conf_list_sorted` over the INI and
# over the conversion of it and comparing, rather than by hand-picking an
# order -- which is how the zero-padded tie got pinned backwards. The
# fixture carries two holes and a suffix well above them, the shape that
# makes the two sides disagree.
@test "_migrate_ini_to_toml: the converted list is the list the INI reader returned (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[image]
rule_8 = suffix:_dev
rule_1 = prefix:app_
rule_4 = @basename
EOF
  cat > "${TEMP_DIR}/probe.sh" <<PROBE
$(_src)
_conf_load_layers _INI '${TEMP_DIR}/.setup.conf' || exit 1
declare -a _before=()
_conf_list_sorted _INI image "rule_" _before
_migrate_ini_to_toml '${TEMP_DIR}' || exit 1
_conf_load_layers _TOML '${TEMP_DIR}/setup.toml' || exit 1
declare -a _after=()
_conf_list_sorted _TOML image "rule_" _after
printf 'before=%s\n' "\${_before[*]}"
printf 'after=%s\n' "\${_after[*]}"
PROBE
  run bash "${TEMP_DIR}/probe.sh"
  assert_success
  local _b _a
  _b="$(printf '%s\n' "${lines[@]}" | sed -n 's/^before=//p')"
  _a="$(printf '%s\n' "${lines[@]}" | sed -n 's/^after=//p')"
  assert_equal "${_a}" "${_b}"
  # Non-vacuous: three entries survive, in suffix order, across a hole
  # and a zero-padded suffix.
  assert_equal "${_b}" "prefix:app_ @basename suffix:_dev"
}

# why: `env_N` has no array-of-tables home, so it is carried over as a
# quoted scalar -- and it is read by `_conf_list_sorted`, which is NOT
# last-wins. Collapsing a repeated one the way an ordinary scalar is
# collapsed dropped a variable from a file the parser accepts and from an
# INI already renamed to .bak. Left uncollapsed, the duplicate reaches
# the commit gate as the unrenderable TOML it is: the conversion is
# declined and both lines are still on disk. A decline is recoverable.
@test "_migrate_ini_to_toml declines a repeated environment env_N rather than dropping one (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[environment]
env_1 = SIGNALING_SERVER=localhost
env_1 = LOG_LEVEL=debug
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial 'SIGNALING_SERVER=localhost'
  assert_output --partial 'LOG_LEVEL=debug'
}

# why: The same outcome one section over, now reached by the other gate.
# `cap_drop_N` has an array home (base#1235 gave it one so a narrowed
# list stops coming back), so a repeated index is refused by the
# duplicate-index check rather than by the commit gate -- two keys at one
# index have no faithful conversion either way. Pinned because the
# refusal is what keeps a dropped capability from being silently
# restored, and that must not depend on which gate catches it.
@test "_migrate_ini_to_toml declines a repeated security cap_drop_N rather than dropping one (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[security]
cap_drop_1 = SYS_ADMIN
cap_drop_1 = NET_RAW
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
}

# why: The collapse still applies to a key a SCALAR accessor reads, which
# is the whole point of it, and a numbered neighbour in the same section
# must not stop it. `[logging] driver` is collapsed; `env_1` next door
# would not be.
@test "_migrate_ini_to_toml: a numbered key beside a repeated scalar does not block the collapse (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[logging]
driver = json-file
max_file = 3
driver = local
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'logging	driver	local'
  assert_line 'logging	max_file	3'
}

# why: The ORDER of the two occurrences decides it. An emptied occurrence
# AFTER a populated one at the same index is the disagreement from the
# other side -- the list readers keep the value they collected, a key
# lookup reads the clear -- so it declines. BEFORE one it is not a
# disagreement at all: both sides answer the populated value, and one
# block is the faithful rendering. The first version of this check
# refused both ways.
@test "_migrate_ini_to_toml declines a clear that lands on a filled entry (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[network]
port_1 = 8080:80
port_1 =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert_output --partial 'clears entry 1'
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial '8080:80'
}

# why: The other order converts, and so does an emptied occurrence whose
# suffix is not its own spelling -- it names no entry for anything to
# collide with, so it must not reach the index check at all.
@test "_migrate_ini_to_toml: a clear before the value it precedes is no collision (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[tmpfs]
tmpfs_18446744073709551617 =
tmpfs_1 =
tmpfs_1 = /tmp
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -c '^\[\[tmpfs\]\]$' "${TEMP_DIR}/setup.toml"
  assert_output "1"
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'tmpfs	tmpfs_1	/tmp'
}

# why: The same two orders on the scalar side, where `env_N` lives. A
# clear BEFORE the value collapses to the value, which is what both the
# list reader and a key lookup answer. A clear AFTER one would retract it
# for the lookup and not for the list reader, so it is left as the
# duplicate TOML key it is and the gate declines.
@test "_migrate_ini_to_toml: a cleared env_N slot refilled on the next line collapses (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[environment]
env_1 =
env_1 = SIGNALING_SERVER=localhost
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'environment	env_1	SIGNALING_SERVER=localhost'
}

# why: The other order on the scalar side. A clear AFTER a value retracts
# it for a key lookup and not for the list reader, which keeps every
# non-empty entry it collected -- so there is no one line the converted
# file can carry. It stays the duplicate TOML key it is and the gate
# declines, with both lines where the operator left them.
@test "_migrate_ini_to_toml declines an env_N cleared after it was filled (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[environment]
env_1 = SIGNALING_SERVER=localhost
env_1 =
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial 'SIGNALING_SERVER=localhost'
}

# ── idempotency ────────────────────────────────────────────────────────

# why: A repo that already has setup.toml must not be re-converted
@test "_migrate_ini_to_toml is idempotent when setup.toml exists (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
EOF
  printf '# existing content\n' > "${TEMP_DIR}/setup.toml"
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output "# existing content"
  # INI file is NOT backed up (nothing happened)
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/.setup.conf.bak" ]
}

# why: A repo that already has setup.local.toml must not be re-converted
@test "_migrate_ini_to_toml is idempotent when setup.local.toml exists (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[gui]
mode = wayland
EOF
  printf '# existing local\n' > "${TEMP_DIR}/setup.local.toml"
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.local.toml"
  assert_output "# existing local"
  assert [ -f "${TEMP_DIR}/.setup.conf.local" ]
}

# ── backup ─────────────────────────────────────────────────────────────

# why: The original INI file is renamed to .bak for the user to verify
@test "_migrate_ini_to_toml backs up .setup.conf to .setup.conf.bak (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = auto
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ ! -f "${TEMP_DIR}/.setup.conf" ]
  assert [ -f "${TEMP_DIR}/.setup.conf.bak" ]
  run cat "${TEMP_DIR}/.setup.conf.bak"
  assert_output --partial 'mode = auto'
}

# why: The local override must also be backed up so the user can verify the conversion
@test "_migrate_ini_to_toml backs up .setup.conf.local (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[gui]
mode = wayland
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.local.toml" ]
  assert [ ! -f "${TEMP_DIR}/.setup.conf.local" ]
  assert [ -f "${TEMP_DIR}/.setup.conf.local.bak" ]
}

# ── .setup.conf.local -> setup.local.toml ──────────────────────────────

# why: The per-instance override is converted the same way
@test "_migrate_ini_to_toml converts .setup.conf.local to setup.local.toml (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[gui]
mode = wayland
[volumes]
mount_1 = /my/path:/container/path
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.local.toml" ]
  run cat "${TEMP_DIR}/setup.local.toml"
  assert_output --partial '[gui]'
  assert_output --partial 'mode = "wayland"'
  assert_output --partial '[[volumes]]'
  assert_output --partial 'source = "/my/path"'
  assert_output --partial 'target = "/container/path"'
}

# ── inertness ──────────────────────────────────────────────────────────

# why: No INI file means no conversion and no output file
@test "_migrate_ini_to_toml is inert when there is no INI file (#1137)" {
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  assert [ ! -f "${TEMP_DIR}/setup.local.toml" ]
}

# ── .env.local -> env.local.toml ─────────────────────────────────────

# why: Flat KEY=VALUE wraps under [environment]
@test "_migrate_env_local_to_toml converts .env.local to env.local.toml (#1137)" {
  cat > "${TEMP_DIR}/.env.local" <<'EOF'
ROS_MASTER_URI=http://localhost:11311
LOG_LEVEL=debug
EOF
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/env.local.toml" ]
  run cat "${TEMP_DIR}/env.local.toml"
  assert_output --partial '[environment]'
  assert_output --partial 'ROS_MASTER_URI = "http://localhost:11311"'
  assert_output --partial 'LOG_LEVEL = "debug"'
}

# why: base#1167 drops the leading dot from the TOML config SOURCES, so the
# converter's target is `env.local.toml`. Reading the target off the source
# with grep cannot judge this rename -- the literal moves either way and the
# text still matches -- so the name is taken from the FILESYSTEM the real
# function wrote, and the written file is handed to the SHIPPED bridge, the
# reader that would have to read it once `.env.local` is gone. Both halves
# are needed: the dotted spelling has to be absent (a converter writing both
# leaves the operator two files and no rule for which wins), and the values
# have to survive the trip (the INI tokenizer over an already-TOML input
# re-quotes every value into `"\"7\""` and the bridge still accepts it, so
# "it parsed" is not "it is intact").
@test "_migrate_env_local_to_toml writes env.local.toml, not the dotted spelling (base#1167)" {
  cat > "${TEMP_DIR}/.env.local" <<'EOF'
ROS_DOMAIN_ID=7
LOG_LEVEL=debug
EOF
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/env.local.toml" ]
  assert [ ! -e "${TEMP_DIR}/.env.local.toml" ]
  assert [ -f "${TEMP_DIR}/.env.local.bak" ]

  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/env.local.toml' --kv"
  assert_success
  assert_line 'environment	ROS_DOMAIN_ID	7'
  assert_line 'environment	LOG_LEVEL	debug'
}

# why: The env override must be backed up; without this the user loses their original file
@test "_migrate_env_local_to_toml backs up .env.local to .env.local.bak (#1137)" {
  printf 'KEY=VALUE\n' > "${TEMP_DIR}/.env.local"
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ ! -f "${TEMP_DIR}/.env.local" ]
  assert [ -f "${TEMP_DIR}/.env.local.bak" ]
}

# why: A second init cycle must not overwrite an operator's already-converted env overrides
@test "_migrate_env_local_to_toml is idempotent when env.local.toml exists (#1137)" {
  printf 'KEY=VALUE\n' > "${TEMP_DIR}/.env.local"
  printf '# existing\n' > "${TEMP_DIR}/env.local.toml"
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/env.local.toml"
  assert_output "# existing"
  # Original not backed up (nothing happened)
  assert [ -f "${TEMP_DIR}/.env.local" ]
}

# why: Comments and blanks from flat env are noise in TOML; carrying them pollutes the output
@test "_migrate_env_local_to_toml skips comments and blank lines (#1137)" {
  cat > "${TEMP_DIR}/.env.local" <<'EOF'
# comment
KEY=VALUE

# another comment
OTHER=VAL
EOF
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/env.local.toml"
  assert_output --partial 'KEY = "VALUE"'
  assert_output --partial 'OTHER = "VAL"'
  refute_output --partial '# comment'
}

# why: A repo with no .env.local must not produce a phantom env.local.toml
@test "_migrate_env_local_to_toml is inert when there is no .env.local (#1137)" {
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ ! -f "${TEMP_DIR}/env.local.toml" ]
}

# why: Values with = in them split on the FIRST = only
@test "_migrate_env_local_to_toml handles values containing = (#1137)" {
  printf 'JAVA_OPTS=-Xmx=1g\n' > "${TEMP_DIR}/.env.local"
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/env.local.toml"
  assert_output --partial 'JAVA_OPTS = "-Xmx=1g"'
}

# ── per-stage section quoting ──────────────────────────────────────────

# why: A section name containing : needs TOML quoting
@test "_migrate_ini_to_toml quotes section names containing colon (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[stage:headless]
gui.mode = off
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/setup.toml"
  assert_output --partial '["stage:headless"]'
  assert_output --partial '"gui.mode" = "off"'
}

# ── [deploy] runtime -> gpu_runtime ────────────────────────────────────
#
# `[deploy] runtime` is the deprecated spelling of `gpu_runtime`
# (doc/deprecations.md). A conversion that carries it over verbatim
# hands the operator a fresh setup.toml that warns
# `conf_runtime_key_deprecated` on the first `setup apply`, for a file
# they never wrote. The converter rewrites it instead.

# why: the converted file names the GPU runtime the way the current
#      readers spell it, so no deprecation WARN follows the upgrade.
@test "_migrate_ini_to_toml writes [deploy] runtime as gpu_runtime (base#1327)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[deploy]
runtime = auto
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'deploy	gpu_runtime	auto'
  refute_line --regexp '^deploy	runtime	'
}

# why: when the INI names both keys, `gpu_runtime` is the one the readers
#      honour (doc/deprecations.md), so its value survives and the legacy
#      line is dropped rather than turned into a duplicate key.
@test "_migrate_ini_to_toml keeps gpu_runtime over a legacy runtime in the same section (base#1327)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[deploy]
runtime = nvidia
gpu_runtime = runc
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -c 'runtime = ' "${TEMP_DIR}/setup.toml"
  assert_output "1"
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'deploy	gpu_runtime	runc'
  refute_line --regexp '^deploy	runtime	'
}

# why: the canonical key wins by NAME, not by position. With
#      `gpu_runtime` written first, a plain rename of the legacy line
#      followed by the last-value-wins scalar collapse would keep the
#      legacy value; the converter must keep the canonical one.
@test "_migrate_ini_to_toml keeps gpu_runtime over a later legacy runtime in the same section (base#1327)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[deploy]
gpu_runtime = runc
runtime = nvidia
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run grep -c 'runtime = ' "${TEMP_DIR}/setup.toml"
  assert_output "1"
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'deploy	gpu_runtime	runc'
  refute_line --regexp '^deploy	runtime	'
}

# why: a per-stage override spells the same key `deploy.runtime`; it is
#      rewritten to `deploy.gpu_runtime` the same way.
@test "_migrate_ini_to_toml writes a per-stage deploy.runtime as deploy.gpu_runtime (base#1327)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[stage:headless]
deploy.runtime = runc
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'stage:headless	deploy.gpu_runtime	runc'
  refute_line --regexp '^stage:headless	deploy\.runtime	'
}

# why: the per-stage form honours the same precedence, in either order.
@test "_migrate_ini_to_toml keeps a per-stage deploy.gpu_runtime over a legacy deploy.runtime in either order (base#1327)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[stage:first]
deploy.gpu_runtime = runc
deploy.runtime = nvidia

[stage:last]
deploy.runtime = nvidia
deploy.gpu_runtime = runc
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  run bash -c "$(_src); toml_bridge_parse '${TEMP_DIR}/setup.toml' --kv"
  assert_success
  assert_line 'stage:first	deploy.gpu_runtime	runc'
  assert_line 'stage:last	deploy.gpu_runtime	runc'
  refute_line --regexp '^stage:[a-z]+	deploy\.runtime	'
  refute_line --regexp '	deploy\.gpu_runtime	nvidia$'
}

# ── Round trip: what the converter writes is what the bridge reads ─────
#
# Every case above asserts the TEXT the converter emits. None of them asks
# the shipped reader what that text means, so a field name the bridge does
# not know, a key the runtime readers do not look for, and a value that is
# not valid TOML all pass. The cases below convert an INI file and then
# hand the result to the bridge in this checkout, so the assertion is the
# configuration the shell side gets back.

BRIDGE_PY="/source/dockerfile/toml_bridge.py"

# why: a migration that loses a mount, an env var or a dropped capability is
#      worse than one that refuses: the repo comes back up with the
#      workspace unmounted, the variable gone and a capability the operator
#      removed restored, and the only record of what it used to be is a
#      .bak file nothing reads.
@test "_migrate_ini_to_toml: the converted file reads back as the same configuration (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[volumes]
mount_1 = /home/user/work:/home/docker/work:rw
mount_2 = /data:/data
[environment]
env_1 = ROS_DOMAIN_ID=42
[security]
cap_add_1 = SYS_ADMIN
cap_drop_1 = NET_RAW
security_opt_1 = seccomp:unconfined
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success

  run python3 "${BRIDGE_PY}" --kv < "${TEMP_DIR}/setup.toml"
  assert_success
  assert_line "volumes	mount_1	/home/user/work:/home/docker/work:rw"
  assert_line "volumes	mount_2	/data:/data"
  assert_line "environment	env_1	ROS_DOMAIN_ID=42"
  assert_line "security	cap_add_1	SYS_ADMIN"
  assert_line "security	cap_drop_1	NET_RAW"
  assert_line "security	security_opt_1	seccomp:unconfined"
}

# why: the converter renames the INI out of the way, so a value it renders
#      as invalid TOML takes the only copy of the configuration with it.
#      A double quote inside a build arg and a backslash inside a watchdog
#      command are both ordinary INI values.
@test "_migrate_ini_to_toml: a quote or a backslash in a value survives (#1137)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[build]
arg_1 = APP_FLAGS=--label="hello"
[lifecycle]
watchdog_check = pgrep -f a\bc
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success

  run python3 "${BRIDGE_PY}" --kv < "${TEMP_DIR}/setup.toml"
  assert_success
  assert_line 'build	arg_1	APP_FLAGS=--label="hello"'
  assert_line 'lifecycle	watchdog_check	pgrep -f a\bc'
}

# ── Refusal: the source INI outlives a conversion that does not parse ──
#
# Every case above converts an INI file the converter CAN place. The
# migration renames the source out of the way unconditionally, so an input
# it renders as invalid TOML took the operator's only copy with it: the
# repo was left with an unparseable setup.toml, a .setup.conf.bak that is
# in the shipped .gitignore, and an idempotency gate that will never
# convert again because the target now exists.
#
# A key whose NAME carries a space is such an input. An INI parser trims
# around the `=` and nothing else, so `max size = 10m` is a key a working
# config can carry -- unread, because no reader asks for that name, and
# harmless -- while TOML has no bare key with a space in it, so the
# conversion of it does not parse. (A key REPEATED inside one section
# used to be the input here; it is now collapsed to its last occurrence,
# the answer every chain accessor gave, so it converts. See the
# repeated-scalar-key cases above.) These cases assert the containment,
# not that particular input: whatever cannot be converted, the source
# survives it.

# why: an INI key carrying a space in its name is harmless there and
#      unrenderable in TOML, so its conversion is a document the parser
#      refuses. The repo must come out of this with its configuration
#      still on disk and readable, because the refusal is recoverable and
#      the rename is not.
@test "_migrate_ini_to_toml keeps the INI when the conversion does not parse (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[project]
name = my-robot
[logging]
max size = 10m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert_output --partial '.setup.conf'
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
  assert [ ! -f "${TEMP_DIR}/.setup.conf.bak" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  run cat "${TEMP_DIR}/.setup.conf"
  assert_output --partial 'max size = 10m'
}

# why: the refusal has to name the input, or the operator reading a resync
#      log of fifty lines cannot tell which of three files it was about,
#      and the one actionable fact -- that their config is untouched --
#      is the one they need.
@test "_migrate_ini_to_toml names the refused input and what the parser objected to (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[logging]
max size = 10m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial "MIGRATION DECLINED for ${TEMP_DIR}/.setup.conf"
  assert_output --partial 'nothing was written and nothing was renamed'
  assert_output --partial 'Parser said:'
  refute_output --partial 'Your settings were converted'
}

# why: a refusal that leaves the half-written TOML behind is the same trap
#      one name over: the idempotency gate is `! -f target`, so a stray
#      temp promoted by a later hand would be read as the configuration,
#      and `git status` in a consumer repo would show a file no .gitignore
#      covers.
@test "_migrate_ini_to_toml leaves no temp file behind when it refuses (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[logging]
max size = 10m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  run bash -c "ls -A '${TEMP_DIR}'"
  assert_output ".setup.conf"
}

# why: the two halves are independently gated, so a repo whose committed
#      conf converts and whose local override does not must keep the
#      conversion it earned and keep the override it still has. Refusing
#      both would throw away a good migration; retiring both would be the
#      original bug. The answer is still the refusal: the caller has to
#      stop either way, because the half that did not convert is the one
#      setup would otherwise seed over.
@test "_migrate_ini_to_toml refuses one half without discarding the other (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
EOF
  cat > "${TEMP_DIR}/.setup.conf.local" <<'EOF'
[logging]
max size = 10m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
  assert [ -f "${TEMP_DIR}/setup.toml" ]
  assert [ -f "${TEMP_DIR}/.setup.conf.bak" ]
  assert [ -f "${TEMP_DIR}/.setup.conf.local" ]
  assert [ ! -f "${TEMP_DIR}/setup.local.toml" ]
  assert [ ! -f "${TEMP_DIR}/.setup.conf.local.bak" ]
}

# why: the flat-env converter renames its source too, and it renders every
#      value by wrapping it in double quotes with nothing escaped, so an
#      env value that carries a quote -- a JVM flag, a label argument --
#      is already unparseable TOML. Whichever way that rendering is fixed,
#      the operator's .env.local must not be the thing that pays for it.
@test "_migrate_env_local_to_toml keeps .env.local when the conversion does not parse (base#1148)" {
  printf 'JAVA_OPTS=-Dfoo="bar"\n' > "${TEMP_DIR}/.env.local"
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_failure
  assert_output --partial 'MIGRATION DECLINED'
  assert [ ! -f "${TEMP_DIR}/env.local.toml" ]
  assert [ ! -f "${TEMP_DIR}/.env.local.bak" ]
  run cat "${TEMP_DIR}/.env.local"
  assert_output 'JAVA_OPTS=-Dfoo="bar"'
}

# why: a refusal only protects the configuration if the caller hears it.
#      init.sh's resync continues into `_call_setup`, which seeds a
#      setup.toml from the template defaults -- and that seeded file
#      satisfies the `! -f target` gate, so a migration that merely
#      declined quietly would never be attempted again and the surviving
#      INI would stop taking effect. The refusal has to reach the caller
#      as a non-zero answer.
@test "_migrate_ini_to_toml answers non-zero when it refuses (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[logging]
max size = 10m
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_failure
}

# why: the answer has to distinguish a refusal from the two ordinary
#      outcomes, or a caller that stops on non-zero stops on every repo
#      that has nothing to migrate and on every repo that migrated fine.
@test "_migrate_ini_to_toml answers zero when it converts and when it is inert (base#1148)" {
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.toml" ]
}

# why: the flat-env converter has the same caller contract to honour, and
#      base#1163 restores its call site once the env.toml readers land.
@test "_migrate_env_local_to_toml answers non-zero when it refuses (base#1148)" {
  printf 'JAVA_OPTS=-Dfoo="bar"\n' > "${TEMP_DIR}/.env.local"
  run bash -c "$(_src); _migrate_env_local_to_toml '${TEMP_DIR}'"
  assert_failure
  assert [ -f "${TEMP_DIR}/.env.local" ]
}

# why: The two halves the upgrade commit needs, recorded where the write
#      happens. `_stage_resync_output` stages every path `_INIT_WROTE`
#      names since base#1097, and nothing else can name this migration's
#      output -- the published lists are written before the migration
#      exists. Un-recorded, a migrated consumer's fresh clone comes up on
#      the template defaults: `setup.toml` untracked and the tracked
#      `.setup.conf` deleted but not staged. The DELETION is asserted as
#      well as the write, because a commit carrying one and not the other
#      leaves the repo with two configurations.
@test "_migrate_ini_to_toml records both sides of the conversion (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
EOF
  run bash -c "declare -gA _INIT_WROTE=()
_init_record_write() { _INIT_WROTE[\"\$1\"]=1; }
$(_src)
_migrate_ini_to_toml '${TEMP_DIR}'
printf 'RECORDED %s\n' \"\${!_INIT_WROTE[@]}\" | LC_ALL=C sort"
  assert_success
  assert_line "RECORDED .setup.conf"
  assert_line "RECORDED setup.toml"
  # The backup is NOT recorded: it is a canonical gitignore entry, so
  # recording it would only be dropped again at the check-ignore fence.
  refute_line "RECORDED .setup.conf.bak"
}

# why: The record is a hand-off to init.sh and the lib is also sourced on
#      its own -- by this spec, and by anything converting outside a
#      resync. A bare call to a function that is not there would print a
#      "command not found" into the middle of a migration's own output.
@test "_migrate_ini_to_toml converts with no record to write to (base#1148)" {
  cat > "${TEMP_DIR}/.setup.conf" <<'EOF'
[gui]
mode = off
EOF
  run bash -c "$(_src); _migrate_ini_to_toml '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/setup.toml" ]
  refute_output --partial "command not found"
  refute_output --partial "_init_record_write"
}

# ── commit gate agrees with the loader (base#1397) ─────────────────────

# why: The commit gate exists so a conversion the loader cannot read is
#      never committed in place of the INI. It parsed in the bridge's
#      default JSON mode, while the loader reads through `--kv`, which is
#      stricter: `[x] volume = [{a = 1}]` is valid TOML, but `--kv`
#      refuses an array of tables that no numbered family carries
#      (base#1307). The gate committed such a file, and the next load
#      failed on it. Driven at the gate itself, because the converter
#      does not currently emit this shape -- the gate is what must hold
#      whatever the converter emits.
@test "_ini_to_toml_commit declines a candidate the --kv load refuses (base#1397)" {
  printf '[x]\nvolume = [{a = 1}]\n' > "${TEMP_DIR}/setup.toml.tmp"
  : > "${TEMP_DIR}/.setup.conf"
  # JSON, because the text sink renders only the display line and the
  # event name and reason are attributes.
  run bash -c "export LOG_FORMAT=json; $(_src); _ini_to_toml_commit '${TEMP_DIR}/.setup.conf' '${TEMP_DIR}/setup.toml.tmp' '${TEMP_DIR}/setup.toml'"
  assert_failure
  assert_output --partial '"body":"ini_to_toml_migration_declined"'
  assert_output --regexp '"reason":"[^"]*x\.volume'
  assert [ ! -f "${TEMP_DIR}/setup.toml" ]
  assert [ ! -f "${TEMP_DIR}/setup.toml.tmp" ]
  assert [ -f "${TEMP_DIR}/.setup.conf" ]
}

# why: The invariant behind the case above: for any candidate, the gate's
#      verdict is the loader's verdict. A gate that accepts what
#      `toml_bridge_merge --kv` refuses commits an unloadable file; one
#      that refuses what the loader accepts blocks a good migration. One
#      candidate of each kind, each compared verdict for verdict.
@test "_ini_to_toml_commit's verdict is the --kv loader's verdict (base#1397)" {
  local _n=0 _cand
  for _cand in '[x]\nvolume = [{a = 1}]\n' '[gui]\nmode = "off"\n'; do
    _n=$(( _n + 1 ))
    mkdir -p "${TEMP_DIR}/${_n}"
    printf '%b' "${_cand}" > "${TEMP_DIR}/${_n}/load.toml"
    cp -- "${TEMP_DIR}/${_n}/load.toml" "${TEMP_DIR}/${_n}/setup.toml.tmp"
    : > "${TEMP_DIR}/${_n}/.setup.conf"
    run bash -c "$(_src); toml_bridge_merge --kv '${TEMP_DIR}/${_n}/load.toml' >/dev/null 2>&1"
    local _load_rc="${status}"
    run bash -c "$(_src); _ini_to_toml_commit '${TEMP_DIR}/${_n}/.setup.conf' '${TEMP_DIR}/${_n}/setup.toml.tmp' '${TEMP_DIR}/${_n}/setup.toml' >/dev/null 2>&1"
    local _gate_rc="${status}"
    printf 'candidate %d: load rc=%s gate rc=%s\n' "${_n}" "${_load_rc}" "${_gate_rc}" >&3
    assert_equal "$(( _gate_rc == 0 ))" "$(( _load_rc == 0 ))"
  done
}

_i3037_mock_docker() {
  mkdir -p "${TEMP_DIR}/mock"
  printf '#!/bin/bash\ncase "$1" in\n  image) exit 0 ;;\n  run) exec /usr/local/bin/toml-bridge --tables ;;\n  *) exit 1 ;;\nesac\n' > "${TEMP_DIR}/mock/docker"
  chmod +x "${TEMP_DIR}/mock/docker"
}

_i3037_init_repo() {
  local _dir="$1"
  mkdir -p "${_dir}/.base"
  cp -a /source/. "${_dir}/.base/"
  rm -rf "${_dir}/.base/.git"
  cp "${_dir}/.base/dist/dockerfile/Dockerfile" "${_dir}/Dockerfile"
  git -C "${_dir}" init -q -b main
  git -C "${_dir}" config user.email t@t
  git -C "${_dir}" config user.name t
  git -C "${_dir}" add -A
  git -C "${_dir}" commit -q -m "chore: init"
}

_i3037_upgrade_merge() {
  local _dir="$1" _tree _side _merge
  _tree="$(git -C "${_dir}" rev-parse 'HEAD^{tree}')"
  _side="$(git -C "${_dir}" commit-tree "${_tree}" -m $'Squashed .base\n\ngit-subtree-dir: .base')"
  _merge="$(git -C "${_dir}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m 'chore: upgrade .base')"
  git -C "${_dir}" update-ref HEAD "${_merge}"
}

_i3037_seed_untracked_ini() {
  local _dir="$1"
  printf '[network]\nipc = private\n' > "${_dir}/.setup.conf"
  printf '[resources]\nshm_size = 777m\n' > "${_dir}/.setup.conf.local"
  printf '# OLD\n' > "${_dir}/.setup.conf.bak"
  printf '# OLD local\n' > "${_dir}/.setup.conf.local.bak"
  chmod 600 "${_dir}/.setup.conf" "${_dir}/.setup.conf.local" \
    "${_dir}/.setup.conf.bak" "${_dir}/.setup.conf.local.bak"
  cp "${_dir}/.setup.conf" "${TEMP_DIR}/orig.conf"
  cp "${_dir}/.setup.conf.local" "${TEMP_DIR}/orig.local"
}

_i3037_assert_non_defer_retires() {
  local _dir="$1"
  assert_success
  refute [ -e "${_dir}/.setup.conf" ]
  refute [ -e "${_dir}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_dir}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/orig.local" "${_dir}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_dir}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_dir}/.setup.conf.local.bak")" '# OLD local'
}

@test "upgrade init keeps untracked .setup.conf and .setup.conf.local with prior backups and emits upgrade_state (#3037)" {
  local _repo="${TEMP_DIR}/repo" _f
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert_output --partial '"upgrade_state":"upgrade"'
  assert_output --partial 'setup.toml'
  grep -Fq 'ipc = "private"' "${_repo}/setup.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf .setup.conf.local .setup.conf.bak .setup.conf.local.bak; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

@test "upgrade init prints distinct localized deferred-move notices in four locales (#3037)" {
  local _lang _repo _line _norm
  local -A _seen=()
  _i3037_mock_docker
  for _lang in en zh-TW zh-CN ja; do
    _repo="${TEMP_DIR}/lang-${_lang}"
    _i3037_init_repo "${_repo}"
    _i3037_upgrade_merge "${_repo}"
    _i3037_seed_untracked_ini "${_repo}"
    cd "${_repo}"
    run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
      _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh --lang "${_lang}"
    assert_success
    assert [ -f "${_repo}/.setup.conf" ]
    assert [ -f "${_repo}/.setup.conf.local" ]
    _line="$(grep -F '.setup.conf' <<< "${output}" | grep -F 'setup.toml' | grep -F 'setup apply' | head -n 1 || true)"
    [[ -n "${_line}" ]] || fail "${_lang} missing deferred notice for .setup.conf: ${output}"
    _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
    [[ -z "${_seen[conf:${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[conf:${_norm}]}: ${_norm}"
    _seen[conf:${_norm}]="${_lang}"
    _line="$(grep -F '.setup.conf.local' <<< "${output}" | grep -F 'setup.local.toml' | grep -F 'setup apply' | head -n 1 || true)"
    [[ -n "${_line}" ]] || fail "${_lang} missing deferred notice for .setup.conf.local: ${output}"
    _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
    [[ -z "${_seen[local:${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[local:${_norm}]}: ${_norm}"
    _seen[local:${_norm}]="${_lang}"
  done
}

@test "upgrade init also defers when invoked by a legacy upgrade.sh without _WRAPPER_VERB (#3037)" {
  local _repo="${TEMP_DIR}/legacy"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  printf '#!/usr/bin/env bash\nunset _WRAPPER_VERB\nbash .base/dist/script/base/init.sh\n' > "${TEMP_DIR}/upgrade.sh"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test bash "${TEMP_DIR}/upgrade.sh"
  assert_success
  assert [ -f "${_repo}/setup.toml" ]
  assert [ -f "${_repo}/setup.local.toml" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

_i3037_subtree_add_repo() {
  local _dir="$1" _tree _side
  mkdir -p "${_dir}"
  git -C "${_dir}" init -q -b main
  git -C "${_dir}" config user.email t@t
  git -C "${_dir}" config user.name t
  git -C "${_dir}" commit -q --allow-empty -m empty
  mkdir -p "${_dir}/.base"
  cp -a /source/. "${_dir}/.base/"
  rm -rf "${_dir}/.base/.git"
  cp "${_dir}/.base/dist/dockerfile/Dockerfile" "${_dir}/Dockerfile"
  git -C "${_dir}" add -A
  _tree="$(git -C "${_dir}" write-tree)"
  _side="$(git -C "${_dir}" commit-tree "${_tree}" -m $'Squashed .base\n\ngit-subtree-dir: .base')"
  git -C "${_dir}" update-ref HEAD "$(git -C "${_dir}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m add)"
}

@test "init does not defer INI backup unless both upgrade caller and subtree upgrade merge match (#3037)" {
  local _repo _tree _side
  run bash -c 'source /source/dist/script/base/init.sh && declare -F _init_defer_env >/dev/null && declare -F _init_legacy_upgrade_parent >/dev/null'
  assert_success
  _i3037_mock_docker

  _repo="${TEMP_DIR}/direct"
  _i3037_init_repo "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env -u _WRAPPER_VERB PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test bash .base/dist/script/base/init.sh
  _i3037_assert_non_defer_retires "${_repo}"

  _repo="${TEMP_DIR}/merge-only"
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env -u _WRAPPER_VERB PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test bash .base/dist/script/base/init.sh
  _i3037_assert_non_defer_retires "${_repo}"

  _repo="${TEMP_DIR}/verb-only"
  _i3037_init_repo "${_repo}"
  _tree="$(git -C "${_repo}" rev-parse 'HEAD^{tree}')"
  _side="$(git -C "${_repo}" commit-tree "${_tree}" -m 'feature branch')"
  git -C "${_repo}" update-ref HEAD "$(git -C "${_repo}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m merge)"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  _i3037_assert_non_defer_retires "${_repo}"

  _repo="${TEMP_DIR}/subtree-add"
  _i3037_subtree_add_repo "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  _i3037_assert_non_defer_retires "${_repo}"
}

@test "upgrade init still retires a git-tracked .setup.conf while keeping untracked .setup.conf.local (#3037)" {
  local _repo="${TEMP_DIR}/tracked"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  printf '[network]\nipc = private\n' > "${_repo}/.setup.conf"
  git -C "${_repo}" add -f .setup.conf
  git -C "${_repo}" commit -q -m "chore: track conf"
  _i3037_upgrade_merge "${_repo}"
  printf '[resources]\nshm_size = 777m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/orig.local"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  grep -Fq 'ipc = "private"' "${_repo}/setup.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  refute [ -e "${_repo}/.setup.conf" ]
  assert [ -f "${_repo}/.setup.conf.bak" ]
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
  refute [ -e "${_repo}/.setup.conf.local.bak" ]
}

@test "upgrade init does not overwrite edited setup.toml or setup.local.toml and warns naming both INI layers (#3037)" {
  local _lang _repo _line _norm
  local -A _seen=()
  _i3037_mock_docker
  for _lang in en zh-TW zh-CN ja; do
    _repo="${TEMP_DIR}/edited-${_lang}"
    _i3037_init_repo "${_repo}"
    _i3037_upgrade_merge "${_repo}"
    _i3037_seed_untracked_ini "${_repo}"
    printf '[network]\nipc = "shareable"\n' > "${_repo}/setup.toml"
    printf '[resources]\nshm_size = "999m"\n' > "${_repo}/setup.local.toml"
    cd "${_repo}"
    run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
      _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh --lang "${_lang}"
    assert_success
    grep -Fq 'ipc = "shareable"' "${_repo}/setup.toml"
    grep -Fq 'shm_size = "999m"' "${_repo}/setup.local.toml"
    cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
    cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
    assert_equal "$(stat -c %a "${_repo}/.setup.conf")" "600"
    assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
    refute [ -e "${_repo}/.setup.conf.bak.1" ]
    refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
    _line="$(grep -F '.setup.conf' <<< "${output}" | grep -vF '.setup.conf.local' | grep -F 'setup.toml' | head -n 1 || true)"
    [[ -n "${_line}" ]] || fail "${_lang} missing warning naming .setup.conf and setup.toml: ${output}"
    _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
    [[ -z "${_seen[conf:${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[conf:${_norm}]}: ${_norm}"
    _seen[conf:${_norm}]="${_lang}"
    _line="$(grep -F '.setup.conf.local' <<< "${output}" | grep -F 'setup.local.toml' | head -n 1 || true)"
    [[ -n "${_line}" ]] || fail "${_lang} missing warning naming .setup.conf.local and setup.local.toml: ${output}"
    _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
    [[ -z "${_seen[local:${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[local:${_norm}]}: ${_norm}"
    _seen[local:${_norm}]="${_lang}"
  done
}

@test "second upgrade after a user commit without build still retires untouched INI on later apply (#3037)" {
  local _repo="${TEMP_DIR}/repeat-upgrade" _f
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert_output --partial '"upgrade_state":"upgrade"'
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: finish first upgrade"
  printf 'work\n' > "${_repo}/note.txt"
  git -C "${_repo}" add note.txt
  git -C "${_repo}" commit -q -m "chore: user commit before build"
  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert_output --partial '"upgrade_state":"upgrade"'
  refute_output --partial 'upgrade_source_ignored'
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json bash script/setup.sh apply --base-path "${_repo}"
  assert_success
  refute_output --partial 'upgrade_source_ignored'
  refute [ -e "${_repo}/.setup.conf" ]
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf.bak .setup.conf.bak.1 .setup.conf.local.bak .setup.conf.local.bak.1; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json bash script/setup.sh check-drift --base-path "${_repo}"
  assert_success
  refute_output --partial 'upgrade_source_ignored'
}

@test "second upgrade after a committed setup.toml edit keeps that edit and still retires the untouched local INI on build (#3037)" {
  local _repo="${TEMP_DIR}/repeat-edited"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  sed -i 's/ipc = "private"/ipc = "shareable"/' "${_repo}/setup.toml"
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: edit setup.toml before build"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/edited.toml"
  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/edited.toml" "${_repo}/setup.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  grep -F '.setup.conf' <<< "${output}" | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    bash script/build.sh --dry-run
  assert_success
  cmp "${TEMP_DIR}/edited.toml" "${_repo}/setup.toml"
  grep -Fx 'IPC_MODE=shareable' "${_repo}/.env.generated"
  grep -qE 'shm_size:.*777m' "${_repo}/compose.yaml"
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local.bak.1")" "600"
}

@test "upgrade init keeps active TOML and warns when INI is edited after a previous upgrade succeeded (#3037)" {
  local _repo="${TEMP_DIR}/succeeded-reedit"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: finish first upgrade"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/first.toml"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  printf '[network]\nipc = shareable\n' > "${_repo}/.setup.conf"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf" "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf" "${TEMP_DIR}/edited.conf"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/edited.local"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/first.toml" "${_repo}/setup.toml"
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  grep -Fq 'ipc = "private"' "${_repo}/setup.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/edited.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/edited.local" "${_repo}/.setup.conf.local"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf")" "600"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf' | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

@test "upgrade init does not overwrite TOML when reading a legacy conversion record without merge commit (#3037)" {
  local _repo="${TEMP_DIR}/legacy-record" _pre_head _rec _f1 _f2
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _pre_head="$(git -C "${_repo}" rev-parse HEAD)"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"
  _rec="$(git -C "${_repo}" rev-parse --git-path base-converted.setup.conf.local)"
  [[ "${_rec}" == /* ]] || _rec="${_repo}/${_rec}"
  assert [ -f "${_rec}" ]
  read -r _f1 _f2 _ < "${_rec}"
  printf '%s %s\n' "${_f1}" "${_f2}" > "${_rec}"

  git -C "${_repo}" reset -q --hard "${_pre_head}"
  rm -f "${_repo}/setup.toml"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/edited.local"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/edited.local" "${_repo}/.setup.conf.local"
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

@test "upgrade init backs up leftover TOML via shared backup numbering before overwriting on rollback retry (#3037)" {
  local _repo="${TEMP_DIR}/reconvert-bak" _pre_head
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _pre_head="$(git -C "${_repo}" rev-parse HEAD)"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  git -C "${_repo}" reset -q --hard "${_pre_head}"
  rm -f "${_repo}/setup.toml"
  printf '# PRIOR TOML BAK\n' > "${_repo}/setup.local.toml.bak"
  chmod 600 "${_repo}/setup.local.toml.bak"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf.local"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  grep -Fq 'shm_size = "888m"' "${_repo}/setup.local.toml"
  assert_equal "$(cat "${_repo}/setup.local.toml.bak")" '# PRIOR TOML BAK'
  assert [ -f "${_repo}/setup.local.toml.bak.1" ]
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml.bak.1"

  _repo="${TEMP_DIR}/reconvert-dedup"
  _i3037_init_repo "${_repo}"
  _pre_head="$(git -C "${_repo}" rev-parse HEAD)"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/dedup.local.toml"

  git -C "${_repo}" reset -q --hard "${_pre_head}"
  rm -f "${_repo}/setup.toml"
  cp "${TEMP_DIR}/dedup.local.toml" "${_repo}/setup.local.toml.bak"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf.local"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  grep -Fq 'shm_size = "888m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/dedup.local.toml" "${_repo}/setup.local.toml.bak"
  refute [ -e "${_repo}/setup.local.toml.bak.1" ]
}

@test "upgrade init refuses to overwrite leftover TOML and exits non-zero when TOML backup fails (#3037)" {
  local _repo="${TEMP_DIR}/reconvert-bak-fail" _pre_head
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _pre_head="$(git -C "${_repo}" rev-parse HEAD)"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  git -C "${_repo}" reset -q --hard "${_pre_head}"
  rm -f "${_repo}/setup.toml"
  mkdir "${_repo}/setup.local.toml.bak"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  chmod 600 "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/edited.local"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_failure
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/edited.local" "${_repo}/.setup.conf.local"
  assert_equal "$(ls -A "${_repo}/setup.local.toml.bak")" ""
}

@test "upgrade init fails with reason and touches no files when git ls-files exits non-1 (#3037)" {
  local _repo="${TEMP_DIR}/git-ls-fail" _real_git
  _i3037_mock_docker
  _real_git="$(command -v git)"
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  printf '#!/bin/bash\n_has_ls=0\n_has_eu=0\nfor _a in "$@"; do\n  [[ "${_a}" == "ls-files" ]] && _has_ls=1\n  [[ "${_a}" == "--error-unmatch" ]] && _has_eu=1\ndone\nif (( _has_ls && _has_eu )); then\n  echo "fatal: index file corrupt" >&2\n  exit 128\nfi\nexec %q "$@"\n' "${_real_git}" > "${TEMP_DIR}/mock/git"
  chmod +x "${TEMP_DIR}/mock/git"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  rm -f "${TEMP_DIR}/mock/git"
  assert_failure
  assert_output --partial 'fatal: index file corrupt'
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  refute [ -e "${_repo}/setup.toml" ]
  refute [ -e "${_repo}/setup.local.toml" ]
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

@test "upgrade init replaces dangling TOML symlinks with converted files and preserves valid symlinks (#3037)" {
  local _repo="${TEMP_DIR}/dangling-link" _repo2="${TEMP_DIR}/valid-link"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  ln -s missing-target.toml "${_repo}/setup.toml"
  ln -s missing-local.toml "${_repo}/setup.local.toml"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert_output --partial '"upgrade_state":"upgrade"'
  refute_output --partial 'upgrade_source_ignored'
  assert [ -f "${_repo}/setup.toml" ]
  refute [ -L "${_repo}/setup.toml" ]
  assert [ -f "${_repo}/setup.local.toml" ]
  refute [ -L "${_repo}/setup.local.toml" ]
  grep -Fq 'ipc = "private"' "${_repo}/setup.toml"
  grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    bash script/setup.sh apply --base-path "${_repo}"
  assert_success
  refute [ -e "${_repo}/.setup.conf" ]
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"

  _i3037_init_repo "${_repo2}"
  _i3037_upgrade_merge "${_repo2}"
  _i3037_seed_untracked_ini "${_repo2}"
  printf '[network]\nipc = "shareable"\n' > "${_repo2}/custom.toml"
  printf '[resources]\nshm_size = "999m"\n' > "${_repo2}/custom.local.toml"
  ln -s custom.toml "${_repo2}/setup.toml"
  ln -s custom.local.toml "${_repo2}/setup.local.toml"
  cd "${_repo2}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  assert [ -L "${_repo2}/setup.toml" ]
  assert [ -L "${_repo2}/setup.local.toml" ]
  grep -Fq 'ipc = "shareable"' "${_repo2}/custom.toml"
  grep -Fq 'shm_size = "999m"' "${_repo2}/custom.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo2}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo2}/.setup.conf.local"
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf' | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

@test "upgrade init succeeds when existing TOML does not need reading an unreadable INI (#3037)" {
  local _repo="${TEMP_DIR}/unreadable-norec" _repo2="${TEMP_DIR}/unreadable-edited"
  _i3037_mock_docker
  _i3037_mock_unreadable_ini_sha256sum "${TEMP_DIR}/mock"

  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  printf '[network]\nipc = "shareable"\n' > "${_repo}/setup.toml"
  printf '[resources]\nshm_size = "999m"\n' > "${_repo}/setup.local.toml"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  grep -Fq 'ipc = "shareable"' "${_repo}/setup.toml"
  grep -Fq 'shm_size = "999m"' "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf' | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'

  _i3037_init_repo "${_repo2}"
  _i3037_upgrade_merge "${_repo2}"
  _i3037_seed_untracked_ini "${_repo2}"
  cd "${_repo2}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_failure
  rm -f "${TEMP_DIR}/mock/sha256sum"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  printf '[network]\nipc = "shareable"\n' > "${_repo2}/setup.toml"
  printf '[resources]\nshm_size = "999m"\n' > "${_repo2}/setup.local.toml"
  git -C "${_repo2}" add setup.toml
  git -C "${_repo2}" commit -q -m "chore: edit setup.toml"
  _i3037_upgrade_merge "${_repo2}"
  _i3037_mock_unreadable_ini_sha256sum "${TEMP_DIR}/mock"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  rm -f "${TEMP_DIR}/mock/sha256sum"
  assert_success
  grep -Fq 'ipc = "shareable"' "${_repo2}/setup.toml"
  grep -Fq 'shm_size = "999m"' "${_repo2}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo2}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo2}/.setup.conf.local"
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf' | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

@test "upgrade init keeps active local TOML when INI is edited after a rolled-back upgrade was retried successfully (#3037)" {
  local _repo="${TEMP_DIR}/retry-succeeded" _pre_head
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _pre_head="$(git -C "${_repo}" rev-parse HEAD)"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  git -C "${_repo}" reset -q --hard "${_pre_head}"
  rm -f "${_repo}/setup.toml"
  git -C "${_repo}" commit -q --allow-empty -m "chore: commit before retry"
  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: finish retried upgrade"

  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/edited.local"
  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/edited.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

@test "upgrade init succeeds with an unreadable INI when the converted TOML is unchanged since a successful upgrade (#3037)" {
  local _repo="${TEMP_DIR}/unreadable-converted"
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: finish first upgrade"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/first.toml"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  _i3037_upgrade_merge "${_repo}"
  _i3037_mock_unreadable_ini_sha256sum "${TEMP_DIR}/mock"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  rm -f "${TEMP_DIR}/mock/sha256sum"
  assert_success
  cmp "${TEMP_DIR}/first.toml" "${_repo}/setup.toml"
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
}

@test "upgrade init keeps active TOML when only a later upgrade was rolled back and INI is edited before retry (#3037)" {
  local _repo="${TEMP_DIR}/later-rollback" _good_head
  _i3037_mock_docker
  _i3037_init_repo "${_repo}"
  _i3037_upgrade_merge "${_repo}"
  _i3037_seed_untracked_ini "${_repo}"
  cd "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  git -C "${_repo}" add setup.toml
  git -C "${_repo}" commit -q -m "chore: finish first upgrade"
  _good_head="$(git -C "${_repo}" rev-parse HEAD)"
  cp "${_repo}/setup.toml" "${TEMP_DIR}/first.toml"
  cp "${_repo}/setup.local.toml" "${TEMP_DIR}/first.local.toml"

  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  git -C "${_repo}" reset -q --hard "${_good_head}"
  cmp "${TEMP_DIR}/first.toml" "${_repo}/setup.toml"
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  git -C "${_repo}" commit -q --allow-empty -m "chore: commit before retry"

  printf '[network]\nipc = shareable\n' > "${_repo}/.setup.conf"
  printf '[resources]\nshm_size = 888m\n' > "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf" "${TEMP_DIR}/edited.conf"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/edited.local"
  _i3037_upgrade_merge "${_repo}"
  run env PATH="${TEMP_DIR}/mock:${PATH}" CONFIG_GEN_IMAGE=config-gen:test \
    LOG_FORMAT=json _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "${TEMP_DIR}/first.toml" "${_repo}/setup.toml"
  cmp "${TEMP_DIR}/first.local.toml" "${_repo}/setup.local.toml"
  cmp "${TEMP_DIR}/edited.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/edited.local" "${_repo}/.setup.conf.local"
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf' | grep -vF '.setup.conf.local' | grep -Fq 'setup.toml'
  grep -F 'upgrade_source_ignored' <<< "${output}" | grep -F '.setup.conf.local' | grep -Fq 'setup.local.toml'
}

_i3037_run_upgrade_init() {
  _i3037_upgrade_merge "$PWD"
  run env PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
}

_i3037_pruned_upgrade() {
  local _repo="$TEMP_DIR/pruned" _old
  _i3037_mock_docker
  _i3037_init_repo "$_repo"
  _i3037_seed_untracked_ini "$_repo"
  cd "$_repo"
  _i3037_run_upgrade_init
  cp setup.local.toml "$TEMP_DIR/converted"
  _old="$(git rev-parse HEAD)"
  git reset -q --hard HEAD^1
  git reflog expire --expire=now --all
  git prune --expire=now
  run git cat-file -e "$_old"
  assert_failure
  git commit -q --allow-empty -m retry
  rm -f setup.toml
}

@test "upgrade init skips ancestry checks for unchanged INI after a pruned merge (#3037)" {
  _i3037_pruned_upgrade
  export REAL_GIT="$(command -v git)" ANCESTRY="$TEMP_DIR/ancestry"
  cat > "$TEMP_DIR/mock/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" --is-ancestor "* ]]; then touch "$ANCESTRY"; fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$TEMP_DIR/mock/git"
  _i3037_run_upgrade_init
  refute [ -e "$ANCESTRY" ]
  cmp "$TEMP_DIR/converted" setup.local.toml
  cmp "$TEMP_DIR/orig.local" .setup.conf.local
  refute [ -e setup.local.toml.bak ]
}

@test "upgrade init treats a pruned merge as rollback only for unedited TOML (#3037)" {
  _i3037_pruned_upgrade
  printf '[resources]\nshm_size = 888m\n' > .setup.conf.local
  _i3037_run_upgrade_init
  cmp "$TEMP_DIR/converted" setup.local.toml.bak
  grep -Fq 'shm_size = "888m"' setup.local.toml
  grep -Fq 'shm_size = 888m' .setup.conf.local

  cd "$TEMP_DIR"
  mv pruned first
  _i3037_pruned_upgrade
  printf '[resources]\nshm_size = "999m"\n' > setup.local.toml
  printf '[resources]\nshm_size = 888m\n' > .setup.conf.local
  _i3037_run_upgrade_init
  grep -Fq 'shm_size = "999m"' setup.local.toml
  grep -Fq 'shm_size = 888m' .setup.conf.local
  assert_output --partial '.setup.conf.local'
  refute [ -e setup.local.toml.bak ]
}

@test "upgrade retry keeps real local TOML backups private and out of Git and Docker (#3037)" {
  local _repo="$TEMP_DIR/consumer" _value _suffix _pattern _ignore
  _i3037_mock_docker
  _i3037_init_repo "$_repo"
  _i3037_seed_untracked_ini "$_repo"
  cd "$_repo"
  printf 'setup.local.toml\ncustom-entry\n' > .gitignore
  cp .gitignore .dockerignore
  git add .gitignore .dockerignore
  git commit -qm 'existing ignore files'
  _i3037_run_upgrade_init
  _suffix=''
  for _value in 888m 999m; do
    chmod 600 setup.local.toml
    cp setup.local.toml "$TEMP_DIR/prior"
    git reset -q --hard HEAD^1
    rm -f setup.toml
    printf '[resources]\nshm_size = %s\n' "$_value" > .setup.conf.local
    _i3037_run_upgrade_init
    cmp "$TEMP_DIR/prior" "setup.local.toml.bak$_suffix"
    assert_equal "$(stat -c %a "setup.local.toml.bak$_suffix")" 600
    grep -Fq "shm_size = \"$_value\"" setup.local.toml
    _suffix=.1
  done
  git add -A
  assert_equal "$(git ls-files -- setup.local.toml.bak setup.local.toml.bak.1)" ''
  for _suffix in '' .1; do
    git check-ignore -q "setup.local.toml.bak$_suffix"
  done
  for _ignore in .gitignore .dockerignore; do
    for _pattern in custom-entry setup.local.toml.bak 'setup.local.toml.bak.[0-9]*'; do
      grep -Fxq "$_pattern" "$_ignore"
    done
  done
}

@test "upgrade init skips tracking for existing TOML without conversion records (#3037)" {
  local _repo="$TEMP_DIR/unrecorded" _ini _toml _fail
  _i3037_mock_docker
  _i3037_init_repo "$_repo"
  cd "$_repo"
  export REAL_GIT="$(command -v git)" TRACE_FILE="$TEMP_DIR/tracking"
  cat > "$TEMP_DIR/mock/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" --error-unmatch "* && " $* " == *" .setup.conf "* ]]; then
  touch "$TRACE_FILE"
  if [[ $FAIL_TRACKING == yes ]]; then exit 128; fi
fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$TEMP_DIR/mock/git"
  for _fail in yes no; do
    export FAIL_TRACKING="$_fail"
    for _ini in private host; do
      for _toml in private host; do
        printf '[network]\nipc = %s\n' "$_ini" > .setup.conf
        printf '[network]\nipc = "%s"\n' "$_toml" > setup.toml
        cp .setup.conf "$TEMP_DIR/input"
        cp setup.toml "$TEMP_DIR/active"
        _i3037_run_upgrade_init
        refute [ -e "$TRACE_FILE" ]
        assert_output --partial '.setup.conf'
        cmp "$TEMP_DIR/input" .setup.conf
        cmp "$TEMP_DIR/active" setup.toml
        refute [ -e .setup.conf.bak ]
      done
    done
  done
}

@test "upgrade init keeps active TOML when INI is edited after a pruned merge was retried successfully (#3037)" {
  _i3037_pruned_upgrade
  _i3037_run_upgrade_init
  git add setup.toml
  git commit -qm 'finish retried upgrade'
  printf '[resources]\nshm_size = 888m\n' > .setup.conf.local
  cp .setup.conf.local "$TEMP_DIR/edited"
  _i3037_run_upgrade_init
  assert_output --partial '.setup.conf.local'
  cmp "$TEMP_DIR/converted" setup.local.toml
  cmp "$TEMP_DIR/edited" .setup.conf.local
  refute [ -e setup.local.toml.bak ]
  run env PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test \
    bash script/setup.sh apply --base-path "$PWD"
  assert_success
  refute [ -e .setup.conf ]
  cmp "$TEMP_DIR/orig.conf" .setup.conf.bak.1
  cmp "$TEMP_DIR/edited" .setup.conf.local
}

_i3037_fail_git_on() {
  export REAL_GIT="$(command -v git)" FAIL_ON="$1"
  cat > "$TEMP_DIR/mock/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" $FAIL_ON "* ]]; then
  echo "fatal: injected $FAIL_ON failure" >&2
  exit 128
fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$TEMP_DIR/mock/git"
}

_i3037_failing_upgrade_init() {
  _i3037_upgrade_merge "$PWD"
  _i3037_fail_git_on "$1"
  run env PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test \
    _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  rm "$TEMP_DIR/mock/git"
}

@test "upgrade init leaves recorded files alone when Git lookups fail (#3037)" {
  local _repo="$TEMP_DIR/lookup" _fail _local
  _i3037_mock_docker
  _i3037_init_repo "$_repo"
  _i3037_seed_untracked_ini "$_repo"
  cd "$_repo"
  _i3037_failing_upgrade_init --git-path
  assert_failure
  assert_output --partial 'injected --git-path failure'
  cmp "$TEMP_DIR/orig.conf" .setup.conf
  cmp "$TEMP_DIR/orig.local" .setup.conf.local
  refute [ -e setup.toml ]
  refute [ -e setup.local.toml ]
  refute [ -e .setup.conf.bak.1 ]
  _i3037_run_upgrade_init
  git add setup.toml
  git commit -qm 'finish first upgrade'
  cp setup.toml "$TEMP_DIR/active"
  cp setup.local.toml "$TEMP_DIR/active.local"
  for _local in 777m 888m; do
    printf '[resources]\nshm_size = %s\n' "$_local" > .setup.conf.local
    cp .setup.conf.local "$TEMP_DIR/input"
    for _fail in --git-path --error-unmatch --is-ancestor; do
      _i3037_failing_upgrade_init "$_fail"
      if [[ $_fail == --git-path ]]; then
        assert_failure
        assert_output --partial 'injected --git-path failure'
      fi
      cmp "$TEMP_DIR/orig.conf" .setup.conf
      cmp "$TEMP_DIR/input" .setup.conf.local
      cmp "$TEMP_DIR/active" setup.toml
      cmp "$TEMP_DIR/active.local" setup.local.toml
      refute [ -e .setup.conf.bak.1 ]
      refute [ -e .setup.conf.local.bak.1 ]
      refute [ -e setup.local.toml.bak ]
    done
  done
}

_linked_upgrade() {
  _i3037_mock_docker
  _i3037_init_repo "$TEMP_DIR/linked"
  cd "$TEMP_DIR/linked"
  export PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test SETUP_LANG=en
  printf '[network]\nipc = "private"\n\n[resources]\nshm_size = "777m"\n' > "$TEMP_DIR/original"
  cp "$TEMP_DIR/original" "$1"
  _i3037_run_upgrade_init
  ln -sfn "$1" "$2"
}

_assert_linked_apply() {
  run bash script/setup.sh apply --base-path "$PWD"
  assert_success
  assert [ -L "$2" ]
  assert [ -r "$2" ]
  cmp "$TEMP_DIR/original" "$1"
  refute [ -e "$1.bak" ]
  run bash script/setup.sh apply --base-path "$PWD"
  assert_success
  grep -Eq 'shm_size:.*777m' compose.yaml
}

@test "apply preserves team settings through a TOML symlink" {
  _linked_upgrade .setup.conf setup.toml
  _assert_linked_apply .setup.conf setup.toml
}

@test "apply preserves local settings through a TOML symlink" {
  _linked_upgrade .setup.conf.local setup.local.toml
  _assert_linked_apply .setup.conf.local setup.local.toml
}

_linked_pair() {
  _i3037_mock_docker
  _i3037_init_repo "$TEMP_DIR/linked"
  cd "$TEMP_DIR/linked"
  printf '[network]\nipc = "private"\n' > .setup.conf
  printf '[resources]\nshm_size = "777m"\n' > .setup.conf.local
  _i3037_run_upgrade_init
  ln "$1" .setup.conf setup.toml
  ln "$1" .setup.conf.local setup.local.toml
  export PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test SETUP_LANG=en
}

@test "apply preserves hard-linked team and local settings" {
  _linked_pair -f
  run bash script/setup.sh apply --base-path "$PWD"
  assert_success
  assert [ setup.toml -ef .setup.conf ]
  assert [ setup.local.toml -ef .setup.conf.local ]
  refute [ -e .setup.conf.bak ]
  refute [ -e .setup.conf.local.bak ]
}

@test "apply names the active TOML files when keeping linked sources" {
  _linked_pair -sfn
  run bash script/setup.sh apply --base-path "$PWD"
  assert_success
  assert_output --partial 'Kept .setup.conf. Put any settings you need in setup.toml, which is in effect'
  assert_output --partial 'Kept .setup.conf.local. Put any settings you need in setup.local.toml, which is in effect'
}

@test "check-drift keeps linked sources without requesting another apply" {
  _linked_pair -sfn
  _i3037_run_upgrade_init
  run bash script/setup.sh check-drift --base-path "$PWD"
  refute_output --partial 'moves the original to a backup'
  assert_success
  assert_output --partial 'setup.toml, which is in effect'
  assert_output --partial 'setup.local.toml, which is in effect'
}

@test "check-drift keeps hard-linked sources without requesting another apply" {
  _i3037_mock_docker
  _i3037_init_repo "$TEMP_DIR/linked"
  cd "$TEMP_DIR/linked"
  export PATH="$TEMP_DIR/mock:$PATH" CONFIG_GEN_IMAGE=config-gen:test SETUP_LANG=en
  printf '[lifecycle]\ninit = true\n\n' > .setup.conf
  cp .setup.conf .setup.conf.local
  _i3037_run_upgrade_init
  cmp .setup.conf setup.toml
  cmp .setup.conf.local setup.local.toml
  ln -f .setup.conf setup.toml
  ln -f .setup.conf.local setup.local.toml
  run bash script/setup.sh check-drift --base-path "$PWD"
  refute_output --partial 'moves the original to a backup'
  assert_success
  assert_output --partial 'Kept .setup.conf. Put any settings you need in setup.toml, which is in effect'
  assert_output --partial 'Kept .setup.conf.local. Put any settings you need in setup.local.toml, which is in effect'
}
