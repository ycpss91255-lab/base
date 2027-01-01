#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  export QUIET=1
  export WRAPPER_TRANSCRIPT=false
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"

  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  export COMPOSE_ENV_LOG="${BATS_TEST_TMPDIR}/compose_env.log"
  create_mock_dir
  mock_cmd docker '[[ "${1}" != run ]] || exec /usr/local/bin/toml-bridge --tables
{ printf "docker"; printf " %q" "$@"; printf "\n"; } >> "${DOCKER_LOG}"
[[ "${1}" == compose ]] || exit 0
if [[ " $* " == *" ps --status running "* ]]; then
  echo "cid"
  exit 0
fi
{ echo "[compose call]"; env; } >> "${COMPOSE_ENV_LOG}"'
  export CONFIG_GEN_IMAGE=config-gen:setup-spec

  REPO_DIR="${BATS_TEST_TMPDIR}/myapp_test"
  mkdir -p "${REPO_DIR}/.base"
  cp -a /source/. "${REPO_DIR}/.base/"
  cp "${REPO_DIR}/.base/dist/setup.toml" "${REPO_DIR}/setup.toml"
  touch "${REPO_DIR}/Dockerfile"
  local _wrapper
  for _wrapper in build exec stop; do
    ln -s ".base/dist/script/docker/wrapper/${_wrapper}.sh" "${REPO_DIR}/${_wrapper}.sh"
  done
  SETUP="${REPO_DIR}/.base/dist/script/docker/wrapper/setup.sh"
}

teardown() {
  cleanup_mock_dir
}

set_build_arg() {
  run bash "${SETUP}" add build.arg "${1}" --base-path "${REPO_DIR}"
  assert_success
  run bash "${SETUP}" apply --base-path "${REPO_DIR}"
  assert_success
  run grep -xF "${1}" "${REPO_DIR}/.env.generated"
  assert_success
  : > "${DOCKER_LOG}"
  : > "${COMPOSE_ENV_LOG}"
}

@test "a build arg named TARGET reaches docker compose and leaves the requested target alone (#3140)" {
  set_build_arg TARGET=devel
  run grep -F 'TARGET: ${TARGET' "${REPO_DIR}/compose.yaml"
  assert_success
  run bash "${REPO_DIR}/build.sh" runtime
  assert_success
  run bash "${REPO_DIR}/exec.sh" -t runtime ls
  assert_success
  run grep -E '^docker compose .* build .*runtime$' "${DOCKER_LOG}"
  assert_success
  run grep -E '^docker compose .* exec runtime ls$' "${DOCKER_LOG}"
  assert_success
  run grep -xF '[compose call]' "${COMPOSE_ENV_LOG}"
  assert_success
  local _wrong
  _wrong="$(grep '^TARGET=' "${COMPOSE_ENV_LOG}" | grep -vxF 'TARGET=devel' || true)"
  assert_equal "${_wrong}" ""
}

@test "a build arg DRY_RUN=false does not turn stop.sh --prune --dry-run into a real stop (#3140)" {
  set_build_arg DRY_RUN=false
  run bash "${REPO_DIR}/stop.sh" --prune --dry-run
  assert_success
  assert_output --partial '[dry-run] docker network prune -f'
  run grep -E ' down | prune ' "${DOCKER_LOG}"
  assert_failure 1
}
