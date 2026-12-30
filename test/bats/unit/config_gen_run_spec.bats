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
