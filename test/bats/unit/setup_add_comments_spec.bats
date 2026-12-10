#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_write() {
  cat > "${TEMP_DIR}/${1:-setup.toml}"
  cp "${TEMP_DIR}/${1:-setup.toml}" "${TEMP_DIR}/before"
}

_run() {
  run main "$@" --base-path "${TEMP_DIR}"
  assert_success
}

_assert_file() {
  cat > "${TEMP_DIR}/expected"
  run diff -u "${TEMP_DIR}/expected" "${TEMP_DIR}/${1:-setup.toml}"
  assert_success
  assert_output ""
}

_assert_back_to_start() {
  run diff -u "${TEMP_DIR}/before" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

_noted_headers() {
  awk '/^\[/ && prev ~ /^#/ { print prev " -> " $0 } { prev = $0 }' "$1"
}

@test "add puts a new list entry before the comment of the next table (base#2983)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"

# about net
# second line
[network]
mode = "host"
EOF
  _run add build.arg B=2
  _assert_file <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

# about net
# second line
[network]
mode = "host"
EOF
  _run remove build.arg B=2
  _assert_back_to_start
}

@test "add puts a new key before the comment of the next table (base#2983)" {
  _write <<'EOF'
[environment]
env_1 = "X=1"

# about net
[network]
mode = "host"
EOF
  _run add environment.env Y=2
  _assert_file <<'EOF'
[environment]
env_1 = "X=1"
env_2 = "Y=2"

# about net
[network]
mode = "host"
EOF
  _run remove environment.env Y=2
  _assert_back_to_start
}

@test "add leaves a comment that a blank line separates from the next table in place (base#2983)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"

# a note that stands alone

[network]
mode = "host"
EOF
  _run add build.arg B=2
  _assert_file <<'EOF'
[[build.args]]
key = "A"
value = "1"

# a note that stands alone

[[build.args]]
key = "B"
value = "2"

[network]
mode = "host"
EOF
  _run remove build.arg B=2
  _assert_back_to_start
}

@test "add then remove gives back the file when the comment has no blank line before it (base#2983)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"
# about net
[network]
mode = "host"
EOF
  _run add build.arg B=2
  run _noted_headers "${TEMP_DIR}/setup.toml"
  assert_output "# about net -> [network]"
  _run remove build.arg B=2
  _assert_back_to_start
}

@test "set past the end of a list puts the padding before the comment too (base#2983)" {
  _write <<'EOF'
[[build.args]]
key = "A"
value = "1"

# about net
[network]
mode = "host"
EOF
  _run set build.arg_3 C=3
  _assert_file <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]

[[build.args]]
key = "C"
value = "3"

# about net
[network]
mode = "host"
EOF
}

@test "add to every list of the shipped setup.toml keeps each comment above its header (base#2983)" {
  local _spec _value
  _noted_headers /source/dist/setup.toml > "${TEMP_DIR}/want"
  [[ -s "${TEMP_DIR}/want" ]]
  while read -r _spec _value; do
    cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
    _run add "${_spec}" "${_value}"
    _noted_headers "${TEMP_DIR}/setup.toml" > "${TEMP_DIR}/got"
    run diff -u "${TEMP_DIR}/want" "${TEMP_DIR}/got"
    assert_output ""
  done <<'EOF'
image.rule suffix:_x
build.arg DSIM=1
volumes.mount /a:/b
tmpfs.tmpfs /t
network.port 80:80
devices.device /dev/null:/dev/null
devices.cgroup_rule c 1:3 r
security.cap_add SYS_PTRACE
security.cap_drop SYS_PTRACE
security.security_opt a:b
additional_contexts.context n=./s
environment.env X=1
EOF
}

@test "add --local keeps the comment of setup.local.toml above its header (base#2983)" {
  _write setup.local.toml <<'EOF'
[[build.args]]
key = "A"
value = "1"

# about net
[network]
mode = "host"
EOF
  _run add build.arg B=2 --local
  run _noted_headers "${TEMP_DIR}/setup.local.toml"
  assert_output "# about net -> [network]"
}
