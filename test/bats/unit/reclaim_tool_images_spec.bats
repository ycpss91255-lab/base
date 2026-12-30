#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  export LOG_FORMAT=text
  export DATA="$BATS_TEST_TMPDIR"
  export PATH="$DATA:$PATH"
  ROOT="$DATA/repo"
  mkdir "$ROOT"
  : > "$DATA/networks"
  : > "$DATA/removed"
  cat > "$DATA/docker" <<'SH'
#!/usr/bin/env bash
case "$1 $2" in
  "network ls") cat "$DATA/networks" ;;
  "network inspect")
    printf '"2025-01-01T00:00:00Z"\nproject\n%s\n--- end of network facts ---\n' "$DATA/${!#}" ;;
  "images "*) cut -d' ' -f1 "$DATA/images" ;;
  "image inspect")
    day=$(awk -v ref="${!#}" '$1 == ref {print $2}' "$DATA/images")
    [[ -n "$day" ]] || exit 1
    printf '"2025-01-%02dT00:00:00Z"\n' "$day" ;;
  "rmi "*) shift; printf '%s\n' "$@" >> "$DATA/removed" ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$DATA/docker"
  fixture "$ROOT"
}

fixture() {
  mkdir -p "$1/dist/script" "$1/dockerfile/config-gen"
  cp /source/.version "$1/"
  cp -R /source/dist/script/docker "$1/dist/script/"
  printf 'FROM scratch\nLABEL tree="%s"\n' "$1" > "$1/dockerfile/Dockerfile.config-gen"
  cp "$1/dockerfile/Dockerfile.config-gen" "$1/dockerfile/Dockerfile.toml-bridge"
}

derive() (
  source "$1/dist/script/docker/lib/config_gen.sh"
  source "$1/dist/script/docker/lib/toml_bridge.sh"
  tool_image_derive "$2"
)

prune() {
  run bash "$ROOT/dist/script/docker/wrapper/prune.sh" -C "$ROOT" --tool-tags "$@"
}

removed_only() {
  run sort "$DATA/removed"
  assert_success
  assert_output "$(printf '%s\n' "$@" | sort)"
}

@test "prune retires unused config-gen and toml-bridge tags" {
  printf '%s\n' 'config-gen:111111111111 1' 'config-gen:222222222222 2' \
    'toml-bridge:333333333333 3' > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only config-gen:111111111111 config-gen:222222222222 toml-bridge:333333333333
}

@test "prune pins both downstream subtree tags with zero keep" {
  local tree="$DATA/consumer/vendor/tools" config bridge
  fixture "$tree"
  ln -s "$tree/dist/script/docker/lib" "$DATA/consumer/lib"
  config=$(derive "$tree" config_gen)
  bridge=$(derive "$tree" toml_bridge)
  printf '%s\n' "$config 1" "$bridge 2" 'config-gen:111111111111 3' \
    'toml-bridge:222222222222 4' > "$DATA/images"
  run bash "$tree/dist/script/docker/wrapper/prune.sh" -C "$DATA/consumer" --tool-tags --keep 0
  assert_success
  removed_only config-gen:111111111111 toml-bridge:222222222222
}

@test "prune pins live checkout tags and retires vanished checkout tags" {
  local live="$DATA/live" gone="$DATA/gone" config bridge old_config old_bridge
  fixture "$live"
  fixture "$gone"
  config=$(derive "$live" config_gen)
  bridge=$(derive "$live" toml_bridge)
  old_config=$(derive "$gone" config_gen)
  old_bridge=$(derive "$gone" toml_bridge)
  mv "$gone" "$DATA/archived"
  printf '%s\n' live gone > "$DATA/networks"
  printf '%s\n' "$config 1" "$bridge 2" "$old_config 3" "$old_bridge 4" > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only "$old_config" "$old_bridge"
}

@test "prune keeps the newest tag independently for each tool" {
  printf '%s\n' 'config-gen:111111111111 7' 'test-tools:222222222222 2' \
    'toml-bridge:333333333333 3' 'config-gen:444444444444 5' \
    'test-tools:555555555555 1' 'toml-bridge:666666666666 4' \
    'config-gen:777777777777 6' > "$DATA/images"
  prune --keep 1
  assert_success
  removed_only config-gen:444444444444 config-gen:777777777777 \
    test-tools:555555555555 toml-bridge:333333333333
}

@test "prune refuses all removals and names a live checkout with missing config-gen input" {
  fixture "$DATA/live"
  printf 'COPY missing /input\n' >> "$DATA/live/dockerfile/Dockerfile.config-gen"
  printf 'live\n' > "$DATA/networks"
  printf '%s\n' 'config-gen:111111111111 1' 'toml-bridge:222222222222 2' \
    'test-tools:333333333333 3' > "$DATA/images"
  prune --keep 0
  assert_failure
  assert_output --partial "$DATA/live"
  [ ! -s "$DATA/removed" ]
}

@test "prune pins explicit config-gen and toml-bridge images with zero keep" {
  export CONFIG_GEN_IMAGE=config-gen:111111111111
  export TOML_BRIDGE_IMAGE=toml-bridge:222222222222
  printf '%s\n' "$CONFIG_GEN_IMAGE 1" "$TOML_BRIDGE_IMAGE 2" \
    'config-gen:333333333333 3' 'toml-bridge:444444444444 4' > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only config-gen:333333333333 toml-bridge:444444444444
}

@test "prune still pins derived tags when explicit images are set" {
  local config bridge
  config=$(derive "$ROOT" config_gen)
  bridge=$(derive "$ROOT" toml_bridge)
  export CONFIG_GEN_IMAGE=config-gen:111111111111
  export TOML_BRIDGE_IMAGE=toml-bridge:222222222222
  printf '%s\n' "$config 1" "$bridge 2" \
    'config-gen:333333333333 3' 'toml-bridge:444444444444 4' > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only config-gen:333333333333 toml-bridge:444444444444
}

@test "prune dry-run lists both tools without invoking rmi" {
  printf '%s\n' 'config-gen:111111111111 1' 'toml-bridge:222222222222 2' > "$DATA/images"
  prune --dry-run --keep 0
  assert_success
  assert_output --partial config-gen:111111111111
  assert_output --partial toml-bridge:222222222222
  [ ! -s "$DATA/removed" ]
}

@test "prune ignores local registry malformed and unknown-age tags" {
  printf '%s\n' 'config-gen:local 1' 'toml-bridge:local 2' 'registry/config-gen:111111111111 3' \
    'registry/toml-bridge:222222222222 4' 'config-gen:123456789ab 5' \
    'toml-bridge:123456789abcd 6' 'config-gen:AAAAAAAAAAAA 7' \
    'config-gen:333333333333' 'toml-bridge:444444444444' 'test-tools:555555555555 1' > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only test-tools:555555555555
}

@test "prune skips absent tool Dockerfiles in live checkouts and still retires unused tags" {
  local bridge
  mkdir "$DATA/plain"
  fixture "$DATA/partial"
  rm -r "$DATA/partial/dockerfile/config-gen" "$DATA/partial/dockerfile/Dockerfile.config-gen"
  bridge=$(derive "$DATA/partial" toml_bridge)
  printf '%s\n' plain partial > "$DATA/networks"
  printf '%s\n' "$bridge 1" 'config-gen:111111111111 2' \
    'toml-bridge:222222222222 3' > "$DATA/images"
  prune --keep 0
  assert_success
  removed_only config-gen:111111111111 toml-bridge:222222222222
}

@test "prune sizes the default keep window separately for each tool" {
  local name
  for name in one two three four; do
    fixture "$DATA/$name"
    rm "$DATA/$name/dockerfile/Dockerfile.toml-bridge"
    printf '%s\n' "$name" >> "$DATA/networks"
  done
  printf 'config-gen:%012d %d\n' 1 1 2 2 3 3 4 4 5 5 6 6 > "$DATA/images"
  printf 'toml-bridge:%012d %d\n' 1 1 2 2 3 3 4 4 >> "$DATA/images"
  printf 'test-tools:%012d %d\n' 1 1 2 2 3 3 4 4 >> "$DATA/images"
  prune
  assert_success
  removed_only config-gen:000000000001 toml-bridge:000000000001 test-tools:000000000001
}

@test "prune applies BASE_TOOL_TAGS_KEEP separately to each tool" {
  export BASE_TOOL_TAGS_KEEP=1
  printf 'config-gen:%012d %d\n' 1 5 2 6 > "$DATA/images"
  printf 'toml-bridge:%012d %d\n' 1 3 2 4 >> "$DATA/images"
  printf 'test-tools:%012d %d\n' 1 1 2 2 >> "$DATA/images"
  prune
  assert_success
  removed_only config-gen:000000000001 toml-bridge:000000000001 test-tools:000000000001
}

@test "prune refuses all removals and names a live checkout with missing toml-bridge input" {
  fixture "$DATA/live"
  printf 'COPY missing /input\n' >> "$DATA/live/dockerfile/Dockerfile.toml-bridge"
  printf 'live\n' > "$DATA/networks"
  printf '%s\n' 'config-gen:111111111111 1' 'toml-bridge:222222222222 2' \
    'test-tools:333333333333 3' > "$DATA/images"
  prune --keep 0
  assert_failure
  assert_output --partial "$DATA/live"
  [ ! -s "$DATA/removed" ]
}

@test "prune refuses all removals and names a live checkout with missing test-tools input" {
  fixture "$DATA/live"
  printf 'FROM scratch\nCOPY missing /input\n' > "$DATA/live/dockerfile/Dockerfile.test-tools"
  printf 'live\n' > "$DATA/networks"
  printf '%s\n' 'config-gen:111111111111 1' 'toml-bridge:222222222222 2' \
    'test-tools:333333333333 3' > "$DATA/images"
  prune --keep 0
  assert_failure
  assert_output --partial "$DATA/live"
  [ ! -s "$DATA/removed" ]
}

@test "prune without a subtree skips profile images and retires old test-tools tags" {
  local deploy="$DATA/deploy"
  mkdir "$deploy"
  cp -R "$ROOT/dist/script/docker/"{wrapper,lib} "$deploy/"
  printf '%s\n' 'config-gen:111111111111 1' 'toml-bridge:222222222222 2' \
    'test-tools:333333333333 3' > "$DATA/images"
  run bash "$deploy/wrapper/prune.sh" -C "$deploy" --tool-tags --keep 0
  assert_success
  assert_line --regexp '([Ss]kip.*subtree|subtree.*[Ss]kip)'
  removed_only test-tools:333333333333
}
