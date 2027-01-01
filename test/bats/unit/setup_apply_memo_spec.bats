#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir
  mock_config_gen_docker
  work="$BATS_TEST_TMPDIR"
  mkdir "$work/repo" "$work/tmp" "$work/shim"
  cp /source/dist/setup.toml "$work/repo/setup.toml"
  apply=(env --default-signal=INT TMPDIR="$work/tmp" LOG_FORMAT=json
    PATH="$work/shim:$PATH" bash /source/dist/script/docker/wrapper/setup.sh
    apply --base-path "$work/repo" -q)
  run "${apply[@]}"
  assert_success
  [[ -f "$work/repo/.env.generated" ]]
  assert_clean
}

wait_for_apply() {
  local i
  for ((i=0; i<$1; i++)); do
    kill -0 "$apply_pid" 2>/dev/null || return 0
    sleep 0.1
  done
  return 1
}

teardown() {
  if [[ -n ${apply_pid:-} ]]; then
    touch "$work/resume"
    kill -TERM "$apply_pid" 2>/dev/null || true
    wait_for_apply 50 || kill -KILL "$apply_pid" 2>/dev/null || true
    wait "$apply_pid" || true
  fi
  cleanup_mock_dir
}

assert_clean() {
  run find "$work/tmp" -mindepth 1
  assert_success
  assert_output ''
}

trace_merges() {
  export REAL_BRIDGE MEMO_TRACE="$work"
  REAL_BRIDGE="$(command -v toml-bridge)"
  cat > "$work/shim/toml-bridge" <<'SH'
#!/usr/bin/env bash
if [[ $1 == --merge ]]; then
  printf '%s\n' "$*" >> "$MEMO_TRACE/merges"
  if [[ ${PAUSE_MERGE:-} == 1 && $(wc -l < "$MEMO_TRACE/merges") == 2 ]]; then
    touch "$MEMO_TRACE/ready"
    for ((i=0; i<200; i++)); do
      [[ -f "$MEMO_TRACE/resume" ]] && break
      sleep 0.05
    done
  fi
fi
exec "$REAL_BRIDGE" "$@"
SH
  chmod +x "$work/shim/toml-bridge"
}

@test "apply with an existing generated env leaves no memo files or spurious warning on repeated runs" {
  local i
  for i in 1 2; do
    run "${apply[@]}"
    assert_success
    refute_output --partial conf_memo_unwritable
    assert_clean
  done
}

@test "apply with an existing generated env merges each layer set only once" {
  trace_merges
  run "${apply[@]}"
  assert_success
  [[ -s "$work/merges" ]]
  run sort -u "$work/merges"
  assert_success
  [[ ${#lines[@]} -eq $(wc -l < "$work/merges") ]]
}

@test "apply cleans up its memo files when an unknown configuration table causes failure" {
  printf '\n[nosuch]\na=1\n' >> "$work/repo/setup.toml"
  run "${apply[@]}"
  assert_failure
  assert_clean
}

interrupt_apply() {
  local signal=$1 expected=$2 i rc=0 memo
  trace_merges
  PAUSE_MERGE=1 "${apply[@]}" > "$work/output" 2>&1 3>&- &
  apply_pid=$!
  for ((i=0; i<600; i++)); do
    [[ -f "$work/ready" ]] && break
    kill -0 "$apply_pid"
    sleep 0.05
  done
  [[ -f "$work/ready" ]]
  memo="$(find "$work/tmp" -mindepth 1 -maxdepth 1 -type d)"
  [[ -d "$memo" ]]
  [[ -n $(find "$memo" -type f -size +0c) ]]
  touch "$memo.warned"
  kill -s "$signal" "$apply_pid"
  touch "$work/resume"
  wait_for_apply 300
  wait "$apply_pid" || rc=$?
  apply_pid=''
  [[ $rc -eq $expected ]]
  assert_clean
}

@test "apply_int removes memo and warning flag and exits 130" {
  interrupt_apply INT 130
}

@test "apply_term removes memo and warning flag and exits 143" {
  interrupt_apply TERM 143
}

@test "two applies in one shell clean up after each return and preserve existing files" {
  touch "$work/tmp/keep"
  run env TMPDIR="$work/tmp" bash -ec '
    source /source/dist/script/docker/wrapper/setup.sh
    for i in 1 2; do
      _setup_apply --base-path "$1" -q
      entries=$(find "$TMPDIR" -mindepth 1)
      [[ "$entries" == "$TMPDIR/keep" && -f "$TMPDIR/keep" ]]
    done
    echo both-returned
  ' bash "$work/repo"
  assert_success
  assert_line both-returned
  [[ -f "$work/tmp/keep" ]]
}

abort_apply() {
  run env TMPDIR="$work/tmp" bash -ec '
    source /source/dist/script/docker/wrapper/setup.sh
    mode=$2
    _announce_template_default_fallback() {
      memo=$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -type d)
      [[ -d "$memo" ]] || exit 90
      touch "$memo.warned"
      if [[ $mode == exit ]]; then
        exit 41
      fi
      return 42
    }
    _setup_apply --base-path "$1" -q
  ' bash "$work/repo" "$1"
  assert_failure "$2"
  assert_clean
}

@test "apply cleans memo and warning flag on explicit exit and preserves status" {
  abort_apply exit 41
}

@test "apply cleans memo and warning flag on errexit and preserves status" {
  abort_apply errexit 42
}

@test "apply_memo_env ignores a foreign or empty cleanup path in the generated env" {
  local other="$work/other" key=_SETUP_APPLY_MEMO_DIR
  mkdir "$other" "$work/empty"
  touch "$other/keep"
  printf '\n%s=%s\n' "$key" "$other" >> "$work/repo/.env.generated"
  run "${apply[@]}"
  assert_success

  printf '\n%s=\n' "$key" >> "$work/repo/.env.generated"
  run env TMPDIR="$work/empty" bash /source/dist/script/docker/wrapper/setup.sh \
    apply --base-path "$work/repo" -q
  assert_success

  run find "$work/tmp" "$work/empty" -mindepth 1
  assert_success
  [[ -f "$other/keep" ]] || echo 'foreign file missing'
  assert_output ''
  [[ -d "$other" && -f "$other/keep" ]]
}

@test "apply removes only its own memo when TMPDIR contains a space and a quote" {
  local dir="$work/keep it's"
  mkdir "$dir"
  touch "$work/keep"
  run env TMPDIR="$dir" bash /source/dist/script/docker/wrapper/setup.sh \
    apply --base-path "$work/repo" -q
  assert_success
  [[ -f "$work/keep" ]]
  run find "$dir" -mindepth 1
  assert_success
  assert_output ''
}

apply_with_memo_mktemp() {
  run env TMPDIR="$work/tmp" bash -ec '
    source /source/dist/script/docker/wrapper/setup.sh
    cd "$1/repo"
    marker="$1/intercepted"
    foreign_dir=$2
    mktemp() {
      if [[ ${FUNCNAME[1]} == _setup_apply && $# == 1 && $1 == -d && ! -e "$marker" ]]; then
        touch "$marker"
        [[ -n "$foreign_dir" ]] || return 0
        echo "$foreign_dir"
        return 1
      fi
      command mktemp "$@"
    }
    _setup_apply --base-path "$PWD" -q
  ' bash "$work" "$1"
  [[ -f "$work/intercepted" ]]
  assert_success
}

@test "apply preserves an existing .warned when memo mktemp succeeds without output" {
  printf 'keep\n' > "$work/expected"
  cp "$work/expected" "$work/repo/.warned"
  apply_with_memo_mktemp ""
  [[ -f "$work/repo/.warned" ]]
  cmp "$work/expected" "$work/repo/.warned"
}

@test "apply leaves a foreign directory empty when memo mktemp prints its path and fails" {
  mkdir "$work/foreign"
  [[ -w "$work/foreign" ]]
  apply_with_memo_mktemp "$work/foreign"
  [[ -d "$work/foreign" ]]
  run find "$work/foreign" -mindepth 1
  assert_success
  assert_output ''
}
