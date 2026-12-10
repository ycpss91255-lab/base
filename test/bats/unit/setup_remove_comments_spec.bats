#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_write() {
  cat > "${TEMP_DIR}/${1:-setup.toml}"
}

_remove() {
  run main remove "$@" --base-path "${TEMP_DIR}"
  assert_success
}

_assert_file() {
  cat > "${TEMP_DIR}/expected"
  run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/${1:-setup.toml}"
  assert_success
  assert_output ""
}

_issue_fixture() {
  _write "${1:-setup.toml}" <<'EOF'
[[build.args]]
key = "A"
value = "1"
# note right after A

# my notes about B, do not delete
[[build.args]]
key = "B"
value = "2"

# my notes about the network
[network]
mode = "host"
EOF
}

@test "remove of the first block of a file keeps the comments before the next block (base#2968)" {
  _issue_fixture
  _remove build.arg A=1
  _assert_file <<'EOF'
# note right after A

# my notes about B, do not delete
[[build.args]]
key = "B"
value = "2"

# my notes about the network
[network]
mode = "host"
EOF
}

@test "remove of a middle block keeps the comment of the next table (base#2968)" {
  _issue_fixture
  _remove build.arg B=2
  _assert_file <<'EOF'
[[build.args]]
key = "A"
value = "1"
# note right after A

# my notes about B, do not delete

# my notes about the network
[network]
mode = "host"
EOF
}

@test "remove of the last block of a file keeps the comments after it (base#2968)" {
  _write <<'EOF'
[network]
mode = "host"

[[network.ports]]
host = "80"
container = "80"

[[network.ports]]
host = "81"
container = "81"

# closing notes

# last line
EOF
  _remove network.port_2
  _assert_file <<'EOF'
[network]
mode = "host"

[[network.ports]]
host = "80"
container = "80"

# closing notes

# last line
EOF
}

@test "remove keeps a comment with blank lines on both sides and its spacing (base#2968)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

# a note that stands alone


[[build.args]]
key = "C"
value = "3"
EOF
  _remove build.arg B=2
  _assert_file <<'EOF'
[[build.args]]
key = "A"
value = "1"

# a note that stands alone


[[build.args]]
key = "C"
value = "3"
EOF
}

@test "remove does not join the comment above the block to the next block's comment (base#2968)" {
  _write <<'EOF'
[network]
mode = "host"

# about A
[[build.args]]
key = "A"
value = "1"

# about B
[[build.args]]
key = "B"
value = "2"
EOF
  _remove build.arg A=1
  _assert_file <<'EOF'
[network]
mode = "host"

# about A

# about B
[[build.args]]
key = "B"
value = "2"
EOF
}

@test "remove keeps a comment between the keys of the removed block (base#2968)" {
  _write <<'EOF'
[[build.args]]
# why A is set
key = "A"

  # indented note
value = "1"

# about B
[[build.args]]
key = "B"
value = "2"
EOF
  _remove build.arg A=1
  _assert_file <<'EOF'
# why A is set

  # indented note

# about B
[[build.args]]
key = "B"
value = "2"
EOF
}

@test "removing two blocks in a row keeps every comment (base#2968)" {
  _issue_fixture
  _remove build.arg A=1
  _remove build.arg B=2
  _assert_file <<'EOF'
# note right after A

# my notes about B, do not delete

# my notes about the network
[network]
mode = "host"

[build]
args = []
EOF
}

@test "one save that removes two blocks keeps every comment (base#2968)" {
  _issue_fixture
  local -a _k=() _v=()
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/src.toml"
  _write_setup_conf "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/src.toml" _k _v \
    "build.arg_1 build.arg_2"
  _assert_file <<'EOF'
# note right after A

# my notes about B, do not delete

# my notes about the network
[network]
mode = "host"

[build]
args = []
EOF
}

@test "remove --local keeps the comments of setup.local.toml and leaves setup.toml alone (base#2968)" {
  _issue_fixture
  _issue_fixture setup.local.toml
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before.toml"
  _remove build.arg B=2 --local
  _assert_file setup.local.toml <<'EOF'
[[build.args]]
key = "A"
value = "1"
# note right after A

# my notes about B, do not delete

# my notes about the network
[network]
mode = "host"
EOF
  cmp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/before.toml"
}

@test "remove keeps the next block's comment for every list (base#2968)" {
  local _path _key
  while read -r _path _key _fields; do
    printf '[[%s]]\n%b\n\n[[%s]]\n%b\n\n# about the next table\n[gui]\nmode = "auto"\n' \
      "${_path}" "${_fields}" "${_path}" "${_fields}" > "${TEMP_DIR}/start"
    cp "${TEMP_DIR}/start" "${TEMP_DIR}/setup.toml"
    _remove "${_key}"
    printf '[[%s]]\n%b\n\n# about the next table\n[gui]\nmode = "auto"\n' \
      "${_path}" "${_fields}" > "${TEMP_DIR}/expected"
    run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/setup.toml"
    assert_output ""
  done <<'EOF'
volumes volumes.mount_2 source="/a"\ntarget="/b"
tmpfs tmpfs.tmpfs_2 path="/t"
network.ports network.port_2 host="80"\ncontainer="80"
build.args build.arg_2 key="K"\nvalue="V"
image.rules image.rule_2 rule="@basename"
devices.bindings devices.device_2 path="/dev/a:/dev/a"
devices.cgroup_rules devices.cgroup_rule_2 rule="a"
security.cap_add security.cap_add_2 cap="SYS_PTRACE"
security.cap_drop security.cap_drop_2 cap="SYS_PTRACE"
security.security_opt security.security_opt_2 opt="seccomp:unconfined"
additional_contexts additional_contexts.context_2 name="n"\nsource="./s"
EOF
}

@test "remove of each entry of the shipped setup.toml keeps all of its comments (base#2968)" {
  local _spec _comments
  _comments="$(grep -c '^[[:space:]]*#' /source/dist/setup.toml)"
  local -a _sects=() _keys=() _vals=()
  _load_setup_conf_full /source/dist/setup.toml _sects _keys _vals
  local _n=0
  for _spec in "${_keys[@]}"; do
    [[ "${_spec}" =~ _[0-9]+$ ]] || continue
    cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
    _remove "${_spec}"
    assert_equal "$(grep -c '^[[:space:]]*#' "${TEMP_DIR}/setup.toml")" "${_comments}"
    _n=$(( _n + 1 ))
  done
  (( _n > 3 ))
}

@test "setup.toml still parses to the remaining entries after a remove that keeps comments (base#2968)" {
  _issue_fixture
  _remove build.arg A=1
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line "build	arg_1	B=2"
  assert_line "network	mode	host"
  refute_output --partial "A=1"
}

@test "add then remove gives back the same file when the next table has a comment (base#2968)" {
  _issue_fixture
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/expected"
  run main add build.arg C=3 --base-path "${TEMP_DIR}"
  assert_success
  _remove build.arg C=3
  run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/setup.toml"
  assert_output ""
}

@test "remove of the first block does not leave a blank line at the top of the file (base#2968)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"

# about B
[[build.args]]
key = "B"
value = "2"
EOF
  _remove build.arg A=1
  _assert_file <<'EOF'
# about B
[[build.args]]
key = "B"
value = "2"
EOF
}

@test "remove leaves one blank line where a key stood between two of them (base#2968)" {
  _write <<'EOF'
[[build.args]]
# why A is set

key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"
EOF
  _remove build.arg A=1
  _assert_file <<'EOF'
# why A is set

[[build.args]]
key = "B"
value = "2"
EOF
}

@test "remove keeps every blank line that stood before the block (base#2968)" {
  _write <<'EOF'
[network]
mode = "host"


[[build.args]]
key = "A"
value = "1"

# about B
[[build.args]]
key = "B"
value = "2"
EOF
  _remove build.arg A=1
  _assert_file <<'EOF'
[network]
mode = "host"


# about B
[[build.args]]
key = "B"
value = "2"
EOF
}
