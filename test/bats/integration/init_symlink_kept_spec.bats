#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  repo="${BATS_TEST_TMPDIR}/consumer"
  outside="${BATS_TEST_TMPDIR}/outside"
  mkdir -p "$repo/.base" "$outside"
  git -C "$repo" init -q -b main
  cp -a /source/dist "$repo/.base/dist"
  echo v0.0.0-test > "$repo/.base/.version"
  cd "$repo"
  existing=(script/hooks/{pre,post}/{build,run,exec,stop,prune,setup,setup_tui}.sh
    script/local/{justfile.local,local.sh} .github/workflows/base-version-monitor.yaml)
  scaffold=(test/bats/smoke/shared/consumer_env.bats .github/workflows/main.yaml
    README.md doc/README.{zh-TW,zh-CN,ja}.md doc/test/TEST.md doc/changelog/CHANGELOG.md)
}

teardown() {
  cleanup_mock_dir
}

plant_links() {
  local path target
  for path in "$@"; do
    target="$outside/${path//\//_}.target"
    mkdir -p "$(dirname "$path")"
    ln -s "$target" "$path"
    [[ -L "$path" && ! -e "$target" ]]
  done
}

check_links() {
  local state="$1" path target warning
  shift
  for path in "$@"; do
    target="$outside/${path//\//_}.target"
    echo "Checking $path -> $target"
    [[ "$(readlink "$path")" == "$target" ]]
    if [[ "$state" == missing ]]; then
      [[ ! -e "$target" && ! -L "$target" ]]
    else
      cmp "$BATS_TEST_TMPDIR/original" "$target"
      [[ "$(stat -c %a "$target")" == 600 ]]
    fi
    warning="$(grep -F 'WARN' <<< "$output" | grep -F "$target")"
    [[ "${warning//"$target"/}" == *"$path"* ]]
    grep -Ei 'remove|delete|unlink|rm ' <<< "$warning"
    grep -i 'init' <<< "${warning#*WARN}"
    [[ "$output" != *"Created $path"* ]]
  done
}

@test "test_existing_dangling 既有 repo 保留失效連結並逐一警告" {
  echo 'FROM busybox AS devel' > Dockerfile
  plant_links "${existing[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  check_links missing "${existing[@]}"
}

@test "test_resync_index 升級只暫存實際安裝的檔案" {
  echo 'FROM busybox AS devel' > Dockerfile
  plant_links "${existing[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  git ls-files --error-unmatch justfile
  git diff --cached --name-only --exit-code -- "${existing[@]}"
}

@test "test_new_dangling 新 repo 保留失效的範本連結並逐一警告" {
  plant_links "${scaffold[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  [ -x script/entrypoint.sh ]
  check_links missing "${scaffold[@]}"
}

@test "test_entrypoint_dangling 新 repo 遇到失效的入口連結仍完成初始化" {
  plant_links script/entrypoint.sh
  run bash ./.base/dist/script/base/init.sh
  echo "$output"
  [ "$status" -eq 0 ]
  [ -f README.md ]
  check_links missing script/entrypoint.sh
}

@test "test_live_links 新 repo 保留連結目標的內容和權限並逐一警告" {
  local paths=(script/entrypoint.sh "${scaffold[@]}" "${existing[@]}") target
  plant_links "${paths[@]}"
  echo original > "$BATS_TEST_TMPDIR/original"
  for target in "${paths[@]}"; do
    install -m 600 "$BATS_TEST_TMPDIR/original" "$(readlink "$target")"
  done
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  check_links present "${paths[@]}"
}

@test "test_warning_event 既有 repo 以已登錄事件警告目標存在的連結" {
  echo 'FROM busybox AS devel' > Dockerfile
  plant_links script/hooks/pre/build.sh
  echo original > script/hooks/pre/build.sh
  run env LOG_FORMAT=json bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  grep -F '"body":"init_symlink_kept"' <<< "$output" | grep -F 'script/hooks/pre/build.sh'
  grep -Fx init_symlink_kept .base/dist/script/docker/lib/log-events.txt
}
