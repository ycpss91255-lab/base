#!/usr/bin/env bats

bats_require_minimum_version 1.5.0
load "${BATS_TEST_DIRNAME}/test_helper"

setup() {
  export LOG_FORMAT=text SETUP_LANG=en WRAPPER_TRANSCRIPT=false
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  create_mock_dir
  mock_cmd docker 'echo "$*" >> "$DOCKER_LOG"; exit 1'
  mkdir -p "${BATS_TEST_TMPDIR}/repo/script/docker"
  cd "${BATS_TEST_TMPDIR}/repo"
  mkdir -p .base/dist/script
  cp -R /source/dist/script/docker .base/dist/script/
  ln -s ../.base/dist/script/docker/wrapper/setup.sh script/setup.sh
  cp /source/dist/script/justfile .
  cp /source/dist/script/docker/justfile.docker script/docker/
  cp /source/dist/setup.toml .
  cp /source/dist/setup.toml .base/dist/
  printf '[network]\nmode = "bridge"\n' > setup.local.toml
  cp -R . ../before
}

teardown() {
  cleanup_mock_dir
}

_reject() {
  local option="$1"
  shift
  printf '%q ' "$@"
  run "$@"
  printf '\nexit=%s\n%s\n' "$status" "$output"
  diff -r ../before .
  assert [ ! -s "$DOCKER_LOG" ]
  assert_failure 2
  assert_line "[setup] ERROR: $option requires a value"
}

@test "setup reset preserves setup.toml when --lang precedes --local (#2858)" {
  _reject --lang ./script/setup.sh reset -y --lang --local
}

@test "setup set preserves both files when --lang precedes --local (#2858)" {
  _reject --lang ./script/setup.sh set --lang --local deploy.gpu_mode force
}

@test "setup rejects missing option values before changing files or calling docker (#2858)" {
  local cmd option
  local -a options
  for cmd in set show list add remove reset apply deploy check-drift; do
    options=(--base-path --lang)
    case "$cmd" in
      apply) options+=(--gui --output -o --local-conf) ;;
      deploy) options+=(--stage --output -o --local-conf) ;;
    esac
    for option in "${options[@]}"; do
      _reject "$option" ./script/setup.sh "$cmd" "$option"
      _reject "$option" ./script/setup.sh "$cmd" "$option" ""
      _reject "$option" ./script/setup.sh "$cmd" "$option" --dry-run
      _reject "$option" ./script/setup.sh "$cmd" "$option" --
      _reject "$option" ./script/setup.sh "$cmd" "$option" -q
    done
  done
}

@test "just docker setup preserves option boundaries and positional values (#2858)" {
  run just docker setup set --lang xx --local deploy.gpu_mode force
  assert_success
  assert_line "[setup] WARNING: unsupported --lang value xx, falling back to 'en'"
  grep -Fx 'gpu_mode = "force"' setup.local.toml
  cmp ../before/setup.toml setup.toml
  run just docker setup set deploy.gpu_count -1
  assert_failure 2
  assert_output --partial 'deploy.gpu_count = -1'
  cp setup.local.toml ../before/
  _reject --lang just docker setup set --lang "" en deploy.gpu_mode force
  _reject --output just docker setup deploy --output --dry-run
}

@test "setup deploy -y stops before docker when an option takes --dry-run as its value (#2858)" {
  local option
  rm setup.local.toml ../before/setup.local.toml
  printf 'FROM scratch AS runtime\n' > Dockerfile
  cp Dockerfile ../before/
  for option in --stage --output -o --lang; do
    _reject "$option" ./script/setup.sh deploy -y "$option" --dry-run
  done
}
