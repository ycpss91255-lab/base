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

@test "test_mixed_files 既有 repo 有連結和自訂檔案時照常建立其他範本" {
  local kept=(script/hooks/pre/build.sh script/local/justfile.local) path
  echo 'FROM busybox AS devel' > Dockerfile
  plant_links "${kept[@]}"
  echo original > "$BATS_TEST_TMPDIR/original"
  for path in "${kept[@]}"; do
    install -m 600 "$BATS_TEST_TMPDIR/original" "$(readlink "$path")"
  done
  install -m 640 "$BATS_TEST_TMPDIR/original" script/hooks/pre/run.sh
  run env LOG_FORMAT=json bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  for path in "${kept[@]}"; do
    [[ -L "$path" ]]
    cmp "$BATS_TEST_TMPDIR/original" "$(readlink "$path")"
    [[ "$(stat -Lc %a "$path")" == 600 ]]
  done
  cmp "$BATS_TEST_TMPDIR/original" script/hooks/pre/run.sh
  [[ "$(stat -c %a script/hooks/pre/run.sh)" == 640 ]]
  git diff --cached --name-only --exit-code -- "${kept[@]}" script/hooks/pre/run.sh
  for path in "${existing[@]}"; do
    [[ " ${kept[*]} script/hooks/pre/run.sh " != *" $path "* ]] || continue
    echo "Checking $path"
    [[ -f "$path" && ! -L "$path" && -s "$path" ]]
    [[ "$path" != script/hooks/* || "$(stat -c %a "$path")" == 755 ]]
    git ls-files --error-unmatch "$path"
    [[ "$(grep -F '"body":"init_symlink_kept"' <<< "$output")" != *"$path"* ]]
  done
  [[ "$(grep -F '"body":"init_symlink_kept"' <<< "$output")" != *script/hooks/pre/run.sh* ]]
}

@test "test_dockerfile_dangling 新 repo 遇到失效的 Dockerfile 連結仍中止且保留 README" {
  plant_links Dockerfile
  echo original > README.md
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -ne 0 ]
  [[ "$(readlink Dockerfile)" == "$outside/Dockerfile.target" ]]
  [[ ! -e "$outside/Dockerfile.target" ]]
  [[ "$(cat README.md)" == original ]]
}

@test "test_event_every_path 新 repo 的每個範本連結都發出相同的警告事件" {
  local paths=("${existing[@]}" "${scaffold[@]}" script/entrypoint.sh) path target events line
  plant_links "${paths[@]}"
  for path in "${paths[@]}"; do
    echo original > "$(readlink "$path")"
  done
  run env LOG_FORMAT=json bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  events="$(grep -F '"body":"init_symlink_kept"' <<< "$output" | grep -F '"severity_text":"WARN"')"
  for path in "${paths[@]}"; do
    target="$(readlink "$path")"
    echo "Checking $path -> $target"
    line="$(grep -F "$target" <<< "$events")"
    [[ "${line//"$target"/}" == *"$path"* ]]
  done
}

@test "test_relative_target 警告使用相對於 repo 的路徑和連結原本的目標" {
  local paths=("${existing[@]}" "${scaffold[@]}") path raw line
  for path in "${paths[@]}"; do
    mkdir -p "$(dirname "$path")"
    ln -sr "$outside/${path//\//_}.target" "$path"
    [[ "$(readlink "$path")" == ../* && ! -e "$path" ]]
  done
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  for path in "${paths[@]}"; do
    raw="$(readlink "$path")"
    echo "Checking $path -> $raw"
    line="$(grep -F 'WARN' <<< "$output" | grep -F "$raw")"
    line="${line//"$raw"/}"
    [[ "$line" == *"$path"* ]]
    [[ "$line" != *"$repo/$path"* ]]
  done
}

@test "test_rerun_advice 新 repo 的連結警告符合移除後重跑 init 的實際結果" {
  local once=(script/entrypoint.sh "${scaffold[@]}") first path warning
  plant_links "${once[@]}" "${existing[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  check_links missing "${once[@]}" "${existing[@]}"
  first="$output"
  rm -- "${once[@]}" "${existing[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  for path in "${existing[@]}"; do
    [[ -f "$path" && ! -L "$path" ]]
    warning="$(grep -F WARN <<< "$first" | grep -F "$path ->")"
    grep -Ei 're-?run init' <<< "$warning"
    [[ ! "$warning" =~ (won\'t|will\ not|cannot) ]]
  done
  for path in "${once[@]}"; do
    [[ ! -e "$path" && ! -L "$path" ]]
  done
  for path in "${once[@]}"; do
    warning="$(grep -F WARN <<< "$first" | grep -F "$path ->")"
    echo "$warning"
    grep -Ei "re-?run.*init.*(will not|won't|does not|doesn't|cannot).*(creat|restor|generat|bring back|replace)" <<< "$warning"
    grep -Ei 'first|initial|new repo' <<< "$warning"
    grep -Ei 'manually|yourself|by hand' <<< "$warning"
  done
}

@test "test_created_hooks 新 repo 沒有連結時顯示已建立 hook" {
  local path
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  for path in script/hooks/{pre,post}/{build,run,exec,stop,prune,setup,setup_tui}.sh; do
    [[ -f "$path" && -x "$path" && ! -L "$path" ]]
  done
  echo "$output"
  grep -F 'Created script/hooks/' <<< "$output"
}

@test "test_skipped_hooks 新 repo 的 hook 都是連結時不顯示已建立 hook" {
  local hooks=(script/hooks/{pre,post}/{build,run,exec,stop,prune,setup,setup_tui}.sh)
  plant_links "${hooks[@]}"
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  check_links missing "${hooks[@]}"
  [[ "$output" == *'Created script/entrypoint.sh'* ]]
  [[ "$output" != *'Created script/hooks'* ]]
}

@test "test_existing_hooks_quiet 既有 repo 補上 hook 時不新增建立訊息" {
  local path
  echo 'FROM busybox AS devel' > Dockerfile
  run bash ./.base/dist/script/base/init.sh
  [ "$status" -eq 0 ]
  for path in script/hooks/{pre,post}/{build,run,exec,stop,prune,setup,setup_tui}.sh; do
    [[ -f "$path" && -x "$path" && ! -L "$path" ]]
  done
  [[ "$output" == *'Created script/local/local.sh'* ]]
  [[ "$output" != *'Created script/hooks'* ]]
}
