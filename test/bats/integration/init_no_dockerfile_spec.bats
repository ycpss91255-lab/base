#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  INIT="./.base/dist/script/base/init.sh"
}

teardown() {
  cleanup_mock_dir
}

_seed_repo() {
  REPO="${BATS_TEST_TMPDIR}/$1/consumer"
  mkdir -p "${REPO}/.base"
  git -C "${REPO}" init -q -b main
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t
  cp -a /source/dist "${REPO}/.base/dist"
  echo "v0.1.0" > "${REPO}/.base/.version"
}

_commit_all() {
  git -C "${REPO}" add -A
  git -C "${REPO}" commit -q -m "$1"
}

_pull_subtree() {
  local _tree _side _merge
  echo "v0.2.0" > "${REPO}/.base/.version"
  git -C "${REPO}" add -A .base
  _tree="$(git -C "${REPO}" write-tree)"
  _side="$(git -C "${REPO}" commit-tree "${_tree}" -m side)"
  _merge="$(git -C "${REPO}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m pull)"
  git -C "${REPO}" reset -q --hard "${_merge}"
}

_scaffold_files() {
  (
    cd "${REPO}" || exit 1
    find . \( -path ./.git -o -path ./.base \) -prune -o -type f -print \
      | sed 's|^\./||' | LC_ALL=C sort
  ) | while IFS= read -r _p; do
    git -C "${REPO}" check-ignore -q -- "${_p}" || printf '%s\n' "${_p}"
  done | grep -vxF -e Dockerfile -e .gitignore -e .dockerignore -e .gitattributes -e setup.toml
}

@test "scaffolding a repo without a Dockerfile keeps every file it already has (base#1737)" {
  _seed_repo first
  _commit_all "only the subtree"
  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  local _list="${BATS_TEST_TMPDIR}/scaffold"
  _scaffold_files > "${_list}"
  assert grep -Fxq README.md "${_list}"
  assert grep -Fxq .github/workflows/main.yaml "${_list}"
  assert grep -Fxq script/entrypoint.sh "${_list}"

  _seed_repo second
  local _p _bad=""
  while IFS= read -r _p; do
    mkdir -p "${REPO}/$(dirname -- "${_p}")"
    printf 'owner text for %s\n' "${_p}" > "${REPO}/${_p}"
  done < "${_list}"
  _commit_all "a repo with its own files"
  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping existing README.md"
  assert [ -f "${REPO}/Dockerfile" ]
  while IFS= read -r _p; do
    [[ "$(cat -- "${REPO}/${_p}")" == "owner text for ${_p}" ]] || _bad+="${_p}"$'\n'
  done < "${_list}"
  assert_equal "${_bad}" ""
}

@test "upgrading a repo with no Dockerfile and no base links changes nothing outside the subtree (base#1737)" {
  _seed_repo subtree-only
  printf '# my modules\n' > "${REPO}/README.md"
  printf 'test:\n    true\n' > "${REPO}/justfile"
  mkdir -p "${REPO}/.github/workflows"
  printf 'name: mine\n' > "${REPO}/.github/workflows/main.yaml"
  _commit_all "subtree used for its CI scripts only"
  _pull_subtree

  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "no Dockerfile"
  assert_output --partial "cp .base/dist/dockerfile/Dockerfile Dockerfile"
  run git -C "${REPO}" status --porcelain --ignored --untracked-files=all
  assert_success
  assert_output ""
}

@test "upgrading a repo with base links but no Dockerfile refreshes the links and adds no container files (base#1737)" {
  _seed_repo links
  printf '# my data\n' > "${REPO}/README.md"
  mkdir -p "${REPO}/script"
  ln -s "../.base/dist/script/docker/wrapper/build.sh" "${REPO}/script/build.sh"
  _commit_all "wrappers without a container"
  _pull_subtree

  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  assert [ -L "${REPO}/script/run.sh" ]
  assert [ ! -e "${REPO}/Dockerfile" ]
  assert [ ! -e "${REPO}/.github/workflows/main.yaml" ]
  assert_equal "$(cat "${REPO}/README.md")" "# my data"
}

@test "the first subtree add still scaffolds a repo without a Dockerfile (base#1737)" {
  _seed_repo bootstrap
  mv "${REPO}/.base" "${BATS_TEST_TMPDIR}/subtree"
  git -C "${REPO}" commit -q --allow-empty -m "empty repo"
  mv "${BATS_TEST_TMPDIR}/subtree" "${REPO}/.base"
  _pull_subtree

  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  assert [ -f "${REPO}/Dockerfile" ]
  assert [ -f "${REPO}/README.md" ]
  assert [ -f "${REPO}/.github/workflows/main.yaml" ]
}
