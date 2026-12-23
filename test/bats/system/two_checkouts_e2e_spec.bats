#!/usr/bin/env bats

setup() {
  export BATS_NO_PARALLELIZE_WITHIN_FILE=true
  if [[ ! -S /var/run/docker.sock ]] || ! docker compose version >/dev/null 2>&1; then
    skip "system test: docker socket or compose plugin not present (run via 'just test system')"
  fi
  export LOG_FORMAT=text QUIET=1 BASE_RECLAIM_GRACE=36500d
  TMP_ROOT="$(mktemp -d -t base-twocheckouts-XXXXXX)"
  UNIQ="twoco$(printf '%s' "${TMP_ROOT##*-}" | tr '[:upper:]' '[:lower:]')"
  A="${TMP_ROOT}/a/${UNIQ}"
  B="${TMP_ROOT}/b/${UNIQ}"
  export TMP_ROOT UNIQ A B
  local _d
  for _d in "${A}" "${B}"; do
    mkdir -p "${_d}/.base" "${_d}/script"
    cp -a /source/dist "${_d}/.base/dist"
    cp -a /source/dockerfile "${_d}/.base/dockerfile"
    cp /source/.version "${_d}/.base/.version"
    touch "${_d}/justfile"
    ln -s ../.base/dist/script/docker/wrapper/run.sh "${_d}/script/run.sh"
    ln -s ../.base/dist/script/docker/wrapper/stop.sh "${_d}/script/stop.sh"
    cat > "${_d}/Dockerfile" <<'DOCK'
FROM alpine:3.20 AS sys
FROM sys AS devel-base
FROM devel-base AS devel
CMD ["sleep", "infinity"]
DOCK
    printf '%s\n' '[deploy]' 'gpu_mode = "off"' 'dri_groups = "off"' \
      '[gui]' 'mode = "off"' > "${_d}/setup.toml"
    "${_d}/.base/dist/script/docker/wrapper/setup.sh" apply --base-path "${_d}" \
      >"${TMP_ROOT}/apply.log" 2>&1 || { cat "${TMP_ROOT}/apply.log" >&2; return 1; }
  done
  PROJECT="$(sed -n 's/^PROJECT_NAME=//p' "${A}/.env.generated" | tr -d '"')"
  export PROJECT
}

teardown() {
  [[ -n "${PROJECT:-}" ]] || return 0
  local _p
  for _p in "${PROJECT}" "${PROJECT}-2"; do
    docker ps -aq --filter "label=com.docker.compose.project=${_p}" | xargs -r docker rm -f >/dev/null
    docker network ls -q --filter "label=com.docker.compose.project=${_p}" | xargs -r docker network rm >/dev/null
  done
  docker images --filter "reference=*/${UNIQ}" --format '{{.Repository}}:{{.Tag}}' | xargs -r docker rmi -f >/dev/null
  rm -rf "${TMP_ROOT}"
}

_ids() { docker ps -aq --no-trunc --filter "label=com.docker.compose.project=${PROJECT}" "$@"; }

@test "two checkouts resolve one project, and B's stop and run leave A's running container alone (base#1550)" {
  [ "${PROJECT}" = "$(sed -n 's/^PROJECT_NAME=//p' "${B}/.env.generated" | tr -d '"')" ]
  run "${A}/script/run.sh" -d
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  local _a
  _a="$(_ids --filter status=running)"
  [ -n "${_a}" ]

  run "${B}/script/stop.sh"
  echo "${output}"
  [ "$(_ids --filter status=running)" = "${_a}" ]
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"${A}"* ]]

  run "${B}/script/run.sh" -d
  echo "${output}"
  [ "$(_ids --filter status=running)" = "${_a}" ]
  [ "${status}" -ne 0 ]

  run "${B}/script/run.sh" -- true
  echo "${output}"
  [ "$(_ids --filter status=running)" = "${_a}" ]
  [ "${status}" -ne 0 ]
}

@test "B's stop keeps the container A left exited (base#1550)" {
  "${A}/script/run.sh" -d
  docker stop -t 0 "$(_ids)" >/dev/null
  local _a
  _a="$(_ids --filter status=exited)"
  [ -n "${_a}" ]
  run "${B}/script/stop.sh"
  echo "${output}"
  [ "$(_ids --filter status=exited)" = "${_a}" ]
  run "${B}/script/run.sh" -d
  echo "${output}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"cd ${A} && just docker stop"* ]]
  [ "$(_ids)" = "${_a}" ]
  run "${B}/script/run.sh" -- true
  [ "${status}" -ne 0 ]
  [ "$(_ids --filter status=exited)" = "${_a}" ]
}

@test "a project name of its own lets B run and stop beside A (base#1550)" {
  run "${A}/script/run.sh" -d
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  local _a
  _a="$(_ids --filter status=running)"
  "${B}/.base/dist/script/docker/wrapper/setup.sh" set --local project.name "${PROJECT}-2" --base-path "${B}"
  run "${B}/script/run.sh" -d
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ -n "$(docker ps -q --filter "label=com.docker.compose.project=${PROJECT}-2")" ]
  run "${B}/script/stop.sh"
  [ "${status}" -eq 0 ]
  [ -z "$(docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}-2")" ]
  [ "$(_ids --filter status=running)" = "${_a}" ]
}

@test "A's own stop removes its container and network (base#1550)" {
  "${A}/script/run.sh" -d
  run "${A}/script/stop.sh"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ -z "$(_ids)" ]
  [ -z "$(docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}")" ]
}

@test "a checkout moved while running can still stop its container (base#1550)" {
  run "${A}/script/run.sh" -d
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  mv "${A}" "${A}-moved"
  run "${A}-moved/script/stop.sh"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ -z "$(_ids)" ]
}


@test "a symlink to A can restart and stop its container (base#1550)" {
  "${A}/script/run.sh" -d
  ln -s "${A}" "${TMP_ROOT}/link"
  "${TMP_ROOT}/link/script/run.sh" -d
  [ -n "$(_ids --filter status=running)" ]
  "${TMP_ROOT}/link/script/stop.sh"
  [ -z "$(_ids)" ]
}

@test "a container A starts during B's pre-run hook is not replaced by B's run (base#1550)" {
  mkdir -p "${B}/script/hooks/pre"
  cat > "${B}/script/hooks/pre/run.sh" <<'HOOK'
#!/usr/bin/env bash
"${A}/script/run.sh" -d || exit 1
docker ps -q --no-trunc --filter "label=com.docker.compose.project=${PROJECT}" > "${TMP_ROOT}/a_id"
HOOK
  chmod +x "${B}/script/hooks/pre/run.sh"
  run "${B}/script/run.sh" -d
  echo "${output}"
  [ -s "${TMP_ROOT}/a_id" ]
  [ "$(_ids --filter status=running)" = "$(cat "${TMP_ROOT}/a_id")" ]
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"cd ${A} && just docker stop"* ]]
}
