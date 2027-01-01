#!/usr/bin/env bash

setup() {
  export LOG_FORMAT=text
  export QUIET=1
  export WRAPPER_TRANSCRIPT=false
  load "${BATS_TEST_DIRNAME}/test_helper"

  SANDBOX="${BATS_TEST_TMPDIR}/repo"
  WORKSPACE="${BATS_TEST_TMPDIR}/workspace"
  mkdir -p "${SANDBOX}/.base/dist/script/docker/lib" \
           "${SANDBOX}/.base/dist/script/docker/wrapper" \
           "${SANDBOX}/.base/dockerfile" \
           "${SANDBOX}/script/hooks/pre" \
           "${SANDBOX}/script/hooks/post" \
           "${WORKSPACE}/worktree"
  cp /source/dist/script/docker/lib/* "${SANDBOX}/.base/dist/script/docker/lib/"
  touch "${SANDBOX}/.base/dockerfile/Dockerfile.test-tools" \
        "${SANDBOX}/setup.toml" \
        "${SANDBOX}/compose.yaml"
  printf 'v9.9.9-test\n' > "${SANDBOX}/.base/.version"
  write_script "${SANDBOX}/.base/dist/script/docker/wrapper/setup.sh" 'exit 0'

  export HOOK_LOG="${BATS_TEST_TMPDIR}/hook.log"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  export COMPOSE_ENV_LOG="${BATS_TEST_TMPDIR}/compose_env.log"
  export SERVICE_RUNNING=false
  : > "${HOOK_LOG}"
  : > "${DOCKER_LOG}"
  : > "${COMPOSE_ENV_LOG}"

  local _wrapper _kind
  for _wrapper in build run exec stop prune; do
    ln -s "/source/dist/script/docker/wrapper/${_wrapper}.sh" "${SANDBOX}/${_wrapper}.sh"
    for _kind in pre post; do
      write_script "${SANDBOX}/script/hooks/${_kind}/${_wrapper}.sh" \
        "echo '${_kind} ${_wrapper}' >> \"\${HOOK_LOG}\""
    done
  done

  create_mock_dir
  mock_cmd docker '{ printf "docker"; printf " %q" "$@"; printf "\n"; } >> "${DOCKER_LOG}"
case "${1} ${2-}" in
  "images "*) echo "mockuser/app-gone:latest" ;;
  "image inspect") echo "mock-image-id" ;;
  "compose "*)
    if [[ " $* " == *" ps --status running "* ]]; then
      [[ "${SERVICE_RUNNING}" != true ]] || echo "cid"
      exit 0
    fi
    { echo "[compose call]"; env; } >> "${COMPOSE_ENV_LOG}" ;;
esac'
}

teardown() {
  cleanup_mock_dir
}

write_script() {
  printf '#!/usr/bin/env bash\n%s\n' "${2}" > "${1}"
  chmod +x "${1}"
}

seed_env() {
  printf '%s\n' "USER_NAME=tester" "IMAGE_NAME=mockimg" "DOCKER_HUB_USER=mockuser" \
    "PROJECT_NAME=mockproj" "WS_PATH=${WORKSPACE}" "$@" > "${SANDBOX}/.env.generated"
}

run_wrapper() {
  local _wrapper="${1}"
  shift
  run bash "${SANDBOX}/${_wrapper}.sh" "$@" < /dev/null
}

assert_nothing_changed() {
  local _changes
  _changes="$(grep -vE '^docker (ps|images|info|image inspect|network (ls|inspect))( |$)' "${DOCKER_LOG}" || true)"
  assert_equal "${_changes}" ""
  assert_equal "$(< "${HOOK_LOG}")" ""
}

assert_docker_ran() {
  grep -qE "^docker ${1}\$" "${DOCKER_LOG}" && return 0
  printf 'docker never ran: %s\nrecorded:\n' "${1}"
  cat "${DOCKER_LOG}"
  return 1
}

refute_docker_ran() {
  grep -E "^docker ${1}" "${DOCKER_LOG}" || return 0
  printf 'docker must not run: %s\n' "${1}"
  return 1
}

assert_hooks_ran() {
  assert_equal "$(< "${HOOK_LOG}")" "pre ${1}"$'\n'"post ${1}"
}

assert_compose_env() {
  local _wrong
  grep -qxF '[compose call]' "${COMPOSE_ENV_LOG}" || {
    printf 'docker compose was never called\n'
    return 1
  }
  _wrong="$(grep "^${1}=" "${COMPOSE_ENV_LOG}" | grep -vxF "${1}=${2}" || true)"
  assert_equal "${_wrong}" ""
}
