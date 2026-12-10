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
  _side="$(git -C "${REPO}" commit-tree "${_tree}" -m "Squashed changes" -m "git-subtree-dir: .base")"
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
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  assert_output --partial "no Dockerfile"
  assert_output --partial "run: ./.base/init.sh"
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
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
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

_assert_scaffolded() {
  local _p
  for _p in Dockerfile script/entrypoint.sh script/run.sh \
    test/bats/smoke/shared .github/workflows/main.yaml README.md; do
    assert [ -e "${REPO}/${_p}" ]
  done
}

@test "the first init scaffolds even with an upgrade variable left in the environment (base#1737)" {
  _seed_repo leftover
  mv "${REPO}/.base" "${BATS_TEST_TMPDIR}/subtree"
  git -C "${REPO}" commit -q --allow-empty -m "empty repo"
  mv "${BATS_TEST_TMPDIR}/subtree" "${REPO}/.base"
  _pull_subtree
  cd "${REPO}"
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  _assert_scaffolded
}

@test "the first init after merging another branch scaffolds, upgrade variable or not (base#1737)" {
  local _verb
  for _verb in "" upgrade; do
    _seed_repo "merged${_verb}"
    _commit_all "add base"
    git -C "${REPO}" checkout -q -b topic
    echo one > "${REPO}/topic.txt"
    _commit_all "topic"
    git -C "${REPO}" checkout -q main
    git -C "${REPO}" merge -q --no-ff -m "merge topic" topic
    cd "${REPO}"
    run env _WRAPPER_VERB="${_verb}" bash "${INIT}"
    assert_success
    _assert_scaffolded
  done
}

@test "the first init in a shallow clone scaffolds, upgrade variable or not (base#1737)" {
  _seed_repo full
  _commit_all "add base"
  _pull_subtree
  local _full="${REPO}" _verb
  for _verb in "" upgrade; do
    REPO="${BATS_TEST_TMPDIR}/shallow${_verb}/consumer"
    mkdir -p "${REPO%/*}"
    git clone -q --depth 1 "file://${_full}" "${REPO}"
    cd "${REPO}"
    run env _WRAPPER_VERB="${_verb}" bash "${INIT}"
    assert_success
    _assert_scaffolded
  done
}

@test "init run by hand after a subtree-only upgrade scaffolds (base#1737)" {
  _seed_repo byhand
  printf '# my modules\n' > "${REPO}/README.md"
  _commit_all "subtree only"
  _pull_subtree
  cd "${REPO}"
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  assert [ ! -e Dockerfile ]
  run bash "${INIT}"
  assert_success
  _assert_scaffolded
  assert_equal "$(cat README.md)" "# my modules"
}

@test "upgrading a repo whose only base link is a retired root one refreshes the links (base#1737)" {
  _seed_repo rootlink
  ln -s .base/script/docker/build.sh "${REPO}/build.sh"
  _commit_all "wrappers on the old root layout"
  _pull_subtree
  cd "${REPO}"
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  assert [ ! -L build.sh ]
  assert [ -L script/build.sh ]
  assert [ ! -e Dockerfile ]
}

@test "upgrading a repo whose script links are its own changes nothing outside the subtree (base#1737)" {
  _seed_repo ownlinks
  mkdir -p "${REPO}/tools" "${REPO}/script"
  echo 'echo mine' > "${REPO}/tools/build.sh"
  ln -s ../tools/build.sh "${REPO}/script/build.sh"
  _commit_all "my own links"
  _pull_subtree
  cd "${REPO}"
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  run git status --porcelain --ignored --untracked-files=all
  assert_success
  assert_output ""
}

@test "upgrading a repo with a Dockerfile and no links still runs the resync (base#1737)" {
  _seed_repo nolinks
  printf 'FROM busybox AS devel\n' > "${REPO}/Dockerfile"
  _commit_all "a Dockerfile of my own"
  _pull_subtree
  cd "${REPO}"
  run env _WRAPPER_VERB=upgrade bash "${INIT}"
  assert_success
  assert [ -L script/build.sh ]
}

@test "scaffolding writes through no dangling symlink and leaves the entrypoint mode alone (base#1737)" {
  _seed_repo dangling
  ln -s elsewhere/README.md "${REPO}/README.md"
  mkdir -p "${REPO}/elsewhere" "${REPO}/script"
  touch "${REPO}/elsewhere/keep"
  printf '# mine\n' > "${REPO}/script/entrypoint.sh"
  chmod 644 "${REPO}/script/entrypoint.sh"
  _commit_all "my own files"
  cd "${REPO}"
  run bash "${INIT}"
  assert_success
  assert_output --partial "Keeping existing README.md"
  assert [ ! -e elsewhere/README.md ]
  assert_equal "$(readlink README.md)" "elsewhere/README.md"
  assert_equal "$(stat -c '%a' script/entrypoint.sh)" "644"
}

_seed_driven_consumer() {
  local _work="${BATS_TEST_TMPDIR}/release" _v
  mkdir -p "${_work}"
  tar -C /source --exclude=./.git --exclude=./.prev-release --exclude=./coverage \
    --exclude=./log -cf - . | tar -C "${_work}" -x -o -f -
  git -C "${_work}" init -q -b main
  git -C "${_work}" config user.email t@t
  git -C "${_work}" config user.name t
  for _v in v99.0.0 v99.0.1; do
    echo "${_v}" > "${_work}/.version"
    git -C "${_work}" add -A
    git -C "${_work}" commit -q -m "${_v}"
    git -C "${_work}" tag "${_v}"
  done
  REPO="${BATS_TEST_TMPDIR}/driven/consumer"
  mkdir -p "${REPO}"
  git -C "${REPO}" init -q -b main
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t
  printf '# my modules\n' > "${REPO}/README.md"
  _commit_all "mine"
  git -C "${REPO}" subtree add -q --prefix=.base "file://${_work}" v99.0.0 --squash
}

_assert_driven_upgrade_changes_only_the_subtree() {
  cd "${REPO}"
  run env WRAPPER_TRANSCRIPT=false TEMPLATE_REMOTE="file://${BATS_TEST_TMPDIR}/release" \
    ./.base/upgrade.sh v99.0.1
  assert_success
  assert_equal "$(cat .base/.version)" "v99.0.1"
  assert_equal "$(git ls-files | grep -v '^\.base/')" "README.md"
}

@test "this tree's own upgrade.sh leaves a subtree-only repo alone, and init then sets it up (base#1737)" {
  _seed_driven_consumer
  _assert_driven_upgrade_changes_only_the_subtree
  run ./.base/init.sh
  assert_success
  _assert_scaffolded
  assert_equal "$(cat README.md)" "# my modules"
}

@test "this tree's own upgrade.sh adds no container files in a shallow clone (base#1737)" {
  _seed_driven_consumer
  local _full="${REPO}" _before
  REPO="${BATS_TEST_TMPDIR}/shallow2/consumer"
  mkdir -p "${REPO%/*}"
  git clone -q --depth 2 "file://${_full}" "${REPO}"
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t
  _assert_driven_upgrade_changes_only_the_subtree

  REPO="${BATS_TEST_TMPDIR}/shallow1/consumer"
  mkdir -p "${REPO%/*}"
  git clone -q --depth 1 "file://${_full}" "${REPO}"
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t
  _before="$(git -C "${REPO}" rev-parse HEAD)"
  cd "${REPO}"
  run env WRAPPER_TRANSCRIPT=false TEMPLATE_REMOTE="file://${BATS_TEST_TMPDIR}/release" \
    ./.base/upgrade.sh v99.0.1
  if (( status == 0 )); then
    assert_equal "$(cat .base/.version)" "v99.0.1"
  else
    assert_equal "$(git rev-parse HEAD)" "${_before}"
  fi
  assert_equal "$(git ls-files | grep -v '^\.base/')" "README.md"
  assert [ ! -e Dockerfile ]
}
