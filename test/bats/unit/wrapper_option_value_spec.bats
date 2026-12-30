#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

WRAPPERS=(build run exec stop prune)

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
  REPO="${TEMP_DIR}/repo"
  ALT="${TEMP_DIR}/alt"
  DOCKER_LOG="${TEMP_DIR}/docker.log"
  export DOCKER_LOG
  touch "${DOCKER_LOG}"
  local _root _wrapper
  for _root in "${REPO}" "${ALT}"; do
    mkdir -p "${_root}/.base/dist/script/docker" "${_root}/script"
    cp -r /source/dist/script/docker/lib /source/dist/script/docker/wrapper \
      "${_root}/.base/dist/script/docker/"
    for _wrapper in "${WRAPPERS[@]}"; do
      seed_argv_hooks "${_root}" "${_wrapper}"
      ln -s "../.base/dist/script/docker/wrapper/${_wrapper}.sh" "${_root}/script/${_wrapper}.sh"
    done
    printf 'services: {}\n' > "${_root}/compose.yaml"
    touch "${_root}/setup.toml"
    printf 'USER_NAME=tester\nDOCKER_HUB_USER=tester\nIMAGE_NAME=%s\nPROJECT_NAME=tester-%s\n' \
      "${_root##*/}" "${_root##*/}" > "${_root}/.env.generated"
  done
  mkdir -p "${TEMP_DIR}/bin"
  cat > "${TEMP_DIR}/bin/docker" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${DOCKER_LOG}"
if [[ " $* " == *" ps "* ]]; then
  echo cid
fi
EOS
  chmod +x "${TEMP_DIR}/bin/docker"
  export PATH="${TEMP_DIR}/bin:${PATH}"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

_assert_missing_value() {
  local _wrapper="$1" _option="$2"
  shift 2
  run bash "${REPO}/script/${_wrapper}.sh" "$@"
  printf '%s ' "${_wrapper}"
  printf '%q ' "$@"
  printf '\nexit=%s docker=%s\n' "${status}" "$(< "${DOCKER_LOG}")"
  assert_failure 2
  assert_line --regexp "\[${_wrapper}\] ERROR: (-t/)?${_option}(/--target)? requires a value( |$)"
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ ! -e "${HOOK_ARGV_DIR}/pre" ]
  assert [ ! -e "${HOOK_ARGV_DIR}/post" ]
}

_check_options() {
  local _wrapper="$1" _option
  shift
  for _option in "$@"; do
    _assert_missing_value "${_wrapper}" "${_option}" "${_option}" --dry-run
    _assert_missing_value "${_wrapper}" "${_option}" "${_option}"
    _assert_missing_value "${_wrapper}" "${_option}" "${_option}" ""
    _assert_missing_value "${_wrapper}" "${_option}" "${_option}" --
    _assert_missing_value "${_wrapper}" "${_option}" "${_option}" -C "${ALT}"
  done
}

@test "stop.sh rejects missing option values before docker or hooks (base#2787)" {
  _check_options stop --lang
}

@test "build.sh rejects missing option values before docker or hooks (base#2787)" {
  _check_options build --gui --lang -t --target
}

@test "run.sh rejects missing option values before docker or hooks (base#2787)" {
  _check_options run --lang --gui -t --target
}

@test "exec.sh rejects missing option values before docker or hooks (base#2787)" {
  _check_options exec -t --target --lang
}

@test "prune.sh rejects missing option values before docker or hooks (base#2787)" {
  _check_options prune --lang --until --keep --grace --workspace --repo --owner
}

@test "prune.sh: a missing value after the target flags is rejected before anything is deleted (base#2787)" {
  _assert_missing_value prune --until --images -y --until --dry-run
  _assert_missing_value prune --lang --images -y --lang --dry-run
}

@test "stop.sh --lang -- -C DIR does not stop the current project (base#2787)" {
  _assert_missing_value stop --lang --lang -- -C "${ALT}"
}

@test "an unsupported --lang value still only warns (base#2787 regression)" {
  run bash "${REPO}/script/stop.sh" --lang xx --dry-run
  assert_success
  assert_output --partial "unsupported --lang value xx"
  assert_line --regexp '^\[dry-run\] docker compose -p tester-repo .* down --remove-orphans$'
}

@test "the value of one option is not read as another option (base#2787 regression)" {
  run bash "${REPO}/script/prune.sh" --images --until 5h --lang zh-TW -C "${ALT}" --dry-run
  assert_success
  assert_line --regexp '^\[dry-run\] docker image prune -f --filter until=5h$'
  run bash "${REPO}/script/exec.sh" --dry-run -t devel -C "${ALT}" tool
  assert_success
  assert_line --regexp '^\[dry-run\] docker compose -p tester-alt .* devel tool$'
}

@test "exec.sh checks options following a valid target (base#2787)" {
  _assert_missing_value exec --lang -t devel --lang --dry-run
}

@test "options after -- or inside the container CMD are not checked (base#2787 regression)" {
  run bash "${REPO}/script/exec.sh" --dry-run -t devel -- tool --lang
  assert_success
  assert_line --regexp ' exec .*devel tool --lang$'
  run bash "${REPO}/script/run.sh" --dry-run tool -t
  assert_success
  assert_line --regexp ' exec .*devel tool -t$'
  run bash "${REPO}/script/exec.sh" --dry-run -- --lang
  assert_success
  assert_line --regexp ' exec .*devel --lang$'
}

@test "prune.sh rejects a missing override value once a target is selected (base#2787)" {
  _assert_missing_value prune --grace --tool-tags -y --grace --dry-run
  _assert_missing_value prune --keep --tool-tags -y --keep --dry-run
  _assert_missing_value prune --workspace --worktree-orphans -y --workspace --dry-run
  _assert_missing_value prune --repo --worktree-orphans -y --workspace "${ALT}" --repo --dry-run
  _assert_missing_value prune --owner --tool-tags -y --owner --dry-run
}

@test "build.sh rejects a missing value after other valid options (base#2787)" {
  _assert_missing_value build --lang --no-cache -t devel --lang --dry-run
  _assert_missing_value build --target devel --lang en --target --dry-run
}

@test "run.sh rejects a missing value after other valid options (base#2787)" {
  _assert_missing_value run --lang -d -t devel --lang --dry-run
  _assert_missing_value run --target -d --lang en --target --dry-run
}
