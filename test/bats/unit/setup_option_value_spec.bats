#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
  REPO="${TEMP_DIR}/repo"
  CALLS="${TEMP_DIR}/calls"
  export CALLS
  mkdir -p "${REPO}/.base" "${TEMP_DIR}/bin"
  cp -r /source/dist "${REPO}/.base/dist"
  printf '[deploy]\ngpu_mode = "off"\n' > "${REPO}/setup.toml"
  local _tool
  for _tool in docker git; do
    printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s $*" >> "${CALLS}"\n' "${_tool}" > "${TEMP_DIR}/bin/${_tool}"
    chmod +x "${TEMP_DIR}/bin/${_tool}"
  done
  export PATH="${TEMP_DIR}/bin:${PATH}"
  SETUP="${REPO}/.base/dist/script/docker/wrapper/setup.sh"
  LIB="/source/dist/script/docker/lib"
  cd "${REPO}"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

_value_options() {
  awk -v fn="${1}" '
    $0 == fn "() {" { inside = 1; next }
    inside && /^}/ { exit }
    !inside { next }
    /^ +-[-a-zA-Z|]+\)/ { arm = $1; sub(/\).*/, "", arm) }
    /shift 2/ && arm != "" { gsub(/\|/, "\n", arm); print arm; arm = "" }
    /;;$/ { arm = "" }
  ' "${2}"
}

_files() {
  find "${REPO}" -path "${REPO}/.base" -prune -o -path "${REPO}/log" -prune \
    -o -type f -exec md5sum {} + | sort -k2
}

_assert_missing_value() {
  local _option="${1}" _before
  shift
  : > "${CALLS}"
  _before="$(_files)"
  run timeout 60 bash "$@" < /dev/null
  assert_failure 2
  assert_output --partial "ERROR: ${_option} requires a value"
  assert_equal "$(cat "${CALLS}")" ""
  assert_equal "$(_files)" "${_before}"
}

_assert_every_option() {
  local _function="${1}" _file="${2}" _option _found=0
  shift 2
  while read -r _option; do
    _found=1
    _assert_missing_value "${_option}" "$@" "${_option}"
    _assert_missing_value "${_option}" "$@" "${_option}" ""
    _assert_missing_value "${_option}" "$@" "${_option}" --dry-run
    _assert_missing_value "${_option}" "$@" "${_option}" --
  done < <(_value_options "${_function}" "${_file}")
  assert_equal "${_found}" 1
}

@test "every value-taking option of setup.sh is found in the parsers (base#2858)" {
  local _subcommand
  for _subcommand in set show list add remove reset; do
    assert_equal "$(_value_options "_setup_${_subcommand}" "${LIB}/setup_cmd.sh" | sort | paste -sd' ')" "--base-path --lang"
  done
  assert_equal "$(_value_options _setup_check_drift "${LIB}/drift.sh" | sort | paste -sd' ')" "--base-path --lang"
  assert_equal "$(_value_options _setup_apply "${LIB}/setup_cmd.sh" | sort | paste -sd' ')" \
    "--base-path --gui --lang --local-conf --output -o"
  assert_equal "$(_value_options _setup_deploy "${LIB}/setup_cmd.sh" | sort | paste -sd' ')" \
    "--base-path --lang --local-conf --output --stage -o"
}

@test "setup set, show, list, add, remove: an option without a value exits 2 and changes nothing (base#2858)" {
  local _subcommand
  for _subcommand in set show list add remove; do
    _assert_every_option "_setup_${_subcommand}" "${LIB}/setup_cmd.sh" "${SETUP}" "${_subcommand}"
  done
}

@test "setup check-drift, reset, apply, deploy: an option without a value exits 2 and changes nothing (base#2858)" {
  _assert_every_option _setup_check_drift "${LIB}/drift.sh" "${SETUP}" check-drift
  _assert_every_option _setup_reset "${LIB}/setup_cmd.sh" "${SETUP}" reset -y
  _assert_every_option _setup_apply "${LIB}/setup_cmd.sh" "${SETUP}" apply
  _assert_every_option _setup_deploy "${LIB}/setup_cmd.sh" "${SETUP}" deploy -y
  _assert_missing_value --lang "${SETUP}" reset -y --lang -q
  _assert_missing_value --output "${SETUP}" deploy -y --output -q
}

@test "setup set --lang --local KEY VALUE does not write the committed setup.toml (base#2858)" {
  _assert_missing_value --lang "${SETUP}" set --lang --local deploy.gpu_mode force
}

@test "an unsupported --lang value still only warns and continues (base#2858 regression)" {
  run bash "${SETUP}" set --lang xx --bogus
  assert_failure 1
  assert_output --partial "unsupported --lang value xx"
  assert_output --partial "--bogus"
}

@test "setup set KEY -1 still reaches the value check (base#2858 regression)" {
  run bash "${SETUP}" set deploy.gpu_count -1
  assert_failure
  refute_output --partial "requires a value"
  refute_output --partial "Unknown argument"
}
