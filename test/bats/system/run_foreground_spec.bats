#!/usr/bin/env bats

setup() {
  if [[ ! -S /var/run/docker.sock ]]; then
    skip "system test: /var/run/docker.sock not mounted (run via 'just test system')"
  fi
  cd "$BATS_TEST_TMPDIR"
  local uuid
  read -r uuid < /proc/sys/kernel/random/uuid
  export PROJECT_NAME="run3003-$uuid"
  mkdir -p script/docker dist/script/docker
  ln -s /source/dist/script/docker/lib dist/script/docker/lib
  ln -s /source/dist/script/docker/wrapper/run.sh script/run.sh
  cp /source/dist/script/docker/justfile.docker script/docker/
  printf "mod docker 'script/docker/justfile.docker'\n" > justfile
  printf 'USER_NAME=tester\nIMAGE_NAME=%s\nPROJECT_NAME=%s\n' "$PROJECT_NAME" "$PROJECT_NAME" > .env.generated
  printf 'services:\n  devel:\n    image: alpine:3.20\n    command: sleep 120\n  runtime:\n    image: alpine:3.20\n    command: sleep 120\n' > compose.yaml
  docker compose -p "$PROJECT_NAME" pull devel
}

teardown() {
  if [[ -n "${PROJECT_NAME:-}" && -f "$BATS_TEST_TMPDIR/compose.yaml" ]]; then
    docker compose -p "$PROJECT_NAME" -f "$BATS_TEST_TMPDIR/compose.yaml" down --remove-orphans -t 0
  fi
}

_running() {
  docker ps -q --filter "label=com.docker.compose.project=$PROJECT_NAME"
}

_clients() {
  local proc args
  for proc in /proc/[0-9]*; do
    [[ "$(readlink "$proc/cwd")" == "$BATS_TEST_TMPDIR" ]] || continue
    args="$(tr '\0' ' ' 2>/dev/null < "$proc/cmdline")" || continue
    case "$args" in
      *script/run.sh*|*docker*compose*" exec "*|*docker*compose*" run "*|*docker*compose*" up "*)
        printf '%s %s\n' "$proc" "$args" ;;
    esac
  done
}

_interrupt_run() {
  local signal="$1" expected="$2" pid clients ids deadline
  shift 2
  just docker run "$@" > run.log 2>&1 3>&- &
  pid=$!
  deadline=$((SECONDS + 30))
  while (( SECONDS < deadline )); do
    ids="$(_running)"
    clients="$(_clients)"
    if [[ -n "$ids" && "$clients" == *script/run.sh* && "$clients" == *docker*compose*"$expected"* ]]; then
      break
    fi
    sleep 0.2
  done
  (( SECONDS < deadline )) || { cat run.log; return 1; }
  kill "-$signal" "$pid"
  wait "$pid" || true
  deadline=$((SECONDS + 30))
  while (( SECONDS < deadline )); do
    ids="$(_running)"
    clients="$(_clients)"
    [[ -z "$ids$clients" ]] && return 0
    sleep 0.2
  done
  printf 'containers=%s\nclients=%s\n' "$ids" "$clients"
  cat run.log
  return 1
}

@test "TERM to just alone stops foreground container and clients (#3003)" {
  _interrupt_run TERM "sleep 90" sleep 90
}

@test "KILL to just alone stops foreground container and clients (#3003)" {
  _interrupt_run KILL "sleep 90" sleep 90
}

@test "KILL to just alone stops runtime container and clients with a command (#3003)" {
  _interrupt_run KILL "run --rm runtime sleep 90" -t runtime sleep 90
}

@test "KILL to just alone stops runtime container and clients without a command (#3003)" {
  _interrupt_run KILL "up runtime" -t runtime
}

@test "just docker run -d leaves its container running (#3003)" {
  just docker run -d
  local id
  id="$(_running)"
  [[ -n "$id" ]]
  sleep 3
  [[ "$(_running)" == "$id" ]]
}
