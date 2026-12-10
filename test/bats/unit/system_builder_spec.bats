#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir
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
  cleanup_mock_dir
}

_run_suite() {
  REPO_ROOT="${TREE}" exec perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash -c '
    _die() { echo "DIE: $*"; exit 1; }
    source /source/script/test/drivers/bats.sh
    _run_system'
}

_suite() {
  printf '@test "subject" {\n  %s\n}\n' "${1}" > "${TREE}/test/bats/system/subject.bats"
}

_daemon_holds() {
  ( cd "${DAEMON}/volume" && ls; cd "${DAEMON}/container" && ls; cd "${DAEMON}/builder" && ls ) | sort
}

_orphan() {
  printf '%s' "${2}" > "${DAEMON}/volume/buildx_buildkit_${1}0_state"
  touch "${DAEMON}/container/buildx_buildkit_${1}0"
}

@test "a system run leaves no BuildKit container or state volume, pass or fail (base#2660)" {
  _suite 'ls "${DAEMON}/container" >> "${DAEMON}/seen"; cat "${DAEMON}"/volume/* > "${DAEMON}/owner"'
  run _run_suite
  assert_success
  run cat "${DAEMON}/seen"
  assert_output --partial "buildx_buildkit_"
  assert_equal "$(cat "${DAEMON}/owner")" "$(cat "${DAEMON}/self")"
  run _daemon_holds
  assert_output ""

  _suite 'false'
  run _run_suite
  assert_failure
  run _daemon_holds
  assert_output ""
}

@test "an interrupted system run stops its suite, then removes its builder (base#2660)" {
  local _signal _pid _rc
  for _signal in INT:130 TERM:143; do
    rm -f "${DAEMON}/started" "${DAEMON}/file_teardown"
    _suite 'touch "${DAEMON}/started"; sleep 60'
    printf 'teardown_file() { _left="$(ls "${DAEMON}/container")"; echo "${_left}" > "${DAEMON}/file_teardown"; }\n' \
      >> "${TREE}/test/bats/system/subject.bats"
    set -m
    _run_suite > "${DAEMON}/out" 2>&1 &
    _pid=$!
    set +m
    timeout 30 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
    kill "-${_signal%:*}" "${_pid}"
    _rc=0
    wait "${_pid}" || _rc=$?
    assert_equal "${_signal%:*} ${_rc}" "${_signal/:/ }"
    run cat "${DAEMON}/file_teardown"
    assert_output --partial "buildx_buildkit_"
    run _daemon_holds
    assert_output ""
  done
}

@test "two system runs use different builders and the first to end leaves the other's alone (base#2660)" {
  _suite 'touch "${DAEMON}/started"; until [[ -e "${DAEMON}/release" ]]; do sleep 0.1; done'
  _run_suite > "${DAEMON}/out" 2>&1 &
  local _first=$!
  timeout 30 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  local _held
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

@test "a system run reclaims only the builders whose run has ended (base#2660)" {
  local _gone _live
  _gone="$(printf 'b%.0s' {1..64})"
  _live="$(printf 'c%.0s' {1..64})"
  touch "${DAEMON}/running/${_live}"
  _orphan base-system-killed-1 "${_gone}"
  _orphan base-system-running-1 "${_live}"
  _orphan base-system-noproof-1 "not-an-id"
  _orphan template-system ""
  _orphan someone-else "${_gone}"
  _suite 'true'

  touch "${DAEMON}/ps_fails"
  run _run_suite
  assert_success
  run _daemon_holds
  assert_line "buildx_buildkit_base-system-killed-10_state"

  rm "${DAEMON}/ps_fails"
  run _run_suite
  assert_success
  run _daemon_holds
  assert_output "$(printf '%s\n' \
    buildx_buildkit_base-system-noproof-10 buildx_buildkit_base-system-noproof-10_state \
    buildx_buildkit_base-system-running-10 buildx_buildkit_base-system-running-10_state \
    buildx_buildkit_someone-else0 buildx_buildkit_someone-else0_state \
    buildx_buildkit_template-system0 buildx_buildkit_template-system0_state | sort)"
}

@test "just test system stops the container it started when the recipe is terminated (base#2660)" {
  export TEST_TOOLS_IMAGE=test-tools:spec COMPOSE_PROJECT_NAME=base-spec XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}"
  mock_cmd docker '
printf "%s\n" "$*" >> "${DAEMON}/calls"
case "$*" in
  "compose run "*)
    while (( $# )); do [[ "$1" == --name ]] && printf "%s" "$2" > "${DAEMON}/name"; shift; done
    touch "${DAEMON}/started"
    trap "touch \"${DAEMON}/client_stopped\"; exit 143" TERM
    sleep 60 & wait ;;
esac'
  local _just
  _just="$(command -v just)"
  mock_cmd just '[[ "$1" == docker ]] || exec "'"${_just}"'" "$@"'
  ( cd /source && exec just test system ) > "${DAEMON}/out" 2>&1 &
  local _pid=$! _rc=0
  timeout 60 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  kill -TERM "${_pid}"
  wait "${_pid}" || _rc=$?
  assert_equal "${_rc}" 143
  assert [ -s "${DAEMON}/name" ]
  run cat "${DAEMON}/calls"
  assert_output --partial "stop --time 60 $(cat "${DAEMON}/name")"
  assert_line "rm -f $(cat "${DAEMON}/name")"
  timeout 10 bash -c 'until [[ -e "${DAEMON}/client_stopped" ]]; do sleep 0.1; done'
}

@test "a system run that fails before it has a builder removes none (base#2660)" {
  _suite 'true'
  SYSTEM_DOCKER_SOCK="${BATS_TEST_TMPDIR}/absent.sock" run _run_suite
  assert_failure
  assert_output --partial "ci_no_docker_socket"
  assert [ ! -e "${DAEMON}/calls" ]
}

@test "a system run that cannot name its own container says what a kill would leave (base#2660)" {
  rm "${DAEMON}/self"
  _suite 'true'
  run _run_suite
  assert_success
  assert_output --partial "a killed run would leave its builder behind"
  run _daemon_holds
  assert_output ""
}
