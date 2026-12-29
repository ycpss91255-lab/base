#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  export LOG_FORMAT=text
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/project_reclaim.sh
  CTX="${BATS_TEST_TMPDIR}/ctx"
  DF="${BATS_TEST_TMPDIR}/Dockerfile"
  create_mock_dir
  export TMPDIR="${BATS_TEST_TMPDIR}/tmp"
  mkdir -p "${CTX}/d" "${TMPDIR}"
  printf 'FROM scratch\nCOPY d /d\n' > "${DF}"
}

teardown() {
  cleanup_mock_dir
}

_files() {
  local _i
  rm -rf "${CTX}/d"
  mkdir "${CTX}/d"
  for (( _i = 0; _i < ${1}; _i++ )); do
    printf 'content %s\n' "${_i}" > "${CTX}/d/f${_i}"
  done
}

_odd_names() {
  mkdir -p "${CTX}/d/sub/deep" "${CTX}/d/emptydir"
  : > "${CTX}/d/empty"
  printf 'no newline' > "${CTX}/d/nonl"
  printf '\n\n\n' > "${CTX}/d/only newlines"
  printf 'dash' > "${CTX}/d/-n"
  printf 'hidden' > "${CTX}/d/.hidden"
  printf 'quotes' > "${CTX}/d/q\"'\$x;*?[a]"
  printf 'format' > "${CTX}/d/%s\\n"
  printf 'utf8' > "${CTX}/d/中文"
  printf 'tab' > "${CTX}/d/a"$'\t'"b"
  printf 'not utf8' > "${CTX}/d/"$'\377\376'
  printf 'deep' > "${CTX}/d/sub/deep/f"
  python3 -c 'import sys; open(sys.argv[1], "wb").write(bytes(range(256)) * 600)' "${CTX}/d/bytes"
  ln -s nonl "${CTX}/d/link"
  ln -s ../../bytes "${CTX}/d/sub/deep/uplink"
  ln -s sub "${CTX}/d/dirlink"
  ln -s nowhere "${CTX}/d/dangling"
}

_reference_digest() {
  _reclaim_tool_context_files "${CTX}" d > "${BATS_TEST_TMPDIR}/list"
  python3 - "${DF}" "${CTX}" "${BATS_TEST_TMPDIR}/list" "${1:-1}" <<'PY'
import hashlib, os, sys
df, ctx, listing, times = sys.argv[1:]
h = hashlib.sha256(open(df, "rb").read())
names = open(listing, "rb").read().split(b"\n")[:-1] * int(times)
for n in names:
    h.update(b"\0" + n + b"\0" + open(os.path.join(os.fsencode(ctx), n), "rb").read())
print(h.hexdigest())
PY
}

_assert_reference() {
  local _want
  _want="$(_reference_digest "${1:-1}")"
  [[ "${_want}" =~ ^[0-9a-f]{64}$ ]] || fail "no reference digest: ${_want}"
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  assert_output "${_want}"
  [[ -z "${stderr}" ]] || fail "unexpected stderr: ${stderr}"
  run ls -A "${TMPDIR}"
  assert_output ""
}

_count_cat() {
  export CAT_RUNS="${MOCK_DIR}/cat.runs"
  mock_cmd cat "echo run >> \"\${CAT_RUNS}\"
exec $(command -v cat) \"\$@\""
}

@test "tool image digest: 600 context files start at most 10 cat processes (base#2783)" {
  _files 600
  _count_cat
  run _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  local _runs
  _runs="$(wc -l < "${CAT_RUNS}")"
  (( _runs >= 1 && _runs <= 10 )) || fail "cat ran ${_runs} times for 600 files"
}

@test "tool image digest: equals the reference byte stream for odd names, bytes and symlinks (base#2783)" {
  _odd_names
  _assert_reference
}

@test "tool image digest: a path COPYed twice enters the stream twice (base#2783)" {
  _odd_names
  printf 'COPY d /again\n' >> "${DF}"
  _assert_reference 2
}

@test "tool image digest: equals the reference at every batch edge (base#2783)" {
  local _n
  for _n in 0 1 127 128 129 255 256 257; do
    _files "${_n}"
    _assert_reference
  done
}

@test "tool image digest: equals the reference when no temporary directory can be made (base#2783)" {
  _odd_names
  local _want
  _want="$(_reference_digest)"
  TMPDIR="${BATS_TEST_TMPDIR}/absent" run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  assert_output "${_want}"
}

@test "tool image digest: equals the reference when the temporary directory is full (base#2783)" {
  _files 200
  local _want
  _want="$(_reference_digest)"
  mock_cmd mktemp "_d=\"\$($(command -v mktemp) \"\$@\")\"; ln -s /dev/full \"\${_d}/3\"; printf '%s\n' \"\${_d}\""
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  assert_output "${_want}"
}

@test "tool image digest: a file that disappears before it is read is refused by name (base#2783)" {
  local _tmp
  for _tmp in "${TMPDIR}" "${BATS_TEST_TMPDIR}/absent"; do
    _files 200
    mock_cmd cat "rm -f '${CTX}/d/f150'
exec $(PATH="${PATH#"${MOCK_DIR}:"}" command -v cat) \"\$@\""
    TMPDIR="${_tmp}" run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
    assert_failure
    [[ "${stderr}" == *"${CTX}/d/f150 is COPYed from the build context but its bytes could not be read"* ]] \
      || fail "the missing file is not named: ${stderr}"
    assert_equal "$(grep -c 'could not be read' <<< "${stderr}")" 1
  done
  run ls -A "${TMPDIR}"
  assert_output ""
}

@test "tool image digest: a name holding a newline is refused, not hashed as two names (base#2783)" {
  printf 'x' > "${CTX}/d/one"$'\n'"two"
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_failure
  [[ "${stderr}" == *"${CTX}/d/one is COPYed from the build context but its bytes could not be read"* ]] \
    || fail "the refusal does not name the path: ${stderr}"
}

@test "tool image digest: a file missing during the batch read and back right after is still refused by name (base#2783)" {
  _files 200
  local _cat
  _cat="$(command -v cat)"
  mock_cmd cat "[ \"\$#\" -gt 3 ] || exec ${_cat} \"\$@\"
mv '${CTX}/d/f150' '${BATS_TEST_TMPDIR}/away'
${_cat} \"\$@\"
_rc=\$?
mv '${BATS_TEST_TMPDIR}/away' '${CTX}/d/f150'
exit \"\${_rc}\""
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_failure
  [[ "${stderr}" == *"${CTX}/d/f150"*"could be read again right after"* ]] \
    || fail "the refusal does not name the file: ${stderr}"
  assert_equal "$(grep -c 'could be read again right after' <<< "${stderr}")" 1
  [[ "${stderr}" != *"is COPYed from the build context"* ]] || fail "a readable file is called unreadable: ${stderr}"
}

@test "tool image digest: a file missing only while the last partial batch is read is refused by name and leaves no files behind (base#2783)" {
  _files 200
  assert_equal "$(_reclaim_tool_context_files "${CTX}" d | tail -n 1)" d/f99
  local _cat
  _cat="$(command -v cat)"
  mock_cmd cat "[ \"\$#\" -gt 3 ] || exec ${_cat} \"\$@\"
mv '${CTX}/d/f99' '${BATS_TEST_TMPDIR}/away'
${_cat} \"\$@\"
_rc=\$?
mv '${BATS_TEST_TMPDIR}/away' '${CTX}/d/f99'
exit \"\${_rc}\""
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_failure
  [[ "${stderr}" == *"${CTX}/d/f99"*"could be read again right after"* ]] \
    || fail "the refusal does not name the file: ${stderr}"
  assert_equal "$(grep -c 'could be read again right after' <<< "${stderr}")" 1
  run ls -A "${TMPDIR}"
  assert_output ""
}

@test "tool image digest: a fixed input keeps its fixed digest (base#2783)" {
  mkdir "${CTX}/d/sub"
  printf 'last\n' > "${CTX}/z"
  printf 'upper' > "${CTX}/d/B"
  printf 'lower\n' > "${CTX}/d/a"
  : > "${CTX}/d/sub/x"
  printf 'FROM scratch\nCOPY z /z\nCOPY d /d\n' > "${DF}"
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  assert_output "06e1e7b393b8d6c9762d4e807c23205b18025f696791803221b511269093e5cb"
}

@test "tool image digest: a file that exists but cannot be read is refused by name (base#2783)" {
  local _tmp
  _files 3
  ln -s /proc/self/mem "${CTX}/d/f1x"
  [[ -f "${CTX}/d/f1x" ]] || fail "the fixture is not a regular file"
  run cat "${CTX}/d/f1x"
  assert_failure
  for _tmp in "${TMPDIR}" "${BATS_TEST_TMPDIR}/absent"; do
    TMPDIR="${_tmp}" run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
    assert_failure
    [[ "${stderr}" == *"${CTX}/d/f1x is COPYed from the build context but its bytes could not be read"* ]] \
      || fail "the unreadable file is not named: ${stderr}"
    assert_equal "$(grep -c 'could not be read' <<< "${stderr}")" 1
  done
  run ls -A "${TMPDIR}"
  assert_output ""
}

@test "tool image digest: a full temporary directory leaves no files and no messages behind (base#2783)" {
  _files 200
  mock_cmd mktemp "_d=\"\$($(command -v mktemp) \"\$@\")\"; ln -s /dev/full \"\${_d}/3\"; printf '%s\n' \"\${_d}\""
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_success
  [[ -z "${stderr}" ]] || fail "unexpected stderr: ${stderr}"
  run ls -A "${TMPDIR}"
  assert_output ""
}

@test "tool image digest: a file list redirection failure exits non-zero and leaves no temp dir (base#2783)" {
  local _long_dir _i
  _long_dir="${CTX}/d/$(printf '%0180d' 0)"
  mkdir -p "${_long_dir}"
  for (( _i = 0; _i < 800; _i++ )); do
    : > "${_long_dir}/f${_i}"
  done
  run --separate-stderr bash -c '
    source /source/dist/script/docker/lib/project_reclaim.sh
    trap "" XFSZ
    ulimit -f 1
    _reclaim_tool_dockerfile_hash "$1" "$2"
  ' _ "${DF}" "${CTX}"
  assert_failure
  run ls -A "${TMPDIR}"
  assert_output ""
}

_assert_signal_cleanup() {
  local _sig="${1}" _want_rc="${2}" _mode _cat _marker _trap_out _pid _rc _i
  _files 3
  _cat="$(command -v cat)"
  for _mode in hash stream; do
    _marker="${BATS_TEST_TMPDIR}/ready-${_sig}-${_mode}"
    _trap_out="${BATS_TEST_TMPDIR}/trap-${_sig}-${_mode}"
    rm -f "${_marker}" "${_trap_out}"
    mock_cmd cat "[ \"\$#\" -gt 3 ] || exec ${_cat} \"\$@\"
: > '${_marker}'
exec sleep 30"
    set -m
    env --default-signal=INT \
      TRAP_OUT="${_trap_out}" PATH="${PATH}" TMPDIR="${TMPDIR}" LOG_FORMAT=text \
      bash -c '
        source /source/dist/script/docker/lib/project_reclaim.sh
        trap "printf CALLER_EXIT > \"\$TRAP_OUT\"" EXIT
        if [[ "$1" == hash ]]; then
          _reclaim_tool_dockerfile_hash "$2" "$3"
        else
          _reclaim_tool_digest_stream "$2" "$3" "$(printf "d/f0\nd/f1\nd/f2\n")"
        fi
      ' _ "${_mode}" "${DF}" "${CTX}" > /dev/null 2>&1 &
    _pid=$!
    set +m
    for (( _i = 0; _i < 100; _i++ )); do
      [[ -e "${_marker}" ]] && break
      sleep 0.1
    done
    [[ -e "${_marker}" ]] || { kill -KILL -- -"${_pid}" 2>/dev/null || true; fail "batch cat never started (${_sig} ${_mode})"; }
    [[ -n "$(ls -A "${TMPDIR}")" ]] || { kill -KILL -- -"${_pid}" 2>/dev/null || true; fail "expected temp dir before ${_sig} (${_mode})"; }
    kill -s "${_sig}" -- -"${_pid}"
    _rc=0
    wait "${_pid}" || _rc=$?
    for (( _i = 0; _i < 100; _i++ )); do
      kill -0 -- -"${_pid}" 2>/dev/null || break
      sleep 0.1
    done
    assert_equal "${_rc}" "${_want_rc}"
    assert_equal "$("${_cat}" "${_trap_out}" 2>/dev/null || true)" "CALLER_EXIT"
    run ls -A "${TMPDIR}"
    assert_output ""
  done
  rm -f "${MOCK_DIR}/cat"
}

_assert_caller_traps_preserved() {
  _files 3
  run --separate-stderr env --default-signal=INT bash -c '
    source /source/dist/script/docker/lib/project_reclaim.sh
    trap "echo CALLER_EXIT" EXIT
    trap "echo CALLER_INT" INT
    trap "echo CALLER_TERM" TERM
    _before="$(trap -p EXIT INT TERM)"
    _reclaim_tool_digest_stream "$1" "$2" "$(printf "d/f0\nd/f1\n")" > /dev/null
    [[ "$(trap -p EXIT INT TERM)" == "${_before}" ]] || { echo "TRAPS_CHANGED_OK"; exit 1; }
    _reclaim_tool_digest_stream "$1" "$2" "d/missing" > /dev/null 2>&1 || true
    [[ "$(trap -p EXIT INT TERM)" == "${_before}" ]] || { echo "TRAPS_CHANGED_ERR"; exit 1; }
    echo "TRAPS_OK"
  ' _ "${DF}" "${CTX}"
  assert_success
  assert_output --partial "TRAPS_OK"
  assert_equal "$(grep -c '^CALLER_EXIT$' <<< "${output}")" 1
  run --separate-stderr env --default-signal=INT bash -c '
    source /source/dist/script/docker/lib/project_reclaim.sh
    _reclaim_tool_digest_stream "$1" "$2" "$(printf "d/f0\nd/f1\n")" > /dev/null
    printf "TRAP=[%s]\n" "$(trap -p EXIT INT TERM)"
  ' _ "${DF}" "${CTX}"
  assert_success
  assert_output "TRAP=[]"
}

@test "tool image digest: SIGINT mid-digest exits 130, removes temp dir and preserves caller traps (base#2783)" {
  _assert_signal_cleanup INT 130
  _assert_caller_traps_preserved
}

@test "tool image digest: SIGTERM mid-digest exits 143, removes temp dir and preserves caller traps (base#2783)" {
  _assert_signal_cleanup TERM 143
  _assert_caller_traps_preserved
}

@test "tool image digest: persistently unreadable files keep the filename and cat error reason (base#2783)" {
  _files 200
  mock_cmd cat "rm -f '${CTX}/d/f150'
exec $(PATH="${PATH#"${MOCK_DIR}:"}" command -v cat) \"\$@\""
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_failure
  [[ "${stderr}" == *"${CTX}/d/f150 is COPYed from the build context but its bytes could not be read"* ]] \
    || fail "the missing file is not named: ${stderr}"
  [[ "${stderr}" == *"No such file or directory"* ]] \
    || fail "cat error reason for missing file was dropped: ${stderr}"
  rm -f "${MOCK_DIR}/cat"
  _files 3
  ln -s /proc/self/mem "${CTX}/d/f1x"
  local _cat_err _reason
  _cat_err="$(cat "${CTX}/d/f1x" 2>&1 || true)"
  _reason="${_cat_err##*: }"
  [[ -n "${_reason}" ]] || fail "cat produced no error reason for ${CTX}/d/f1x"
  run --separate-stderr _reclaim_tool_dockerfile_hash "${DF}" "${CTX}"
  assert_failure
  [[ "${stderr}" == *"${CTX}/d/f1x is COPYed from the build context but its bytes could not be read"* ]] \
    || fail "the unreadable file is not named: ${stderr}"
  [[ "${stderr}" == *"${_reason}"* ]] \
    || fail "cat error reason (${_reason}) was dropped: ${stderr}"
  run ls -A "${TMPDIR}"
  assert_output ""
}

_assert_caller_handler_decides() {
  local _sig="${1}" _mode _cat _marker _calls _pid _rc _i
  _files 3
  _cat="$(command -v cat)"
  for _mode in hash stream; do
    _marker="${BATS_TEST_TMPDIR}/handler-ready-${_sig}-${_mode}"
    _calls="${BATS_TEST_TMPDIR}/handler-calls-${_sig}-${_mode}"
    mock_cmd cat "[ \"\$#\" -gt 3 ] || exec ${_cat} \"\$@\"
: > '${_marker}'
exec sleep 30"
    set -m
    env --default-signal=INT CALLS="${_calls}" \
      bash -c '
        source /source/dist/script/docker/lib/project_reclaim.sh
        trap "echo HANDLER >> \"\$CALLS\"; exit 7" "$4"
        trap "echo EXIT >> \"\$CALLS\"" EXIT
        if [[ "$1" == hash ]]; then
          _reclaim_tool_dockerfile_hash "$2" "$3"
        else
          _reclaim_tool_digest_stream "$2" "$3" "$(printf "d/f0\nd/f1\nd/f2\n")"
        fi
      ' _ "${_mode}" "${DF}" "${CTX}" "${_sig}" > /dev/null 2>&1 &
    _pid=$!
    set +m
    for (( _i = 0; _i < 100; _i++ )); do
      [[ -e "${_marker}" ]] && break
      sleep 0.1
    done
    [[ -e "${_marker}" ]] || { kill -KILL -- -"${_pid}" 2>/dev/null || true; fail "batch cat never started (${_sig} ${_mode})"; }
    kill -s "${_sig}" -- -"${_pid}"
    _rc=0
    wait "${_pid}" || _rc=$?
    for (( _i = 0; _i < 100; _i++ )); do
      kill -0 -- -"${_pid}" 2>/dev/null || break
      sleep 0.1
    done
    assert_equal "${_mode}: $("${_cat}" "${_calls}" 2>/dev/null || true)" "${_mode}: HANDLER"$'\n'"EXIT"
    assert_equal "${_mode}: ${_rc}" "${_mode}: 7"
    run ls -A "${TMPDIR}"
    assert_output ""
  done
}

@test "tool image digest: a caller's own INT handler still decides the exit and no temp dir is left (base#2783)" {
  _assert_caller_handler_decides INT
}

@test "tool image digest: a caller's own TERM handler still decides the exit and no temp dir is left (base#2783)" {
  _assert_caller_handler_decides TERM
}
