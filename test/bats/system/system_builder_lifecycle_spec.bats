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

_nested_run() {
  mkdir -p "${BATS_TEST_TMPDIR}/repo/test/bats/system"
  printf '@test "subject" {\n  printf "%%s" "${BASE_SYSTEM_BUILDER}" > "%s/builder"\n  %s\n}\n' \
    "${BATS_TEST_TMPDIR}" "${1}" > "${BATS_TEST_TMPDIR}/repo/test/bats/system/subject.bats"
  env -u GITHUB_ACTIONS REPO_ROOT="${BATS_TEST_TMPDIR}/repo" BUILDX_CONFIG="${BATS_TEST_TMPDIR}/buildx" bash -c '
    _die() { echo "DIE: $*"; exit 1; }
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
  local _dead="base-system-dead-${BASE_SYSTEM_BUILDER##*-system-}" _owner
  _owner="$(docker create "${TEST_TOOLS_IMAGE}" true)"
  docker rm "${_owner}" >/dev/null
  docker volume create --label "base.system.owner=${_owner}" "buildx_buildkit_${_dead}0_state" >/dev/null
  BUILDX_CONFIG="${BATS_TEST_TMPDIR}/killed" \
    docker buildx create --name "${_dead}" --driver docker-container --bootstrap >/dev/null
  [ "$(_left "${_dead}" | wc -l)" -eq 2 ]

  run _nested_run true
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ -z "$(_left "${_dead}")" ]
  [ "$(_left "${BASE_SYSTEM_BUILDER}" | wc -l)" -eq 2 ]
}
