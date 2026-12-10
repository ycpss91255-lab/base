#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

LIB="/source/dist/script/docker/lib"
FLOOR="v0.43.0"
STEP="v0.43.0-rc9"
TO="v0.43.1"

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  UP="${BATS_TEST_TMPDIR}/up"
  REPO="${BATS_TEST_TMPDIR}/consumer"
  _git_repo "${UP}"
}

_git_repo() {
  git init -q -b main "$1"
  git -C "$1" config user.email t@t
  git -C "$1" config user.name t
}

_commit_all() {
  git -C "$1" add -A
  git -C "$1" commit -q -m "$2"
}

_release() {
  local _ver="$1" _payload="${2:-}"
  git -C "${UP}" rm -rq --ignore-unmatch .
  if [[ -n "${_payload}" ]]; then
    cp -a /source/dist "${UP}/dist"
  else
    mkdir -p "${UP}/dist/script/base"
    printf 'exit 0\n' > "${UP}/dist/script/base/init.sh"
    if [[ -n "${OLD_EVENTS:-}" ]]; then
      mkdir -p "${UP}/dist/script/docker/lib"
      printf '%s\n' ${OLD_EVENTS} > "${UP}/dist/script/docker/lib/log-events.txt"
    fi
    printf 'old\n' > "${UP}/old.txt"
  fi
  cp /source/init.sh "${UP}/init.sh"
  cat > "${UP}/upgrade.sh" <<'DRIVER'
#!/usr/bin/env bash
set -euo pipefail
git subtree pull -q --prefix="$2" "${TEMPLATE_REMOTE}" "$1" --squash -m "chore: upgrade"
[[ -z "${AFTER_PULL:-}" ]] || bash -c "${AFTER_PULL}"
"./$2/init.sh"
DRIVER
  chmod 755 "${UP}/init.sh" "${UP}/upgrade.sh"
  [[ "${_ver}" == none ]] || printf '%s\n' "${_ver}" > "${UP}/.version"
  _commit_all "${UP}" "${_ver}"
  git -C "${UP}" tag "${_ver}"
}

_consumer_at() {
  local _ver="$1" _prefix="${2:-.base}"
  _release "${_ver}"
  _git_repo "${REPO}"
  printf 'FROM scratch\n' > "${REPO}/Dockerfile"
  printf 'mine\n' > "${REPO}/notes.txt"
  _commit_all "${REPO}" "consumer"
  git -C "${REPO}" subtree add -q --prefix="${_prefix}" "${UP}" "${_ver}" --squash
  printf 'kept\n' > "${REPO}/untracked.txt"
  PRE="$(git -C "${REPO}" rev-parse HEAD)"
}

_upgrade() {
  local _prefix="${1:-.base}"
  cd "${REPO}"
  run env TEMPLATE_REMOTE="${UP}" "./${_prefix}/upgrade.sh" "${TO}" "${_prefix}"
}

_pull() {
  git -C "${REPO}" subtree pull -q --prefix=.base "${UP}" "$1" --squash -m "chore: upgrade"
  HEAD_AFTER="$(git -C "${REPO}" rev-parse HEAD)"
}

_check() {
  run bash -c 'source "$1/../../base/upstream.sh"; source "$1/_lib.sh"; source "$1/version_migrate.sh"; require_support_floor "$2" .base "$3"' \
    _ "${LIB}" "${REPO}" "$1"
}

_assert_restored() {
  assert_equal "$(git -C "${REPO}" rev-parse HEAD)" "${PRE}"
  assert_equal "$(git -C "${REPO}" write-tree)" "$(git -C "${REPO}" rev-parse "${PRE}^{tree}")"
  assert_equal "$(git -C "${REPO}" status --porcelain)" "?? untracked.txt"
  assert_equal "$(cat "${REPO}/untracked.txt")" "kept"
}

_assert_kept() {
  assert_equal "$(git -C "${REPO}" rev-parse HEAD^1)" "${PRE}"
  assert_equal "$(cat "${REPO}/.base/.version")" "${TO}"
}

@test "an upgrade from v0.41.0 is refused and the repo is put back (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  _upgrade
  assert_failure
  assert_output --partial "v0.41.0"
  assert_output --partial "Upgrading to ${TO} needs ${FLOOR} or newer"
  assert_output --partial "./.base/upgrade.sh ${STEP}"
  assert_output --partial "./.base/dist/script/base/upgrade.sh ${TO}"
  assert_output --partial "The upgrade was undone"
  _assert_restored
}

@test "the steps are printed when the old base has its own event list (base#2818)" {
  OLD_EVENTS="upgrade_rollback upgrade_rollback_failed" _consumer_at v0.42.0
  _release "${TO}" payload
  _upgrade
  assert_failure
  refute_output --partial "unregistered log body"
  assert_output --partial "v0.42.0"
  assert_output --partial "Upgrading to ${TO} needs ${FLOOR} or newer"
  assert_output --partial "upgrade.sh ${STEP}"
  assert_output --partial "./.base/dist/script/base/upgrade.sh ${TO}"
  assert_output --partial "The upgrade was undone"
  _assert_restored
}

@test "the steps say to stop at the first error and where to read more (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  _upgrade
  assert_failure
  assert_output --partial "If a step reports an error, run nothing else"
  assert_output --partial "https://github.com/ycpss91255-lab/base/blob/main/doc/deprecations.md"
}

@test "the refusal comes before any rewrite (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  _upgrade
  assert_failure
  refute_output --partial "Existing repo detected"
  refute_output --partial "resync"
}

@test "a tracked edit made after the pull stops the undo and survives the printed steps (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  AFTER_PULL='printf edited > notes.txt' _upgrade
  assert_failure
  _assert_kept
  assert_equal "$(cat "${REPO}/notes.txt")" "edited"
  assert_output --partial "The upgrade was NOT undone"
  assert_output --partial "git stash"
  assert_output --partial "git reset --keep ${PRE}"
  refute_output --partial "The upgrade was undone"

  git stash -q
  git reset -q --keep "${PRE}"
  git stash pop -q --index
  assert_equal "$(git rev-parse HEAD)" "${PRE}"
  assert_equal "$(cat notes.txt)" "edited"
  assert_equal "$(cat untracked.txt)" "kept"
}

@test "an edit that is only staged stops the undo (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  AFTER_PULL='printf staged > notes.txt; git add notes.txt; printf "mine\n" > notes.txt' _upgrade
  assert_failure
  _assert_kept
  assert_equal "$(git -C "${REPO}" show :notes.txt)" "staged"
  assert_output --partial "git stash"
}

@test "an edit git was told to ignore stops the undo, with no stash step (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  git -C "${REPO}" update-index --assume-unchanged notes.txt
  printf 'hidden\n' > "${REPO}/notes.txt"
  _upgrade
  assert_failure
  _assert_kept
  assert_equal "$(cat "${REPO}/notes.txt")" "hidden"
  assert_output --partial "git reset --keep ${PRE}"
  refute_output --partial "git stash"
}

@test "an untracked file the undo would overwrite stops the undo and is kept (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  AFTER_PULL='printf mine > .base/old.txt' _upgrade
  assert_failure
  _assert_kept
  assert_equal "$(cat "${REPO}/.base/old.txt")" "mine"
  assert_output --partial "git reset --keep ${PRE}"
  refute_output --partial "The upgrade was undone"
}

@test "a pull that is already on a remote is not undone (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}" payload
  AFTER_PULL='git update-ref refs/remotes/origin/main HEAD' _upgrade
  assert_failure
  _assert_kept
  assert_output --partial "git reset --keep ${PRE}"
  refute_output --partial "git stash"
}

@test "the floor admits its own release candidates and nothing older (base#2818)" {
  local _from
  for _from in v0.42.99 v0.43.0-rc1 v0.43.0; do
    UP="${BATS_TEST_TMPDIR}/up-${_from}"
    REPO="${BATS_TEST_TMPDIR}/repo-${_from}"
    _git_repo "${UP}"
    _consumer_at "${_from}"
    _release "${TO}"
    _pull "${TO}"
    _check "${TO}"
    if [[ "${_from}" == v0.42.99 ]]; then
      assert_failure
      _assert_restored
    else
      assert_success
      assert_output ""
      assert_equal "$(git -C "${REPO}" rev-parse HEAD)" "${HEAD_AFTER}"
    fi
  done
}

@test "an upgrade that stays below the floor is left alone (base#2818)" {
  _consumer_at v0.9.5
  _release v0.42.99
  _pull v0.42.99
  _check v0.42.99
  assert_success
  assert_output ""
  assert_equal "$(git -C "${REPO}" rev-parse HEAD)" "${HEAD_AFTER}"
}

@test "versions from v0.41.0 get the upgrade steps and older ones the re-create steps (base#2818)" {
  local _from
  for _from in v0.41.0 v0.40.99; do
    UP="${BATS_TEST_TMPDIR}/up-${_from}"
    REPO="${BATS_TEST_TMPDIR}/repo-${_from}"
    _git_repo "${UP}"
    _consumer_at "${_from}"
    _release "${TO}"
    _pull "${TO}"
    _check "${TO}"
    assert_failure
    if [[ "${_from}" == v0.41.0 ]]; then
      assert_output --partial "./.base/upgrade.sh ${STEP}"
      refute_output --partial "git subtree add"
    else
      assert_output --partial "git rm -rq .base"
      assert_output --partial "git subtree add --prefix=.base https://github.com/ycpss91255-lab/base.git ${STEP} --squash"
      refute_output --partial "./.base/upgrade.sh ${STEP}"
    fi
  done
}

@test "the first step names the upgrade script the old version really has (base#2818)" {
  _release v0.42.0
  git -C "${UP}" mv upgrade.sh dist/script/base/upgrade.sh
  git -C "${UP}" commit -q -m "the v0.42.0 layout"
  git -C "${UP}" tag -f v0.42.0 > /dev/null
  _git_repo "${REPO}"
  git -C "${REPO}" commit -q --allow-empty -m "consumer"
  git -C "${REPO}" subtree add -q --prefix=.base "${UP}" v0.42.0 --squash
  _release "${TO}"
  _pull "${TO}"
  _check "${TO}"
  assert_failure
  assert_output --partial " ./.base/dist/script/base/upgrade.sh ${STEP}"
  refute_output --partial "./.base/upgrade.sh"
}

@test "a source version that is missing or malformed is refused as unknown (base#2818)" {
  local _from
  for _from in none "not-a-version" "v0.43"; do
    UP="${BATS_TEST_TMPDIR}/up-${_from}"
    REPO="${BATS_TEST_TMPDIR}/repo-${_from}"
    _git_repo "${UP}"
    _consumer_at "${_from}"
    _release "${TO}"
    _pull "${TO}"
    _check "${TO}"
    assert_failure
    assert_output --partial "base unknown"
    assert_output --partial "git subtree add"
    _assert_restored
  done
}

@test "a target version that is missing or malformed leaves the repo alone (base#2818)" {
  local _to
  _consumer_at v0.41.0
  _release "${TO}"
  _pull "${TO}"
  for _to in "" "not-a-version" "v0.43"; do
    _check "${_to}"
    assert_success
    assert_output ""
    assert_equal "$(git -C "${REPO}" rev-parse HEAD)" "${HEAD_AFTER}"
  done
}

@test "a shallow clone whose history ends at the pull is not refused (base#2818)" {
  _consumer_at v0.41.0
  _release "${TO}"
  _pull "${TO}"
  git clone -q --depth 1 "file://${REPO}" "${BATS_TEST_TMPDIR}/shallow"
  REPO="${BATS_TEST_TMPDIR}/shallow"
  _check "${TO}"
  assert_success
  assert_output ""
}

@test "a subtree under another prefix is refused and put back (base#2818)" {
  _consumer_at v0.8.1 template
  _release "${TO}" payload
  _upgrade template
  assert_failure
  assert_output --partial "git rm -rq template"
  assert_output --partial "--prefix=.base"
  _assert_restored
}

@test "merging a branch that already upgraded in steps is not refused (base#2818)" {
  _consumer_at v0.41.0
  git -C "${REPO}" checkout -q -b upgrade
  _release "${STEP}"
  _pull "${STEP}"
  _release "${TO}"
  _pull "${TO}"
  git -C "${REPO}" checkout -q main
  git -C "${REPO}" merge -q --no-ff -m "merge the upgrade" upgrade
  HEAD_AFTER="$(git -C "${REPO}" rev-parse HEAD)"
  _check "${TO}"
  assert_success
  assert_output ""
  assert_equal "$(git -C "${REPO}" rev-parse HEAD)" "${HEAD_AFTER}"
}

@test "a first install, a re-created subtree and a plain commit are not refused (base#2818)" {
  _consumer_at "${TO}"
  _check "${TO}"
  assert_success

  REPO="${BATS_TEST_TMPDIR}/recreated"
  _consumer_at v0.41.0
  git -C "${REPO}" rm -rq .base
  git -C "${REPO}" commit -q -m "remove the old base"
  git -C "${REPO}" subtree add -q --prefix=.base "${UP}" "${TO}" --squash
  _check "${TO}"
  assert_success

  git -C "${REPO}" commit -q --allow-empty -m "later work"
  _check "${TO}"
  assert_success
}

@test "the floor is the one the released-caller window uses (base#2818)" {
  local _window _lib
  _window="$(sed -n 's/^PREV_RELEASE_FLOOR="\(v[0-9.]*\)"$/\1/p' /source/script/test/prepare-prev-release.sh)"
  _lib="$(bash -c 'source "$1/_lib.sh"; source "$1/version_migrate.sh"; printf "%s" "${_SUPPORT_FLOOR}"' _ "${LIB}")"
  assert [ -n "${_window}" ]
  assert_equal "${_lib}" "${_window}"
}
