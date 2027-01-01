#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_resolve_helper"

# _cg_reset_calls -- forget every recorded call and empty DOCKER_LOG, so a
#   loop iteration's assertions read only that iteration's calls.
_cg_reset_calls() {
  rm -f -- "${CG_CALLS}"/call.*
  : > "${DOCKER_LOG}"
}

# assert_cg_tables_run <name>
#   assert_cg_run_argv for the run config_gen_tables makes: the file on
#   stdin (-i, `-`), the caller's uid:gid, the image _expected_tag names,
#   and <name> as the binary's label (base#1937).
assert_cg_tables_run() {
  assert_cg_run_argv run --rm -i --user "$(id -u):$(id -g)" \
    "$(_expected_tag)" tables --name "$1" -
}

# _mock_docker_tables_output_failed
#   docker records its argv; `image inspect` answers present. `run` is the
#   binary failing to write its answer (tables.go, exitOutput): a valid
#   prefix of the table list on stdout, then one 8-field NUL frame
#   `config_gen_output_failed` on stderr, exit 4.
_mock_docker_tables_output_failed() {
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         printf "a\nb\n"
         printf "D\0error\0config_gen_output_failed\0layer.toml\0\0\0\0write /dev/stdout: broken pipe\0" >&2
         exit 4 ;;
       *) exit 1 ;;
     esac'
}

# why: the binary can write a valid prefix of its answer and then fail
#      (rc 4). A shim that publishes whatever stdout carried would hand the
#      caller a truncated table list as if it were complete. The outvar is
#      cleared on entry (a stale value does not survive) and set only on
#      rc 0; the refusal is the binary's own frame re-emitted.
@test "config-gen: tables publishes nothing when the binary fails after a valid prefix (rc 4)" {
  _seed_cg_subtree
  _mock_docker_tables_output_failed
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b]\n' > "${_wd}/layer.toml"

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 4 config_gen_output_failed "file=layer.toml"
  assert_equal "$(_cg_tables_seen)" "[]"
}

# why: on rc 0 the outvar carries the binary's answer, byte for byte: the
#      table list of the mounted file, `[a]` and `[b.c]` giving a, b and
#      b.c (the binary's own output for that input, observed by running it
#      on the file). The run gives the file on stdin as the caller's
#      uid:gid and names it to the binary by the caller's text.
@test "config-gen: tables publishes the binary's table list on rc 0" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b.c]\n' > "${_wd}/layer.toml"

  _run_cg_tables "${_wd}" layer.toml
  assert_success
  assert_output ""
  assert_equal "$(_cg_tables_seen)" "$(printf '[a\nb\nb.c\n]')"
  # The image is the tag project_reclaim.sh's digest names (_expected_tag,
  # pinned to base#1169 by the tag row), not one read back from the shim.
  assert_cg_run_argv run --rm -i --user "$(id -u):$(id -g)" \
    "$(_expected_tag)" tables --name layer.toml -
  assert_cg_calls image run
}

# why: the image resolves in the caller's shell, so the run names what
#      resolve published there. With CONFIG_GEN_IMAGE pinned in the
#      caller's shell, the run carries that literal and nothing is
#      inspected; a resolve run in a subshell publishes nothing to the
#      caller and the run would name an empty image.
@test "config-gen: tables runs the image CONFIG_GEN_IMAGE pins in the caller's shell" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b.c]\n' > "${_wd}/layer.toml"

  CONFIG_GEN_IMAGE=config-gen:pinned-1470 _run_cg_tables "${_wd}" layer.toml
  assert_success
  assert_equal "$(_cg_tables_seen)" "$(printf '[a\nb\nb.c\n]')"
  assert_cg_run_argv run --rm -i --user "$(id -u):$(id -g)" \
    config-gen:pinned-1470 tables --name layer.toml -
  assert_cg_calls run
}

# why: setup also runs inside a container that talks to the host daemon
#      through docker.sock (the ci-system service, init.sh, new-repo
#      setup). There the caller's path (/source/dist/setup.toml) exists
#      only inside that container, so a bind mount of it is resolved by the
#      host daemon and refused: `invalid mount config for type "bind": bind
#      source path does not exist` (observed on PR #2020's CI). The stand-in
#      daemon here refuses every mount, bind or volume, with that message;
#      it hands the container the caller's file only on stdin, as
#      toml_bridge_parse does (`docker run -i ... < file`), through a pipe
#      as docker's attach is. The answer must still be the table list.
#      Like docker, the stand-in attaches stdin only when it was given
#      `-i`; without it the binary reads an empty stdin and the list is
#      empty, so a run that drops `-i` fails here.
@test "config-gen: tables needs no host-visible path for the file (docker.sock caller, base#1937)" {
  _seed_cg_subtree
  [[ -n "${CONFIG_GEN_BIN:-}" && -x "${CONFIG_GEN_BIN}" ]] \
    || fail "ci_config_gen_unprovisioned: CONFIG_GEN_BIN='${CONFIG_GEN_BIN:-}' is not an executable config-gen binary (base#1469)"
  export CONFIG_GEN_BIN
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         shift
         attached=0
         while (($#)); do
           case "$1" in
             --mount|-v|--volume|--mount=*|--volume=*)
               printf "docker: Error response from daemon: invalid mount config for type \"bind\": bind source path does not exist: /source/dist/setup.toml\n" >&2
               exit 125 ;;
             -i) attached=1; shift ;;
             --rm) shift ;;
             --user) shift 2 ;;
             *) shift; break ;;
           esac
         done
         if ((attached)); then
           cat | "${CONFIG_GEN_BIN}" "$@"
         else
           "${CONFIG_GEN_BIN}" "$@" < /dev/null
         fi ;;
       *) exit 1 ;;
     esac'
  local _wd="${BATS_TEST_TMPDIR}/source/dist"
  mkdir -p "${_wd}"
  printf '[a]\n[b.c]\n' > "${_wd}/setup.toml"

  _run_cg_tables "${_wd}" setup.toml
  assert_success
  assert_output ""
  assert_equal "$(_cg_tables_seen)" "$(printf '[a\nb\nb.c\n]')"
}

# why: a name that does not exist is refused on the host by a stat alone
#      (the host never opens the path), before any container starts: a
#      `docker run` for it would bind-mount a src that is not there. The
#      refusal is no_such_file naming the caller's text, and the outvar
#      stays cleared.
@test "config-gen: tables refuses a missing file with no_such_file and starts no container" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"

  _run_cg_tables "${_wd}" missing.toml
  assert_refusal 1 no_such_file "file=missing.toml"
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_calls image
}

# why: a quoted TOML key may hold U+0000. For `["a\u0000b"]` then `[c]`
#      the binary exits 0 and writes `a`, NUL, `b`, newline, `c`, newline
#      (observed by running it on that file). A bash variable cannot hold
#      a NUL, so publishing would silently truncate the list to `a`. The
#      shim refuses it as config_gen_output_nul and leaves the outvar
#      cleared.
@test "config-gen: tables refuses a table list holding a NUL with config_gen_output_nul" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '["a\\u0000b"]\nx = 1\n[c]\ny = 2\n' > "${_wd}/layer.toml"

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 config_gen_output_nul "file=layer.toml"
  assert_equal "$(_cg_tables_seen)" "[]"
}

# _mock_docker_tables_run_fails <status>
#   docker records its argv; `image inspect` answers present. `run` is
#   docker itself failing before the binary speaks (125 daemon/option
#   error, 126 not executable, 127 not found): a plain-text message on
#   stderr, no NUL frame, exit <status>.
_mock_docker_tables_run_fails() {
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         printf "docker: Error response from daemon: run failed.\n" >&2
         exit '"$1"' ;;
       *) exit 1 ;;
     esac'
}

# why: when docker itself fails (rc 125/126/127) the binary never ran, so
#      no frame names the refusal; a shim that only re-emits frames would
#      return that status with no record of why. Such a run is refused as
#      config_gen_run_failed carrying docker's status, docker's own message
#      is forwarded once as config_gen_stray_stderr (it is the only account
#      of the cause), the status is the answer, and the outvar stays
#      cleared.
@test "config-gen: tables refuses a docker failure with no frame as config_gen_run_failed" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _rc
  for _rc in 125 126 127; do
    cleanup_mock_dir || true
    _mock_docker_tables_run_fails "${_rc}"
    _run_cg_tables "${_wd}" layer.toml
    assert_refusal "${_rc}" config_gen_run_failed "file=layer.toml" "status=${_rc}"
    assert_logged_event config_gen_stray_stderr "file=layer.toml" \
      "docker: Error response from daemon: run failed."
    assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_stray_stderr)" 1
    assert_equal "$(_cg_tables_seen)" "[]"
  done
}

# why: unframed text can also follow the last frame (docker reporting the
#      container's exit after the binary spoke). Read with `read -d ''`,
#      those bytes carry no NUL, so the read fails at EOF and the loop
#      never sees them; dropped, docker's message vanishes. They are
#      forwarded once as config_gen_stray_stderr, the frame before them is
#      re-emitted as its own event, and nothing is called malformed.
@test "config-gen: tables forwards unframed stderr after the last frame once as config_gen_stray_stderr" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _err="${BATS_TEST_TMPDIR}/frame.err"
  printf 'D\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0\0dup key\0trailing docker text\n' > "${_err}"
  _mock_docker_tables_stderr "${_err}" 1

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 conf_toml_parse_failed "file=layer.toml" "line=3" "col=7"
  assert_logged_event config_gen_stray_stderr "file=layer.toml" "trailing docker text"
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_stray_stderr)" 1
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_diag_malformed)" 0
  assert_equal "$(_cg_tables_seen)" "[]"
}

# _mock_docker_tables_stderr <errfile> <status>
#   docker records its argv; `image inspect` answers present. `run` writes
#   the bytes of <errfile> to stderr verbatim, nothing to stdout, and
#   exits <status>: a scripted diagnostic stream.
_mock_docker_tables_stderr() {
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         cat -- '"'$1'"' >&2
         exit '"$2"' ;;
       *) exit 1 ;;
     esac'
}

# why: the binary's diagnostics are 8-field NUL frames (tag D, severity,
#      event, file, line, col, key, text; tables.go). A stream that is
#      not such a frame -- 7 fields, an 8th field cut off before its NUL,
#      a tag other than D, an event id the registry does not know -- is
#      not a diagnostic the shim can re-emit: dropping it would leave the
#      refusal unexplained, and re-emitting an unknown id makes the logger
#      refuse the body. Each one is refused as config_gen_diag_malformed
#      naming the caller's text, docker's status stays the answer, and
#      the outvar stays cleared.
@test "config-gen: tables refuses a malformed diagnostic frame with config_gen_diag_malformed" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _err="${BATS_TEST_TMPDIR}/frame.err"
  local _shape
  for _shape in seven truncated tag unregistered; do
    case "${_shape}" in
      seven) printf 'D\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0dup\0' > "${_err}" ;;
      truncated) printf 'D\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0\0dup key' > "${_err}" ;;
      tag) printf 'X\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0\0dup key\0' > "${_err}" ;;
      unregistered) printf 'D\0error\0config_gen_no_such_event_1470\0layer.toml\0003\0007\0\0dup key\0' > "${_err}" ;;
    esac
    cleanup_mock_dir || true
    _mock_docker_tables_stderr "${_err}" 1
    _run_cg_tables "${_wd}" layer.toml
    assert_refusal 1 config_gen_diag_malformed "file=layer.toml"
    assert_equal "$(_cg_tables_seen)" "[]"
  done
}

# why: docker writes its own unframed text to the same stderr as the
#      binary's frames (a platform WARNING line before the binary starts).
#      Read as a frame, that text swallows the frame's tag and the real
#      refusal is lost; dropped, docker's message vanishes. The unframed
#      bytes are forwarded once as config_gen_stray_stderr naming the
#      caller's text, the frame that follows is re-emitted as its own
#      event (conf_toml_parse_failed at line 3 col 7), no frame is called
#      malformed, docker's status stays the answer, and the outvar stays
#      cleared.
@test "config-gen: tables forwards unframed stderr once as config_gen_stray_stderr beside the frame" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _err="${BATS_TEST_TMPDIR}/frame.err"
  printf 'WARNING: The requested image platform does not match the host\nD\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0\0dup key\0' > "${_err}"
  _mock_docker_tables_stderr "${_err}" 1

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 conf_toml_parse_failed "file=layer.toml" "line=3" "col=7"
  assert_logged_event config_gen_stray_stderr "file=layer.toml" "WARNING: The requested image platform does not match the host"
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_stray_stderr)" 1
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_diag_malformed)" 0
  assert_equal "$(_cg_tables_seen)" "[]"
}

# why: a frame's file, line, col, key and text fields each land in the
#      record attribute of that name. Every field here is distinct and
#      non-empty (key `a.b`, text `dup key`), so a dropped key= or a key=
#      fed from another field shows as a missing or wrong attribute.
@test "config-gen: tables re-emits each frame field as its own attribute" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _err="${BATS_TEST_TMPDIR}/frame.err"
  printf 'D\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0a.b\0dup key\0' > "${_err}"
  _mock_docker_tables_stderr "${_err}" 1

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 conf_toml_parse_failed "file=layer.toml" "line=3" \
    "col=7" "key=a.b" "text=dup key"
  assert_equal "$(_cg_tables_seen)" "[]"
}

# why: config_gen_tables takes exactly <file> and <outvar>, and <outvar> is
#      the name of a shell variable it assigns through a nameref. A call
#      with one argument, three arguments, or an outvar that is not a bash
#      identifier (`1bad`, `a-b`) is the caller's mistake: running the
#      generator for it would assign the answer nowhere, or to a name the
#      caller did not mean. Each is refused as config_gen_usage_invalid with
#      rc 2 (the binary's own usage status, tables.go) before any docker
#      call -- no image inspect, no run.
@test "config-gen: tables refuses a malformed call with config_gen_usage_invalid and calls no docker" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  local _call
  for _call in 'layer.toml' 'layer.toml out extra' 'layer.toml 1bad' 'layer.toml a-b'; do
    _cg_reset_calls
    LOG_FORMAT=json run --separate-stderr bash -c "cd '${_wd}' || exit 9
source '${CG}'
config_gen_tables ${_call}"
    assert_refusal 2 config_gen_usage_invalid
    assert_cg_calls
  done
}

# why: <outvar> is bound by a nameref, and a nameref resolves to the
#      nearest variable of that name: one of config_gen_tables' own locals
#      before the caller's. An outvar named like a local (`_list`, `_tmp`,
#      `_rc`, `_abs`, `_dir`) would take the answer into the local and the
#      caller's variable would stay empty on rc 0. Every local of the
#      function carries the reserved prefix `_cgt_`, so no other name can
#      collide, and an outvar under that prefix (`_cgt_out` is the nameref
#      itself, a circular reference) is refused as config_gen_usage_invalid
#      with rc 2 before any docker call.
@test "config-gen: tables sets an outvar named like a local and refuses the reserved _cgt_ prefix" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b.c]\n' > "${_wd}/layer.toml"
  local _name
  for _name in _list _tmp _rc _abs _dir; do
    LOG_FORMAT=json run --separate-stderr bash -c "cd '${_wd}' || exit 9
source '${CG}'
${_name}=stale
config_gen_tables layer.toml ${_name}
rc=\$?
printf '[%s]' \"\${${_name}}\"
exit \"\${rc}\""
    assert_success
    assert_equal "${output}" "$(printf '[a\nb\nb.c\n]')"
  done
  for _name in _cgt_out _cgt_list; do
    _cg_reset_calls
    LOG_FORMAT=json run --separate-stderr bash -c "cd '${_wd}' || exit 9
source '${CG}'
config_gen_tables layer.toml ${_name}"
    assert_refusal 2 config_gen_usage_invalid
    assert_cg_calls
  done
  # Every local the function declares is under the reserved prefix, so the
  # refusal above covers every name a nameref could resolve to a local.
  run bash -c "source '${CG}'; declare -f config_gen_tables"
  assert_success
  local _locals
  _locals="$(sed -nE 's/^[[:space:]]*local[[:space:]]+(-[a-z]+[[:space:]]+)*//p' <<< "${output}" \
    | tr ' ;' '\n\n' | sed -nE 's/^([A-Za-z_][A-Za-z0-9_]*)(=.*)?$/\1/p')"
  [[ -n "${_locals}" ]] || fail "no local found in config_gen_tables: ${output}"
  run grep -v '^_cgt_' <<< "${_locals}"
  assert_output ""
}

# why: the binary can also write its whole answer and then refuse (rc 1
#      with a frame). A shim that publishes stdout unless the status is 4
#      would hand the caller a list the binary disowned. Only rc 0
#      publishes; the refusal is the binary's frame re-emitted.
@test "config-gen: tables publishes nothing when the binary writes a full list and exits 1" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b]\n' > "${_wd}/layer.toml"
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         printf "a\nb\n"
         printf "D\0error\0conf_toml_parse_failed\0layer.toml\0003\0007\0\0dup key\0" >&2
         exit 1 ;;
       *) exit 1 ;;
     esac'

  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 conf_toml_parse_failed "file=layer.toml" "line=3" "col=7"
  assert_equal "$(_cg_tables_seen)" "[]"
}

# why: a file the binary cannot parse -- a duplicate key, a syntax error,
#      bytes that are not UTF-8 -- is refused by the binary itself with
#      one conf_toml_parse_failed frame carrying the line and column it
#      reports. The shim re-emits it naming the caller's text, never the
#      in-container path /in/f, and the outvar stays cleared.
@test "config-gen: tables re-emits the binary's parse refusal naming the caller's file" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  local _case _line _col
  for _case in dup:3:7 syntax:2:5 utf8:2:5; do
    IFS=: read -r _case _line _col <<< "${_case}"
    case "${_case}" in
      dup) printf '[a]\nx = 1\nx = 2\n' > "${_wd}/layer.toml" ;;
      syntax) printf '[a]\nx = \n' > "${_wd}/layer.toml" ;;
      utf8) printf '[a]\nx = "\xff"\n' > "${_wd}/layer.toml" ;;
    esac
    _run_cg_tables "${_wd}" layer.toml
    assert_refusal 1 conf_toml_parse_failed "file=layer.toml" "line=${_line}" "col=${_col}"
    [[ "${stderr}" != */in/f* ]] || fail "the log names the in-container path: ${stderr}"
    assert_equal "$(_cg_tables_seen)" "[]"
  done
}

# why: the caller's text reaches the binary as one argv word and comes
#      back in the frame's file field; a tab in it must survive the round
#      trip to the JSON log, not be split or dropped.
@test "config-gen: tables keeps a tab in the file name intact in the refusal" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  # toml-fixture-lint: allow a duplicate key is not TOML; the parse refusal IS the assertion
  printf '[a]\nx = 1\nx = 2\n' > "${_wd}/la"$'\t'"yer.toml"

  _run_cg_tables "${_wd}" "la"$'\t'"yer.toml"
  assert_refusal 1 conf_toml_parse_failed "file=la"$'\t'"yer.toml"
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_tables_run "la"$'\t'"yer.toml"
  assert_cg_calls image run
}

# why: a name that exists but is not a regular file -- a directory, a FIFO
#      with no writer -- is refused on the host as
#      config_gen_input_not_regular naming the caller's text, before any
#      container starts: opening a FIFO with no writer for stdin would hold
#      the run (the runner's timeout turns a hang into rc 124).
@test "config-gen: tables refuses a directory or a FIFO as config_gen_input_not_regular" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}/d.toml"
  mkfifo "${_wd}/f.toml"
  local _name
  for _name in d.toml f.toml; do
    _run_cg_tables "${_wd}" "${_name}"
    assert_refusal 1 config_gen_input_not_regular "file=${_name}"
    assert_equal "$(_cg_tables_seen)" "[]"
    assert_cg_calls image
    _cg_reset_calls
  done
}

# bats test_tags=kcov-fragile
# why: a file the caller's uid cannot read is refused on the host as
#      config_gen_input_unreadable naming the caller's text, before any
#      container starts. A mode-000 file does not stop root, so the test
#      skips when the suite runs as root.
@test "config-gen: tables refuses an unreadable file as config_gen_input_unreadable" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  (($(id -u) != 0)) || skip "root reads a mode-000 file"
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  chmod 000 "${_wd}/layer.toml"

  _run_cg_tables "${_wd}" layer.toml
  chmod 600 "${_wd}/layer.toml"
  assert_refusal 1 config_gen_input_unreadable "file=layer.toml"
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_calls image
}

# why: when the binary itself is called wrongly (here the run reaches it
#      as `tables /in/f`, no --name), it exits 2 with one
#      config_gen_usage_invalid frame; the shim keeps that status and
#      re-emits the frame rather than folding it into run_failed.
@test "config-gen: tables keeps the binary's own usage refusal and rc 2" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"

  CGT_DROP_NAME=1 _run_cg_tables "${_wd}" layer.toml
  assert_refusal 2 config_gen_usage_invalid
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_run_failed)" 0
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_tables_run layer.toml
  assert_cg_calls image run
}

# why: the image resolves in the caller's shell before any run; when it
#      cannot (the build fails, or the subtree cannot name the image) the
#      shim answers 1 with resolve's own refusal and starts no container.
@test "config-gen: tables refuses with resolve's refusal and starts no container when the image cannot be provisioned" {
  _seed_cg_subtree
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n' > "${_wd}/layer.toml"
  _mock_docker fail
  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 config_gen_build_failed "path=${CG_DF}" "status=125"
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_calls image build image

  # A fresh stub: _cg_assert_recording in assert_cg_calls proves it
  # records before its empty call list is read.
  cleanup_mock_dir || true
  _cg_reset_calls
  _mock_docker present
  rm -f "${CG_DF}"
  _run_cg_tables "${_wd}" layer.toml
  assert_refusal 1 config_gen_unprovisionable "path=${CG_DF}"
  assert_equal "$(_cg_tables_seen)" "[]"
  assert_cg_calls
}

# why: the file read must be the one the kernel opens for the caller's
#      name. With `lnk -> real/sub`, `lnk/../layer.toml` is real/layer.toml
#      to the kernel (each `..` applies to the physical directory), while a
#      lexical reading drops `lnk/..` and names ./layer.toml, another file.
#      The expected answer is the kernel's own walk (`cat` of the name in
#      this test), not the shim's resolve: the outvar holds that file's
#      table list.
@test "config-gen: tables reads the file the kernel opens for a name with .. after a symlink" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}/real/sub"
  ln -s real/sub "${_wd}/lnk"
  printf '[kernel]\n' > "${_wd}/real/layer.toml"
  printf '[lexical]\n' > "${_wd}/layer.toml"
  run cat -- "${_wd}/lnk/../layer.toml"
  assert_output "[kernel]"

  _run_cg_tables "${_wd}" lnk/../layer.toml
  assert_success
  assert_equal "$(_cg_tables_seen)" "$(printf '[kernel\n]')"
  assert_cg_tables_run lnk/../layer.toml
  assert_cg_calls image run
}

# why: config_gen_tables keeps the binary's stdout and stderr in a temp
#      directory; one left behind per call would fill TMPDIR over a long
#      shell. It is removed whether the run publishes or refuses.
@test "config-gen: tables removes its temp directory on success and on refusal" {
  _seed_cg_subtree
  _mock_docker_tables_exec
  local _wd="${BATS_TEST_TMPDIR}/wd" _tmpd="${BATS_TEST_TMPDIR}/tmpd"
  mkdir -p "${_wd}" "${_tmpd}"
  printf '[a]\n' > "${_wd}/good.toml"
  # toml-fixture-lint: allow a duplicate key is not TOML; bad.toml must drive the refusal path
  printf '[a]\nx = 1\nx = 2\n' > "${_wd}/bad.toml"
  local _name
  for _name in good.toml bad.toml; do
    TMPDIR="${_tmpd}" _run_cg_tables "${_wd}" "${_name}"
    run find "${_tmpd}" -mindepth 1
    assert_output ""
  done
}

_assert_tables_user() {
  _seed_cg_subtree
  export CGT_MODE="$1" CGT_UID="$2" CGT_GID="$3"
  _mock_docker_tables_exec
  mock_cmd id 'case "$1" in
    -u) echo "${CGT_UID}" ;;
    -g) echo "${CGT_GID}" ;;
    *) exit 1 ;;
  esac'
  local _wd="${BATS_TEST_TMPDIR}/wd"
  mkdir -p "${_wd}"
  printf '[a]\n[b.c]\n' > "${_wd}/layer.toml"

  _run_cg_tables "${_wd}" layer.toml
  assert_success
  assert_output ""
  assert_equal "${stderr}" ""
  assert_equal "$(_cg_tables_seen)" "$(printf '[a\nb\nb.c\n]')"
  assert_cg_run_argv run --rm -i --user "$4" "$(_expected_tag)" tables --name layer.toml -
  if [[ "$4" == 65535:65535 ]]; then
    assert_cg_calls image run
  fi
}

@test "config-gen: tables uses 0:0 on rootless Docker with high uid and gid" {
  _assert_tables_user rootless 1000000 1000000 0:0
}

@test "config-gen: tables uses 0:0 on rootless Docker with high gid only" {
  _assert_tables_user rootless 1000 1000000 0:0
}

@test "config-gen: tables uses 0:0 on rootless Docker with high uid only" {
  _assert_tables_user rootless 1000000 1000 0:0
}

@test "config-gen: tables keeps high uid on rootful Docker" {
  _assert_tables_user rootful 1000000 1000 1000000:1000
}

@test "config-gen: tables keeps 65535:65535 without docker info on rootless Docker" {
  _assert_tables_user rootless 65535 65535 65535:65535
}

@test "config-gen: tables keeps high uid silently when docker info fails" {
  _assert_tables_user failed 1000000 1000 1000000:1000
}

@test "config-gen: tables uses 0:0 on rootless Docker with uid 65536" {
  _assert_tables_user rootless 65536 1000 0:0
}

@test "config-gen: tables uses 0:0 on rootless Docker with gid 65536" {
  _assert_tables_user rootless 1000 65536 0:0
}

@test "config-gen: tables uses 0:0 on rootless Docker with high uid under strict mode" {
  CGT_STRICT=1 _assert_tables_user rootless 1000000 1000000 0:0
}

@test "config-gen: tables keeps high uid on rootful Docker under strict mode" {
  CGT_STRICT=1 _assert_tables_user rootful 1000000 1000 1000000:1000
}

@test "config-gen: tables keeps high uid when docker info fails under strict mode" {
  CGT_STRICT=1 _assert_tables_user failed 1000000 1000 1000000:1000
}

@test "config-gen: tables keeps 1000:1000 when the caller has readonly uid gid and options" {
  export CGT_READONLY=1
  _assert_tables_user rootless 1000 1000 1000:1000
  assert_cg_calls image run
}

@test "config-gen: tables uses 0:0 for high rootless IDs when the caller has readonly uid gid and options" {
  export CGT_READONLY=1
  _assert_tables_user rootless 1000000 1000000 0:0
}
