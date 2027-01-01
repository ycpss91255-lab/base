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

_seed_consumer_without_root_dockerfile() {
  CONSUMER="$1/consumer"
  _seed_consumer
  rm "${CONSUMER}/Dockerfile"
}

_seeded_paths() {
  printf '%s\n' README.md doc/README.zh-TW.md doc/README.zh-CN.md \
    doc/README.ja.md doc/test/TEST.md doc/changelog/CHANGELOG.md \
    .github/workflows/main.yaml script/entrypoint.sh \
    test/bats/smoke/shared/consumer_env.bats
}

_describe_paths() {
  local _p
  while IFS= read -r _p; do
    if [[ -L "${CONSUMER}/${_p}" ]]; then
      printf 'link %s %s\n' "$(readlink -- "${CONSUMER}/${_p}")" "${_p}"
    elif [[ -e "${CONSUMER}/${_p}" ]]; then
      printf '%s %s %s\n' "$(stat -c '%a' -- "${CONSUMER}/${_p}")" \
        "$(sha256sum < "${CONSUMER}/${_p}" | cut -d' ' -f1)" "${_p}"
    else
      printf 'absent %s\n' "${_p}"
    fi
  done
}

_files_outside_base() {
  (cd "${CONSUMER}" && find . -path ./.git -prune -o -path ./.base -prune \
    -o ! -type d -print) | sed 's|^\./||' | LC_ALL=C sort
}

_other_new_repo_paths() {
  printf '%s\n' Dockerfile compose.yaml .env .env.generated .env.local \
    test/bats/smoke/{devel-test,runtime-test}/.gitkeep
}

@test "an empty repo still gets the same nine project files, contents and modes (base#1737)" {
  umask 022
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/empty"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  refute_output --partial "Keeping your own"
  assert cmp script/entrypoint.sh .base/dist/dockerfile/entrypoint.sh
  assert_equal "$(stat -c '%a' script/entrypoint.sh)" "755"
  assert_equal "$(_seeded_paths | grep -vxF script/entrypoint.sh | _describe_paths)" \
"644 31a60f04d6e7813b3404f535f798f0c88d2f216b373fd9c8281984b9ed643093 README.md
644 8cdc36624480d7a2628ec51246f80c1a0176b5e4c03708dbac189878eef6eafc doc/README.zh-TW.md
644 8cdc36624480d7a2628ec51246f80c1a0176b5e4c03708dbac189878eef6eafc doc/README.zh-CN.md
644 8cdc36624480d7a2628ec51246f80c1a0176b5e4c03708dbac189878eef6eafc doc/README.ja.md
644 39171cf038b2a18a13accb067b026ae6c9ae277f9a3c485708dbe32e042c2a69 doc/test/TEST.md
644 27a408db8a4efe04f310049bd0bbde8a63eb7465e0b8f20486b4538774665fd5 doc/changelog/CHANGELOG.md
644 3bdff773f8be46842de4749e49c0a3a757d05ae0e8b5d3de8d06bc6a21329867 .github/workflows/main.yaml
644 e47912d176bd10cc9497247d7151885f3b3380dcaabe79107a3f7d0e7d1eff6a test/bats/smoke/shared/consumer_env.bats"
  assert_equal "$(_files_outside_base)" \
    "$({ bash "${INIT}" --list-installed-paths; _seeded_paths; _other_new_repo_paths; } | LC_ALL=C sort -u)"
}

_plant_seeded_files() {
  local _p
  while IFS= read -r _p; do
    mkdir -p "${CONSUMER}/$(dirname -- "${_p}")"
    printf 'written by the repo owner: %s\n' "${_p}" > "${CONSUMER}/${_p}"
    chmod 750 "${CONSUMER}/${_p}"
    [[ "${_p}" != script/entrypoint.sh ]] || chmod 640 "${CONSUMER}/${_p}"
  done
}

@test "without a root Dockerfile init keeps the contents and modes of all nine project files (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/own"
  _seeded_paths | _plant_seeded_files
  git -C "${CONSUMER}" add -A
  git -C "${CONSUMER}" commit -q -m "consumer with its own project files"
  local _want
  _want="$(_seeded_paths | _describe_paths)"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_equal "$(_seeded_paths | _describe_paths)" "${_want}"
  run bash "${INIT}"
  assert_success
  assert_equal "$(_seeded_paths | _describe_paths)" "${_want}"
}

_link_seeded_paths_to() {
  local _p
  while IFS= read -r _p; do
    mkdir -p "${CONSUMER}/$(dirname -- "${_p}")" "$1/$(dirname -- "${_p}")"
    ln -s "$1/${_p}" "${CONSUMER}/${_p}"
  done < <(_seeded_paths)
}

@test "without a root Dockerfile init keeps symlinked project files and what they point to (base#1737)" {
  local _owner="${BATS_TEST_TMPDIR}/owner" _links _targets
  CONSUMER="${_owner}"
  _seeded_paths | _plant_seeded_files
  _targets="$(_seeded_paths | _describe_paths)"
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/linked"
  _link_seeded_paths_to "${_owner}"
  _links="$(_seeded_paths | _describe_paths)"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_equal "$(_seeded_paths | _describe_paths)" "${_links}"
  CONSUMER="${_owner}"
  assert_equal "$(_seeded_paths | _describe_paths)" "${_targets}"
}

@test "without a root Dockerfile init keeps dangling project symlinks and creates no target (base#1737)" {
  local _owner="${BATS_TEST_TMPDIR}/owner" _links _absent
  for _absent in script/entrypoint.sh none; do
    _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/${_absent##*/}"
    _link_seeded_paths_to "${_owner}"
    rm -f "${CONSUMER}/${_absent}"
    _links="$(_seeded_paths | grep -vxF "${_absent}" | _describe_paths)"
    cd "${CONSUMER}"
    run bash "${INIT}"
    assert_equal "$(find "${_owner}" ! -type d | LC_ALL=C sort)" ""
    assert_equal "$(_seeded_paths | grep -vxF "${_absent}" | _describe_paths)" "${_links}"
    assert_success
  done
}

_assert_only_missing_created() {
  local _kept="$1" _missing _want_kept _want_missing
  _missing="$(_seeded_paths | grep -vxFf <(printf '%s\n' "${_kept}"))"
  CONSUMER="${BATS_TEST_TMPDIR}/empty/consumer"
  _want_missing="$(_describe_paths <<<"${_missing}")"
  _seed_consumer_without_root_dockerfile "$2"
  _plant_seeded_files <<<"${_kept}"
  _want_kept="$(_describe_paths <<<"${_kept}")"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_equal "$(_describe_paths <<<"${_kept}")" "${_want_kept}"
  assert_equal "$(_describe_paths <<<"${_missing}")" "${_want_missing}"
}

@test "without a root Dockerfile init keeps the project files present and creates only the missing ones (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/empty"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  local _first
  _first="$(printf '%s\n' README.md doc/README.zh-CN.md \
    doc/changelog/CHANGELOG.md .github/workflows/main.yaml)"
  _assert_only_missing_created "${_first}" "${BATS_TEST_TMPDIR}/first"
  _assert_only_missing_created \
    "$(_seeded_paths | grep -vxFf <(printf '%s\n' "${_first}"))" \
    "${BATS_TEST_TMPDIR}/second"
}

@test "a generated TEST.md counts the tests in the owner's own smoke spec (base#1737)" {
  local _spec="test/bats/smoke/shared/consumer_env.bats"
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/counted"
  mkdir -p "${CONSUMER}/test/bats/smoke/shared"
  printf '@test "%s" { true; }\n' one two three > "${CONSUMER}/${_spec}"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  run cat doc/test/TEST.md
  assert_output --partial "**3 tests** total"
  assert_line "### ${_spec} (3)"
}

@test "without a root Dockerfile init names each kept project file once and does not call it created (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/named"
  _seeded_paths | _plant_seeded_files
  ln -sf "${BATS_TEST_TMPDIR}/nowhere" "${CONSUMER}/doc/README.ja.md"
  mv "${CONSUMER}/doc/README.zh-CN.md" "${CONSUMER}/doc/own.md"
  ln -s own.md "${CONSUMER}/doc/README.zh-CN.md"
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  local _p _bad=""
  while IFS= read -r _p; do
    [[ "$(grep -cF -- "Keeping your own ${_p}" <<<"${output}")" == 1 ]] \
      || _bad+="not named once: ${_p}"$'\n'
    ! grep -F -- "${_p}" <<<"${output}" | grep -q 'Created' \
      || _bad+="called created: ${_p}"$'\n'
  done < <(_seeded_paths)
  assert_equal "${_bad}" ""
  refute_line --regexp 'Created .*translations'
  refute_output --partial "follow base updates"
}

@test "the README and its translations are reported kept or created separately (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/readme"
  printf 'README.md\n' | _plant_seeded_files
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping your own README.md"
  refute_output --partial "Keeping your own doc/"
  refute_line --regexp 'Created README\.md'

  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/translations"
  printf 'doc/README.%s.md\n' zh-TW zh-CN ja | _plant_seeded_files
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping your own doc/README.zh-TW.md"
  assert_output --partial "Keeping your own doc/README.zh-CN.md"
  assert_output --partial "Keeping your own doc/README.ja.md"
  refute_output --partial "Keeping your own README.md"
  assert_line --regexp 'Created README\.md'
  refute_line --regexp 'Created .*(translations|doc/README)'
}

@test "one kept translation is named alone and the set is not called created (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/one-translation"
  printf 'doc/README.zh-CN.md\n' | _plant_seeded_files
  cd "${CONSUMER}"
  run bash "${INIT}"
  assert_success
  assert_equal "$(grep -oE 'Keeping your own [[:alnum:]_./-]+[[:alnum:]]' <<<"${output}")" \
    "Keeping your own doc/README.zh-CN.md"
  refute_line --regexp 'Created (README\.md \+ )?doc/ translations'
  refute_line --regexp 'Created .*README\.zh-CN\.md'
  assert_line --regexp 'Created README\.md'
}

@test "a kept project file is logged as init_user_file_kept with its path (base#1737)" {
  _seed_consumer_without_root_dockerfile "${BATS_TEST_TMPDIR}/logged"
  _seeded_paths | _plant_seeded_files
  cd "${CONSUMER}"
  LOG_FORMAT=json run bash "${INIT}"
  assert_success
  local _p _bad=""
  while IFS= read -r _p; do
    grep -F '"init_user_file_kept"' <<<"${output}" \
      | grep -qE "\"path\": ?\"${_p//./\\.}\"" || _bad+="${_p}"$'\n'
  done < <(_seeded_paths)
  assert_equal "${_bad}" ""
}

@test "--help says a repo without a root Dockerfile keeps the files it already has (base#1737)" {
  run bash /source/dist/script/base/init.sh --help
  assert_success
  run awk '/Carries none of them/ { on = 1 } on && /^$/ { exit } on' <<<"${output}"
  assert_output --partial "Carries none of them"
  assert_output --regexp '[Kk]eep|[Kk]ept|[Mm]issing|[Pp]reserv|already exist'
}
