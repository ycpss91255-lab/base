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

_link_paths() {
  printf '%s\n' .hadolint.yaml justfile script/justfile \
    script/{build,run,exec,stop,prune,setup,setup_tui}.sh \
    script/docker/justfile.docker script/base/justfile.base \
    script/base/completions.sh script/template/justfile.template \
    script/template/new.sh
}

_base_file() {
  case "$1" in
    .hadolint.yaml) printf 'dist/.hadolint.yaml' ;;
    justfile|script/justfile) printf 'dist/script/justfile' ;;
    script/*/*) printf 'dist/%s' "$1" ;;
    *) printf 'dist/script/docker/wrapper/%s' "${1##*/}" ;;
  esac
}

_set_base_release() {
  local _p
  rm -rf "${CONSUMER}/.base/dist"
  cp -a /source/dist "${CONSUMER}/.base/dist"
  echo "$1" > "${CONSUMER}/.base/.version"
  while IFS= read -r _p; do
    printf '# shipped by %s\n' "$1" >> "${CONSUMER}/.base/$(_base_file "${_p}")"
  done < <(_link_paths | grep -vxF justfile)
}

_pull_release() {
  local _tree _side
  _set_base_release "$1"
  git -C "${CONSUMER}" add -A .base
  _tree="$(git -C "${CONSUMER}" write-tree)"
  _side="$(git -C "${CONSUMER}" commit-tree "${_tree}" -m side)"
  git -C "${CONSUMER}" reset -q --hard \
    "$(git -C "${CONSUMER}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m pull)"
}

_seed_consumer_with_copies() {
  local _p
  _seed_consumer
  _set_base_release v0.1.0
  while IFS= read -r _p; do
    mkdir -p "${CONSUMER}/$(dirname -- "${_p}")"
    cp "${CONSUMER}/.base/$(_base_file "${_p}")" "${CONSUMER}/${_p}"
  done < <(_link_paths)
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer with plain copies of base's files"
}

_assert_links_followed() {
  local _p _bad=""
  while IFS= read -r _p; do
    [[ -L "${CONSUMER}/${_p}" ]] \
      && cmp -s "${CONSUMER}/${_p}" "${CONSUMER}/.base/$(_base_file "${_p}")" \
      || _bad+="${_p}"$'\n'
  done < <(_link_paths)
  assert_equal "${_bad}" ""
}

@test "an untouched copy of the previous release's file becomes the link on upgrade (base#2682)" {
  _seed_consumer_with_copies
  _pull_release v0.2.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  refute_output --partial "Keeping your own"
  _assert_links_followed
}

@test "an untouched copy two releases old becomes the link too (base#2682)" {
  _seed_consumer_with_copies
  _pull_release v0.2.0
  _pull_release v0.3.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  refute_output --partial "Keeping your own"
  _assert_links_followed
}

@test "an edited copy of an old release and a copy of another base file are kept (base#2682)" {
  _seed_consumer_with_copies
  printf 'echo mine\n' >> "${CONSUMER}/script/run.sh"
  cp "${CONSUMER}/script/build.sh" "${CONSUMER}/script/stop.sh"
  git -C "${CONSUMER}" commit -q -am "the owner's own wrappers"
  _pull_release v0.2.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping your own script/run.sh:"
  assert_output --partial "Keeping your own script/stop.sh:"
  assert_equal "$(tail -1 "${CONSUMER}/script/run.sh")" "echo mine"
  assert [ ! -L "${CONSUMER}/script/stop.sh" ]
  assert [ -L "${CONSUMER}/script/build.sh" ]
}

@test "a copy older than a shallow clone's history is kept and named (base#2682)" {
  _seed_consumer_with_copies
  _pull_release v0.2.0
  local _full="${CONSUMER}"
  CONSUMER="${BATS_TEST_TMPDIR}/shallow"
  git clone -q --depth 1 "file://${_full}" "${CONSUMER}"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping script/build.sh:"
  assert_output --partial "it may be an untouched copy of an older base version"
  assert_output --partial "delete it and run ./.base/init.sh to get the current version"
  assert [ ! -L "${CONSUMER}/script/build.sh" ]
}

@test "replacing a plain copy of base's file prints which file was replaced (base#2682)" {
  _seed_consumer_with_copies
  _pull_release v0.2.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  local _p
  while IFS= read -r _p; do
    assert_line --partial "Replacing ${_p}: "
  done < <(_link_paths)
  run bash "${INIT}"
  assert_success
  refute_output --partial "Replacing "
}

@test "a copy from a release that shipped the file at another path becomes the link (base#2682)" {
  _seed_consumer
  mkdir -p "${CONSUMER}/.base/script/docker" "${CONSUMER}/script"
  printf '#!/bin/sh\necho flat layout\n' > "${CONSUMER}/.base/script/docker/run.sh"
  chmod 755 "${CONSUMER}/.base/script/docker/run.sh"
  cp "${CONSUMER}/.base/script/docker/run.sh" "${CONSUMER}/script/run.sh"
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer on the flat layout"
  rm -rf "${CONSUMER}/.base/script"
  _pull_release v0.2.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  refute_output --partial "script/run.sh: it is not"
  assert [ -L "${CONSUMER}/script/run.sh" ]
}

@test "a copy that differs only in mode, line endings or one space is the owner's (base#2682)" {
  _seed_consumer_with_copies
  chmod 644 "${CONSUMER}/script/build.sh"
  sed -i 's/$/\r/' "${CONSUMER}/script/run.sh"
  sed -i '1s/$/ /' "${CONSUMER}/script/stop.sh"
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "small edits"
  printf '* text=auto\n' > "${CONSUMER}/.gitattributes"
  git -C "${CONSUMER}" add .gitattributes
  git -C "${CONSUMER}" commit -q -m "normalize line endings"
  local _want _p
  _want="$(cd "${CONSUMER}" && stat -c '%a %n' script/{build,run,stop}.sh && sha256sum script/{build,run,stop}.sh)"
  _pull_release v0.2.0
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  for _p in build run stop; do
    assert_output --partial "Keeping your own script/${_p}.sh:"
    assert [ ! -L "script/${_p}.sh" ]
  done
  assert_equal "$(stat -c '%a %n' script/{build,run,stop}.sh && sha256sum script/{build,run,stop}.sh)" "${_want}"
}

@test "a copy of the current file with another mode is the owner's (base#2682)" {
  _seed_consumer
  mkdir -p "${CONSUMER}/script"
  cp "${CONSUMER}/.base/dist/script/docker/wrapper/run.sh" "${CONSUMER}/script/run.sh"
  chmod 644 "${CONSUMER}/script/run.sh"
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping your own script/run.sh:"
  assert_equal "$(stat -c '%a' script/run.sh)" "644"
}

@test "a .hadolint.yaml symlink to the owner's file is kept and not staged (base#2682)" {
  _seed_consumer
  mkdir -p "${CONSUMER}/lint"
  cp /source/dist/.hadolint.yaml "${CONSUMER}/lint/own.yaml"
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer"
  ln -s lint/own.yaml "${CONSUMER}/.hadolint.yaml"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping your own .hadolint.yaml:"
  assert_equal "$(readlink .hadolint.yaml)" "lint/own.yaml"
  run git diff --cached --name-only
  assert_success
  refute_line ".hadolint.yaml"
}
