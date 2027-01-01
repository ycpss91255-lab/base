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

_orphan() {
  printf '%s' "${2}" > "${DAEMON}/volume/buildx_buildkit_${1}0_state"
  touch "${DAEMON}/container/buildx_buildkit_${1}0"
}

@test "a killed system run's builder is reclaimed by the next run (base#2660)" {
  _suite 'touch "${DAEMON}/started"; until [[ -e "${DAEMON}/release" ]]; do sleep 0.1; done'
  _run_suite > "${DAEMON}/out" 2>&1 3>&- &
  local _killed=$!
  timeout 30 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  kill -KILL "${_killed}"
  wait "${_killed}" || true
  touch "${DAEMON}/release"
  rm "${DAEMON}/running/$(cat "${DAEMON}/self")"
  rm "${DAEMON}"/builder/*
  run _daemon_holds
  assert_output --partial "buildx_buildkit_"

  printf 'd%.0s' {1..64} > "${DAEMON}/self"
  touch "${DAEMON}/running/$(cat "${DAEMON}/self")"
  _suite 'true'
  run _run_suite
  assert_success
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
  assert_line "buildx_buildkit_base-system-killed-10"
  assert_line "buildx_buildkit_base-system-killed-10_state"

  rm "${DAEMON}/ps_fails"
  run _run_suite
  assert_success
  run _daemon_holds
  refute_line "buildx_buildkit_base-system-killed-10"
  refute_line "buildx_buildkit_base-system-killed-10_state"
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
  ( cd /source && exec just test system ) > "${DAEMON}/out" 2>&1 3>&- &
  local _pid=$! _rc=0
  timeout 60 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  kill -TERM "${_pid}"
  wait "${_pid}" || _rc=$?
  run cat "${DAEMON}/calls"
  assert_output --regexp $'(^|\n)stop '
  assert [ -s "${DAEMON}/name" ]
  assert_output --partial "stop --time 60 $(cat "${DAEMON}/name")"
  assert_line "rm -f $(cat "${DAEMON}/name")"
  assert_equal "${_rc}" 143
  timeout 10 bash -c 'until [[ -e "${DAEMON}/client_stopped" ]]; do sleep 0.1; done'
}

@test "a system run that cannot name its own container warns that a kill would leave its builder (base#2660)" {
  rm "${DAEMON}/self"
  _suite 'true'
  run _run_suite
  assert_success
  assert_output --partial '"body":"ci_system_owner_unknown"'
  assert_output --partial '"severity_text":"WARN"'
  run _daemon_holds
  assert_output ""
}

@test "a system run names its builder to the suite in BASE_SYSTEM_BUILDER (base#2660)" {
  _suite 'echo "${BASE_SYSTEM_BUILDER:-}" > "${DAEMON}/named"; ls "${DAEMON}/builder" > "${DAEMON}/held"'
  run _run_suite
  assert_success
  assert [ -s "${DAEMON}/held" ]
  assert_equal "$(cat "${DAEMON}/named")" "$(cat "${DAEMON}/held")"
}

_docker_after_create() {
  mv "${MOCK_DIR}/docker" "${MOCK_DIR}/docker-daemon"
  mock_cmd docker 'docker-daemon "$@" || exit
[[ "$1 $2" == "buildx create" ]] || exit 0
'"${1}"
}

_run_suite_strict() {
  REPO_ROOT="${TREE}" exec bash -euo pipefail -c '
    _die() { echo "DIE: $*"; exit 1; }
    source /source/dist/script/docker/lib/log.sh
    source /source/script/test/drivers/bats.sh
    _run_system'
}

@test "a system run whose builder fails to start leaves nothing of it (base#2660)" {
  _docker_after_create 'touch "${DAEMON}/created"; exit 1'
  _suite 'touch "${DAEMON}/suite_ran"'
  run _run_suite_strict
  assert_failure
  assert [ -e "${DAEMON}/created" ]
  assert [ ! -e "${DAEMON}/suite_ran" ]
  run _daemon_holds
  assert_output ""
}

@test "a system run stopped by TERM while its builder starts leaves nothing of it (base#2660)" {
  _docker_after_create 'touch "${DAEMON}/created"; until [[ -e "${DAEMON}/release" ]]; do sleep 0.1; done'
  _suite 'touch "${DAEMON}/suite_ran"'
  _run_suite_strict > "${DAEMON}/out" 2>&1 3>&- &
  local _pid=$! _rc=0
  timeout 30 bash -c 'until [[ -e "${DAEMON}/created" ]]; do sleep 0.1; done'
  kill -TERM "${_pid}"
  touch "${DAEMON}/release"
  wait "${_pid}" || _rc=$?
  assert_equal "${_rc}" 143
  assert [ ! -e "${DAEMON}/suite_ran" ]
  run _daemon_holds
  assert_output ""
}
