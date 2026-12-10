#!/usr/bin/env bats

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/_lib.sh
  _die() { local _ev="${1}"; shift; _log_err ci "${_ev}" "display=$*"; return 1; }
  # shellcheck disable=SC1091
  source /source/script/test/drivers/exec_stderr_null.sh
  SCRATCH="$(mktemp -d)"
  mkdir -p "${SCRATCH}/dist" "${SCRATCH}/script"
  REPO_ROOT="${SCRATCH}"
}

teardown() {
  [[ -n "${SCRATCH:-}" ]] && rm -rf "${SCRATCH}"
}

_judge() {
  printf '%s\n' '#!/usr/bin/env bash' "$1" > "${SCRATCH}/dist/x.sh"
  run _run_exec_stderr_null
}

@test "_run_exec_stderr_null: FAILS on every spelling that silences the shell (base#2758)" {
  local _line
  local -a _cases=()
  mapfile -t _cases <<'L'
exec {_fd}>&- 2>/dev/null || true
exec 3>&- 2>/dev/null
exec 2>/dev/null 3>&-
exec 2> /dev/null {_fd}<&-
exec 9>"${lock}" 2>/dev/null
exec 9>>"${dir}/a b.lock" 2>>/dev/null
exec 9<>'lock' 2>/dev/null
exec 9>lock 2>"/dev/null"
exec 9>lock 2>'/dev/null'
exec 9>lock 2>|/dev/null
exec >out 2>/dev/null
exec > >(tee log) 2>/dev/null
  exec 9>lock 2>/dev/null
if ! exec 9>lock 2>/dev/null; then return 1; fi
if true; then exec 9>lock 2>/dev/null; fi
for f in a; do exec 9>lock 2>/dev/null; done
{ exec 9>&- 2>/dev/null; }
[[ -n "${fd}" ]] && exec 9>&- 2>/dev/null
true;exec 9>&- 2>/dev/null
exec 9>&- 2>/dev/null # quiet
exec 3>&1; exec 9>&- 2>/dev/null
exec 2>/dev/null; exec 9>&- 2>/dev/null
L
  for _line in "${_cases[@]}"; do
    _judge "${_line}"
    assert_failure
    assert_line "dist/x.sh:2: ${_line}"
  done
}

@test "_run_exec_stderr_null: FAILS on a redirection split by a backslash, naming the first line (base#2758)" {
  _judge $'exec 9>&- \\\n  2>/dev/null'
  assert_failure
  assert_line --partial "dist/x.sh:2: "
}

@test "_run_exec_stderr_null: FAILS on a statement whose continuation ends the file (base#2758)" {
  printf 'exec 8>&- 2>/dev/null \\\n' > "${SCRATCH}/dist/a.sh"
  printf 'exec 9>&- 2>/dev/null \\\n' > "${SCRATCH}/dist/b.sh"
  run _run_exec_stderr_null
  assert_failure
  assert_line --partial "dist/a.sh:1: exec 8>&-"
  assert_line --partial "dist/b.sh:1: exec 9>&-"
}

@test "_run_exec_stderr_null: PASSES forms that do not silence the shell by accident (base#2758)" {
  local _line
  local -a _cases=()
  mapfile -t _cases <<'L'
{ exec {_fd}>&-; } 2>/dev/null || true
exec 2>/dev/null
exec 3>&1 1>&2
exec 3>&2 2>/dev/null
exec 9>lock 2>errors.log
exec 9>lock 2>/dev/nullx
exec 9>lock 12>/dev/null
exec 9>lock; true 2>/dev/null
exec 1>&- 2>&1
exec docker ps 9>&- 2>/dev/null
exec 9>&- docker 2>/dev/null
docker exec 9>&- 2>/dev/null
my-exec 9>&- 2>/dev/null
# exec 9>&- 2>/dev/null
# note; exec 9>&- 2>/dev/null
L
  for _line in "${_cases[@]}"; do
    _judge "${_line}"
    assert_success
  done
}

@test "_run_exec_stderr_null: scans script/ and counts each offending file (base#2758)" {
  mkdir -p "${SCRATCH}/script/ci"
  printf 'exec 3>&- 2>/dev/null\n' > "${SCRATCH}/script/ci/a.sh"
  printf 'true\nexec 4>&- 2>/dev/null' > "${SCRATCH}/dist/b.sh"
  printf 'exec 5>&- 2>/dev/null\n' > "${SCRATCH}/dist/c.txt"
  run _run_exec_stderr_null
  assert_failure
  assert_line "script/ci/a.sh:1: exec 3>&- 2>/dev/null"
  assert_line "dist/b.sh:2: exec 4>&- 2>/dev/null"
  refute_output --partial "c.txt"
  assert_output --partial "2 "
  assert_output --partial "{ exec {fd}>&-; } 2>/dev/null"
}

@test "_run_exec_stderr_null: FAILS when a scan root is missing (base#2758)" {
  local _root
  for _root in dist script; do
    mv "${SCRATCH}/${_root}" "${SCRATCH}/gone"
    run _run_exec_stderr_null
    assert_failure
    assert_output --partial "'${_root}/'"
    mv "${SCRATCH}/gone" "${SCRATCH}/${_root}"
  done
}

@test "_run_exec_stderr_null: FAILS when there is no script to check (base#2758)" {
  run _run_exec_stderr_null
  assert_failure
  assert_output --partial "nothing was checked"
}

@test "_run_exec_stderr_null: FAILS when the scan itself fails (base#2758)" {
  awk() { return 2; }
  _judge 'true'
  assert_failure
  assert_output --partial "awk failed"
}

@test "_run_exec_stderr_null: PASSES against the live tree (base#2758)" {
  REPO_ROOT=/source
  run _run_exec_stderr_null
  assert_success
}

@test "lint exec-stderr-null is dispatched from both flags (base#2758)" {
  run /source/script/test/test.sh --lint-group-members 1/1
  assert_success
  assert_line "exec-stderr-null"
  run code_grep -c -- '--exec-stderr-null' /source/script/test/test.sh
  assert_success
  assert [ "${output}" -ge 2 ]
}
