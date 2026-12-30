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

teardown() {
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
