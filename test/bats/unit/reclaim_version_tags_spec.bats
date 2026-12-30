#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

checkout() {
  mkdir -p "$1/.base/dockerfile"
  touch "$1/.base/dockerfile/Dockerfile.test-tools"
  printf '  %s  \n' "$2" > "$1/.base/.version"
}

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  export LOG_FORMAT=text
  export STATE="$BATS_TEST_TMPDIR"
  export PATH="$STATE:$PATH"
  checkout "$STATE/repo" v4.0.0
  mkdir -p "$STATE/repo/.base/dist/script/docker"
  cp -R /source/dist/script/docker/lib "$STATE/repo/.base/dist/script/docker/"
  ln -s /source/dist/script/docker/wrapper/prune.sh "$STATE/repo/prune.sh"
  touch "$STATE/removed" "$STATE/calls"
  cat > "$STATE/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STATE/calls"
if [[ -n "${FAIL_CALL:-}" && "$*" == *"$FAIL_CALL"* ]]; then exit 1; fi
case "$*" in
  "images "*) cat "$STATE/images" ;;
  "network ls "*) if [[ -f "$STATE/network" ]]; then echo abc123; fi ;;
  "network inspect "*)
    printf '"2020-01-01T00:00:00Z"\nproject\n%s\n--- end of network facts ---\n' "$(cat "$STATE/network")"
    ;;
  "ps -a "*com.docker.compose.project.working_dir*)
    if [[ -f "$STATE/dirs" ]]; then cat "$STATE/dirs"; fi
    ;;
  "ps -aq --filter ancestor="*)
    ref=${4#ancestor=}
    if [[ "$ref" == "${FAIL_REF:-}" ]]; then exit 1; fi
    if [[ "$ref" == "${USED_REF:-}" ]]; then echo abcdef; fi
    ;;
  "image inspect "*)
    case "${!#}" in
      test-tools:v9.0.0) echo '"unknown"' ;;
      test-tools:v5.0.0) echo '"2024-01-01T00:00:00Z"' ;;
      test-tools:v0.1.0) echo '"2020-01-01T00:00:00Z"' ;;
      test-tools:v3.0.0) echo '"2023-01-01T00:00:00Z"' ;;
      test-tools:v2.0.0|test-tools:bbbbbbbbbbbb) echo '"2022-01-01T00:00:00Z"' ;;
      *) echo '"2021-01-01T00:00:00Z"' ;;
    esac
    ;;
  "rmi "*) printf '%s\n' "${@:2}" >> "$STATE/removed" ;;
  *) exit 1 ;;
esac
EOS
  chmod +x "$STATE/docker"
  cd "$STATE/repo"
}

images() {
  printf 'test-tools:%s\n' "$@" > "$STATE/images"
}

prune() {
  run bash ./prune.sh --tool-tags "$@"
}

removed() {
  assert_equal "$(sort "$STATE/removed")" "$(printf 'test-tools:%s\n' "$@" | sort)"
}

@test "prune retires unused releases and RCs but keeps the invoking checkout version" {
  images v4.0.0 v0.42.0 v0.43.0-rc9
  prune --keep 0
  assert_success
  removed v0.42.0 v0.43.0-rc9
}

@test "prune keeps live network and Compose checkouts but retires a vanished checkout version" {
  checkout "$STATE/network repo" v1.0.0
  checkout "$STATE/container repo" v2.0.0
  mkdir "$STATE/no-tools"
  printf '%s\n' "$STATE/network repo" > "$STATE/network"
  printf '%s\n' "$STATE/container repo" "$STATE/gone" "$STATE/no-tools" > "$STATE/dirs"
  images v1.0.0 v2.0.0 v3.0.0
  prune --keep 0
  assert_success
  removed v3.0.0
}

@test "prune excludes container ancestors before counting recent releases" {
  export USED_REF=test-tools:v3.0.0
  images v1.0.0 v3.0.0 v2.0.0
  prune --keep 1
  assert_success
  removed v1.0.0
  grep -Fx "ps -aq --filter ancestor=$USED_REF" "$STATE/calls"
}

@test "prune keeps the newest hash and newest release independently" {
  images v1.0.0 bbbbbbbbbbbb v2.0.0 aaaaaaaaaaaa
  prune --keep 1
  assert_success
  removed aaaaaaaaaaaa v1.0.0
}

@test "prune reports missing and blank checkout versions while still retiring hashes" {
  checkout "$STATE/broken" v1.0.0
  echo "$STATE/broken" > "$STATE/dirs"
  rm "$STATE/broken/.base/.version"
  images v1.0.0 v2.0.0 aaaaaaaaaaaa
  for mode in missing blank; do
    if [[ "$mode" == blank ]]; then printf ' \t\n' > "$STATE/broken/.base/.version"; fi
    : > "$STATE/removed"
    prune --keep 0
    removed aaaaaaaaaaaa
    assert_failure
    assert_output --partial "$STATE/broken"
  done
}

@test "prune refuses the entire release batch when an ancestor query fails" {
  export FAIL_REF=test-tools:v1.0.0
  images v2.0.0 v1.0.0 aaaaaaaaaaaa
  prune --keep 0
  removed aaaaaaaaaaaa
  assert_failure
}

@test "prune dry run lists exactly the releases removed by a real run" {
  images v1.0.0 v2.0.0 v3.0.0 v4.0.0
  prune --keep 1 --dry-run
  assert_success
  [ ! -s "$STATE/removed" ]
  local preview
  preview="$(grep -oE 'test-tools:[^[:space:],"]+' <<< "$output" | sort -u)"
  run grep '^rmi ' "$STATE/calls"
  assert_failure 1
  prune --keep 1
  assert_success
  removed v1.0.0 v2.0.0
  assert_equal "$preview" "$(sort "$STATE/removed")"
}

@test "prune skips local registry malformed and undated tags while retiring a hash" {
  images local v1.0.0-beta v1.0.0-rc v1.0.0-rc1x v9.0.0 aaaaaaaaaaaa
  echo 'registry.example/team/test-tools:v1.0.0' >> "$STATE/images"
  prune --keep 0
  assert_success
  removed aaaaaaaaaaaa
}

@test "prune refuses every release but still retires hashes when Compose checkouts cannot be listed" {
  export FAIL_CALL=com.docker.compose.project.working_dir
  images v1.0.0 aaaaaaaaaaaa
  prune --keep 0
  removed aaaaaaaaaaaa
  assert_failure
}

@test "prune still retires releases when a checkout hash cannot be resolved" {
  mkdir "$STATE/repo/dockerfile"
  echo 'ADD tool /tool' > "$STATE/repo/dockerfile/Dockerfile.test-tools"
  images v1.0.0 aaaaaaaaaaaa
  prune --keep 0
  removed v1.0.0
  assert_failure
}

@test "prune sizes the release window from BASE_TOOL_TAGS_KEEP or three without counting pinned releases" {
  checkout "$STATE/repo" v5.0.0
  images v5.0.0 v3.0.0 v2.0.0 v1.0.0 v0.1.0
  BASE_TOOL_TAGS_KEEP=1 prune
  assert_success
  removed v2.0.0 v1.0.0 v0.1.0
  : > "$STATE/removed"
  prune
  assert_success
  removed v0.1.0
}

@test "prune widens the default release window to the number of distinct live checkout versions" {
  for version in v1.0.0 v2.0.0 v3.0.0; do
    checkout "$STATE/$version" "$version"
    echo "$STATE/$version" >> "$STATE/dirs"
  done
  checkout "$STATE/duplicate" v3.0.0
  echo "$STATE/duplicate" >> "$STATE/dirs"
  images v5.0.0 v6.0.0 v7.0.0 v8.0.0 v0.1.0
  prune
  assert_success
  removed v0.1.0
}

@test "prune ignores versions of relative Compose directories and checkouts without a tooling Dockerfile" {
  checkout "$STATE/repo/relative" v1.0.0
  checkout "$STATE/no-tools" v2.0.0
  rm "$STATE/no-tools/.base/dockerfile/Dockerfile.test-tools"
  printf '%s\n' relative '' "$STATE/no-tools" > "$STATE/dirs"
  images v1.0.0 v2.0.0
  prune --keep 0
  assert_success
  removed v1.0.0 v2.0.0
}

@test "prune removes neither kind when networks or images cannot be listed" {
  images v1.0.0 aaaaaaaaaaaa
  for call in 'network ls' 'images --format'; do
    export FAIL_CALL="$call"
    prune --keep 0
    assert_failure
    [ ! -s "$STATE/removed" ]
  done
}

@test "prune protects TEST_TOOLS_IMAGE even with zero keep" {
  export TEST_TOOLS_IMAGE=test-tools:v1.0.0
  images v1.0.0 v2.0.0
  prune --keep 0
  assert_success
  removed v2.0.0
}

@test "prune excludes TEST_TOOLS_IMAGE from the recent release count" {
  export TEST_TOOLS_IMAGE=test-tools:v3.0.0
  images v3.0.0 v2.0.0 v1.0.0
  prune --keep 1
  assert_success
  removed v1.0.0
}

@test "prune does not widen the default release window for TEST_TOOLS_IMAGE" {
  for version in v6.0.0 v7.0.0; do
    checkout "$STATE/$version" "$version"
    echo "$STATE/$version" >> "$STATE/dirs"
  done
  export TEST_TOOLS_IMAGE=test-tools:v8.0.0
  images v8.0.0 v5.0.0 v3.0.0 v2.0.0 v0.1.0
  prune
  assert_success
  removed v0.1.0
}

@test "prune retires a release that TEST_TOOLS_IMAGE does not name exactly" {
  images v1.0.0
  for image in unset '' registry.example/team/test-tools:v1.0.0 test-tools:v1.0.0-rc1; do
    export TEST_TOOLS_IMAGE="$image"
    if [[ "$image" == unset ]]; then unset TEST_TOOLS_IMAGE; fi
    : > "$STATE/removed"
    prune --keep 0
    assert_success
    removed v1.0.0
  done
}

@test "prune reports an invalid keep count even when checkout hash resolution fails" {
  mkdir "$STATE/repo/dockerfile"
  echo 'ADD tool /tool' > "$STATE/repo/dockerfile/Dockerfile.test-tools"
  images v1.0.0 aaaaaaaaaaaa
  prune --keep abc
  assert_failure
  [ ! -s "$STATE/removed" ]
  assert_output --partial "cannot tell which tooling tag"
  assert_output --partial "not a count: abc"
}
