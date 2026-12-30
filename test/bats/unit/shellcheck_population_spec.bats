#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  tree="$BATS_TEST_TMPDIR/tree"
  mkdir -p "$tree/script/test" "$tree/dist/script/docker/wrapper"
  ln -s /source/script/watch "$tree/script/watch"
  ln -s /source/script/test/*.sh /source/script/test/drivers "$tree/script/test/"
  ln -s /source/dist/script/docker/lib "$tree/dist/script/docker/lib"
  for file in root.sh script/tool.sh dist/script/docker/wrapper/run.sh; do
    printf '#!/bin/sh\ntrue\n' > "$tree/$file"
  done
}

check_tree() {
  run bash -eo pipefail -c 'source "$1/script/test/test.sh"; _run_shellcheck' _ "$1"
}

expect_violation() {
  printf '#!/usr/bin/env bash\nx=$1\necho $x\n' > "$tree/$1"
  check_tree "$tree"
  assert_failure
  assert_output --partial "$1"
  assert_output --partial SC2086
}

@test "_run_shellcheck reports a .bash violation in dist" {
  expect_violation "dist/bad helper.bash"
}

@test "_run_shellcheck reports a .bash violation in script" {
  expect_violation "script/bad helper.bash"
}

@test "_run_shellcheck reports an extensionless bash violation in dist" {
  expect_violation "dist/bad tool"
}

@test "_run_shellcheck reports an extensionless bash violation in script" {
  expect_violation "script/bad tool"
}

record_files() {
  MOCK_DIR="$BATS_TEST_TMPDIR"
  mock_cmd shellcheck 'printf "%s\n" "$@"'
  export PATH="$MOCK_DIR:$PATH"
  check_tree "$1"
  assert_success
}

@test "_run_shellcheck selects exact shell interpreters with arguments" {
  printf '#!/bin/sh -e\n' > "$tree/dist/direct"
  printf '#!/usr/bin/env -S bash -eu\n' > "$tree/script/split"
  printf '#!/usr/bin/dash\n' > "$tree/script/plain"
  printf '#!/usr/bin/env ksh\n' > "$tree/dist/env"
  record_files "$tree"
  for file in dist/direct script/split script/plain dist/env; do
    assert_line "$tree/$file"
  done
}

@test "_run_shellcheck includes the shipped smoke test helper" {
  record_files /source
  assert_line /source/dist/test/bats/smoke/shared/test_helper.bash
}

@test "_run_shellcheck selects .bash but excludes links and non-shell files" {
  for dir in "$tree/dist" "$tree/script"; do
    printf 'true\n' > "$dir/helper.bash"
    ln -s helper.bash "$dir/link.bash"
    ln -s helper.bash "$dir/link.sh"
    printf 'text\n#!/bin/sh\n' > "$dir/notes"
    printf '#!/bin/bash\n' > "$dir/settings.conf"
    for name in python zsh fish bashful; do
      printf '#!/usr/bin/env %s\n' "$name" > "$dir/$name"
    done
  done
  record_files "$tree"
  for dir in "$tree/dist" "$tree/script"; do
    assert_line "$dir/helper.bash"
    for file in link.bash link.sh notes settings.conf python zsh fish bashful; do
      refute_line "$dir/$file"
    done
  done
}

check_read_access() {
  local cmd='set -eo pipefail; source "$tree/script/test/test.sh"; _run_shellcheck'
  if (( EUID == 0 )); then
    run su -s /bin/bash nobody -c "$cmd"
  else
    run bash -c "$cmd"
  fi
}

teardown() {
  if [[ -n "${read_probe_dir:-}" ]]; then
    rm -rf "$read_probe_dir"
  fi
}

@test "_run_shellcheck fails when an extensionless file cannot be read" {
  read_probe_dir="$(mktemp -d /tmp/shellcheck.XXXXXXXX)"
  chmod 755 "$read_probe_dir"
  cp -R "$tree" "$read_probe_dir/"
  export tree="$read_probe_dir/tree"
  printf '#!/bin/bash\n' > "$tree/script/unreadable"
  check_read_access
  assert_success
  chmod 000 "$tree/script/unreadable"
  check_read_access
  assert_failure
}

@test "_run_shellcheck selects extensionless scripts but excludes links and similar interpreters" {
  for dir in "$tree/dist" "$tree/script"; do
    printf '#!/bin/sh\n' > "$dir/tool"
    ln -s tool "$dir/alias"
    : > "$dir/empty"
    for name in zsh fish python3; do
      printf '#!/usr/bin/%s\n' "$name" > "$dir/$name"
    done
  done
  record_files "$tree"
  for dir in "$tree/dist" "$tree/script"; do
    assert_line "$dir/tool"
    for file in alias empty zsh fish python3; do
      refute_line "$dir/$file"
    done
  done
}
