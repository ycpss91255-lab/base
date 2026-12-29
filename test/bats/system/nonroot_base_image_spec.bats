#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup_file() {
  if [[ ! -S "${SYSTEM_DOCKER_SOCK:-/var/run/docker.sock}" ]]; then
    skip "system test: docker socket not mounted (run via 'just test system')"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    skip "system test: docker CLI not present"
  fi
}

_make_context() {
  local -n _mc_out="${1}"
  _mc_out="$(mktemp -d -t nonroot-base-XXXXXX)"
  mkdir -p "${_mc_out}/.base/dist/script/docker"
  cp -a /source/dist/script/docker/build "${_mc_out}/.base/dist/script/docker/"
}

_image_tag() {
  printf 'base-sys-%s-%s-%s:test\n' \
    "$1" "${BATS_TEST_NUMBER:-0}" "${CONTEXT_DIR##*-}" \
    | tr '[:upper:]' '[:lower:]'
}

_build_base_image() {
  local _ctx="${1}" _tag="${2}" _final_user="${3}"
  cat > "${_ctx}/Dockerfile.base" <<EOF
FROM ubuntu:24.04
RUN groupadd -g 2001 basegrp && useradd -m -u 2001 -g 2001 -s /bin/bash baseuser
USER ${_final_user}
EOF
  docker build \
    --progress=plain \
    -t "${_tag}" \
    -f "${_ctx}/Dockerfile.base" \
    "${_ctx}" 2>&1
}

_build_sys_stage() {
  local _ctx="${1}" _base="${2}" _tag="${3}"
  docker build \
    --no-cache \
    --progress=plain \
    --target sys \
    --build-arg "BASE_IMAGE=${_base}" \
    --build-arg "TEST_TOOLS_IMAGE=${TEST_TOOLS_IMAGE:-scratch}" \
    --build-arg "USER_NAME=sysuser" \
    --build-arg "USER_GROUP=sysgrp" \
    --build-arg "USER_UID=2002" \
    --build-arg "USER_GID=2002" \
    -t "${_tag}" \
    -f /source/dist/dockerfile/Dockerfile \
    "${_ctx}" 2>&1
}

_assert_sys_user() {
  local _img="${1}" _user="${2}" _group="${3}" _uid="${4}" _gid="${5}"
  run docker run --rm "${_img}" id -un "${_user}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_user}" ]
  run docker run --rm "${_img}" id -u "${_user}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_uid}" ]
  run docker run --rm "${_img}" id -g "${_user}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_gid}" ]
  run docker run --rm "${_img}" id -gn "${_user}"
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_group}" ]
  run docker run --rm "${_img}" grep -Fx "${_user} ALL=(ALL) NOPASSWD:ALL" /etc/sudoers
  [ "${status}" -eq 0 ]
  [ "${output}" = "${_user} ALL=(ALL) NOPASSWD:ALL" ]
}

teardown() {
  [[ -n "${CONTEXT_DIR:-}" && -d "${CONTEXT_DIR}" ]] && rm -rf "${CONTEXT_DIR}"
  if [[ -n "${SYS_TAG:-}" ]]; then
    docker rmi -f "${SYS_TAG}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${BASE_TAG:-}" ]]; then
    docker rmi -f "${BASE_TAG}" >/dev/null 2>&1 || true
  fi
  return 0
}

@test "sys stage builds and configures user when BASE_IMAGE ends with a non-root user (#2591)" {
  _make_context CONTEXT_DIR
  BASE_TAG="$(_image_tag base-nonroot)"
  SYS_TAG="$(_image_tag sys-nonroot)"
  run _build_base_image "${CONTEXT_DIR}" "${BASE_TAG}" baseuser
  [ "${status}" -eq 0 ]
  run _build_sys_stage "${CONTEXT_DIR}" "${BASE_TAG}" "${SYS_TAG}"
  [ "${status}" -eq 0 ]
  _assert_sys_user "${SYS_TAG}" sysuser sysgrp 2002 2002
}

@test "sys stage builds and configures user when BASE_IMAGE ends with root (#2591)" {
  _make_context CONTEXT_DIR
  BASE_TAG="$(_image_tag base-root)"
  SYS_TAG="$(_image_tag sys-root)"
  run _build_base_image "${CONTEXT_DIR}" "${BASE_TAG}" root
  [ "${status}" -eq 0 ]
  run _build_sys_stage "${CONTEXT_DIR}" "${BASE_TAG}" "${SYS_TAG}"
  [ "${status}" -eq 0 ]
  _assert_sys_user "${SYS_TAG}" sysuser sysgrp 2002 2002
}
