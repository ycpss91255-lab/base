#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

@test "setup set keeps trailing comment on scalar key and environment entry (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[network]
# keep network note
mode = "host" # why host
ipc = "host" # keep ipc

[logging]
max_file = 3 # keep int
compress = true # keep bool

[environment]
env_1 = "FOO=1" # keep env
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[network]
# keep network note
mode = "bridge" # why host
ipc = "host" # keep ipc

[logging]
max_file = 7 # keep int
compress = false # keep bool

[environment]
env_1 = "FOO=2" # keep env
EOF

  run main set network.mode bridge --base-path "${TEMP_DIR}" -q
  assert_success
  run main set logging.max_file 7 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set logging.compress false --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_1 FOO=2 --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\thost'
  assert_line $'logging\tmax_file\t7'
  assert_line $'logging\tcompress\tfalse'
  assert_line $'environment\tenv_1\tFOO=2'
}

@test "setup set keeps trailing comments on single-line triple-quoted strings (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[lifecycle]
watchdog_check = """a "b" # in""" # out

[environment]
env_1 = '''x # y''' # lit
env_2 = """B="q"""" # four
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[lifecycle]
watchdog_check = "echo ready" # out

[environment]
env_1 = "A=1" # lit
env_2 = "B=2" # four
EOF

  run main set lifecycle.watchdog_check 'echo ready' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_1 A=1 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_2 B=2 --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set tells hashes after unpaired quotes in single-line triple-quoted strings from comments (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[lifecycle]
watchdog_check = """a " # in""" # out

[environment]
env_1 = '''A=it's # y''' # lit
env_2 = """B=\""" # in""" # esc
env_3 = '''C=\''' # bs

[[build.args]]
key = "K" # ka
value = """v " #1""" # va
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[lifecycle]
watchdog_check = "echo ready" # out

[environment]
env_1 = "A=1" # lit
env_2 = "B=2" # esc
env_3 = "C=3" # bs

[[build.args]]
key = "K" # ka
value = "w#2" # va
EOF

  run main set lifecycle.watchdog_check 'echo ready' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_1 A=1 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_2 B=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_3 C=3 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_1 'K=w#2' --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'lifecycle\twatchdog_check\techo ready'
  assert_line $'environment\tenv_1\tA=1'
  assert_line $'environment\tenv_2\tB=2'
  assert_line $'environment\tenv_3\tC=3'
  assert_line $'build\targ_1\tK=w#2'
}

@test "setup set preserves hash inside double-quoted, single-quoted, escaped and tight-comment values (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = "COLOR=#fff" # white
env_2 = 'TAG=#raw' # single
env_3 = "SAY=\"#hi\"" # escaped
env_4 = 'RAW=end\' # after-bs

[lifecycle]
watchdog_check = "echo # inside" # outside

[network]
mode = "host"#tight
ipc = 'host'#tight-single

[logging]
max_file = 3#tight-int
EOF

  run main set environment.env_1 'COLOR=#000' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_2 'TAG=#new' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_3 'SAY="#bye"' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_4 'RAW=ok#2' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set lifecycle.watchdog_check 'say # x' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set network.mode bridge --base-path "${TEMP_DIR}" -q
  assert_success
  run main set network.ipc private --base-path "${TEMP_DIR}" -q
  assert_success
  run main set logging.max_file 9 --base-path "${TEMP_DIR}" -q
  assert_success

  run grep -Fx 'env_1 = "COLOR=#000" # white' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Fx 'env_2 = "TAG=#new" # single' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Fx 'env_3 = "SAY=\"#bye\"" # escaped' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Fx 'env_4 = "RAW=ok#2" # after-bs' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Fx 'watchdog_check = "say # x" # outside' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Ex 'mode = "bridge"[[:space:]]*#tight' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Ex 'ipc = "private"[[:space:]]*#tight-single' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Ex 'max_file = 9[[:space:]]*#tight-int' "${TEMP_DIR}/setup.toml"
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'environment\tenv_1\tCOLOR=#000'
  assert_line $'environment\tenv_2\tTAG=#new'
  assert_line $'environment\tenv_3\tSAY="#bye"'
  assert_line $'environment\tenv_4\tRAW=ok#2'
  assert_line $'lifecycle\twatchdog_check\tsay # x'
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\tprivate'
  assert_line $'logging\tmax_file\t9'
}

@test "setup set keeps per-key comments, key order and standalone comments in array entries (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
# in A
key = "A" # ka
value = "1" # va

[[build.args]]
value = "old" # vb
# between B
key = "B" # kb
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
# in A
key = "A" # ka
value = "2" # va

[[build.args]]
value = "new" # vb
# between B
key = "B" # kb
EOF

  run main set build.arg_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_2 B=new --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'
  assert_line $'build\targ_2\tB=new'
}

@test "setup set preserves inline comments across all array-of-tables families (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[image.rules]]
rule = "prefix:docker_" # r1

[[build.args]]
key = "K" # bk
value = "a#1" # bv

[[network.ports]]
host = "8080" # ph
container = "80" # pc

[[volumes]]
source = "/a" # vs
target = "/b" # vt
mode = "rw" # vm

[[tmpfs]]
path = "/tmp" # tp

[[devices.bindings]]
path = "/dev/a:/dev/a" # db

[[devices.cgroup_rules]]
rule = "c 189:* rwm" # dc

[[additional_contexts]]
name = "ctx1" # an
source = "./a#1" # as

[[security.cap_add]]
cap = "SYS_ADMIN" # ca

[[security.cap_drop]]
cap = "NET_RAW" # cd

[[security.security_opt]]
opt = "no-new-privileges:true" # so
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[image.rules]]
rule = "suffix:_dev" # r1

[[build.args]]
key = "K" # bk
value = "b#2" # bv

[[network.ports]]
host = "9090" # ph
container = "8080" # pc

[[volumes]]
source = "/x" # vs
target = "/y" # vt
mode = "ro" # vm

[[tmpfs]]
path = "/run:size=64m" # tp

[[devices.bindings]]
path = "/dev/b:/dev/b:ro" # db

[[devices.cgroup_rules]]
rule = "c 226:* rw" # dc

[[additional_contexts]]
name = "ctx2" # an
source = "./b#2" # as

[[security.cap_add]]
cap = "NET_ADMIN" # ca

[[security.cap_drop]]
cap = "MKNOD" # cd

[[security.security_opt]]
opt = "seccomp:unconfined" # so
EOF

  run main set image.rule_1 suffix:_dev --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_1 'K=b#2' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set network.port_1 9090:8080 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set volumes.mount_1 /x:/y:ro --base-path "${TEMP_DIR}" -q
  assert_success
  run main set tmpfs.tmpfs_1 /run:size=64m --base-path "${TEMP_DIR}" -q
  assert_success
  run main set devices.device_1 /dev/b:/dev/b:ro --base-path "${TEMP_DIR}" -q
  assert_success
  run main set devices.cgroup_rule_1 'c 226:* rw' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set additional_contexts.context_1 'ctx2=./b#2' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set security.cap_add_1 NET_ADMIN --base-path "${TEMP_DIR}" -q
  assert_success
  run main set security.cap_drop_1 MKNOD --base-path "${TEMP_DIR}" -q
  assert_success
  run main set security.security_opt_1 seccomp:unconfined --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'image\trule_1\tsuffix:_dev'
  assert_line $'build\targ_1\tK=b#2'
  assert_line $'network\tport_1\t9090:8080'
  assert_line $'volumes\tmount_1\t/x:/y:ro'
  assert_line $'tmpfs\ttmpfs_1\t/run:size=64m'
  assert_line $'devices\tdevice_1\t/dev/b:/dev/b:ro'
  assert_line $'devices\tcgroup_rule_1\tc 226:* rw'
  assert_line $'additional_contexts\tcontext_1\tctx2=./b#2'
  assert_line $'security\tcap_add_1\tNET_ADMIN'
  assert_line $'security\tcap_drop_1\tMKNOD'
  assert_line $'security\tsecurity_opt_1\tseccomp:unconfined'
}

@test "setup set adds new array fields after last key or under header when block has no keys (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[volumes]]
# top note
source = "/a" # sa
target = "/b" # ta
# tail note

[[volumes]]
# empty slot note
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[volumes]]
# top note
source = "/x" # sa
target = "/y" # ta
mode = "ro"
# tail note

[[volumes]]
source = "/p"
target = "/q"
# empty slot note
EOF

  run main set volumes.mount_1 /x:/y:ro --base-path "${TEMP_DIR}" -q
  assert_success
  run main set volumes.mount_2 /p:/q --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'volumes\tmount_1\t/x:/y:ro'
  assert_line $'volumes\tmount_2\t/p:/q'
}

@test "setup set turns removed array field comment into standalone line in place (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[volumes]]
source = "/a" # sa
mode = "rw" # ma
target = "/b" # ta

[[volumes]]
source = "/c" # sc
target = "/d" # td
mode = "ro"

[[build.args]]
key = "A" # ka
value = "1" # va
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[volumes]]
source = "/x" # sa
# ma
target = "/y" # ta

[[volumes]]
source = "/u" # sc
target = "/v" # td

[[build.args]]
key = "" # ka
# va
EOF

  run main set volumes.mount_1 /x:/y --base-path "${TEMP_DIR}" -q
  assert_success
  run main set volumes.mount_2 /u:/v --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_1 "" --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'volumes\tmount_1\t/x:/y'
  assert_line $'volumes\tmount_2\t/u:/v'
}

@test "setup set --local keeps inline comments identically to setup.toml (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[network]
mode = "host" # shared note
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/setup.before.toml"
  cat > "${TEMP_DIR}/setup.local.toml" <<'EOF'
[network]
mode = "host" # local note

[environment]
env_1 = "COLOR=#fff" # local color

[[build.args]]
# in local
key = "A" # lka
value = "1" # lva

[[volumes]]
source = "/a" # lsa
target = "/b" # lta
mode = "rw" # lma
EOF
  cat > "${TEMP_DIR}/want.local.toml" <<'EOF'
[network]
mode = "bridge" # local note

[environment]
env_1 = "COLOR=#000" # local color

[[build.args]]
# in local
key = "A" # lka
value = "2" # lva

[[volumes]]
source = "/x" # lsa
target = "/y" # lta
# lma
EOF

  run main set --local network.mode bridge --base-path "${TEMP_DIR}" -q
  assert_success
  run main set --local environment.env_1 'COLOR=#000' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set --local build.arg_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set --local volumes.mount_1 /x:/y --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.local.toml" "${TEMP_DIR}/setup.local.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/setup.before.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.local.toml" --kv
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'environment\tenv_1\tCOLOR=#000'
  assert_line $'build\targ_1\tA=2'
  assert_line $'volumes\tmount_1\t/x:/y'
}

@test "setup set keeps comments whose own text holds hashes, quotes and shell characters (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[network]
mode = "host" # see #1, was "bridge"
ipc = "host" # it's 'old' \n %s & = "x
network_name = "" # empty "" at first

[environment]
env_1 = "A=it's #1" # don't "touch" #2
env_2 = 'B=say "x" #1' # "quoted" #2
env_3 = "C=end\\" # after \\ "bs"

[lifecycle]
watchdog_check = "a && b" # run & check

[[build.args]]
key = "K" # name = "K" #a
value = "1" # it's #1, was "0"
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[network]
mode = "bridge" # see #1, was "bridge"
ipc = "private" # it's 'old' \n %s & = "x
network_name = "net1" # empty "" at first

[environment]
env_1 = "A=it's #9" # don't "touch" #2
env_2 = "B=say \"y\" #9" # "quoted" #2
env_3 = "C=new\\" # after \\ "bs"

[lifecycle]
watchdog_check = "c && d # e" # run & check

[[build.args]]
key = "K" # name = "K" #a
value = "2" # it's #1, was "0"
EOF

  run main set network.mode bridge --base-path "${TEMP_DIR}" -q
  assert_success
  run main set network.ipc private --base-path "${TEMP_DIR}" -q
  assert_success
  run main set network.network_name net1 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_1 "A=it's #9" --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_2 'B=say "y" #9' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set environment.env_3 "C=new\\" --base-path "${TEMP_DIR}" -q
  assert_success
  run main set lifecycle.watchdog_check 'c && d # e' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_1 K=2 --base-path "${TEMP_DIR}" -q
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'network\tipc\tprivate'
  assert_line $'network\tnetwork_name\tnet1'
  assert_line $'environment\tenv_1\tA=it\'s #9'
  assert_line $'environment\tenv_2\tB=say "y" #9'
  assert_line $'environment\tenv_3\tC=new\\'
  assert_line $'lifecycle\twatchdog_check\tc && d # e'
  assert_line $'build\targ_1\tK=2'

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set tells hash values from comments in single-quoted, escaped, tight and removed array fields (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = 'A' # ka
value = 'v#1' # va

[[build.args]]
key = "B"#kb
value = "say \"#1\"" # vb

[[additional_contexts]]
name = "ctx" # an
source = './a#1'#as

[[volumes]]
source = "/a" # sa
target = "/b" # ta
mode = "rw#x" # ma #1
EOF

  run main set build.arg_1 'A=w#2' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set build.arg_2 'B=say "#2"' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set additional_contexts.context_1 'ctx=./b#2' --base-path "${TEMP_DIR}" -q
  assert_success
  run main set volumes.mount_1 /x:/y --base-path "${TEMP_DIR}" -q
  assert_success

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=w#2'
  assert_line $'build\targ_2\tB=say "#2"'
  assert_line $'additional_contexts\tcontext_1\tctx=./b#2'
  assert_line $'volumes\tmount_1\t/x:/y'

  run grep -Fx 'value = "w#2" # va' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Ex 'key = "B"[[:space:]]*#kb' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Fx 'value = "say \"#2\"" # vb' "${TEMP_DIR}/setup.toml"
  assert_success
  run grep -Ex 'source = "\./b#2"[[:space:]]*#as' "${TEMP_DIR}/setup.toml"
  assert_success
  run tail -n 4 "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output '[[volumes]]
source = "/x" # sa
target = "/y" # ta
# ma #1'
}

@test "setup set adds a missing port or context field after the commented field it has (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[network.ports]]
# web
host = "80" # ph
# tail port

[[additional_contexts]]
name = "ctx" # an
# tail context
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[network.ports]]
# web
host = "9090" # ph
container = "8080"
# tail port

[[additional_contexts]]
name = "ctx" # an
source = "./b"
# tail context
EOF

  run main set network.port_1 9090:8080 --base-path "${TEMP_DIR}" -q
  assert_success
  run main set additional_contexts.context_1 ctx=./b --base-path "${TEMP_DIR}" -q
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""

  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'network\tport_1\t9090:8080'
  assert_line $'additional_contexts\tcontext_1\tctx=./b'
}

@test "setup set drops multiline continuation text with hash when rewriting array entry (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A"
value = """foo\
x=#secret"""
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A"
value = "2"
EOF

  local -a _keys=(build.arg_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/tui.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'

  run main set build.arg_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'
}

@test "setup set keeps only real trailing comment after multiline basic string in array entry (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = """foo\
k=v # inner\
m=w""" # keep-basic
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = "2" # keep-basic
EOF

  local -a _keys=(build.arg_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/tui.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'

  run main set build.arg_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'
}

@test "setup set keeps only real trailing comment after multiline literal string in array entry (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = '''
k=v # inner''' # keep-lit
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = "2" # keep-lit
EOF

  local -a _keys=(build.arg_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/tui.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'

  run main set build.arg_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=2'
}

@test "setup set ignores header-like line inside multiline string when updating next array entry (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = """
[[build.args]] #\
bar""" # va

[[build.args]]
key = "B" # kb
value = "1" # vb

[network]
mode = "host" # keep net
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = """
[[build.args]] #\
bar""" # va

[[build.args]]
key = "B" # kb
value = "2" # vb

[network]
mode = "host" # keep net
EOF

  local -a _keys=(build.arg_2)
  local -a _vals=(B=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/tui.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=[[build.args]] #bar'
  assert_line $'build\targ_2\tB=2'
  assert_line $'network\tmode\thost'

  run main set build.arg_2 B=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=[[build.args]] #bar'
  assert_line $'build\targ_2\tB=2'
  assert_line $'network\tmode\thost'
}

@test "setup set ignores header-like line inside multiline string when counting array entries (#2982)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = """
[[build.args]] #\
bar""" # va

[[build.args]]
key = "B" # kb
value = "1" # vb

[network]
mode = "host" # keep net
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "A" # ka
value = """
[[build.args]] #\
bar""" # va

[[build.args]]
key = "B" # kb
value = "1" # vb

[[build.args]]
key = "C"
value = "3"

[network]
mode = "host" # keep net
EOF

  local -a _keys=(build.arg_3)
  local -a _vals=(C=3)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/tui.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=[[build.args]] #bar'
  assert_line $'build\targ_2\tB=1'
  assert_line $'build\targ_3\tC=3'
  assert_line $'network\tmode\thost'

  run main set build.arg_3 C=3 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'build\targ_1\tA=[[build.args]] #bar'
  assert_line $'build\targ_2\tB=1'
  assert_line $'build\targ_3\tC=3'
  assert_line $'network\tmode\thost'
}

@test "setup set keeps every later setting when the rewritten triple-quoted string is never closed (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1
# keep env note
env_2 = "B=1" # keep env

[network]
mode = "host" # keep net
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = "A=2"
# keep env note
env_2 = "B=1" # keep env

[network]
mode = "host" # keep net
EOF

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'environment\tenv_1\tA=2'
  assert_line $'environment\tenv_2\tB=1'
  assert_line $'network\tmode\thost'
}

@test "setup set replaces a whole multiline basic string and leaves no new key behind (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1\
y=1 #secret"""
env_2 = "B=1"
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = "A=2"
env_2 = "B=1"
EOF

  local -a _keys=(environment.env_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run toml_bridge_parse "${TEMP_DIR}/setup.toml" --kv
  assert_success
  assert_line $'environment\tenv_1\tA=2'
  assert_line $'environment\tenv_2\tB=1'
  refute_line --partial $'environment\ty\t'
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set rewrites a multiline basic string whose continuation is plain text (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1\
second"""
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = "A=2"
EOF

  local -a _keys=(environment.env_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set replaces a whole multiline literal string on a scalar key (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
# keep first note
env_1 = '''
A=it's \
y=1 # inner'''
# keep second note
env_2 = "B=1" # keep env
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
# keep first note
env_1 = "A=2"
# keep second note
env_2 = "B=1" # keep env
EOF

  local -a _keys=(environment.env_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set replaces a whole multiline string that holds a section-like line (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1\
[network] # note\
mode = 1 # inner"""
env_2 = "B=1" # keep env

[network]
mode = "host" # keep net
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = "A=2"
env_2 = "B=1" # keep env

[network]
mode = "host" # keep net
EOF

  local -a _keys=(environment.env_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set keeps only the comment after the closing quotes of a multiline string on a scalar key (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1\
k=1 # inner""" # keep env
env_2 = "B=1"
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = "A=2" # keep env
env_2 = "B=1"
EOF

  local -a _keys=(environment.env_1)
  local -a _vals=(A=2)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set environment.env_1 A=2 --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set rewrites a watchdog_check whose value holds real newlines (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[lifecycle]
watchdog_check = """
pgrep -f my_node

pgrep -f my_helper
"""

[network]
mode = "host" # keep net
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[lifecycle]
watchdog_check = "pgrep -f other"

[network]
mode = "host" # keep net
EOF

  local -a _keys=(lifecycle.watchdog_check)
  local -a _vals=('pgrep -f other')
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set lifecycle.watchdog_check 'pgrep -f other' --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}

@test "setup set leaves the same key of another section alone when a multiline string holds a section-like line (#3135)" {
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[environment]
env_1 = """A=1\
[network] # note\
B=2""" # keep env
mode = "keep"

[network]
mode = "host" # keep net
EOF
  cp "${TEMP_DIR}/setup.toml" "${TEMP_DIR}/tui.toml"
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[environment]
env_1 = """A=1\
[network] # note\
B=2""" # keep env
mode = "keep"

[network]
mode = "bridge" # keep net
EOF

  local -a _keys=(network.mode)
  local -a _vals=(bridge)
  run _write_setup_conf "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/tui.toml" _keys _vals
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/tui.toml"
  assert_success
  assert_output ""

  run main set network.mode bridge --base-path "${TEMP_DIR}" -q
  assert_success
  run diff -u "${TEMP_DIR}/want.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
  run diff -u "${TEMP_DIR}/tui.toml" "${TEMP_DIR}/setup.toml"
  assert_success
  assert_output ""
}
