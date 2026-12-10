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
  local _root _wrapper
  for _root in "${REPO}" "${ALT}"; do
    mkdir -p "${_root}/.base/dist/script/docker" "${_root}/script"
    cp -r /source/dist/script/docker/lib /source/dist/script/docker/wrapper \
      "${_root}/.base/dist/script/docker/"
    for _wrapper in "${WRAPPERS[@]}"; do
      ln -s "../.base/dist/script/docker/wrapper/${_wrapper}.sh" "${_root}/script/${_wrapper}.sh"
    done
    printf 'services: {}\n' > "${_root}/compose.yaml"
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

_value_options() {
  awk '
    /^ +-[-a-zA-Z|]+\)$/ { arm = $1; sub(/\)$/, "", arm) }
    /\$\{2:\?/ && arm != "" { gsub(/\|/, "\n", arm); print arm; arm = "" }
    /^ +;;/ { arm = "" }
  ' "/source/dist/script/docker/wrapper/${1}.sh"
}

_assert_missing_value() {
  local _wrapper="${1}" _option="${2}"
  shift 2
  : > "${DOCKER_LOG}"
  seed_argv_hooks "${REPO}" "${_wrapper}"
  run bash "${REPO}/script/${_wrapper}.sh" "$@"
  assert_failure 2
  assert_output --regexp "\[${_wrapper}\] ERROR: (-t/)?${_option}(/--target)? requires a value"
  assert_equal "$(cat "${DOCKER_LOG}")" ""
  assert [ ! -e "${HOOK_ARGV_DIR}/pre" ]
}

@test "every value-taking wrapper option is found in the parsers (base#2787)" {
  local _wrapper
  run --separate-stderr eval 'for _wrapper in "${WRAPPERS[@]}"; do
    printf "%s:" "${_wrapper}"; _value_options "${_wrapper}" | sort | paste -sd" "; done'
  assert_success
  assert_line --index 0 "build:--gui --lang --target -t"
  assert_line --index 1 "run:--gui --lang --target -t"
  assert_line --index 2 "exec:--lang --target -t"
  assert_line --index 3 "stop:--lang"
  assert_line --index 4 "prune:--grace --keep --lang --owner --repo --until --workspace"
}

@test "a value option followed by nothing, an empty value, another option or -- exits 2 before any docker call or hook (base#2787)" {
  local _wrapper _option
  for _wrapper in "${WRAPPERS[@]}"; do
    while read -r _option; do
      _assert_missing_value "${_wrapper}" "${_option}" "${_option}"
      _assert_missing_value "${_wrapper}" "${_option}" "${_option}" ""
      _assert_missing_value "${_wrapper}" "${_option}" "${_option}" --dry-run
      _assert_missing_value "${_wrapper}" "${_option}" "${_option}" -- -C "${ALT}"
    done < <(_value_options "${_wrapper}")
  done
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
  _assert_missing_value exec --lang -t devel --lang --dry-run
}

@test "options after -- or inside the container CMD are not checked (base#2787 regression)" {
  run bash "${REPO}/script/exec.sh" --dry-run -t devel -- tool --lang
  assert_success
  assert_line --regexp ' exec .*devel tool --lang$'
  run bash "${REPO}/script/exec.sh" --dry-run tool -t
  assert_success
  assert_line --regexp ' exec .*devel tool -t$'
  run bash "${REPO}/script/exec.sh" --dry-run -- --lang
  assert_success
  assert_line --regexp ' exec .*devel --lang$'
}
