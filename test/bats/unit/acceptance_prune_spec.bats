#!/usr/bin/env bats

setup() {
  export CI_RUN_KEY=retry
  export calls="${BATS_TEST_TMPDIR}/calls"
  sed '$d' "${BATS_TEST_DIRNAME}/../../../script/ci/acceptance.sh" > "${BATS_TEST_TMPDIR}/functions.sh"
  cat > "${BATS_TEST_TMPDIR}/run.sh" <<'SCRIPT'
#!/usr/bin/env bash
source "${BATS_TEST_TMPDIR}/functions.sh"
probe="${BATS_TEST_TMPDIR}/probe"

docker() {
  case "$*" in
    "network create e2e_prune_probe-ci-retry")
      echo create >> "$calls"
      touch "$probe"
      ;;
    "network ls"*)
      echo list >> "$calls"
      if [[ -f "$probe" ]]; then
        echo e2e_prune_probe-ci-retry
      fi
      ;;
    *) exit 91 ;;
  esac
}

sleep() {
  echo "sleep $*" >> "$calls"
}

just() {
  [[ "$*" == 'docker prune --networks --until 1s' ]] || exit 92
  echo prune >> "$calls"
  local attempt
  attempt="$(grep -cx prune "$calls")"
  (( attempt <= 60 )) || exit 93
  case "$scenario" in
    error)
      echo 'Cannot connect to the Docker daemon' >&2
      return 1
      ;;
    busy_error)
      echo 'Error response from daemon: a prune operation is already running' >&2
      return 1
      ;;
    retained) return 0 ;;
    retry | busy | vanished)
      if [[ "$scenario" == busy || "$attempt" == 1 ]]; then
        if [[ "$scenario" == vanished ]]; then
          rm -f "$probe"
          echo 'Error response from daemon: a prune operation is already running'
          echo '{"body":"prune_skipped_concurrent","attributes":{"display":"another prune is running on this daemon, skipped network"}}' >&2
        else
          echo 'Error response from daemon: a prune operation is already running' >&2
          echo 'prune_skipped_concurrent: another prune is running on this daemon, skipped network' >&2
        fi
        return 0
      fi
      ;;
  esac
  rm -f "$probe"
  echo 'Deleted Networks:'
  echo e2e_prune_probe-ci-retry
}

_assert_prune
SCRIPT
}

_run_prune() {
  run env scenario="$1" bash "${BATS_TEST_TMPDIR}/run.sh"
  trace="$(< "$calls")"
}

@test "acceptance prune fails immediately when the probe remains" {
  _run_prune retained
  [ "$status" -ne 0 ]
  [[ "$output" == *'ERROR: just docker prune --networks did not remove the probe network'* ]]
  [[ "$trace" == $'create\nsleep 2\nprune\nlist' || "$trace" == $'create\nsleep 2\nprune\nlist\nlist' ]]
}

@test "acceptance prune reports a daemon failure without retrying" {
  _run_prune error
  [ "$status" -ne 0 ]
  [[ "$output" == *'Cannot connect to the Docker daemon'* ]]
  [ "$trace" = $'create\nsleep 2\nprune' ]
}

@test "acceptance prune succeeds on the first removal" {
  _run_prune success
  [ "$status" -eq 0 ]
  [[ "$output" == *'Deleted Networks:'* ]]
  [ "$trace" = $'create\nsleep 2\nprune\nlist' ]
}

@test "acceptance prune waits and retries after a concurrent prune" {
  _run_prune retry
  [ "$status" -eq 0 ]
  [ "$trace" = $'create\nsleep 2\nprune\nsleep 5\nprune\nlist' ]
  [[ "$output" == *'a prune operation is already running'* ]]
  [[ "$output" == *'another prune is running on this daemon, skipped network'* ]]
  [[ "$output" == *'Deleted Networks:'* ]]
}

@test "acceptance prune reports contention after 60 skipped attempts" {
  _run_prune busy
  [ "$status" -ne 0 ]
  [[ "$output" != *'did not remove the probe network'* ]]
  local expected=$'create\nsleep 2\nprune' i message
  for ((i = 1; i < 60; i++)); do
    expected+=$'\nsleep 5\nprune'
  done
  [ "$trace" = "$expected" ]
  message="$(grep '^ERROR.*another prune kept running' <<< "$output")"
  grep -qw 60 <<< "$message"
  [ "$(grep -c 'a prune operation is already running' <<< "$output")" -eq 60 ]
}

@test "acceptance prune retries even if the probe vanished during the skip" {
  _run_prune vanished
  [ "$status" -eq 0 ]
  [ "$trace" = $'create\nsleep 2\nprune\nsleep 5\nprune\nlist' ]
  [[ "$output" == *'a prune operation is already running'* ]]
}

@test "acceptance prune does not retry a nonzero exit that mentions contention" {
  _run_prune busy_error
  [ "$status" -ne 0 ]
  [[ "$output" == *'a prune operation is already running'* ]]
  [ "$trace" = $'create\nsleep 2\nprune' ]
}
