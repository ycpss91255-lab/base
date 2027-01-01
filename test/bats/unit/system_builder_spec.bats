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
  export HOST_UID=1001 HOSTNAME=aaaaaaaaaaaa
  SUITE_PID=""
  _mock_daemon
  printf 'a%.0s' {1..64} > "${DAEMON}/self"
  touch "${DAEMON}/running/$(cat "${DAEMON}/self")"
}

_mock_daemon() {
  mock_cmd docker '
printf "%s\n" "$*" >> "$DAEMON/calls"
cd "$DAEMON" || exit 1
last="${!#}"
node="buildx_buildkit_${last}0"
case "$1 $2" in
  "volume ls")
    [[ ! -e list_fails ]] || exit 1
    for v in volume/*; do grep -q "^base.system.owner=" "$v" 2>/dev/null && echo "${v##*/}"; done; exit 0 ;;
  "volume create")
    echo "$last" > created_volume
    [[ ! -e collide ]] || echo base.system.run=foreign > "volume/$last"
    if [[ ! -e "volume/$last" ]]; then
      printf "%s\n" "$@" | grep "^base.system\." > "volume/$last"
    fi
    echo "$last" ;;
  "volume inspect")
    [[ -f "volume/$last" && ! -e "fail-$last" ]] || exit 1
    while IFS="=" read -r key value; do
      [[ -z "$key" || "$*" != *"$key"* ]] || echo "$value"
    done < "volume/$last"; exit 0 ;;
  "volume rm") rm "volume/$last" ;;
  "buildx inspect") [[ -e "builder/$last" ]] ;;
  "buildx create")
    node="buildx_buildkit_${4}0"
    touch "builder/$4"
    [[ ! -e unrelated ]] || echo other > "container/$node"
    [[ -e "container/$node" ]] || echo "${node}_state" > "container/$node"
    [[ -e "volume/${node}_state" ]] || touch "volume/${node}_state" ;;
  "buildx rm")
    rm "builder/$last" || exit 1
    [[ "$*" == *--keep-daemon* ]] || rm -f "container/$node" "volume/${node}_state" ;;
  "rm -f")
    for c in container/*; do
      if [[ "$last" == "${c##*/}" || "$last" == "$(sha256sum <<< "${c##*/}" | cut -d" " -f1)" ]]; then rm "$c"; fi
    done ;;
  *) docker-query "$@" ;;
esac'
  _mock_queries
}

_mock_queries() {
  mock_cmd docker-query '
last="${!#}"
node_id() { sha256sum <<< "$1" | cut -d" " -f1; }
case "$1 $2" in
  ps*|"container ls"*)
    [[ ! -e ps_fails ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
    for id in running/*; do [[ "$*" == *"id=${id##*/}"* ]] && echo "${id##*/}"; done
    for c in container/*; do
      [[ -f "$c" ]] || continue
      [[ "$*" == *name=*"${c##*/}"* || "$*" == *"volume=$(cat "$c")"* ]] && node_id "${c##*/}"
    done; exit 0 ;;
  inspect*|"container inspect"*)
    for c in container/*; do [[ "$last" != "$(node_id "${c##*/}")" ]] || last="${c##*/}"; done
    [[ "$last" == buildx_buildkit_* ]] || { cat self; exit; }
    [[ ! -e "fail-$last" ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
    [[ -f "container/$last" ]] || { echo "Error: No such container: $last" >&2; exit 1; }
    [[ "$*" != *".Id"* ]] || node_id "$last"
    [[ "$*" != *".Mounts"* ]] || cat "container/$last" ;;
esac'
}

teardown() {
  touch "${DAEMON}/release"
  if [[ -n "${SUITE_PID:-}" ]]; then wait "$SUITE_PID" || true; fi
  cleanup_mock_dir
}

_run_suite() {
  REPO_ROOT="${TREE}" exec perl -e '$SIG{INT} = "DEFAULT"; exec @ARGV' bash -euo pipefail -c '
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
  SUITE_PID=$!
  local _first=$SUITE_PID _held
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
  SUITE_PID=""
  run _daemon_holds
  assert_output ""
}

_orphan() {
  local node="buildx_buildkit_${1}0"
  printf '%s\n' "base.system.owner=$2" "base.system.run=${1##*-}" "${3-base.system.uid=1001}" > "${DAEMON}/volume/${node}_state"
  echo "${node}_state" > "${DAEMON}/container/${node}"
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

  export HOSTNAME=dddddddddddd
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

_mock_recipe() {
  export TEST_TOOLS_IMAGE=test-tools:spec COMPOSE_PROJECT_NAME=base-spec XDG_RUNTIME_DIR="${BATS_TEST_TMPDIR}"
  mock_cmd docker '
printf "%s\n" "$*" >> "$DAEMON/calls"
cd "$DAEMON" || exit 1
case "$*" in
  "compose run "*)
    while (( $# )); do
      case "$1" in
        --name) echo "$2" > name ;;
        --label) echo "$2" > label ;;
      esac
      shift
    done
    touch present started
    [[ ! -e conflict ]] || { echo "Conflict. The container name \"/$(cat name)\" is already in use" >&2; exit 125; }
    [[ ! -e query_error ]] || exit 1
    trap "touch client_stopped; exit 143" TERM
    sleep 60 >/dev/null 2>&1 3>&- & wait ;;
  ps*|container\ ls*)
    [[ -e started ]] || exit 0
    [[ -s label && "$*" == *"label=$(cat label)"* ]] || exit 0
    [[ ! -e query_error ]] || exit 1
    [[ -e conflict ]] || cat self
    exit 0 ;;
  stop*|rm*)
    [[ "${!#}" != "$(cat name)" && "${!#}" != "$(cat self)" ]] || rm -f present ;;
esac'
  local _just
  _just="$(command -v just)"
  mock_cmd just '[[ "$1" == docker ]] || exec "'"${_just}"'" "$@"'
}

@test "just test system stops the container it started when the recipe is terminated (base#2660)" {
  _mock_recipe
  ( cd /source && exec just test system ) > "${DAEMON}/out" 2>&1 3>&- &
  local _pid=$! _rc=0
  timeout 60 bash -c 'until [[ -e "${DAEMON}/started" ]]; do sleep 0.1; done'
  kill -TERM "${_pid}"
  wait "${_pid}" || _rc=$?
  run cat "${DAEMON}/calls"
  assert_output --regexp $'(^|\n)stop '
  assert [ -s "${DAEMON}/name" ]
  assert_output --partial "stop --time 60 $(cat "${DAEMON}/self")"
  assert_line "rm -f $(cat "${DAEMON}/self")"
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

@test "a system run whose builder fails to start leaves nothing of it (base#2660)" {
  _docker_after_create 'touch "${DAEMON}/created"; exit 1'
  _suite 'touch "${DAEMON}/suite_ran"'
  run _run_suite
  assert_failure
  assert [ -e "${DAEMON}/created" ]
  assert [ ! -e "${DAEMON}/suite_ran" ]
  run _daemon_holds
  assert_output ""
}

@test "a system run stopped by TERM while its builder starts leaves nothing of it (base#2660)" {
  _docker_after_create 'touch "${DAEMON}/created"; until [[ -e "${DAEMON}/release" ]]; do sleep 0.1; done'
  _suite 'touch "${DAEMON}/suite_ran"'
  _run_suite > "${DAEMON}/out" 2>&1 3>&- &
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

_failed_recipe() {
  _mock_recipe
  touch "$DAEMON/$1"
  cd /source
  run --separate-stderr just test system
  assert_failure
  assert [ -e "$DAEMON/started" ]
  assert [ -e "$DAEMON/present" ]
  refute_output --partial "command not found"
}

@test "recipe leaves the existing container after a name conflict (base#2660)" {
  _failed_recipe conflict
  [[ "$stderr" == *"$(cat "$DAEMON/name")"* ]]
}

@test "recipe warns and keeps the container when lookup fails (base#2660)" {
  _failed_recipe query_error
  run grep -iE "$LOOKUP_FAILED" <<< "$stderr"
  assert_success
}

LOOKUP_FAILED='(query|lookup|list|查詢).*(fail|error|失敗)|(fail|error|失敗).*(query|lookup|list|查詢)'

_assert_warned_kept() {
  run grep -F '"body":"ci_system_builder_kept"' <<< "$output"
  assert_success
  assert_output --partial '"severity_text":"WARN"'
  assert_output --partial "$1"
}

_assert_kept() {
  assert [ -f "$DAEMON/volume/${1}_state" ]
  assert [ -f "$DAEMON/container/$1" ]
  _assert_warned_kept "$1"
}

@test "an existing state volume survives a name collision (base#2660)" {
  touch "$DAEMON/collide"
  _suite 'touch "$DAEMON/ran"'
  run _run_suite
  local volume
  volume="$(cat "$DAEMON/created_volume")"
  assert [ -f "$DAEMON/volume/$volume" ]
  assert_equal "$(cat "$DAEMON/volume/$volume")" base.system.run=foreign
  assert_failure
  assert [ ! -e "$DAEMON/ran" ]
  _assert_warned_kept "$volume"
}

@test "cleanup leaves a same-name container mounted elsewhere (base#2660)" {
  touch "$DAEMON/unrelated"
  _suite 'true'
  run _run_suite
  local volume
  volume="$(cat "$DAEMON/created_volume")"
  _assert_kept "${volume%_state}"
}

_changed_volume() {
  export ACTION="$1"
  _suite 'v="$(cat "$DAEMON/created_volume")"; case "$ACTION" in
    missing) echo base.system.uid=1001 > "$DAEMON/volume/$v" ;;
    empty) echo base.system.run= > "$DAEMON/volume/$v" ;;
    failed) touch "$DAEMON/fail-$v" ;;
    unseen) touch "$DAEMON/fail-${v%_state}" ;;
  esac'
  run _run_suite
  local volume
  volume="$(cat "$DAEMON/created_volume")"
  _assert_kept "${volume%_state}"
}

@test "cleanup warns when the run label disappears (base#2660)" {
  _changed_volume missing
}

@test "cleanup warns when the run label is empty (base#2660)" {
  _changed_volume empty
}

@test "cleanup warns when volume inspection fails (base#2660)" {
  _changed_volume failed
}

_unknown_owner() {
  export HOSTNAME="$1"
  local held
  _orphan base-system-other-1 "$(cat "$DAEMON/self")"
  held="$(_daemon_holds)"
  _suite 'cp "$DAEMON/volume/$(cat "$DAEMON/created_volume")" "$DAEMON/labels"'
  run _run_suite
  assert_success
  assert_equal "$(_daemon_holds)" "$held"
  assert_output --partial ci_system_owner_unknown
  run cat "$DAEMON/labels"
  refute_output --partial "base.system.owner=$(cat "$DAEMON/self")"
}

@test "empty HOSTNAME cannot identify the owner (base#2660)" {
  _unknown_owner ""
}

@test "HOSTNAME resolving to another container cannot identify the owner (base#2660)" {
  _unknown_owner bbbbbbbbbbbb
}

_stopped() {
  export NODE=buildx_buildkit_base-system-killed-10
  _orphan base-system-killed-1 "$(printf 'b%.0s' {1..64})" "${1-base.system.uid=1001}"
  _suite 'true'
}

@test "reclaim keeps another user's builder (base#2660)" {
  _stopped base.system.uid=1002
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim keeps builders without a uid label (base#2660)" {
  _stopped ""
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim keeps builders with an empty uid label (base#2660)" {
  _stopped base.system.uid=
  run _run_suite
  _assert_kept "$NODE"
}

@test "unset HOST_UID disables reclaim but allows own cleanup (base#2660)" {
  _stopped
  local held
  held="$(_daemon_holds)"
  unset HOST_UID
  run _run_suite
  assert_success
  assert_equal "$(_daemon_holds)" "$held"
  assert_output --partial ci_system_builder_kept
}

@test "invalid HOST_UID disables reclaim but allows own cleanup (base#2660)" {
  _stopped
  local held
  held="$(_daemon_holds)"
  export HOST_UID=invalid
  run _run_suite
  assert_success
  assert_equal "$(_daemon_holds)" "$held"
  assert_output --partial ci_system_builder_kept
}

@test "reclaim warns when volume listing fails (base#2660)" {
  _stopped
  touch "$DAEMON/list_fails"
  run _run_suite
  assert [ -f "$DAEMON/volume/${NODE}_state" ]
  assert [ -f "$DAEMON/container/$NODE" ]
  _assert_warned_kept ""
  run grep -iE "$LOOKUP_FAILED" <<< "$output"
  assert_success
}

@test "reclaim warns when the owner state is unknown (base#2660)" {
  _stopped
  touch "$DAEMON/ps_fails"
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim warns when volume inspection fails (base#2660)" {
  _stopped
  touch "$DAEMON/fail-${NODE}_state"
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim warns when the owner label is empty (base#2660)" {
  _stopped
  _orphan base-system-killed-1 ""
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim keeps the container when mount inspection fails (base#2660)" {
  _stopped
  touch "$DAEMON/fail-$NODE"
  run _run_suite
  _assert_kept "$NODE"
}

@test "reclaim leaves a container mounted elsewhere (base#2660)" {
  _stopped
  echo other > "$DAEMON/container/$NODE"
  run _run_suite
  _assert_kept "$NODE"
}

@test "recipe labels each run's container with a new random key (base#2660)" {
  _mock_recipe
  touch "$DAEMON/conflict"
  cd /source
  run just test system
  assert [ -e "$DAEMON/started" ]
  assert [ -s "$DAEMON/label" ]
  local first
  first="$(cat "$DAEMON/label")"
  [[ "$first" == base.system.run=?* ]]
  run just test system
  [[ "$(cat "$DAEMON/label")" == base.system.run=?* ]]
  assert [ "$(cat "$DAEMON/label")" != "$first" ]
}

@test "a system run puts its random key in its builder name and volume labels (base#2660)" {
  _suite 'cp "$DAEMON/volume/$(cat "$DAEMON/created_volume")" "$DAEMON/labels"
  echo "$BASE_SYSTEM_BUILDER" > "$DAEMON/named"'
  local key previous="" round
  for round in 1 2; do
    run _run_suite
    assert_success
    key="$(sed -n 's/^base\.system\.run=//p' "$DAEMON/labels")"
    assert [ -n "$key" ]
    assert [ "$key" != "$previous" ]
    previous="$key"
    run cat "$DAEMON/named"
    assert_output --partial "$key"
    run cat "$DAEMON/labels"
    assert_line "base.system.uid=1001"
    assert_line "base.system.owner=$(cat "$DAEMON/self")"
  done
}

@test "cleanup and reclaim remove containers by id, never by name (base#2660)" {
  _stopped
  run _run_suite
  assert_success
  run _daemon_holds
  assert_output ""
  local node own
  own="$(cat "$DAEMON/created_volume")"
  run cat "$DAEMON/calls"
  for node in "$NODE" "${own%_state}"; do
    assert_line --regexp "^rm -f .*$(sha256sum <<< "$node" | cut -d' ' -f1)"
  done
  refute_line --regexp '^rm .*buildx_buildkit_'
  run bash -c 'grep "^buildx rm" "$DAEMON/calls" | grep -vF -- --keep-daemon'
  assert_output ""
}

_docker_first() {
  mv "${MOCK_DIR}/docker" "${MOCK_DIR}/docker-daemon"
  mock_cmd docker "${1}"'
exec docker-daemon "$@"'
}

@test "a builder that fails before its container exists leaves no volume (base#2660)" {
  _docker_first '[[ "$1 $2" != "buildx create" ]] || { touch "$DAEMON/tried"; exit 1; }'
  _suite 'touch "$DAEMON/ran"'
  run _run_suite
  assert_failure
  assert [ -e "$DAEMON/tried" ]
  assert [ ! -e "$DAEMON/ran" ]
  run _daemon_holds
  assert_output ""
}

@test "a state volume whose labels cannot be read back is kept (base#2660)" {
  _docker_first '[[ "$1 $2" != "volume inspect" ]] || exit 1'
  _suite 'touch "$DAEMON/ran"'
  run _run_suite
  local volume
  volume="$(cat "$DAEMON/created_volume")"
  assert [ -f "$DAEMON/volume/$volume" ]
  assert_failure
  assert [ ! -e "$DAEMON/ran" ]
  _assert_warned_kept "$volume"
}

@test "cleanup warns when container inspection fails (base#2660)" {
  _changed_volume unseen
}

@test "a HOST_UID that is no number reclaims nothing even if the label repeats it (base#2660)" {
  local uid held
  for uid in invalid ""; do
    export HOST_UID="$uid"
    _stopped "base.system.uid=$uid"
    held="$(_daemon_holds)"
    run _run_suite
    assert_success
    assert_equal "$(_daemon_holds)" "$held"
    _assert_warned_kept ""
  done
  unset HOST_UID
  _stopped ""
  held="$(_daemon_holds)"
  run _run_suite
  assert_success
  assert_equal "$(_daemon_holds)" "$held"
  _assert_warned_kept ""
}
