#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup_file() {
  if [[ ! -S "${SYSTEM_DOCKER_SOCK:-/var/run/docker.sock}" ]]; then
    skip "system test: docker socket not mounted (run via 'just test system')"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    skip "system test: docker CLI not present"
  fi
  if ! docker compose version >/dev/null 2>&1; then
    skip "system test: docker compose plugin not present"
  fi
  TEST_TOOLS_IMAGE="$(/source/script/test/test.sh --test-tools-image)"
  export TEST_TOOLS_IMAGE
  if ! docker image inspect "${TEST_TOOLS_IMAGE}" >/dev/null 2>&1; then
    skip "system test: tooling image ${TEST_TOOLS_IMAGE} not in the daemon (run via 'just test system')"
  fi
}

setup() {
  local _uniq
  _uniq="$(basename "${BATS_TEST_TMPDIR}")-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')"
  PROJECT="base-net-${_uniq}"
  export HOST_UID=0 HOST_GID=0
  export BASE_CHECKOUT_PATH="/nonexistent/${PROJECT}"
  OVERRIDE="${BATS_TEST_TMPDIR}/no-mounts.yaml"
  cat > "${OVERRIDE}" <<'YAML'
services:
  ci:
    volumes: !reset []
  ci-system:
    volumes: !reset []
  coverage:
    volumes: !reset []
YAML
}

teardown() {
  [[ -n "${PROJECT:-}" ]] || return 0
  local _id
  while IFS= read -r _id; do
    [[ -z "${_id}" ]] || docker rm -f "${_id}" >/dev/null 2>&1 || true
  done < <(docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}")
  while IFS= read -r _id; do
    [[ -z "${_id}" ]] || docker network rm "${_id}" >/dev/null 2>&1 || true
  done < <(docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}")
}

_run_service() {
  local _service="${1}" _script="${2}"
  docker compose -p "${PROJECT}" -f /source/compose.yaml -f "${OVERRIDE}" \
    run --rm -T --entrypoint /bin/sh "${_service}" -c "${_script}" </dev/null
}

_network_count() {
  local _by_label _by_name
  _by_label="$(docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}")"
  _by_name="$(docker network ls -q --filter "name=^${PROJECT}_")"
  printf '%s\n%s\n' "${_by_label}" "${_by_name}" | sort -u | grep -c . || true
}

_running_count() {
  docker ps -q --filter "label=com.docker.compose.project=${PROJECT}" | grep -c . || true
}

_await_running() {
  local _want="${1}" _i
  for _i in $(seq 1 120); do
    [[ "$(_running_count)" -ge "${_want}" ]] && return 0
    sleep 0.5
  done
  printf 'never saw %s running container(s) of %s\n' "${_want}" "${PROJECT}" >&2
  return 1
}

@test "a finished test run leaves no compose network, pass or fail (#2635)" {
  local _service _count
  for _service in ci ci-system coverage; do
    run _run_service "${_service}" 'exit 0'
    printf '%s rc=%s\n%s\n' "${_service}" "${status}" "${output}"
    [ "${status}" -eq 0 ]
    run _run_service "${_service}" 'exit 7'
    printf '%s rc=%s\n%s\n' "${_service}" "${status}" "${output}"
    [ "${status}" -eq 7 ]
    _count="$(_network_count)"
    printf '%s left %s network(s)\n' "${_service}" "${_count}"
    [ "${_count}" -eq 0 ]
  done
}

@test "of two concurrent test runs the first to finish leaves the other unharmed and no network stays (#2635)" {
  local _short _long _rc=0 _count
  _run_service ci 'while [ ! -e /tmp/stop ]; do sleep 0.2; done; echo survivor' \
    > "${BATS_TEST_TMPDIR}/long.out" 2>&1 3>&- &
  _long=$!
  _await_running 1
  _run_service ci 'sleep 2; echo finished' > "${BATS_TEST_TMPDIR}/short.out" 2>&1 3>&- &
  _short=$!
  _await_running 2
  wait "${_short}" || _rc=$?
  cat "${BATS_TEST_TMPDIR}/short.out"
  [ "${_rc}" -eq 0 ]
  [ "$(_running_count)" -eq 1 ]
  docker exec "$(docker ps -q --filter "label=com.docker.compose.project=${PROJECT}")" touch /tmp/stop
  wait "${_long}" || _rc=$?
  cat "${BATS_TEST_TMPDIR}/long.out"
  [ "${_rc}" -eq 0 ]
  grep -q survivor "${BATS_TEST_TMPDIR}/long.out"
  _count="$(_network_count)"
  printf 'left %s network(s)\n' "${_count}"
  [ "${_count}" -eq 0 ]
}
