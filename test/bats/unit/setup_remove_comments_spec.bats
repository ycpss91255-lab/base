#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_write_issue_fixture() {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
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

@test "remove build.arg A keeps notes before B (#2968)" {
  _write_issue_fixture
  run main remove build.arg A=1 --base-path "${TEMP_DIR}"
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tB=2'
  assert_line $'network\tmode\thost'
  refute_output --partial 'A=1'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'# note right after A\n# my notes about B, do not delete\n[[build.args]]\nkey = "B"\nvalue = "2"\n# my notes about the network\n[network]\nmode = "host"'
}

@test "remove build.arg B keeps notes before network (#2968)" {
  _write_issue_fixture
  run main remove build.arg B=2 --base-path "${TEMP_DIR}"
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=1'
  assert_line $'network\tmode\thost'
  refute_output --partial 'B=2'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'[[build.args]]\nkey = "A"\nvalue = "1"\n# note right after A\n# my notes about B, do not delete\n# my notes about the network\n[network]\nmode = "host"'
}

@test "remove volumes.mount and environment.env both keep following table notes (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[volumes]]
source = "/a"
target = "/a"

[[volumes]]
source = "/b"
target = "/b"

# environment settings
[environment]
env_1 = "A=1"
# note after env_1
env_2 = "B=2"

# network settings
[network]
mode = "host"
EOF
  run main remove volumes.mount /b:/b --base-path "${TEMP_DIR}"
  assert_success
  run main remove environment.env B=2 --base-path "${TEMP_DIR}"
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'volumes\tmount_1\t/a:/a'
  assert_line $'environment\tenv_1\tA=1'
  assert_line $'network\tmode\thost'
  refute_output --partial '/b:/b'
  refute_output --partial 'B=2'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'[[volumes]]\nsource = "/a"\ntarget = "/a"\n# environment settings\n[environment]\nenv_1 = "A=1"\n# note after env_1\n# network settings\n[network]\nmode = "host"'
}

@test "remove network.port keeps trailing comments and add-then-remove stays byte-identical (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[network]
mode = "host"

[[network.ports]]
host = "80"
container = "80"

[[network.ports]]
host = "443"
container = "443"
# note after 443

# logging settings
[logging]
driver = "json-file"
EOF
  run main remove network.port 443:443 --base-path "${TEMP_DIR}"
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'network\tport_1\t80:80'
  assert_line $'logging\tdriver\tjson-file'
  refute_output --partial '443:443'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'[network]\nmode = "host"\n[[network.ports]]\nhost = "80"\ncontainer = "80"\n# note after 443\n# logging settings\n[logging]\ndriver = "json-file"'

  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/after_remove.toml"
  run main add network.port 8080:8080 --base-path "${TEMP_DIR}"
  assert_success
  run main remove network.port 8080:8080 --base-path "${TEMP_DIR}"
  assert_success
  run diff -u "${TEMP_DIR}/after_remove.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "remove middle build.arg leaves a single blank line before following banner comment (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

# my notes about the network
[network]
mode = "host"
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A"
value = "1"

# my notes about the network
[network]
mode = "host"
EOF
  run main remove build.arg B=2 --base-path "${TEMP_DIR}"
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "_write_setup_conf keeps trailing notes at EOF after removing the last entry (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"
# end of arguments
EOF
  local -a _keys=() _vals=()
  run _write_setup_conf "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/setup.toml" _keys _vals 'build.arg_2'
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=1'
  refute_output --partial 'B=2'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'[[build.args]]\nkey = "A"\nvalue = "1"\n# end of arguments'
}

@test "_write_setup_conf keeps comments when removing the only array entry leaves an empty array (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[build]
network = "auto"

[[build.args]]
key = "A"
value = "1"
# note after last arg

# network notes
[network]
mode = "host"
EOF
  local -a _keys=() _vals=()
  run _write_setup_conf "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/setup.toml" _keys _vals 'build.arg_1'
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\tnetwork\tauto'
  assert_line $'network\tmode\thost'
  refute_output --partial 'A=1'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'[build]\nnetwork = "auto"\nargs = []\n# note after last arg\n# network notes\n[network]\nmode = "host"'
}

@test "_write_setup_conf drops hash lines inside a removed multiline string and keeps following comment (#2968)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A"
value = """\
1 \
# inside value\
"""
# note after A

[[build.args]]
key = "B"
value = "2"
EOF
  local -a _keys=() _vals=()
  run _write_setup_conf "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/setup.toml" _keys _vals 'build.arg_1'
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tB=2'
  refute_output --partial 'inside value'

  run grep -v '^$' "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output $'# note after A\n[[build.args]]\nkey = "B"\nvalue = "2"'
}
