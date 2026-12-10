#!/usr/bin/env bash

_rollback_setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  create_mock_dir
  mock_config_gen_docker
  TMP_ROOT="$(mktemp -d)"
  REPO_DIR="${TMP_ROOT}/myapp_test"
  mkdir -p "${REPO_DIR}/.base"
  cp -a /source/. "${REPO_DIR}/.base/"
  rm -rf "${REPO_DIR}/.base/.git"
  cd "${REPO_DIR}" || return 1
  git init -q
  git config user.email t@t
  git config user.name t
  bash .base/dist/script/base/init.sh > /dev/null 2>&1
  _rc9_ignores | tee .gitignore > .dockerignore
  git add -A
  git commit -q -m rc9
}

_rc9_ignores() {
  printf '%s\n' .env .env.local .env.local.toml .env.generated .env.bak .env.local.bak \
    env.local.toml compose.yaml .setup.conf.bak setup.toml.bak .setup.conf.local \
    .setup.conf.local.bak setup.local.toml coverage/ .Dockerfile.generated \
    .docker.xauth log/ /deploy/
}

_untracked() {
  git ls-files -z --others --exclude-standard > "$1"
}

_rollback_before() {
  PRE_HEAD="$(git rev-parse HEAD)"
  _untracked "${TMP_ROOT}/before"
}

_upgrade_merge() {
  local _tree _side _merge
  _tree="$(git rev-parse 'HEAD^{tree}')"
  _side="$(git commit-tree "${_tree}" -m $'Squashed .base\n\ngit-subtree-dir: .base')"
  _merge="$(git commit-tree "${_tree}" -p HEAD -p "${_side}" -m upgrade)"
  git update-ref HEAD "${_merge}"
}

_upgrade_init() {
  _upgrade_merge
  run env _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
}

_rc9_rollback() {
  local _path _known
  local -a _before=() _after=()
  git reset -q --hard "${PRE_HEAD}"
  _untracked "${TMP_ROOT}/after"
  mapfile -d '' -t _before < "${TMP_ROOT}/before"
  mapfile -d '' -t _after < "${TMP_ROOT}/after"
  for _path in "${_after[@]}"; do
    for _known in "${_before[@]}"; do
      [[ "${_known}" != "${_path}" ]] || continue 2
    done
    rm -f -- "${_path}"
  done
}

_fingerprint() {
  local _file
  for _file in "$@"; do
    printf '%s %s %s\n' "${_file}" "$(stat -c %a "${_file}")" "$(sha256sum < "${_file}")"
  done
}

_upgrade_then_rollback() {
  local _want
  _want="$(_fingerprint "$@")"
  _rollback_before
  _upgrade_init
  _rc9_rollback
  run _fingerprint "$@"
  assert_output "${_want}"
  run git status --porcelain
  refute_output --partial ".bak"
  refute_output --partial "setup.toml"
  _upgrade_init
  run _fingerprint "$@"
  assert_output "${_want}"
}

_kept() {
  local _file
  for _file in "$@"; do
    if [[ -f "${_file}" ]] && cmp -s "${TMP_ROOT}/mine" "${_file}"; then
      return 0
    fi
  done
  return 1
}
