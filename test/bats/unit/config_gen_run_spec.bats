#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  [[ -x "${CONFIG_GEN_BIN:-}" ]]
  cd "$BATS_TEST_TMPDIR"
  printf '[deploy]\ngpu_runtime = "off"\n' > valid.toml
}

request() {
  local expected=$1 rc=0
  shift
  "$CONFIG_GEN_BIN" run "$@" > stdout 2> stderr || rc=$?
  if [[ "$rc" != "$expected" ]]; then
    printf 'expected %s, got %s\n' "$expected" "$rc"
    return 1
  fi
}

@test "config-gen run: zero queries publish a complete response in either flag order" {
  printf 'CG1\0END\0000\0' > expected
  request 0 --layers valid.toml --format nul
  cmp expected stdout
  [[ ! -s stderr ]]
  request 0 --format nul --layers valid.toml --
  cmp expected stdout
  [[ ! -s stderr ]]
}

read_frames() {
  mapfile -d '' -t fields < stderr
  printf '%s\0' "${fields[@]}" > rebuilt
  cmp rebuilt stderr
}

@test "config-gen run: rc 1 reports both layer refusals with source locations" {
  printf '[security]\nprivileged = "yes"\n' > type.toml
  printf '[deploy]\ngpu_cuont = 1\n' > key.toml
  request 1 --layers type.toml key.toml --format nul
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 16 ]]
  [[ "${fields[*]:0:7}" == "D error conf_value_type_refused type.toml 2 1 security.privileged" ]]
  [[ "${fields[*]:8:7}" == "D error conf_unknown_key key.toml 2 1 deploy.gpu_cuont" ]]
  request 1 --format nul
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 8 && ${fields[2]} == merge_no_files ]]
}
