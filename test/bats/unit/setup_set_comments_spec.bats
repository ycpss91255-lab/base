#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_write() {
  cat > "${TEMP_DIR}/${1:-setup.toml}"
}

_set() {
  run main set "$@" --base-path "${TEMP_DIR}"
  assert_success
}

_assert_file() {
  cat > "${TEMP_DIR}/expected"
  run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/${1:-setup.toml}"
  assert_success
  assert_output ""
}

_assert_unchanged() {
  run diff -u "${TEMP_DIR}/before" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

_spellings() {
  _write "$@" <<'EOF'
[network]
  mode="host"#why host
ipc	=	"host"   # tab and spaces
network_name = 'my_net' # literal

[logging]
max_file = 3 # three
compress = true	# yes

[lifecycle]
watchdog_check = "curl '#1' \"#2\" # not a comment" # real comment
watchdog_notify = 'echo # inside' # outside
EOF
}

@test "set keeps the comment, spacing and indentation around the value (base#2982)" {
  _spellings
  _set network.mode bridge
  _set network.ipc private
  _set network.network_name other
  _set logging.max_file 5
  _set logging.compress false
  _assert_file <<'EOF'
[network]
  mode="bridge"#why host
ipc	=	"private"   # tab and spaces
network_name = "other" # literal

[logging]
max_file = 5 # three
compress = false	# yes

[lifecycle]
watchdog_check = "curl '#1' \"#2\" # not a comment" # real comment
watchdog_notify = 'echo # inside' # outside
EOF
}

@test "set does not read a hash inside a quoted value as a comment (base#2982)" {
  _spellings
  _set lifecycle.watchdog_check 'true'
  _set lifecycle.watchdog_notify 'say "x" # y'
  run grep -E '^watchdog' "${TEMP_DIR}/setup.toml"
  assert_line --index 0 'watchdog_check = true # real comment'
  assert_line --index 1 'watchdog_notify = "say \"x\" # y" # outside'
}

@test "set to the value already there leaves setup.toml byte-identical (base#2982)" {
  _spellings
  cat >> "${TEMP_DIR}/setup.toml" <<'EOF'

[[build.args]] # head
# why
value = '1' # v
key = "A" # k
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before"
  _set network.mode host
  _set network.ipc host
  _set network.network_name my_net
  _set logging.max_file 3
  _set logging.compress true
  _set lifecycle.watchdog_check "curl '#1' \"#2\" # not a comment"
  _set lifecycle.watchdog_notify 'echo # inside'
  _set build.arg_1 A=1
  _assert_unchanged
}

@test "set of a list entry keeps each key's comment and the order of the keys (base#2982)" {
  _write <<'EOF'
[[build.args]]
# in A
key = "A" # ka
value = "1#2" # va
# after

[[volumes]]
target = "/b" # tail t

source = "/a" # tail s
EOF
  _set build.arg_1 A=2
  _set volumes.mount_1 /c:/d:ro
  _assert_file <<'EOF'
[[build.args]]
# in A
key = "A" # ka
value = "2" # va
# after

[[volumes]]
target = "/d" # tail t

source = "/c" # tail s
mode = "ro"
EOF
}

@test "set of a list entry drops only the fields the new value does not have (base#2982)" {
  _write <<'EOF'
[[volumes]]
source = "/a" # s
target = "/b" # t
mode = "ro"

# about the network
[network]
mode = "host"
EOF
  _set volumes.mount_1 /c:/d
  _assert_file <<'EOF'
[[volumes]]
source = "/c" # s
target = "/d" # t

# about the network
[network]
mode = "host"
EOF
}

@test "set fills an empty list entry right after its header (base#2982)" {
  _write <<'EOF'
[[build.args]] # head
# note

[[build.args]]
key = "B"
value = "2"
EOF
  _set build.arg_1 A=1
  _assert_file <<'EOF'
[[build.args]] # head
key = "A"
value = "1"
# note

[[build.args]]
key = "B"
value = "2"
EOF
}

@test "set keeps the comments of every list (base#2982)" {
  local _path _key _value _fields _want
  while read -r _path _key _value _fields _want; do
    printf '[[%s]]\n%b\n' "${_path}" "${_fields}" > "${TEMP_DIR}/start"
    cp "${TEMP_DIR}/start" "${TEMP_DIR}/setup.toml"
    _set "${_key}" "${_value}"
    printf '[[%s]]\n%b\n' "${_path}" "${_want}" > "${TEMP_DIR}/expected"
    run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/setup.toml"
    assert_output ""
  done <<'EOF'
volumes volumes.mount_1 /c:/d source="/a"#s\ntarget="/b"#t source="/c"#s\ntarget="/d"#t
tmpfs tmpfs.tmpfs_1 /u path="/t"#p path="/u"#p
network.ports network.port_1 81:82 host="80"#h\ncontainer="80"#c host="81"#h\ncontainer="82"#c
image.rules image.rule_1 prefix:x rule="@basename"#r rule="prefix:x"#r
devices.bindings devices.device_1 /dev/b:/dev/b path="/dev/a:/dev/a"#p path="/dev/b:/dev/b"#p
security.cap_add security.cap_add_1 SYS_ADMIN cap="SYS_PTRACE"#c cap="SYS_ADMIN"#c
security.cap_drop security.cap_drop_1 SYS_ADMIN cap="SYS_PTRACE"#c cap="SYS_ADMIN"#c
security.security_opt security.security_opt_1 a:b opt="c:d"#o opt="a:b"#o
additional_contexts additional_contexts.context_1 m=./t name="n"#n\nsource="./s"#s name="m"#n\nsource="./t"#s
EOF
}

@test "set next to an array keeps the array and its comments (base#2982)" {
  _write <<'EOF'
[network]
ports = [] # no ports, "quoted" # twice
mode = "host" # why host
EOF
  _set network.mode bridge
  _assert_file <<'EOF'
[network]
ports = [] # no ports, "quoted" # twice
mode = "bridge" # why host
EOF
}

@test "set --local keeps the comments of setup.local.toml and leaves setup.toml alone (base#2982)" {
  _spellings
  _spellings setup.local.toml
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before"
  _set network.mode bridge --local
  _assert_unchanged
  run grep -F 'mode=' "${TEMP_DIR}/setup.local.toml"
  assert_output '  mode="bridge"#why host'
}

@test "set environment.env keeps its comment when the value has a hash (base#2982)" {
  _write <<'EOF'
[environment]
env_1 = "COLOR=#fff" # white
EOF
  _set environment.env_1 'COLOR=#000'
  _assert_file <<'EOF'
[environment]
env_1 = "COLOR=#000" # white
EOF
}

@test "set of a tmpfs entry keeps its separate size key and its comment (base#2982)" {
  _write <<'EOF'
[[tmpfs]]
path = "/tmp" # p
size = "64m" # s
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before"
  _set tmpfs.tmpfs_1 /tmp:size=64m
  _assert_unchanged
  _set tmpfs.tmpfs_1 /tmp:size=128m
  _assert_file <<'EOF'
[[tmpfs]]
path = "/tmp" # p
size = "128m" # s
EOF
  _set tmpfs.tmpfs_1 /tmp
  _assert_file <<'EOF'
[[tmpfs]]
path = "/tmp" # p
EOF
}

@test "set that clears a list entry keeps the comment of the key that stays (base#2982)" {
  _write <<'EOF'
[[volumes]]
source = "/a" # s
target = "/b"
EOF
  _set volumes.mount_1 ''
  _assert_file <<'EOF'
[[volumes]]
source = "" # s
EOF
}

@test "set tells a value with two backslashes from one with a single backslash (base#2982)" {
  _write <<'EOF'
[lifecycle]
watchdog_check = "a\\b" # escaped
EOF
  _set lifecycle.watchdog_check 'a\\b'
  _assert_file <<'EOF'
[lifecycle]
watchdog_check = "a\\\\b" # escaped
EOF
}
