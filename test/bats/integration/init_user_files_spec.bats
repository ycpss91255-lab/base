#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  CONSUMER="${BATS_TEST_TMPDIR}/consumer"
  INIT="./.base/dist/script/base/init.sh"
}

teardown() {
  cleanup_mock_dir
}

_seed_consumer() {
  mkdir -p "${CONSUMER}/.base"
  git -C "${CONSUMER}" init -q -b main
  git -C "${CONSUMER}" config user.email t@t
  git -C "${CONSUMER}" config user.name t
  cp -a /source/dist "${CONSUMER}/.base/dist"
  echo "v0.0.0-test" > "${CONSUMER}/.base/.version"
  printf 'FROM busybox AS devel\n' > "${CONSUMER}/Dockerfile"
}

_merged_paths() {
  printf '%s\n' .dockerignore .gitattributes .gitignore
}

_own_paths() {
  bash "/source/dist/script/base/init.sh" --list-installed-paths \
    | grep -vxFf <(_merged_paths) | grep -vxF setup.toml
}

_plant_own_files() {
  local _p
  while IFS= read -r _p; do
    mkdir -p "${CONSUMER}/$(dirname -- "${_p}")"
    printf '# written by the repo owner: %s\n' "${_p}" > "${CONSUMER}/${_p}"
  done < <(_own_paths)
  while IFS= read -r _p; do
    printf '# owner rule for %s\n' "${_p}" > "${CONSUMER}/${_p}"
  done < <(_merged_paths)
  { printf '# owner setup\n'; cat /source/dist/setup.toml; } > "${CONSUMER}/setup.toml"
}

_assert_own_files_unchanged() {
  local _p _bad=""
  while IFS= read -r _p; do
    if [[ -L "${CONSUMER}/${_p}" ]] \
      || [[ "$(cat -- "${CONSUMER}/${_p}")" != "# written by the repo owner: ${_p}${1:-}" ]]; then
      _bad+="${_p}"$'\n'
    fi
  done < <(_own_paths)
  assert_equal "${_bad}" ""
}

@test "init leaves every file the repo owner wrote at an installed path unchanged (base#2682)" {
  _seed_consumer
  _plant_own_files
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer with its own files"
  assert [ "$(_own_paths | wc -l)" -gt 20 ]

  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  _assert_own_files_unchanged
  run bash "${INIT}"
  assert_success
  _assert_own_files_unchanged

  local _p
  while IFS= read -r _p; do
    assert grep -Fxq "# owner rule for ${_p}" "${CONSUMER}/${_p}"
  done < <(_merged_paths)
  assert_equal "$(head -1 "${CONSUMER}/setup.toml")" "# owner setup"
}

@test "init names every kept link path and stages none of the owner's uncommitted edits (base#2682)" {
  _seed_consumer
  _plant_own_files
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer with its own files"
  local _p
  while IFS= read -r _p; do
    printf 'uncommitted\n' >> "${CONSUMER}/${_p}"
  done < <(_own_paths)

  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  for _p in justfile script/justfile script/build.sh script/run.sh script/docker/justfile.docker; do
    assert_output --partial "Keeping your own ${_p}:"
  done
  _assert_own_files_unchanged $'\nuncommitted'
  run git -C "${CONSUMER}" diff --cached --name-only
  assert_success
  local _staged="${output}"
  while IFS= read -r _p; do
    refute grep -Fxq -- "${_p}" <<<"${_staged}"
  done < <(_own_paths)
}
