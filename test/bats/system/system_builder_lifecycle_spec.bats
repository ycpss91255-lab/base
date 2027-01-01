#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup_file() {
  if [[ ! -S /var/run/docker.sock ]]; then
    skip "system test: /var/run/docker.sock not mounted (run via 'just test system')"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    skip "system test: docker CLI not present"
  fi
}

teardown() {
  [[ -n "${OWNER:-}" ]] || return 0
  docker rm -f "${OWNER}" "buildx_buildkit_${DEAD}0" >/dev/null 2>&1 || true
  docker volume rm "buildx_buildkit_${DEAD}0_state" >/dev/null 2>&1 || true
}

_nested_run() {
  mkdir -p "${BATS_TEST_TMPDIR}/repo/test/bats/system"
  printf '@test "subject" {\n  printf "%%s" "${BASE_SYSTEM_BUILDER}" > "%s/builder"\n  %s\n}\n' \
    "${BATS_TEST_TMPDIR}" "${1}" > "${BATS_TEST_TMPDIR}/repo/test/bats/system/subject.bats"
  env -u GITHUB_ACTIONS REPO_ROOT="${BATS_TEST_TMPDIR}/repo" BUILDX_CONFIG="${BATS_TEST_TMPDIR}/buildx" bash -c '
    _die() { echo "DIE: $*"; exit 1; }
    source /source/dist/script/docker/lib/log.sh
    source /source/script/test/drivers/bats.sh
    _run_system'
}

_left() {
  docker ps -aq --filter "name=buildx_buildkit_${1}0"
  docker volume ls -q --filter "name=buildx_buildkit_${1}0_state"
}

@test "a system run leaves nothing of its builder on the daemon, pass or fail (base#2660)" {
  local _body _want=0 _builder
  for _body in 'docker buildx inspect "${BASE_SYSTEM_BUILDER}"' false; do
    run _nested_run "${_body}"
    echo "${output}"
    [ "${status}" -eq "${_want}" ]
    _builder="$(cat "${BATS_TEST_TMPDIR}/builder")"
    [[ "${_builder}" == base-system-* ]]
    [ "${_builder}" != "${BASE_SYSTEM_BUILDER}" ]
    [ -z "$(_left "${_builder}")" ]
    _want=1
  done
  [ -n "$(_left "${BASE_SYSTEM_BUILDER}")" ]
}

@test "a killed run's builder is reclaimed by the next run, a live run's is not (base#2660)" {
  DEAD="base-system-dead-${BASE_SYSTEM_BUILDER##*-system-}"
  OWNER="$(docker run -d --entrypoint sleep "${TEST_TOOLS_IMAGE}" 900)"
  docker volume create --label "base.system.owner=${OWNER}" "buildx_buildkit_${DEAD}0_state" >/dev/null
  BUILDX_CONFIG="${BATS_TEST_TMPDIR}/killed" \
    docker buildx create --name "${DEAD}" --driver docker-container --bootstrap >/dev/null
  [ "$(_left "${DEAD}" | wc -l)" -eq 2 ]
  docker rm -f "${OWNER}" >/dev/null

  run _nested_run true
  echo "${output}"
  [ "${status}" -eq 0 ]
  local _deadline=$(( SECONDS + 60 ))
  while [[ -n "$(_left "${DEAD}")" ]] && (( SECONDS < _deadline )); do sleep 1; done
  [ -z "$(_left "${DEAD}")" ]
  [ "$(_left "${BASE_SYSTEM_BUILDER}" | wc -l)" -eq 2 ]
}
