#!/usr/bin/env bats

export BATS_TEST_TIMEOUT=600
bats_require_minimum_version 1.5.0

setup() {
  if [[ ! -S /var/run/docker.sock ]] || ! docker compose version >/dev/null 2>&1; then
    skip "requires docker and compose"
  fi
  export LOG_FORMAT=text QUIET=1 BASE_RECLAIM_GRACE=36500d
  TMP_ROOT="$(mktemp -d -t base-exit-XXXXXX)"
  UNIQ="exitcode$(printf '%s' "${TMP_ROOT##*-}" | tr '[:upper:]' '[:lower:]')"
  mkdir -p "${TMP_ROOT}/${UNIQ}/.base" "${TMP_ROOT}/${UNIQ}/script"
  cd "${TMP_ROOT}/${UNIQ}"
  cp -a /source/dist /source/dockerfile /source/.version .base/
  ln -s ../.base/dist/script/docker/wrapper/run.sh script/run.sh
  mkdir script/docker
  ln -s ../../.base/dist/script/docker/justfile.docker script/docker/justfile.docker
  ln -s ../.base/dist/script/justfile script/justfile
  ln -s script/justfile justfile
  cat > Dockerfile <<'DOCK'
FROM alpine:3.20 AS sys
FROM sys AS devel-base
FROM devel-base AS devel
FROM sys AS runtime-base
FROM runtime-base AS runtime
CMD ["sh", "-c", "sleep 1; exit 3"]
DOCK
}

_prepare_stage() {
  printf '%s\n' '[deploy]' 'gpu_mode = "off"' 'dri_groups = "off"' \
    '[gui]' 'mode = "off"' '[lifecycle]' "restart = \"$1\"" > setup.toml
  timeout -k 10 180 .base/dist/script/docker/wrapper/setup.sh apply --base-path "$PWD"
  PROJECT="$(sed -n 's/^PROJECT_NAME=//p' .env.generated | tr -d '"')"
  [ -n "${PROJECT}" ]
}

_ids() {
  docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}"
}

teardown() {
  if [[ -n "${PROJECT:-}" ]]; then
    _ids | xargs -r docker rm -f >/dev/null
    docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}" | xargs -r docker network rm >/dev/null
  fi
  [[ -n "${UNIQ:-}" ]] || return 0
  docker images --filter "reference=*/${UNIQ}" --format '{{.Repository}}:{{.Tag}}' | xargs -r docker rmi -f >/dev/null
  rm -rf "${TMP_ROOT}"
}

@test "foreground runtime succeeds despite a failed one-off container" {
  echo 'CMD ["sh", "-c", "exit 0"]' >> Dockerfile
  _prepare_stage no
  run -7 timeout -k 10 180 docker compose -p "${PROJECT}" --env-file .env.generated \
    --profile '*' run -T runtime sh -c 'exit 7' < /dev/null
  [ "$(docker inspect -f '{{.State.ExitCode}}' "$(_ids)")" = 7 ]
  run -0 timeout -k 10 120 ./script/run.sh -t runtime
}

@test "run.sh returns the foreground runtime exit code and removes the container" {
  _prepare_stage no
  run timeout -k 10 120 ./script/run.sh -t runtime
  echo "status=$status $output"
  [ -z "$(_ids)" ]
  [ "$status" -eq 3 ]
}

@test "just docker run forwards the foreground runtime exit code and removes the container" {
  _prepare_stage no
  run timeout -k 10 120 just docker run -t runtime
  echo "status=$status $output"
  [ -z "$(_ids)" ]
  [ "$status" -eq 3 ]
}

@test "foreground runtime restarts twice before returning its final exit code" {
  _prepare_stage on-failure:2
  run timeout -k 10 120 ./script/run.sh --no-rm -t runtime
  echo "status=$status $output"
  [ "$(docker inspect -f '{{.RestartCount}} {{.State.ExitCode}}' "$(_ids)")" = "2 3" ]
  [ "$status" -eq 3 ]
}

@test "run.sh succeeds when stop.sh terminates the foreground runtime" {
  ln -s ../.base/dist/script/docker/wrapper/stop.sh script/stop.sh
  echo 'CMD ["sh","-c","trap \"exit 143\" TERM; echo ready; while :; do sleep 1; done"]' >> Dockerfile
  _prepare_stage unless-stopped
  timeout -k 10 180 ./script/run.sh --no-rm -t runtime > run.log 2>&1 3>&- &
  local pid=$! cid="" rc=0
  for ((i=0; i<100; i++)); do
    cid="$(_ids)"
    if [[ -n "$cid" ]] && docker logs "$cid" 2>&1 | grep -qx ready; then
      break
    fi
    sleep 1
  done
  [ "$i" -lt 100 ]
  timeout -k 5 60 docker wait "$cid" > exit-code 3>&- &
  local waiter=$!
  timeout -k 10 45 ./script/stop.sh
  wait "$pid" || rc=$?
  echo "run.sh status=$rc"
  wait "$waiter"
  [ "$(cat exit-code)" = 143 ]
  [ "$rc" -eq 0 ]
}
