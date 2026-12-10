#!/usr/bin/env bats

setup_file() {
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

teardown_file() {
  [[ -n "${PROJECT:-}" ]] || return 0
  docker ps -aq --filter "label=com.docker.compose.project=${PROJECT}" | xargs -r docker rm -f >/dev/null
  docker network ls -q --filter "label=com.docker.compose.project=${PROJECT}" | xargs -r docker network rm >/dev/null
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

@test "a symlink, a vanished checkout, a container without the label and a git worktree do not block run (base#1550)" {
  local _old="${A}-moved" _w="${TMP_ROOT}/w/${UNIQ}" _git=(git -c user.name=t -c user.email=t@example.invalid)
  docker run -d --label "com.docker.compose.project=${PROJECT}" alpine:3.20 sleep 600 >/dev/null
  run "${_old}/script/run.sh" -d
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  ln -s "${_old}" "${TMP_ROOT}/link"
  run "${TMP_ROOT}/link/script/run.sh" -d
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }

  "${_git[@]}" -C "${_old}" init -q
  "${_git[@]}" -C "${_old}" add -A
  "${_git[@]}" -C "${_old}" commit -q -m init
  "${_git[@]}" -C "${_old}" worktree add -q "${_w}"
  rm "${TMP_ROOT}/link"
  mv "${_old}" "${A}"
  local _i
  for _i in first again; do
    run "${_w}/script/run.sh" -d
    [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  done
  [ -n "$(_ids --filter "label=com.docker.compose.project.working_dir=${_w}" --filter status=running)" ]
  run "${A}/script/run.sh" -d
  echo "${output}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"cd ${_w} && just docker stop"* ]]
}
