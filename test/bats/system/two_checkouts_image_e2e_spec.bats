#!/usr/bin/env bats

setup_file() {
  export BATS_NO_PARALLELIZE_WITHIN_FILE=true
  if [[ ! -S /var/run/docker.sock ]] || ! docker compose version >/dev/null 2>&1; then
    skip "system test: docker socket or compose plugin not present (run via 'just test system')"
  fi
  export LOG_FORMAT=text QUIET=1 TEST_TOOLS_IMAGE=unused:unused
  TMP_ROOT="$(mktemp -d -t base-twoimages-XXXXXX)"
  export XDG_STATE_HOME="${TMP_ROOT}/state"
  UNIQ="twoim$(printf '%s' "${TMP_ROOT##*-}" | tr '[:upper:]' '[:lower:]')"
  A="${TMP_ROOT}/a/${UNIQ}"
  B="${TMP_ROOT}/b/${UNIQ}"
  export TMP_ROOT UNIQ A B
  local _d
  for _d in "${A}" "${B}"; do
    mkdir -p "${_d}/.base" "${_d}/script"
    cp -a /source/dist "${_d}/.base/dist"
    cp -a /source/dockerfile "${_d}/.base/dockerfile"
    cp /source/.version "${_d}/.base/.version"
    ln -s ../.base/dist/script/docker/wrapper/build.sh "${_d}/script/build.sh"
    printf '%s\n' '[deploy]' 'gpu_mode = "off"' 'dri_groups = "off"' \
      '[gui]' 'mode = "off"' > "${_d}/setup.toml"
    _dockerfile "${_d}" none
    "${_d}/.base/dist/script/docker/wrapper/setup.sh" apply --base-path "${_d}" \
      >"${TMP_ROOT}/apply.log" 2>&1 || { cat "${TMP_ROOT}/apply.log" >&2; return 1; }
  done
  HUB="$(sed -n 's/^DOCKER_HUB_USER=//p' "${A}/.env.generated" | tr -d '"')"
  export TAG="${HUB}/${UNIQ}:devel"
}

teardown_file() {
  [[ -n "${TAG:-}" ]] || return 0
  sort -u "${TMP_ROOT}/built" 2>/dev/null | xargs -r docker rmi -f >/dev/null 2>&1 || true
  docker rmi -f "${TAG}" >/dev/null 2>&1 || true
  rm -rf "${TMP_ROOT}"
}

_dockerfile() {
  cat > "$1/Dockerfile" <<DOCK
FROM alpine:3.20 AS sys
FROM sys AS devel-base
FROM devel-base AS devel
LABEL twoimages.content="${UNIQ}-$2"
DOCK
}

_build() {
  _dockerfile "$1" "$2"
  run "$1/script/build.sh" devel
  [ "${status}" -eq 0 ] || { echo "${output}"; return 1; }
  BUILT="$(docker image inspect -f '{{.Id}}' "${TAG}")"
  printf '%s\n' "${BUILT}" >> "${TMP_ROOT}/built"
}

_exists() { docker image inspect "$1" >/dev/null 2>&1; }
_gone() { if _exists "$1"; then echo "still present: $1"; return 1; fi; }

@test "building in B keeps the image A built under the shared tag (base#1551)" {
  _build "${A}" first
  local _a="${BUILT}" _b
  _build "${B}" second
  _b="${BUILT}"
  [[ "$(docker image inspect -f '{{json .Config.Labels}}' "${TAG}")" != *"${TMP_ROOT}"* ]]
  echo "${output}"
  [ "${_a}" != "${_b}" ]
  _exists "${_a}"
  [[ "${output}" == *"${A}"* ]]

  _build "${B}" third
  _gone "${_b}"
  _exists "${_a}"

  _build "${A}" fourth
  _gone "${_a}"
  [[ "${output}" != *"skip prune"* ]]
}

@test "identical Dockerfiles in A and B do not let B delete what A built (base#1551)" {
  _build "${A}" same
  local _a="${BUILT}"
  _build "${B}" same
  _build "${B}" other
  _exists "${_a}"
}

@test "a lone checkout still prunes its own predecessor, after a move too (base#1551)" {
  _build "${B}" one
  local _first="${BUILT}" _second
  _build "${B}" two
  _second="${BUILT}"
  _gone "${_first}"
  mv "${B}" "${B}-moved"
  _build "${B}-moved" three
  _gone "${_second}"
}

@test "an image that records no checkout survives a build elsewhere, and its ID is printed (base#1551)" {
  printf 'FROM alpine:3.20\nLABEL twoimages.content=%s-old\n' "${UNIQ}" | docker build -q -t "${TAG}" - >/dev/null
  local _old
  _old="$(docker image inspect -f '{{.Id}}' "${TAG}")"
  printf '%s\n' "${_old}" >> "${TMP_ROOT}/built"
  _build "${A}" after-old
  echo "${output}"
  _exists "${_old}"
  [[ "${output}" == *"${_old:7:12}"* ]]
  _build "${A}" after-old-again
  _exists "${_old}"
}

_prune_held() {
  FILE_PATH="$1" bash -c '
    source /source/dist/script/docker/lib/_lib.sh
    source /source/dist/script/docker/lib/wrapper.sh
    _prune_held_images "$1"' _ "${TAG%:*}"
}

@test "prune clears what this directory kept and only lists another directory's (base#1551)" {
  printf 'FROM alpine:3.20\nLABEL twoimages.content=%s-old2\n' "${UNIQ}" | docker build -q -t "${TAG}" - >/dev/null
  local _old _a
  _old="$(docker image inspect -f '{{.Id}}' "${TAG}")"
  printf '%s\n' "${_old}" >> "${TMP_ROOT}/built"
  _build "${A}" prune-a
  _a="${BUILT}"
  _build "${B}-moved" prune-b
  run _prune_held "${B}-moved"
  echo "${output}"
  [ "${status}" -eq 0 ]
  _exists "${_old}"
  _exists "${_a}"
  [[ "${output}" == *"built by ${A}"* ]]
  run _prune_held "${A}"
  echo "${output}"
  [ "${status}" -eq 0 ]
  _gone "${_old}"
}

@test "--no-prune does not lose another checkout's image either (base#1551)" {
  _build "${A}" np-a
  local _a="${BUILT}"
  mv "${B}-moved" "${B}"
  _dockerfile "${B}" np-b
  run "${B}/script/build.sh" --no-prune devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  docker image inspect -f '{{.Id}}' "${TAG}" >> "${TMP_ROOT}/built"
  _exists "${_a}"
}
