#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir
  export LOG_FORMAT=json
  export DAEMON="${BATS_TEST_TMPDIR}/daemon"
  mkdir -p "${DAEMON}"/{volume,container,builder,running}
  export SYSTEM_DOCKER_SOCK="${BATS_TEST_TMPDIR}/docker.sock"
  perl -e 'use IO::Socket::UNIX; IO::Socket::UNIX->new(Type=>SOCK_STREAM, Local=>$ARGV[0], Listen=>1) or die $!;' "${SYSTEM_DOCKER_SOCK}"
  export TREE="${BATS_TEST_TMPDIR}/repo"
  mkdir -p "${TREE}/test/bats/system"
  mock_cmd docker '
printf "%s\n" "$*" >> "${DAEMON}/calls"
last="${!#}"
case "$1 $2" in
  "volume ls") for v in "${DAEMON}"/volume/*; do [[ -s "${v}" ]] && printf "%s\n" "${v##*/}"; done; exit 0 ;;
  "volume create") printf "%s" "${4#*=}" > "${DAEMON}/volume/${last}" ;;
  "volume inspect") cat "${DAEMON}/volume/${last}" ;;
  "volume rm") rm "${DAEMON}/volume/${last}" ;;
  "buildx inspect") [[ -e "${DAEMON}/builder/${last}" ]] ;;
  "buildx create")
    touch "${DAEMON}/builder/$4" "${DAEMON}/container/buildx_buildkit_${4}0"
    [[ -e "${DAEMON}/volume/buildx_buildkit_${4}0_state" ]] || touch "${DAEMON}/volume/buildx_buildkit_${4}0_state" ;;
  "buildx rm")
    [[ -e "${DAEMON}/builder/${last}" ]] || exit 1
    rm -f "${DAEMON}/builder/${last}" "${DAEMON}/container/buildx_buildkit_${last}0" "${DAEMON}/volume/buildx_buildkit_${last}0_state" ;;
  "rm -f") rm "${DAEMON}/container/${last}" ;;
  "inspect --type") cat "${DAEMON}/self" ;;
  "ps -q")
    [[ ! -e "${DAEMON}/ps_fails" ]] || exit 1
    for id in "${DAEMON}"/running/*; do [[ "$*" == *"id=${id##*/}"* ]] && printf "%s\n" "${id##*/}"; done; exit 0 ;;
esac'
  printf 'a%.0s' {1..64} > "${DAEMON}/self"
  touch "${DAEMON}/running/$(cat "${DAEMON}/self")"
}

teardown() {
  touch "${DAEMON}/release"
  wait
  cleanup_mock_dir
}

_run_suite() {
  REPO_ROOT="${TREE}" exec perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash -c '
    _die() { echo "DIE: $*"; exit 1; }
    source /source/dist/script/docker/lib/log.sh
    source /source/script/test/drivers/bats.sh
    _run_system'
}

_suite() {
  printf '@test "subject" {\n  %s\n}\n' "${1}" > "${TREE}/test/bats/system/subject.bats"
}

_daemon_holds() {
  ( cd "${DAEMON}/volume" && ls; cd "${DAEMON}/container" && ls; cd "${DAEMON}/builder" && ls ) | sort
}

@test "a system run leaves no BuildKit container or state volume, pass or fail (base#2660)" {
  _suite 'ls "${DAEMON}/container" > "${DAEMON}/seen"'
  run _run_suite
  assert_success
  run cat "${DAEMON}/seen"
  assert_output --partial "buildx_buildkit_"
  run _daemon_holds
  assert_output ""

  _suite 'ls "${DAEMON}/container" > "${DAEMON}/seen_failing"; false'
  run _run_suite
  assert_failure
  run cat "${DAEMON}/seen_failing"
  assert_output --partial "buildx_buildkit_"
  run _daemon_holds
  assert_output ""
}

@test "a system run that fails before it has a builder removes none (base#2660)" {
  _suite 'true'
  SYSTEM_DOCKER_SOCK="${BATS_TEST_TMPDIR}/absent.sock" run _run_suite
  assert_failure
  assert_output --partial "ci_no_docker_socket"
  assert [ ! -e "${DAEMON}/calls" ]
}

_assert_interrupted_run_cleans_up() {
  local _pid _rc=0
  _suite 'touch "${DAEMON}/started"; sleep 60'
  printf 'teardown_file() { _left="$(ls "${DAEMON}/container")"; echo "${_left}" > "${DAEMON}/file_teardown"; }\n' \
    >> "${TREE}/test/bats/system/subject.bats"
  set -m
  _run_suite > "${DAEMON}/out" 2>&1 3>&- &
  _pid=$!
  set +m
  timeout 30 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  kill "-${1}" "${_pid}"
  wait "${_pid}" || _rc=$?
  assert_equal "${1} ${_rc}" "${1} ${2}"
  run cat "${DAEMON}/file_teardown"
  assert_output --partial "buildx_buildkit_"
  run _daemon_holds
  assert_output ""
}

@test "a system run stopped by INT stops its suite, then removes its builder (base#2660)" {
  _assert_interrupted_run_cleans_up INT 130
}

@test "a system run stopped by TERM stops its suite, then removes its builder (base#2660)" {
  _assert_interrupted_run_cleans_up TERM 143
}

@test "two system runs use different builders and the first to end leaves the other's alone (base#2660)" {
  _suite 'touch "${DAEMON}/started"; until [[ -e "${DAEMON}/release" ]]; do sleep 0.1; done'
  _run_suite > "${DAEMON}/out" 2>&1 3>&- &
  local _first=$! _held
  timeout 30 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  _held="$(_daemon_holds)"
  assert [ -n "${_held}" ]

  TREE="${BATS_TEST_TMPDIR}/other"
  mkdir -p "${TREE}/test/bats/system"
  _suite 'ls "${DAEMON}/container" > "${DAEMON}/seen"'
  run _run_suite
  assert_success
  assert_equal "$(wc -l < "${DAEMON}/seen")" 2
  assert_equal "$(_daemon_holds)" "${_held}"

  touch "${DAEMON}/release"
  wait "${_first}"
  run _daemon_holds
  assert_output ""
}
