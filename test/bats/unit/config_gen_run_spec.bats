#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "$CONFIG_GEN_BIN" ]]; then
    printf "ci_config_gen_unprovisioned: CONFIG_GEN_BIN='%s' is not executable\n" "${CONFIG_GEN_BIN:-}"
    return 1
  fi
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

usage_error() {
  local token=$1
  shift
  request 2 --layers bad.toml "$@"
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 8 ]]
  [[ "${fields[*]:0:3}" == "D error config_gen_run_usage" ]]
  [[ "${fields[7]%%usage:*}" == *"$token"* ]]
}

@test "config-gen run: rc 2 identifies usage errors before loading invalid layers" {
  printf '[deploy]\nbogus = 1\n' > bad.toml
  usage_error mystery --format nul -- mystery
  usage_error json --format json
  usage_error --format
  usage_error --format --format
  usage_error --format --format nul --format nul
  usage_error --layers --layers --format nul
  usage_error --layers --format nul --layers
  usage_error extra --format nul extra
  local flag
  for flag in --render --out-dir --facts --unknown; do
    usage_error "$flag" --format nul "$flag" value
  done
}

@test "config-gen run: rc 4 takes precedence for input and reports output failures" {
  printf '[deploy]\nbogus = 1\n' > bad.toml
  request 4 --layers valid.toml/child bad.toml --format nul
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 16 ]]
  [[ "${fields[*]:0:4}" == "D error config_gen_check_input_failed valid.toml/child" ]]
  [[ "${fields[10]}" == conf_unknown_key ]]
  local rc=0
  "$CONFIG_GEN_BIN" run --layers valid.toml --format nul > /dev/full 2> stderr || rc=$?
  [[ "$rc" == 4 ]]
  read_frames
  [[ ${#fields[@]} == 8 ]]
  [[ "${fields[*]:0:3}" == "D error config_gen_output_failed" ]]
  [[ "${fields[7]}" == *"no space left on device"* ]]
}

@test "config-gen run: rc 2 wins over a missing layer list" {
  request 2
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 8 && ${fields[2]} == config_gen_run_usage ]]
  [[ "${fields[7]%%usage:*}" == *--format* ]]
  request 2 --format nul -- mystery
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 8 && ${fields[2]} == config_gen_run_usage ]]
  [[ "${fields[7]}" == *mystery* ]]
}

@test "config-gen run: an unreadable layer after a refused one still gives rc 4" {
  printf '[deploy]\nbogus = 1\n' > bad.toml
  request 4 --layers bad.toml valid.toml/child --format nul
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 16 ]]
  [[ "${fields[*]:0:7}" == "D error conf_unknown_key bad.toml 2 1 deploy.bogus" ]]
  [[ "${fields[*]:8:4}" == "D error config_gen_check_input_failed valid.toml/child" ]]
}

@test "config-gen run: closed stdout pipe gives rc 4 and one output failure frame" {
  local rc=0
  exec 9> >(true)
  wait "$!"
  "$CONFIG_GEN_BIN" run --layers valid.toml --format nul >&9 2> stderr || rc=$?
  exec 9>&-
  printf 'rc=%s stderr bytes=%s\n' "$rc" "$(wc -c < stderr)"
  [[ "$rc" == 4 ]]
  read_frames
  [[ ${#fields[@]} == 8 ]]
  [[ "${fields[*]:0:3}" == "D error config_gen_output_failed" ]]
  [[ "${fields[7]}" == *"broken pipe"* ]]
}

@test "config-gen run: closed stderr pipe gives rc 4 on a usage error" {
  local rc=0
  exec 9> >(true)
  wait "$!"
  "$CONFIG_GEN_BIN" run --format json > stdout 2>&9 || rc=$?
  exec 9>&-
  printf 'rc=%s\n' "$rc"
  [[ "$rc" == 4 ]]
  [[ ! -s stdout ]]
}

usage_text() {
  request 2 "$@"
  [[ ! -s stdout ]]
  read_frames
  [[ ${#fields[@]} == 8 && ${fields[2]} == config_gen_run_usage ]]
  printf 'display: %s\n' "${fields[7]}"
  [[ "${fields[7]}" == *"; usage: config-gen run --layers <path>... --format nul [-- <query>...]" ]]
}

@test "config-gen run: every usage error display ends with the command usage" {
  usage_text
  usage_text --format
  usage_text --format json
  usage_text --format nul --layers
  usage_text --format nul extra
  usage_text --format nul -- mystery
}
