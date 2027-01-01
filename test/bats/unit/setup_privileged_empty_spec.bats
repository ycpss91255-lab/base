#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_apply_privileged() {
  printf '[security]\n%s\n["stage:headless"]\n"network.mode" = "host"\n%s\n' \
    "$1" "${2-}" > "$TEMP_DIR/setup.toml"
  printf 'FROM ubuntu AS devel\nFROM devel AS headless\n' > "$TEMP_DIR/Dockerfile"
  run main apply --base-path "$TEMP_DIR" --lang "${3-en}"
  assert_success
}

_assert_inherited() {
  refute_output --partial 'privileged'
  run grep '^PRIVILEGED=' "$TEMP_DIR/.env.generated"
  assert_output "PRIVILEGED=$1"
  run grep '^[ ]*privileged:' "$TEMP_DIR/compose.yaml"
  assert_output $'    privileged: ${PRIVILEGED}\n    privileged: ${PRIVILEGED}'
}

@test "apply defaults missing privileged to false without warning (#2669)" {
  _apply_privileged ''
  _assert_inherited false
}

@test "apply keeps explicit false without warning (#2669)" {
  _apply_privileged 'privileged = false'
  _assert_inherited false
}

@test "apply inherits true when the stage omits privileged (#2669)" {
  _apply_privileged 'privileged = true'
  _assert_inherited true
}

@test "apply inherits true when the stage clears privileged (#2669)" {
  _apply_privileged 'privileged = true' '"security.privileged" = ""'
  _assert_inherited true
}

@test "set rejects empty security.privileged without changing setup.toml (#2669)" {
  printf '[security]\nprivileged = true\n' > "$TEMP_DIR/setup.toml"
  cp "$TEMP_DIR/setup.toml" "$TEMP_DIR/original"
  LOG_FORMAT=json run --separate-stderr main set security.privileged "" --base-path "$TEMP_DIR"
  assert_refusal 2 conf_invalid_value section=security key=privileged
  cmp "$TEMP_DIR/original" "$TEMP_DIR/setup.toml"
}

_check_empty_privileged() {
  _apply_privileged 'privileged = ""' '' "$1"
  local warning
  warning="$(grep -F 'privileged' <<< "$output")" || warning=''
  assert_equal "$warning" "${warning%%$'\n'*}"
  assert_line --partial 'WARN'
  [[ "$warning" == *WARN*'setup.toml'*'[security] privileged'*"$2"* ]]
  run grep '^PRIVILEGED=' "$TEMP_DIR/.env.generated"
  assert_output 'PRIVILEGED=false'
}

@test "apply warns once and uses false for empty privileged in English (#2669)" {
  _check_empty_privileged en 'must be true or false; using false'
}

@test "apply warns once and uses false for empty privileged in Traditional Chinese (#2669)" {
  _check_empty_privileged zh-TW '需為 true 或 false，已當成 false'
}

@test "apply warns once and uses false for empty privileged in Simplified Chinese (#2669)" {
  _check_empty_privileged zh-CN '需为 true 或 false，已当作 false'
}

@test "apply warns once and uses false for empty privileged in Japanese (#2669)" {
  _check_empty_privileged ja 'true または false を指定してください。false として扱います'
}
