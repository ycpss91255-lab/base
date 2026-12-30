#!/usr/bin/env bats
#
# conf_toml_writer_spec.bats -- the two config writers in lib/conf.sh
# (`_upsert_conf_value`, `_write_setup_conf`) emit TOML when the file
# they write is a `.toml` file.
#
# More cases of value spelling are in conf/toml_value_spelling_spec.bats,
# and of array entries in conf/toml_array_entry_spec.bats.
#
# why: Every `setup.sh set` / `add` / `remove` and the `mount_1` bootstrap
# in setup_detect.sh go through these two writers. Until they learned
# TOML, each write appended INI (`mode = bridge`, `[volumes]`) into
# setup.toml, and the next bridge parse refused the file setup.sh had
# just written. The proof here is the round trip: writer output is fed
# straight to the bridge (`toml_bridge_parse --kv`) and the value is read
# back, rather than grepping for a substring the bridge might still
# reject.
#
# The bridge is the native `toml-bridge` binary in the test-tools image;
# no docker interaction from inside the test.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck source=dist/script/docker/lib/conf.sh
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/conf.sh
  TEMP_DIR="$(mktemp -d)"
  TPL=/source/dist/setup.toml
  CONF="${TEMP_DIR}/setup.toml"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# ════════════════════════════════════════════════════════════════════
# _upsert_conf_value
# ════════════════════════════════════════════════════════════════════

# why: The layout-preservation property: comments, blank lines and
# untouched lines are copied through, so a hand-edited setup.toml
# survives a `set` with its annotations intact.
@test "_upsert_conf_value: comments and untouched lines survive a TOML write" {
  cp "${TPL}" "${CONF}"
  local _comments_before
  _comments_before="$(grep -c '^#' "${TPL}")"
  _upsert_conf_value "${CONF}" network mode bridge
  _upsert_conf_value "${CONF}" volumes mount_1 '/a:/b'

  run grep -c '^#' "${CONF}"
  assert_output "${_comments_before}"
  run grep -Fx '# mode defaults to host for cross-machine ROS compatibility.' "${CONF}"
  assert_success
  run grep -Fx 'ipc = "host"' "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# _write_setup_conf
# ════════════════════════════════════════════════════════════════════

# why: The template-rewrite writer behind `setup.sh remove` and TUI Save.
# One save exercises every shape at once: a scalar override lands in its
# table, an existing array entry is replaced in place, a new one is
# appended after the last of its kind, a removed entry drops its block
# (the array compacts, so what was entry 3 reads back as entry 2), and
# a section the template never had is opened with a quoted header.
# The removed mount is the one ABOVE slot 1 on purpose: slot 1 of
# `[volumes]` is the workspace bind by position, so a save that would
# promote another mount into it is refused rather than compacted (the
# containment cases at the end of this file). Compaction is what every
# other entry of every family still does, which is the claim here.
@test "_write_setup_conf: a TOML rewrite with scalar, array, removed and new-section overrides parses and reads back" {
  cp "${TPL}" "${CONF}"
  _upsert_conf_value "${CONF}" volumes mount_1 '/a:/b'
  _upsert_conf_value "${CONF}" volumes mount_2 '/c:/d'

  local -a _keys=(network.mode image.rule_2 image.rule_4 volumes.mount_3 stage:headless.gui.mode deploy.gpu_count)
  local -a _vals=(bridge 'suffix:_dev' '@parent' /e:/f off 2)
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals 'volumes.mount_2 build.arg_2'

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
  assert_line 'image	rule_1	prefix:docker_'
  assert_line 'image	rule_2	suffix:_dev'
  assert_line 'image	rule_3	@basename'
  assert_line 'image	rule_4	@parent'
  assert_line 'volumes	mount_1	/a:/b'
  assert_line 'volumes	mount_2	/e:/f'
  refute_output --partial '/c:/d'
  assert_line 'build	arg_1	APT_MIRROR_UBUNTU=tw.archive.ubuntu.com'
  assert_line 'build	arg_2	TZ=Asia/Taipei'
  refute_output --partial 'APT_MIRROR_DEBIAN'
  assert_line 'stage:headless	gui.mode	off'
  assert_line 'deploy	gpu_count	2'

  run grep -c '^\[\[volumes\]\]$' "${CONF}"
  assert_output "2"
  run grep -c '^\[\[image.rules\]\]$' "${CONF}"
  assert_output "4"
  run grep -Fx '["stage:headless"]' "${CONF}"
  assert_success
}

# why: `setup remove build.arg_1` on a repo whose ONLY build argument that
# is -- the whole list, gone. Arrays are replaced atomically at every
# depth, so "the operator removed every entry" has to reach the merge as a
# replacement by nothing: an explicit `args = []`. Dropping the
# declaration instead makes the key ABSENT, which is the one state that is
# not a replacement -- the merge inherits the layer below and hands back
# every template entry the operator just removed, silently. A root-level
# array (`[[volumes]]`) needs its declaration in the file's root-key
# region, before the first table header, which is the only place a
# root-level key can go.
@test "_write_setup_conf: removing the last entry of an array leaves an explicit empty array" {
  cat > "${CONF}" << 'EOF'
[build]
target_arch = ""

[[build.args]]
key = "ONLY"
value = "1"

[[volumes]]
source = "/a"
target = "/b"
EOF
  local -a _keys=() _vals=()
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals 'build.arg_1 volumes.mount_1'

  run grep -Fx 'args = []' "${CONF}"
  assert_success
  run grep -Fx 'volumes = []' "${CONF}"
  assert_success
  run grep -c '^\[\[build.args\]\]$' "${CONF}"
  assert_output "0"
  run grep -c '^\[\[volumes\]\]$' "${CONF}"
  assert_output "0"

  # The file parses, and the emptied list is what the MERGE sees: the
  # template's own build args stay removed.
  run toml_bridge_merge --kv "${TPL}" "${CONF}"
  assert_success
  refute_line --regexp '^build\targ_'
  refute_line --regexp '^volumes\tmount_'
}

# why: `[network] # chosen mode` is a valid TOML table header and the
# bridge reads it as one. Both halves of the upsert writer required the
# `]` to be the last non-blank character of the line, so neither saw a
# header there: `setup.sh set network.mode bridge` never entered the
# table, appended a SECOND `[network]` at the end of the file, and left
# the original value standing. TOML rejects a table declared twice, so a
# user who annotated their own config got a file nothing can read -- and
# got it from a write that reported success.
@test "_upsert_conf_value: a table header with a trailing comment is entered, not declared a second time" {
  cat > "${CONF}" << 'EOF'
[network] # chosen mode
mode = "host"

[[volumes]] # the workspace
source = "/a"
target = "/b"
EOF
  _upsert_conf_value "${CONF}" network mode bridge
  _upsert_conf_value "${CONF}" volumes mount_1 '/c:/d'

  run grep -c '^\[network\]' "${CONF}"
  assert_output "1"
  run grep -c '^\[\[volumes\]\]' "${CONF}"
  assert_output "1"
  # The annotation the user wrote is still on the header.
  run grep -Fx '[network] # chosen mode' "${CONF}"
  assert_success

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
  assert_line 'volumes	mount_1	/c:/d'
  refute_line 'network	mode	host'
}

# why: The rewrite writer matches the same headers, and misses them the
# same way: an override for `network.mode` never matches a line inside a
# `[network]` it does not know it is in, so it is appended as a brand-new
# `[network]` section -- the same duplicate table, reached through TUI
# Save and `setup remove` instead. The array half has to agree too, or
# the block its numbered key addresses is a different block.
@test "_write_setup_conf: a table header with a trailing comment is entered, not declared a second time" {
  cat > "${CONF}" << 'EOF'
[network] # chosen mode
mode = "host"

[[image.rules]] # tried first
rule = "prefix:docker_"

[[image.rules]]
rule = "suffix:_ws"
EOF
  local -a _keys=(network.mode image.rule_1)
  local -a _vals=(bridge '@basename')
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals

  run grep -c '^\[network\]' "${CONF}"
  assert_output "1"

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
  assert_line 'image	rule_1	@basename'
  assert_line 'image	rule_2	suffix:_ws'
}

# why: The other half of the removal. `args = []` is an ordinary key, and
# TOML will not let a key already bound to an array be extended by
# `[[build.args]]` blocks -- so an `add` after the remove that left the
# declaration standing produced `Cannot mutate immutable namespace
# ('build', 'args')`: the add reported success and every read after it
# failed. The declaration is therefore a decision the writers RE-MAKE,
# not a line they copy: dropped on the way through, written back only
# while the list is still empty. Remove-then-add has to be a round trip.
# The add leaves it only as a comment, behind _CONF_ADD_DECL_NOTE, so the
# remove that empties the list again can put it back where it stood
# (base#1363).
@test "_upsert_conf_value: refilling an emptied array drops the empty-array declaration" {
  cat > "${CONF}" << 'EOF'
volumes = []

[build]
target_arch = ""
args = []
EOF
  _upsert_conf_value "${CONF}" build arg_1 'BAZ=qux'
  _upsert_conf_value "${CONF}" volumes mount_1 '/a:/b'

  # No live declaration is left; each stays only as the retired comment.
  run grep -Fx 'args = []' "${CONF}"
  assert_failure
  run grep -Fx 'volumes = []' "${CONF}"
  assert_failure
  run grep -Fx "${_CONF_ADD_DECL_NOTE}args = []" "${CONF}"
  assert_success
  run grep -Fx "${_CONF_ADD_DECL_NOTE}volumes = []" "${CONF}"
  assert_success

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'build	arg_1	BAZ=qux'
  assert_line 'volumes	mount_1	/a:/b'
}

# why: The rewrite writer re-makes the same decision, and has the other
# half of it to get right as well: an array the file already declares
# empty is an operator decision, so a save that does not refill it must
# leave the declaration there rather than dropping the clear.
@test "_write_setup_conf: an override refills an emptied array, an unrelated save leaves it empty" {
  cat > "${CONF}" << 'EOF'
volumes = []

[build]
target_arch = ""
args = []
EOF
  local -a _keys=(build.arg_1)
  local -a _vals=('ONE=1')
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals

  run grep -F 'args = []' "${CONF}"
  assert_failure
  # Untouched by this save, so still explicitly empty.
  run grep -Fx 'volumes = []' "${CONF}"
  assert_success

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'build	arg_1	ONE=1'
  refute_line --regexp '^volumes\tmount_'
}

# why: `['network']` is a valid TOML table declaration -- a literal-quoted
# key -- and the bridge reads it as the table `network`.
# `_conf_header_name` stripped basic quotes only, so the name came back as
# `'network'`, no writer recognised the section, and setting
# `network.mode` appended a second `[network]`. That is the same duplicate
# table a trailing comment produced, reached through the other
# half-recognised header spelling.
@test "_upsert_conf_value: a literal-quoted table header is entered, not declared a second time" {
  cat > "${CONF}" << 'EOF'
['network']
mode = "host"
EOF
  _upsert_conf_value "${CONF}" network mode bridge

  run grep -c '^\[' "${CONF}"
  assert_output "1"
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
  refute_line 'network	mode	host'
}

# why: An operator who clears a list is exactly the operator who writes
# down why: `args = [] # intentionally cleared` is valid TOML and still
# an empty array. Matching the value as the bare two characters missed
# it, so the declaration was copied through and the added
# `[[build.args]]` landed beside a key already bound to an array -- the
# `Cannot mutate immutable namespace` file again, reached by annotating
# the very decision the declaration records.
@test "_upsert_conf_value: an annotated empty-array declaration is still an empty array" {
  cat > "${CONF}" << 'EOF'
[build]
target_arch = ""
args = [ ]  # intentionally cleared
EOF
  _upsert_conf_value "${CONF}" build arg_1 'BAZ=qux'

  # Only the retired comment carries it now, annotation included.
  run grep -E '^[[:space:]]*args[[:space:]]*=' "${CONF}"
  assert_failure
  run grep -Fx "${_CONF_ADD_DECL_NOTE}args = [ ]  # intentionally cleared" "${CONF}"
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'build	arg_1	BAZ=qux'
}

# why: A key the template only mentions in a comment (`watchdog_interval`
# under `[lifecycle]`) has no line to replace, so it is appended at the
# end of its table, before the next header. The renderers match
# patterns of their own on the way, and the header the walk is about to
# open must still be the one it read, not what a renderer last matched.
@test "_write_setup_conf: a scalar with no template line is appended inside its table, and the next table still opens" {
  cp "${TPL}" "${CONF}"
  local -a _keys=(lifecycle.watchdog_interval lifecycle.watchdog_check gui.mode)
  local -a _vals=(30 'curl -sf http://localhost:8080/health' x11)
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'lifecycle	watchdog_interval	30'
  assert_line 'lifecycle	watchdog_check	curl -sf http://localhost:8080/health'
  assert_line 'lifecycle	init	true'
  assert_line 'gui	mode	x11'
  run grep -c '^\[gui\]$' "${CONF}"
  assert_output "1"
  run grep -c '^\[lifecycle\]$' "${CONF}"
  assert_output "1"
}

# why: The same property the upsert writer has, on the rewrite writer:
# a save must not strip the template's commentary.
@test "_write_setup_conf: comments survive a TOML rewrite" {
  cp "${TPL}" "${CONF}"
  local _comments_before
  _comments_before="$(grep -c '^#' "${TPL}")"
  local -a _keys=(network.mode) _vals=(bridge)
  _write_setup_conf "${CONF}" "${CONF}" _keys _vals

  run grep -c '^#' "${CONF}"
  assert_output "${_comments_before}"
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
}

# ════════════════════════════════════════════════════════════════════
# The INI destination is untouched
# ════════════════════════════════════════════════════════════════════

# why: The frozen TUI (ADR-00000037) still writes `.setup.conf` through
# the same two writers. Format follows the destination's extension, so
# its file must keep coming out as INI: bare values, bare headers.
@test "writers: a non-TOML destination still gets INI" {
  local _ini="${TEMP_DIR}/.setup.conf"
  printf '[network]\nmode = host\n' > "${_ini}"
  _upsert_conf_value "${_ini}" network mode bridge
  _upsert_conf_value "${_ini}" volumes mount_1 '/a:/b'
  _upsert_conf_value "${_ini}" stage:headless gui.mode off
  run cat "${_ini}"
  assert_line 'mode = bridge'
  assert_line '[volumes]'
  assert_line 'mount_1 = /a:/b'
  assert_line '[stage:headless]'
  assert_line 'gui.mode = off'

  local -a _keys=(network.mode volumes.mount_2) _vals=(none /c:/d)
  _write_setup_conf "${_ini}" "${_ini}" _keys _vals
  run cat "${_ini}"
  assert_line 'mode = none'
  assert_line 'mount_2 = /c:/d'
  refute_output --partial '"'
}

# ════════════════════════════════════════════════════════════════════
# The setup.sh call sites
# ════════════════════════════════════════════════════════════════════

# why: The acceptance criterion as stated: what `setup.sh set` / `add` /
# `remove` leave behind has to parse through the bridge. `add` twice
# has to append twice (its slot is computed from the TOML view now, so
# the second add is entry 2 and not an overwrite of entry 1), and
# `remove` by value has to find the entry in that same view. The value
# removed is the one in slot 2: remove-by-value resolves to a SLOT, and
# a resolution that lands on slot 1 of `[volumes]` -- the workspace bind
# by position -- is refused rather than compacted, which the containment
# cases at the end of this file cover on their own.
@test "setup.sh set, add and remove leave a setup.toml the bridge parses" {
  local _repo="${TEMP_DIR}/repo"
  mkdir -p "${_repo}"
  cp "${TPL}" "${_repo}/setup.toml"
  run bash -c "
    source /source/dist/script/docker/wrapper/setup.sh
    main set network.mode bridge --base-path '${_repo}' -q || exit 11
    main add volumes.mount /a:/b --base-path '${_repo}' -q || exit 12
    main add volumes.mount /c:/d --base-path '${_repo}' -q || exit 13
    main add build.arg FOO=bar --base-path '${_repo}' -q || exit 14
    main remove volumes.mount /c:/d --base-path '${_repo}' -q || exit 15
  "
  assert_success

  run toml_bridge_parse "${_repo}/setup.toml" --kv
  assert_success
  assert_line 'network	mode	bridge'
  assert_line 'volumes	mount_1	'
  assert_line 'volumes	mount_2	/a:/b'
  refute_output --partial '/c:/d'
  assert_line 'build	arg_4	FOO=bar'
}

# why: TOML has two quote forms for a key, and a hand-edited file uses
# either: `'mode' = 'host'` is a literal-quoted key and exactly as valid
# as `"mode"`. `_conf_line_key` stripped only the double quotes, so the
# key came back as `'mode'`, `setup.sh set network.mode bridge` did not
# recognise the line it was there to replace, and it appended a SECOND
# `mode` to the table -- which TOML refuses, so a file that parsed before
# the write stopped parsing after it while the write reported success.
# The table HEADER matcher already took both forms; this is that rule one
# level down. Asserted through the parse, because the symptom is a file
# the bridge rejects rather than a wrong value.
@test "_upsert_conf_value: a literal-quoted key is the key it names, not a second one" {
  cat > "${CONF}" << 'EOF'
[network]
'mode' = 'host'
EOF
  _upsert_conf_value "${CONF}" network mode bridge
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line 'network	mode	bridge'
}

# why: THE BACKSTOP, and the reason it is a parse rather than a fifth
# pattern. The writers are line-oriented, so a value spanning physical
# lines had its FIRST line replaced and the rest left standing:
# `watchdog_check = """` / `pgrep -f my_node` / `"""` became
# `watchdog_check = "pgrep -f other"` above the orphaned body, and the
# bridge answered `Expected '=' after a key in a key/value pair`. That is
# the fourth shape of one class this branch has fixed -- a commented
# header declared twice, an empty-array declaration beside new blocks, a
# literal-quoted key appended as a duplicate, this -- and patching the
# fifth as it is reported leaves the sixth. So the rewrite is now
# promoted only once the SHIPPED bridge has parsed it, the same gate
# `_ini_to_toml_commit` puts in front of the converter. A refused write
# leaves the operator's file byte-for-byte as it was, which is what this
# asserts: not that the edit succeeds, but that a failure costs nothing.
@test "_upsert_conf_value: a rewrite the bridge refuses is not promoted, and the file is untouched" {
  cat > "${CONF}" << 'EOF'
[lifecycle]
watchdog_check = """
pgrep -f my_node
"""
EOF
  cp "${CONF}" "${TEMP_DIR}/before.toml"
  LOG_FORMAT=json run --separate-stderr _upsert_conf_value "${CONF}" lifecycle watchdog_check 'pgrep -f other'
  assert_refusal 1 conf_write_declined "file=${CONF}" target=lifecycle.watchdog_check
  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success
  # Still the TOML it was. Asked in JSON mode, not `--kv`: this value
  # decodes to a string CONTAINING a newline, which the tab-separated
  # shell view refuses on its own account (see toml_bridge_spec). The
  # claim here is about the file, not about the stream.
  run toml_bridge_parse "${CONF}"
  assert_success
}

# why: The control for the removal case below, and the reason it needed a
# second gate at all. A SET into an inline table is already caught by the
# parse gate: the writer opens a `[resources]` table where `resources` is
# already a key bound to one, which TOML refuses, so the rewrite does not
# parse and is not promoted. The removal is the one that slips through,
# because it writes nothing new.
@test "_upsert_conf_value: a set into an inline table is refused by the parse gate" {
  printf 'resources = { shm_size = "64m" }\n' > "${CONF}"
  cp "${CONF}" "${TEMP_DIR}/before.toml"
  LOG_FORMAT=json run --separate-stderr _upsert_conf_value "${CONF}" resources shm_size '128m'
  assert_refusal 1 conf_write_declined "file=${CONF}" target=resources.shm_size
  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success
}

# why: A removal that did NOTHING leaves a file the parse gate is happy
# with -- readable, with the value still in it. The writers edit a key
# written on its own line, and `resources = { shm_size = "64m" }` is a
# valid inline table the bridge finds `resources.shm_size` inside: the
# rewrite copied the line through, parsed clean, and `setup.sh remove
# resources.shm_size` reported success and exit 0 with the limit still
# configured. So the gate now asks the reader what the file SAYS, which
# is the only check that also covers a shape nobody has thought of yet.
# A numbered-family key is excluded on purpose, and the helper's header
# says why: removing an array entry COMPACTS the ones after it, so
# `<prefix>_N` is expected to survive holding the next value, and whether
# that is right for slot 1 of `[volumes]` is base#1233's open question --
# not something this gate may settle by refusing.
@test "_write_setup_conf: a removal the rewrite did not make is refused, and the file is untouched" {
  printf 'resources = { shm_size = "64m" }\n' > "${CONF}"
  local -a _k=() _v=()
  LOG_FORMAT=json run --separate-stderr _write_setup_conf "${CONF}" "${CONF}" _k _v "resources.shm_size"
  assert_refusal 1 conf_write_not_applied "file=${CONF}" target=resources.shm_size
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'resources\tshm_size\t64m'
}

# why: The question an array-entry removal can be asked WITHOUT answering
# base#1233. Compaction means `<prefix>_N` is expected to survive holding
# the next value, so an absence check would fail on a correct removal --
# but the family getting SHORTER is unambiguous either way, and says
# nothing about which value lands where. The first spelling of this gate
# excused array keys unconditionally, and an inline ARRAY is a spelling
# the line-oriented writer cannot reach any more than an inline table:
# `args = [{ key = "FOO", value = "bar" }]` exposes `build.arg_1` to the
# reader, the rewrite left it untouched, and the removal reported success
# with `FOO=bar` still active.
@test "_write_setup_conf: an array removal the rewrite did not make is refused" {
  printf '[build]\nargs = [{ key = "FOO", value = "bar" }]\n' > "${CONF}"
  local -a _k=() _v=()
  LOG_FORMAT=json run --separate-stderr _write_setup_conf "${CONF}" "${CONF}" _k _v "build.arg_1"
  assert_refusal 1 conf_write_declined "file=${CONF}" target= "Cannot overwrite a value"
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'build\targ_1\tFOO=bar'
}

# why: The control, and the half the length check must not break. A
# removal the writer CAN make compacts, so `arg_1` survives holding what
# was `arg_2` -- which is exactly why the check is on the length and not
# on the key's absence. A gate that refused this would have made
# `setup.sh remove` unusable on every numbered family.
@test "_write_setup_conf: a block-spelled array removal compacts and is accepted" {
  cat > "${CONF}" << 'EOF'
[build]

[[build.args]]
key = "FOO"
value = "bar"

[[build.args]]
key = "KEEP"
value = "yes"
EOF
  local -a _k=() _v=()
  _write_setup_conf "${CONF}" "${CONF}" _k _v "build.arg_1"
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'build\targ_1\tKEEP=yes'
  refute_line --regexp '^build	arg_2	'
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

_assert_first_arg_removed() {
  local -a _keys=() _vals=()
  run _write_setup_conf "${CONF}" "${CONF}" _keys _vals 'build.arg_1'
  assert_success

  run diff -u "${TEMP_DIR}/want.toml" "${CONF}"
  assert_success
  assert_output ""
}

@test "_write_setup_conf keeps a comment between the key and a removed multiline value (#2968)" {
  cat > "${CONF}" <<'EOF'
[[build.args]]
key = "A"
# why A is set
value = """
first
second
"""
[[build.args]]
key = "B"
value = "2"
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
# why A is set
[[build.args]]
key = "B"
value = "2"
EOF
  _assert_first_arg_removed
}

@test "_write_setup_conf drops a hash line that carries the closing quotes of a removed value (#2968)" {
  cat > "${CONF}" <<'EOF'
[[build.args]]
key = "A"
value = """
first
# inside value"""
[[build.args]]
key = "B"
value = "2"
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "B"
value = "2"
EOF
  _assert_first_arg_removed
}

@test "_write_setup_conf drops a hash line inside a removed literal multiline value (#2968)" {
  cat > "${CONF}" <<'EOF'
[[build.args]]
key = "A"
value = '''
# inside value
'''
[[build.args]]
key = "B"
value = "2"
EOF
  cat > "${TEMP_DIR}/want.toml" <<'EOF'
[[build.args]]
key = "B"
value = "2"
EOF
  _assert_first_arg_removed
}

# why: The one array position that identifies something rather than just
# ordering it. Removing an entry COMPACTS the ones after it, so `remove
# volumes.mount_1` promotes whatever was slot 2 -- and slot 1 of
# `[volumes]` is the workspace bind, by POSITION and nothing else.
# Measured both ways on a two-mount file: with the promoted bind's source
# PRESENT, `_reconcile_workspace_path` honours it as a deliberately
# pinned workspace with no warning at all and WS_PATH resolves to the
# operator's data directory; with it ABSENT, the stale-path branch WARNs
# and overwrites the operator's own bind with the portable workspace
# mount. Neither is a removal of mount_1. So the save is declined before
# the rewrite is built -- the answer the converter already gives for a
# shape it cannot represent faithfully -- and the message names the
# CLEAR, which is the published opt-out and moves no other slot.
@test "_write_setup_conf: removing slot 1 of [volumes] while a later mount survives is refused" {
  cat > "${CONF}" << 'EOF'
[[volumes]]
source = "/ws"
target = "/work"

[[volumes]]
source = "/srv/data"
target = "/data"
EOF
  cp "${CONF}" "${TEMP_DIR}/before.toml"
  local -a _k=() _v=()
  LOG_FORMAT=json run --separate-stderr _write_setup_conf "${CONF}" "${CONF}" _k _v "volumes.mount_1"
  assert_refusal 1 conf_write_ws_slot_refused "file=${CONF}" key=volumes.mount_1
  assert_stderr_contains 'setup.sh set volumes.mount_1'
  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'volumes\tmount_1\t/ws:/work'
  assert_line $'volumes\tmount_2\t/srv/data:/data'
}

# why: The refusal above has to be NARROW or it is a blanket ban on
# `remove`. Slot 1 can only be taken over when something is left to
# promote into it, so removing the one and only mount cannot corrupt
# anything: the array is replaced by nothing, which is `volumes = []`,
# and `_reconcile_workspace_path` reads that as the cleared workspace --
# its silent branch, which touches no file. This is the control for the
# containment, pinned through the MERGE rather than the file text.
@test "_write_setup_conf: removing slot 1 of [volumes] when it is the only mount is not refused" {
  printf '[[volumes]]\nsource = "/ws"\ntarget = "/work"\n' > "${CONF}"
  local -a _k=() _v=()
  _write_setup_conf "${CONF}" "${CONF}" _k _v "volumes.mount_1"
  run toml_bridge_merge --kv "${TPL}" "${CONF}"
  assert_success
  refute_line --regexp '^volumes\tmount_'
}

# why: The second control, and the ordinary case the containment must not
# touch: an entry ABOVE slot 1. Removing it compacts the entries after it
# and leaves slot 1 exactly where it was, so the workspace bind is never
# promoted into or out of. A gate that refused this would have made
# `setup.sh remove` unusable on `[volumes]` altogether.
@test "_write_setup_conf: a [volumes] removal above slot 1 still compacts" {
  cat > "${CONF}" << 'EOF'
[[volumes]]
source = "/ws"
target = "/work"

[[volumes]]
source = "/srv/data"
target = "/data"

[[volumes]]
source = "/srv/logs"
target = "/logs"
EOF
  local -a _k=() _v=()
  _write_setup_conf "${CONF}" "${CONF}" _k _v "volumes.mount_2"
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'volumes\tmount_1\t/ws:/work'
  assert_line $'volumes\tmount_2\t/srv/logs:/logs'
  refute_line --regexp '^volumes	mount_3	'
  refute_output --partial '/srv/data'
}

# why: The same takeover reached without a second block in the file. A
# save that removes slot 1 and ADDS an entry at another index has nothing
# to compact, but the added block is appended as the array's only one, so
# it reads back as `mount_1` -- the operator's `/srv/data:/data` became
# the workspace bind (measured). The refusal asks whether anything is
# left to occupy slot 1, not how many blocks the file has, so this case
# is one answer and not a second rule.
@test "_write_setup_conf: a save that removes slot 1 of [volumes] and adds a mount is refused" {
  printf '[[volumes]]\nsource = "/ws"\ntarget = "/work"\n' > "${CONF}"
  cp "${CONF}" "${TEMP_DIR}/before.toml"
  local -a _k=(volumes.mount_2) _v=(/srv/data:/data)
  LOG_FORMAT=json run --separate-stderr _write_setup_conf "${CONF}" "${CONF}" _k _v "volumes.mount_1"
  assert_refusal 1 conf_write_ws_slot_refused "file=${CONF}" key=volumes.mount_1
  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success
}

# why: The containment is about COMPACTION, which only the TOML
# destination does. An INI file keeps every remaining key's own suffix
# and tolerates the gap, so `mount_2` stays `mount_2` and nothing is
# promoted into the workspace position -- the frozen TUI's `.setup.conf`
# must keep removing mount_1 as it always has.
@test "_write_setup_conf: an INI destination still removes mount_1, which promotes nothing" {
  local _ini="${TEMP_DIR}/.setup.conf"
  printf '[volumes]\nmount_1 = /ws:/work\nmount_2 = /srv/data:/data\n' > "${_ini}"
  local -a _k=() _v=()
  _write_setup_conf "${_ini}" "${_ini}" _k _v "volumes.mount_1"
  run cat "${_ini}"
  assert_line 'mount_2 = /srv/data:/data'
  refute_output --partial '/ws:/work'
}

# ════════════════════════════════════════════════════════════════════
# One numbered family, one spelling: the write face (base#1243)
# ════════════════════════════════════════════════════════════════════

# why: A WRITE THAT CANNOT DO WHAT IT SAYS MUST NOT REPORT SUCCESS, and
# this one did. On a file carrying `cap_add_1` as a table scalar AND a
# `[[security.cap_add]]` block, `setup.sh set security.cap_add_1 CHOWN`
# maps the key through `_conf_toml_aot_slot` to array block 1, replaces
# THAT, and leaves the scalar line untouched -- measured: exit 0, with
# the effective list then `CHOWN NET_RAW`. So an operator who added one
# capability got two, one of them the value they had just replaced, and
# `add` / `remove` reach the same writer with no path to the stale
# scalar. The commit gate now asks the question in the mode the
# configuration is actually read in, so the rewrite is not promoted and
# the operator's file is left exactly as it was. `cap_add` and not
# `cap_drop` on purpose: this family has had an array home from the
# start, so the write face is the family's and not one slice's.
@test "_upsert_conf_value: a set on a numbered family carried both ways is declined, and the file is untouched (base#1243)" {
  cat > "${CONF}" << 'EOF'
[security]
privileged = false
cap_add_1 = "NET_RAW"

[[security.cap_add]]
cap = "SYS_ADMIN"
EOF
  cp "${CONF}" "${TEMP_DIR}/before.toml"

  LOG_FORMAT=json run --separate-stderr _upsert_conf_value "${CONF}" security cap_add_1 'CHOWN'
  assert_refusal 1 conf_write_declined "file=${CONF}" target=security.cap_add_1

  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success
}

# why: The control the gate must not break: a write on a file spelling
# the family the ONE way the writers produce still round-trips. The
# array spelling is the winner here -- `_conf_toml_aot_slot` routes every
# numbered key of a family with an array home to the array renderer, so
# it is the only spelling either writer can emit -- and a set that
# replaces block 1 leaves the family one-spelled and readable. A gate
# that refused this would have made `setup.sh set` unusable on every
# numbered family.
@test "_upsert_conf_value: a set on a single-spelling array family still round-trips (base#1243)" {
  cat > "${CONF}" << 'EOF'
[security]
privileged = false

[[security.cap_add]]
cap = "SYS_ADMIN"

[[security.cap_add]]
cap = "NET_RAW"
EOF
  _upsert_conf_value "${CONF}" security cap_add_1 'CHOWN'

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'security\tcap_add_1\tCHOWN'
  assert_line $'security\tcap_add_2\tNET_RAW'
}

# why: The other half of "one spelling wins", and a deliberate behaviour
# change. A file carrying the family ONLY as table scalars is readable --
# both accessors agree on it -- but the writers cannot produce that
# spelling for a family with an array home, so the rewrite appends a
# `[[security.cap_drop]]` block beside the scalar line and MAKES the
# ambiguous file. Before the gate asked in the reading mode, that write
# reported success and left the two readers disagreeing. Declining it is
# the only answer that neither reports a success it did not achieve nor
# migrates a spelling, which base#1243 bounds out; the refusal is also
# why no `setup.sh` subcommand for clearing a stale scalar is owed.
@test "_upsert_conf_value: a set that would make the file ambiguous is declined, not promoted (base#1243)" {
  cat > "${CONF}" << 'EOF'
[security]
privileged = false
cap_drop_1 = "NET_RAW"
EOF
  cp "${CONF}" "${TEMP_DIR}/before.toml"

  LOG_FORMAT=json run --separate-stderr _upsert_conf_value "${CONF}" security cap_drop_1 'CHOWN'
  assert_refusal 1 conf_write_declined "file=${CONF}" target=security.cap_drop_1

  run diff -u "${TEMP_DIR}/before.toml" "${CONF}"
  assert_success

  # The file it was: still one-spelled, still readable, still saying what
  # the operator wrote.
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'security\tcap_drop_1\tNET_RAW'
}

# ════════════════════════════════════════════════════════════════════
# File mode across a rewrite (base#1356)
# ════════════════════════════════════════════════════════════════════

# why: Both writers land the rewrite with `mv` from a `mktemp` sibling,
# and mktemp creates that sibling at 0600. setup.toml is the user's own
# committed file: a group-writable (0664) or world-readable (0644) one
# must come back at exactly that mode, not 0600. A restrictive umask
# (077) so a hardcoded mode or a umask-derived one cannot pass -- only
# the destination's own mode can (the base#1323 precedent).
@test "_upsert_conf_value: the rewritten setup.toml keeps its exact mode under umask 077 (base#1356)" {
  local _mode
  for _mode in 664 644; do
    cp "${TPL}" "${CONF}"
    chmod "${_mode}" "${CONF}"
    ( umask 077; _upsert_conf_value "${CONF}" lifecycle restart no )
    run grep -Fx 'restart = "no"' "${CONF}"
    assert_success
    run stat -c '%a' "${CONF}"
    assert_output "${_mode}"
  done
}

# why: The template-rewrite writer behind TUI Save and `setup.sh remove`
# lands its rewrite the same way, so the same mode contract holds.
@test "_write_setup_conf: the rewritten setup.toml keeps its exact mode under umask 077 (base#1356)" {
  local _mode
  for _mode in 664 644; do
    cp "${TPL}" "${CONF}"
    chmod "${_mode}" "${CONF}"
    local -a _keys=(network.mode) _vals=(bridge)
    ( umask 077; _write_setup_conf "${CONF}" "${CONF}" _keys _vals )
    run toml_bridge_parse "${CONF}" --kv
    assert_success
    assert_line $'network\tmode\tbridge'
    run stat -c '%a' "${CONF}"
    assert_output "${_mode}"
  done
}

# why: A setup.toml the write itself creates has no mode to keep; it must
# get what any new file gets under the caller's umask, not mktemp's 0600
# (base#1356). The two existing-destination specs above pre-create the
# file, so they cannot see this branch. The expected mode is read off a
# probe file created under the same umask, never hardcoded; 022 and 002
# are the umasks where 0600 and the umask mode differ.
@test "_write_setup_conf: a setup.toml the write creates gets the umask mode, not 0600 (base#1356)" {
  local _um _expect _dst
  for _um in 022 002 077; do
    _dst="${TEMP_DIR}/new-${_um}/setup.toml"
    mkdir -p "${TEMP_DIR}/new-${_um}"
    _expect="$(umask "${_um}"; : > "${TEMP_DIR}/probe-${_um}"; stat -c '%a' "${TEMP_DIR}/probe-${_um}")"
    local -a _keys=(network.mode) _vals=(bridge)
    ( umask "${_um}"; _write_setup_conf "${_dst}" "${TPL}" _keys _vals )
    run toml_bridge_parse "${_dst}" --kv
    assert_success
    assert_line $'network\tmode\tbridge'
    run stat -c '%a' "${_dst}"
    assert_output "${_expect}"
  done
}

_tw_snapshot_dir() {
  ( cd "${1}" && ls -1A | LC_ALL=C sort )
}

_tw_write_truncated_read_script() {
  local _script="${1}" _target="${2}" _lim="${3}" _fmt="${4}" _body="${5}"
  cat > "${_script}" <<EOF
export LOG_FORMAT=${_fmt}
_TR_TARGET='${_target}'
_TR_LIM=${_lim}
_TR_N=0
read() {
  if [[ /proc/\${BASHPID}/fd/0 -ef "\${_TR_TARGET}" ]]; then
    _TR_N=\$(( _TR_N + 1 ))
    if (( _TR_N >= _TR_LIM )); then
      if [[ "\${!#}" =~ ^[A-Za-z_][A-Za-z0-9_]*\$ ]]; then
        printf -v "\${!#}" ''
      else
        REPLY=''
      fi
      return 1
    fi
  fi
  builtin read "\$@"
}
${_body}
EOF
}

_tw_assert_declined_unchanged() {
  local _conf="${1}" _before="${2}" _dir="${3}" _entries="${4}" _reason="${5}"
  (( status != 0 )) || fail "expected non-zero status, got 0; stderr=${stderr}"
  assert_equal "${output}" ""
  refute_stderr_contains "unregistered log body"
  assert_stderr_contains "WRITE DECLINED"
  [[ "${stderr,,}" == *"nothing was written"* ]] || fail "missing 'nothing was written' in stderr: ${stderr}"
  [[ "${stderr,,}" == *"unchanged"* ]] || fail "missing 'unchanged' in stderr: ${stderr}"
  if [[ "${_reason}" == "__READ__" ]]; then
    [[ "${stderr,,}" == *"read"* || "${stderr,,}" == *"incomplete"* ]] \
      || fail "missing read failure explanation in stderr: ${stderr}"
  else
    assert_stderr_contains "${_reason}"
  fi
  run cmp "${_before}" "${_conf}"
  assert_success
  assert_equal "$(_tw_snapshot_dir "${_dir}")" "${_entries}"
}

_tw_seed_multi_section_toml() {
  cat > "${1}" <<'EOF'
[network]
mode = "bridge"

[[build.args]]
key = "A"
value = "1"

[environment]
env_1 = "X=1"
EOF
}

@test "setup.sh set: refuses write when reading setup.toml is interrupted (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_conf}" 4 text \
    "source /source/dist/script/docker/wrapper/setup.sh
main set network.mode host --base-path '${_dir}' -q"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "__READ__"
}

@test "_upsert_conf_value: refuses list item write when reading setup.toml is interrupted (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_conf}" 4 text \
    "source /source/dist/script/docker/lib/conf.sh
_upsert_conf_value '${_conf}' build arg_1 'A=2'"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "__READ__"
}

@test "_write_setup_conf: refuses TUI save when reading setup.toml is interrupted (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_conf}" 4 text \
    "source /source/dist/script/docker/lib/conf.sh
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "__READ__"
}

@test "writers: refuse write when last section is truncated with section count unchanged (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[environment]
env_1 = "X=1"
env_2 = "Y=2"
EOF
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"

  _tw_write_truncated_read_script "${TEMP_DIR}/run_upsert.sh" "${_conf}" 6 text \
    "source /source/dist/script/docker/lib/conf.sh
_upsert_conf_value '${_conf}' network mode host"
  run --separate-stderr bash "${TEMP_DIR}/run_upsert.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "__READ__"

  _tw_write_truncated_read_script "${TEMP_DIR}/run_wsc.sh" "${_conf}" 6 text \
    "source /source/dist/script/docker/lib/conf.sh
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run_wsc.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "__READ__"
}

@test "_write_setup_conf: refuses write when reading is interrupted inside a multiline string (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[lifecycle]
watchdog_check = """
line1
line2
"""
EOF
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_conf}" 7 json \
    "source /source/dist/script/docker/lib/conf.sh
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 1 conf_read_incomplete "file=${_conf}"
  run cmp "${TEMP_DIR}/before.toml" "${_conf}"
  assert_success
  assert_equal "$(_tw_snapshot_dir "${_dir}")" "${_entries}"
}

@test "_upsert_conf_value: refuses non-TOML write when reading is interrupted (#3136)" {
  local _dir="${TEMP_DIR}/case" _ini="${TEMP_DIR}/case/.setup.conf" _entries
  mkdir -p "${_dir}"
  cat > "${_ini}" <<'EOF'
[network]
mode = bridge

[environment]
env_1 = X=1
EOF
  cp "${_ini}" "${TEMP_DIR}/before.conf"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_ini}" 4 text \
    "source /source/dist/script/docker/lib/conf.sh
_upsert_conf_value '${_ini}' network mode host"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_ini}" "${TEMP_DIR}/before.conf" "${_dir}" "${_entries}" "__READ__"
}

@test "_upsert_conf_value: refuses write when rewrite loses an unasked setting (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[environment]
env_1 = "X=1"
EOF
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  cat > "${TEMP_DIR}/run.sh" <<EOF
export LOG_FORMAT=text
source /source/dist/script/docker/lib/conf.sh
_conf_upsert_scalar() {
  printf '[network]\nmode = "host"\n' > "\${2}"
}
_upsert_conf_value '${_conf}' network mode host
EOF
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "environment.env_1"
}

@test "_write_setup_conf: refuses save when rewrite loses or alters an unasked setting (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"
ipc = "host"

[environment]
env_1 = "X=1"
EOF
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"

  cat > "${TEMP_DIR}/run_drop.sh" <<EOF
export LOG_FORMAT=text
source /source/dist/script/docker/lib/conf.sh
_orig="\$(declare -f _wsc_emit)"
eval "\${_orig/_wsc_emit/_real_wsc_emit}"
_wsc_emit() {
  [[ "\${1}" == "[environment]" || "\${1}" == env_1* ]] && return 0
  _real_wsc_emit "\$@"
}
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v
EOF
  run --separate-stderr bash "${TEMP_DIR}/run_drop.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "environment.env_1"

  cat > "${TEMP_DIR}/run_alter.sh" <<EOF
export LOG_FORMAT=text
source /source/dist/script/docker/lib/conf.sh
_orig="\$(declare -f _wsc_emit)"
eval "\${_orig/_wsc_emit/_real_wsc_emit}"
_wsc_emit() {
  if [[ "\${1}" == 'ipc = "host"' ]]; then
    _real_wsc_emit 'ipc = "private"'
    return
  fi
  _real_wsc_emit "\$@"
}
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v
EOF
  run --separate-stderr bash "${TEMP_DIR}/run_alter.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "network.ipc"
}

@test "setup.sh remove: leaves no temp files when rewrite loses an unasked setting (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[environment]
env_1 = "X=1"
EOF
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  cat > "${TEMP_DIR}/run.sh" <<EOF
export LOG_FORMAT=text
source /source/dist/script/docker/wrapper/setup.sh
_orig="\$(declare -f _wsc_emit)"
eval "\${_orig/_wsc_emit/_real_wsc_emit}"
_wsc_emit() {
  [[ "\${1}" == "[network]" || "\${1}" == mode* ]] && return 0
  _real_wsc_emit "\$@"
}
main remove environment.env_1 --base-path '${_dir}' -q
EOF
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  _tw_assert_declined_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_dir}" "${_entries}" "network.mode"
}

@test "setup.sh remove, emptying a list, and add-then-remove succeed (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml"
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

[environment]
env_1 = "X=1"
EOF
  cat > "${TEMP_DIR}/run.sh" <<EOF
source /source/dist/script/docker/wrapper/setup.sh
main remove environment.env_1 --base-path '${_dir}' -q || exit 11
main remove build.arg_1 --base-path '${_dir}' -q || exit 12
main remove build.arg_1 --base-path '${_dir}' -q || exit 13
main add build.arg C=3 --base-path '${_dir}' -q || exit 14
main remove build.arg C=3 --base-path '${_dir}' -q || exit 15
EOF
  run bash "${TEMP_DIR}/run.sh"
  assert_success
  run toml_bridge_parse "${_conf}" --kv
  assert_success
  assert_line $'network\tmode\tbridge'
  refute_line --regexp '^build\targ_'
  refute_line --regexp '^environment\tenv_'
  run grep -Fx 'args = []' "${_conf}"
  assert_success
}

@test "writers: accept multiline string containing section-header-like text (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml"
  mkdir -p "${_dir}"
  cat > "${_conf}" <<'EOF'
[network]
mode = "bridge"

[[build.args]]
key = "A"
value = """
[environment] #\
bar"""
EOF
  cat > "${TEMP_DIR}/run.sh" <<EOF
source /source/dist/script/docker/wrapper/setup.sh
main set network.mode host --base-path '${_dir}' -q
EOF
  run bash "${TEMP_DIR}/run.sh"
  assert_success

  local -a _k=(network.mode) _v=(none)
  run _write_setup_conf "${_conf}" "${_conf}" _k _v
  assert_success

  run toml_bridge_parse "${_conf}" --kv
  assert_success
  assert_line $'network\tmode\tnone'
  assert_line $'build\targ_1\tA=[environment] #bar'
}

@test "_write_setup_conf: accepts simultaneous list update and removal in same family (#3136)" {
  cat > "${CONF}" <<'EOF'
[network]
mode = "bridge"

[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

[[build.args]]
key = "C"
value = "3"
EOF
  local -a _k=(build.arg_2) _v=(B=20)
  run _write_setup_conf "${CONF}" "${CONF}" _k _v 'build.arg_1'
  assert_success

  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'network\tmode\tbridge'
  assert_line $'build\targ_1\tB=20'
  assert_line $'build\targ_2\tC=3'
  refute_line --regexp '^build\targ_3\t'
}

@test "writers: accept files without trailing newline and empty files (#3136)" {
  printf '[network]\nmode = "bridge"\n\n[environment]\nenv_1 = "X=1"' > "${CONF}"
  run _upsert_conf_value "${CONF}" network mode host
  assert_success
  local -a _k=(environment.env_1) _v=(Y=2)
  run _write_setup_conf "${CONF}" "${CONF}" _k _v
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'network\tmode\thost'
  assert_line $'environment\tenv_1\tY=2'

  local _empty="${TEMP_DIR}/empty.toml"
  : > "${_empty}"
  run _upsert_conf_value "${_empty}" network mode bridge
  assert_success
  run toml_bridge_parse "${_empty}" --kv
  assert_success
  assert_line $'network\tmode\tbridge'

  local _empty2="${TEMP_DIR}/empty2.toml"
  : > "${_empty2}"
  local -a _k2=(network.mode) _v2=(host)
  run _write_setup_conf "${_empty2}" "${_empty2}" _k2 _v2
  assert_success
  run toml_bridge_parse "${_empty2}" --kv
  assert_success
  assert_line $'network\tmode\thost'
}

@test "writers: compare against template source, handle dotted names, and skip unparseable source baseline (#3136)" {
  local _dst="${TEMP_DIR}/dst.toml" _src="${TEMP_DIR}/src.toml"
  printf '[environment]\nenv_1 = "OLD=1"\n' > "${_dst}"
  printf '[network]\nmode = "bridge"\n' > "${_src}"
  local -a _k=(network.mode) _v=(host)
  run _write_setup_conf "${_dst}" "${_src}" _k _v
  assert_success
  run toml_bridge_parse "${_dst}" --kv
  assert_success
  assert_line $'network\tmode\thost'
  refute_line --regexp '^environment\tenv_1\t'

  cat > "${CONF}" <<'EOF'
[network]
mode = "bridge"

[logging.web]
driver = "json-file"

["stage:headless"]
gui.mode = "off"
EOF
  local -a _kd=(logging.web.driver stage:headless.gui.mode) _vd=(local x11)
  run _write_setup_conf "${CONF}" "${CONF}" _kd _vd
  assert_success
  run _upsert_conf_value "${CONF}" logging.web driver json-file
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'logging.web\tdriver\tjson-file'
  assert_line $'stage:headless\tgui.mode\tx11'
  assert_line $'network\tmode\tbridge'

  cat > "${CONF}" <<'EOF'
[network]
mode = "bridge"

[lifecycle]
watchdog_check = """
line1
line2
"""
EOF
  local -a _ku=(lifecycle.watchdog_check) _vu=('pgrep ok')
  run _write_setup_conf "${CONF}" "${CONF}" _ku _vu
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_line $'lifecycle\twatchdog_check\tpgrep ok'
  assert_line $'network\tmode\tbridge'
}

_tw_assert_dir_unchanged() {
  local _conf="${1}" _before="${2}" _entries="${3}"
  run cmp "${_before}" "${_conf}"
  assert_success
  assert_equal "$(_tw_snapshot_dir "$(dirname "${_conf}")")" "${_entries}"
}

@test "_upsert_conf_value: an interrupted read of a list item write reports conf_read_incomplete (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_conf}" 4 json \
    "source /source/dist/script/docker/lib/conf.sh
_upsert_conf_value '${_conf}' build arg_1 'A=2'"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 1 conf_read_incomplete "file=${_conf}"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

@test "_write_setup_conf: an interrupted read names the source file when it differs from the destination (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _src="${TEMP_DIR}/src.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_src}"
  printf '[network]\nmode = "none"\n' > "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_src}" 4 json \
    "source /source/dist/script/docker/lib/conf.sh
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_src}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 1 conf_read_incomplete "file=${_src}"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

@test "_write_setup_conf: refuses a non-TOML save when reading is interrupted (#3136)" {
  local _dir="${TEMP_DIR}/case" _ini="${TEMP_DIR}/case/.setup.conf" _entries
  mkdir -p "${_dir}"
  printf '[network]\nmode = bridge\n\n[environment]\nenv_1 = X=1\n' > "${_ini}"
  cp "${_ini}" "${TEMP_DIR}/before.conf"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_truncated_read_script "${TEMP_DIR}/run.sh" "${_ini}" 4 json \
    "source /source/dist/script/docker/lib/conf.sh
declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_ini}' '${_ini}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 1 conf_read_incomplete "file=${_ini}"
  _tw_assert_dir_unchanged "${_ini}" "${TEMP_DIR}/before.conf" "${_entries}"
}

@test "setup.sh remove: an interrupted read removes nothing and leaves no temp files (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_multi_section_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  cat > "${TEMP_DIR}/run.sh" <<EOF
export LOG_FORMAT=json
source /source/dist/script/docker/wrapper/setup.sh
_TR_N=0
read() {
  if [[ "\$(readlink "/proc/\${BASHPID}/fd/0")" == '${_conf}'* ]]; then
    _TR_N=\$(( _TR_N + 1 ))
    if (( _TR_N >= 4 )); then
      printf -v "\${!#}" ''
      return 1
    fi
  fi
  builtin read "\$@"
}
main remove environment.env_1 --base-path '${_dir}' -q
EOF
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 2 conf_read_incomplete
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

_tw_seed_three_args_toml() {
  cat > "${1}" <<'EOF'
[network]
mode = "bridge"

[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"

[[build.args]]
key = "C"
value = "3"
EOF
}

_tw_write_altered_rewrite_script() {
  local _script="${1}" _writer="${2}" _sed="${3}" _call="${4}"
  cat > "${_script}" <<EOF
export LOG_FORMAT=json
source /source/dist/script/docker/lib/conf.sh
_orig="\$(declare -f ${_writer})"
eval "\${_orig/${_writer}/_real_writer}"
${_writer}() {
  _real_writer "\$@"
  sed -i '${_sed}' "\${2}"
}
${_call}
EOF
}

_tw_write_altered_emit_script() {
  local _script="${1}" _cases="${2}" _call="${3}"
  cat > "${_script}" <<EOF
export LOG_FORMAT=json
source /source/dist/script/docker/lib/conf.sh
_orig="\$(declare -f _wsc_emit)"
eval "\${_orig/_wsc_emit/_real_wsc_emit}"
_wsc_emit() {
  case "\${1}" in
    ${_cases}
    *) _real_wsc_emit "\$@" ;;
  esac
}
${_call}
EOF
}

@test "_upsert_conf_value: refuses write when rewrite loses or alters an unasked list item (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_three_args_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"

  _tw_write_altered_rewrite_script "${TEMP_DIR}/run_scalar.sh" _conf_upsert_scalar \
    '/^value = "2"$/,${/^value = "2"$/!d;}' "_upsert_conf_value '${_conf}' network mode host"
  run --separate-stderr bash "${TEMP_DIR}/run_scalar.sh"
  assert_refusal 1 conf_write_settings_lost "file=${_conf}" "target=build.arg_3"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"

  _tw_write_altered_rewrite_script "${TEMP_DIR}/run_list.sh" _conf_toml_upsert_aot \
    's/^value = "2"$/value = "9"/' "_upsert_conf_value '${_conf}' build arg_1 A=5"
  run --separate-stderr bash "${TEMP_DIR}/run_list.sh"
  assert_refusal 1 conf_write_settings_lost "file=${_conf}" "target=build.arg_2"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

@test "_write_setup_conf: refuses save when rewrite alters an unasked list item (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_three_args_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  _tw_write_altered_emit_script "${TEMP_DIR}/run.sh" \
    "'value = \"2\"') _real_wsc_emit 'value = \"9\"' ;;" \
    "declare -a _k=(network.mode) _v=(host)
_write_setup_conf '${_conf}' '${_conf}' _k _v"
  run --separate-stderr bash "${TEMP_DIR}/run.sh"
  assert_refusal 1 conf_write_settings_lost "file=${_conf}" "target=build.arg_2"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

@test "_write_setup_conf: refuses a list removal when a remaining item is altered or reordered (#3136)" {
  local _dir="${TEMP_DIR}/case" _conf="${TEMP_DIR}/case/setup.toml" _entries
  mkdir -p "${_dir}"
  _tw_seed_three_args_toml "${_conf}"
  cp "${_conf}" "${TEMP_DIR}/before.toml"
  _entries="$(_tw_snapshot_dir "${_dir}")"
  local _call="declare -a _k=() _v=()
_write_setup_conf '${_conf}' '${_conf}' _k _v build.arg_1"

  _tw_write_altered_emit_script "${TEMP_DIR}/run_alter.sh" \
    "'value = \"3\"') _real_wsc_emit 'value = \"9\"' ;;" "${_call}"
  run --separate-stderr bash "${TEMP_DIR}/run_alter.sh"
  assert_refusal 1 conf_write_settings_lost "file=${_conf}"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"

  _tw_write_altered_emit_script "${TEMP_DIR}/run_reorder.sh" \
    "'key = \"B\"') _real_wsc_emit 'key = \"C\"' ;;
    'value = \"2\"') _real_wsc_emit 'value = \"3\"' ;;
    'key = \"C\"') _real_wsc_emit 'key = \"B\"' ;;
    'value = \"3\"') _real_wsc_emit 'value = \"2\"' ;;" "${_call}"
  run --separate-stderr bash "${TEMP_DIR}/run_reorder.sh"
  assert_refusal 1 conf_write_settings_lost "file=${_conf}"
  _tw_assert_dir_unchanged "${_conf}" "${TEMP_DIR}/before.toml" "${_entries}"
}

@test "writers: accept removing one of two identical list items and INI files without trailing newline (#3136)" {
  cat > "${CONF}" <<'EOF'
[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "A"
value = "1"

[[build.args]]
key = "B"
value = "2"
EOF
  local -a _none_k=() _none_v=()
  run _write_setup_conf "${CONF}" "${CONF}" _none_k _none_v build.arg_1
  assert_success
  run toml_bridge_parse "${CONF}" --kv
  assert_success
  assert_output $'build\targ_1\tA=1\nbuild\targ_2\tB=2'

  local _ini="${TEMP_DIR}/.setup.conf"
  printf '[network]\nmode = bridge\n\n[environment]\nenv_1 = X=1' > "${_ini}"
  run _upsert_conf_value "${_ini}" network mode host
  assert_success
  printf '%s' "$(cat "${_ini}")" > "${_ini}.bare"
  local -a _k=(network.mode) _v=(none)
  run _write_setup_conf "${_ini}" "${_ini}.bare" _k _v
  assert_success
  run cat "${_ini}"
  assert_output $'[network]\nmode = none\n\n[environment]\nenv_1 = X=1'
}
