#!/usr/bin/env bash

seed_wrapper_sandbox() {
    local _wrapper="${1:?BUG: seed_wrapper_sandbox expects a wrapper name}"
    local _subject="/source/dist/script/docker/wrapper/${_wrapper}.sh"
    assert_spec_subject "${_subject}" "the wrapper whose options this spec runs"

    unset TEST_TOOLS_IMAGE BUILDKIT_PROGRESS QUIET SETUP_GUI COMPOSE_PROFILES
    export LOG_FORMAT=text
    TEMP_DIR="$(mktemp -d)"
    SANDBOX="${TEMP_DIR}/repo"
    BIN_DIR="${TEMP_DIR}/bin"
    export DOCKER_LOG="${TEMP_DIR}/docker.log"
    export DOCKER_PROGRESS_LOG="${TEMP_DIR}/docker-progress.log"
    export SETUP_LOG="${TEMP_DIR}/setup.log"
    export COMPOSE_PS_FILE="${TEMP_DIR}/compose-ps"
    export TEMP_DIR SANDBOX BIN_DIR
    : > "${DOCKER_LOG}"
    : > "${DOCKER_PROGRESS_LOG}"
    : > "${SETUP_LOG}"
    : > "${COMPOSE_PS_FILE}"

    seed_wrapper_repo "${SANDBOX}"
    ln -s "${_subject}" "${SANDBOX}/${_wrapper}.sh"
    _seed_docker_stub
    export PATH="${BIN_DIR}:${PATH}"
}

seed_wrapper_repo() {
    local _repo="${1:?BUG: seed_wrapper_repo expects a directory}"
    local _base="${_repo}/.base"
    mkdir -p "${_base}/dist/script/docker/lib" \
             "${_base}/dist/script/docker/wrapper" \
             "${_base}/dockerfile"
    cp /source/dist/script/docker/lib/* "${_base}/dist/script/docker/lib/"
    touch "${_base}/dockerfile/Dockerfile.test-tools"
    printf 'v9.9.9-test\n' > "${_base}/.version"
    printf '# stub\n' > "${_repo}/setup.toml"
    printf '# stub\n' > "${_repo}/compose.yaml"
    printf '%s\n' USER_NAME=tester IMAGE_NAME=mockimg DOCKER_HUB_USER=mockuser \
        > "${_repo}/.env.generated"

    cat > "${_base}/dist/script/docker/wrapper/setup.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${SETUP_LOG}"
STUB
    chmod +x "${_base}/dist/script/docker/wrapper/setup.sh"
}

_seed_docker_stub() {
    mkdir -p "${BIN_DIR}"
    cat > "${BIN_DIR}/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "docker $*" >> "${DOCKER_LOG}"
printf '%s\n' "${BUILDKIT_PROGRESS:-unset} docker $*" >> "${DOCKER_PROGRESS_LOG}"
case " $* " in
  " image inspect "*) printf 'sha256:%064d\n' 0 ;;
  " compose "*" ps "*) grep -xF -- "${!#}" "${COMPOSE_PS_FILE}" || true ;;
  " compose "*" build "*)
    printf '#1 [devel-test 1/1] RUN bats /smoke\n#1 DONE 0.1s\n' ;;
esac
STUB
    chmod +x "${BIN_DIR}/docker"
}

_docker_calls() {
    local _ere="${1:?BUG: _docker_calls expects a pattern}"
    [[ -s "${DOCKER_LOG}" ]] \
        || fail "docker was never called, so nothing here says what the option did. Output was: ${output:-}"
    grep -E -- "${_ere}" "${DOCKER_LOG}" || true
}

assert_docker_call() {
    local _calls
    _calls="$(_docker_calls "${1:?BUG: assert_docker_call expects a pattern}")" \
        || fail "${_calls}"
    [[ -n "${_calls}" ]] \
        || fail "no docker call matches '${1}'. Calls were: $(< "${DOCKER_LOG}")"
}

refute_docker_call() {
    local _calls
    _calls="$(_docker_calls "${1:?BUG: refute_docker_call expects a pattern}")" \
        || fail "${_calls}"
    [[ -z "${_calls}" ]] || fail "docker was called with '${1}': ${_calls}"
}
