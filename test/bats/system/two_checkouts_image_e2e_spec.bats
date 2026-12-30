#!/usr/bin/env bats

_write_dockerfile() {
  local _d="${1}" _variant="${2}"
  cat > "${_d}/Dockerfile" <<DOCK
FROM alpine:3.20 AS sys
FROM sys AS devel-base
FROM devel-base AS devel
LABEL e2e.variant="${_variant}-devel"
FROM devel AS runtime
LABEL e2e.variant="${_variant}-runtime"
DOCK
}

_init_consumer() {
  local _d="${1}" _variant="${2}"
  mkdir -p "${_d}/.base" "${_d}/script"
  cp -a /source/dist "${_d}/.base/dist"
  cp -a /source/dockerfile "${_d}/.base/dockerfile"
  cp /source/.version "${_d}/.base/.version"
  touch "${_d}/justfile"
  ln -s ../.base/dist/script/docker/wrapper/build.sh "${_d}/script/build.sh"
  ln -s ../.base/dist/script/docker/wrapper/prune.sh "${_d}/script/prune.sh"
  _write_dockerfile "${_d}" "${_variant}"
  printf '%s\n' '[deploy]' 'gpu_mode = "off"' 'dri_groups = "off"' \
    '[gui]' 'mode = "off"' > "${_d}/setup.toml"
  "${_d}/.base/dist/script/docker/wrapper/setup.sh" apply --base-path "${_d}" \
    >"${TMP_ROOT}/apply.log" 2>&1 || { cat "${TMP_ROOT}/apply.log" >&2; return 1; }
}

setup() {
  export BATS_NO_PARALLELIZE_WITHIN_FILE=true
  if [[ ! -S /var/run/docker.sock ]] || ! docker compose version >/dev/null 2>&1; then
    skip "system test: docker socket or compose plugin not present (run via 'just test system')"
  fi
  export LOG_FORMAT=text QUIET=1 BASE_RECLAIM_GRACE=36500d
  TMP_ROOT="$(mktemp -d -t base-twoimg-XXXXXX)"
  export XDG_STATE_HOME="${TMP_ROOT}/state"
  mkdir -p "${XDG_STATE_HOME}"
  UNIQ="twoimg$(printf '%s' "${TMP_ROOT##*-}" | tr '[:upper:]' '[:lower:]')"
  WS_NAME="wsimg$(printf '%s' "${TMP_ROOT##*-}" | tr '[:upper:]' '[:lower:]')"
  A="${TMP_ROOT}/a/${UNIQ}"
  B="${TMP_ROOT}/b/${UNIQ}"
  export TMP_ROOT UNIQ WS_NAME A B
}

_init_pair() {
  _init_consumer "${A}" "A"
  _init_consumer "${B}" "B"
  TAG_PREFIX="$(_hub_user "${A}")/${UNIQ}"
  export TAG_PREFIX
}

_hub_user() { sed -n 's/^DOCKER_HUB_USER=//p' "$1/.env.generated" | tr -d '"'; }

teardown() {
  [[ -n "${UNIQ:-}" ]] || return 0
  local _repo
  for _repo in "${UNIQ}" "${WS_NAME}"; do
    docker images --filter "reference=*/${_repo}" --format '{{.Repository}}:{{.Tag}}' \
      | xargs -r docker rmi -f >/dev/null 2>&1 || true
  done
  rm -rf "${TMP_ROOT}"
}

_img_id() { docker image inspect --format '{{.Id}}' "$1"; }
_img_co() { docker image inspect --format '{{index .Config.Labels "base.image.checkout"}}' "$1"; }
_assert_img_absent() {
  if docker image inspect "$1" >/dev/null 2>&1; then
    echo "expected image to be absent: $1" >&2
    return 1
  fi
}

_prune_images_without_host_wide_prune() {
  local _dir="$1"
  shift
  local _bin="${TMP_ROOT}/bin"
  mkdir -p "${_bin}"
  cat > "${_bin}/docker" <<EOS
#!/usr/bin/env bash
if [[ "\${1:-} \${2:-}" == "image prune" ]]; then
  printf 'intercepted docker %s\n' "\$*"
  exit 0
fi
exec "$(command -v docker)" "\$@"
EOS
  chmod +x "${_bin}/docker"
  PATH="${_bin}:${PATH}" "${_dir}/script/prune.sh" --images "$@"
}

@test "two checkouts sharing one tag keep all stages of A before B builds and auto-remove kept tag when A rebuilds (base#1551)" {
  _init_pair
  run "${A}/script/build.sh" devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  run "${A}/script/build.sh" runtime
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }

  local _a_devel _a_rt _a_co _a_rt_co _a_d12 _a_r12
  _a_devel="$(_img_id "${TAG_PREFIX}:devel")"
  _a_rt="$(_img_id "${TAG_PREFIX}:runtime")"
  _a_co="$(_img_co "${TAG_PREFIX}:devel")"
  _a_rt_co="$(_img_co "${TAG_PREFIX}:runtime")"
  _a_d12="${_a_devel#sha256:}"
  _a_d12="${_a_d12:0:12}"
  _a_r12="${_a_rt#sha256:}"
  _a_r12="${_a_r12:0:12}"

  [[ "${_a_co}" =~ ^[0-9a-f]{32}$ ]]
  [ "${_a_co}" = "${_a_rt_co}" ]
  [[ "${_a_co}" != *"${A}"* ]]

  run "${B}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]

  docker image inspect "${_a_devel}" >/dev/null
  docker image inspect "${_a_rt}" >/dev/null
  [ "$(_img_id "${TAG_PREFIX}:devel-kept-${_a_d12}")" = "${_a_devel}" ]
  [ "$(_img_id "${TAG_PREFIX}:runtime-kept-${_a_r12}")" = "${_a_rt}" ]
  [[ "${output}" == *"${TAG_PREFIX}:devel-kept-${_a_d12}"* ]]
  [[ "${output}" == *"${TAG_PREFIX}:runtime-kept-${_a_r12}"* ]]
  [[ "${output}" == *"${A}"* ]]
  [[ "${output}" == *"docker rmi "* ]]

  local _b_devel _b_co _b_d12
  _b_devel="$(_img_id "${TAG_PREFIX}:devel")"
  _b_co="$(_img_co "${TAG_PREFIX}:devel")"
  _b_d12="${_b_devel#sha256:}"
  _b_d12="${_b_d12:0:12}"
  [ "${_b_devel}" != "${_a_devel}" ]
  [[ "${_b_co}" =~ ^[0-9a-f]{32}$ ]]
  [ "${_b_co}" != "${_a_co}" ]

  _write_dockerfile "${A}" "A2"
  run "${A}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]

  docker image inspect "${_b_devel}" >/dev/null
  [ "$(_img_id "${TAG_PREFIX}:devel-kept-${_b_d12}")" = "${_b_devel}" ]
  _assert_img_absent "${TAG_PREFIX}:devel-kept-${_a_d12}"
}

@test "two different repos under one *_ws directory sharing the default image name keep the first repo image (base#1551)" {
  local _r1="${TMP_ROOT}/${WS_NAME}_ws/tmp/a/repo1"
  local _r2="${TMP_ROOT}/${WS_NAME}_ws/tmp/b/repo2"
  _init_consumer "${_r1}" "repo1"
  _init_consumer "${_r2}" "repo2"

  local _img1 _img2 _ws_tag _id1 _id1_12
  _img1="$(sed -n 's/^IMAGE_NAME=//p' "${_r1}/.env.generated" | tr -d '"')"
  _img2="$(sed -n 's/^IMAGE_NAME=//p' "${_r2}/.env.generated" | tr -d '"')"
  [ "${_img1}" = "${WS_NAME}" ]
  [ "${_img2}" = "${WS_NAME}" ]
  _ws_tag="$(_hub_user "${_r1}")/${WS_NAME}:devel"

  run "${_r1}/script/build.sh" devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  _id1="$(_img_id "${_ws_tag}")"
  _id1_12="${_id1#sha256:}"
  _id1_12="${_id1_12:0:12}"

  run "${_r2}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]

  docker image inspect "${_id1}" >/dev/null
  [ "$(_img_id "${_ws_tag}-kept-${_id1_12}")" = "${_id1}" ]
  [[ "${output}" == *"${_r1}"* ]]
  [[ "${output}" == *"docker rmi "* ]]
}

@test "own displaced predecessor and a deleted checkout image are pruned without kept tags (base#1551)" {
  _init_pair
  run "${A}/script/build.sh" devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  local _id1 _id2 _id3 _kept
  _id1="$(_img_id "${TAG_PREFIX}:devel")"

  _write_dockerfile "${A}" "A2"
  run "${A}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  _id2="$(_img_id "${TAG_PREFIX}:devel")"
  [ "${_id2}" != "${_id1}" ]
  _assert_img_absent "${_id1}"
  _kept="$(docker images --filter "reference=${TAG_PREFIX}:*-kept-*" --format '{{.Repository}}:{{.Tag}}')"
  [ -z "${_kept}" ]

  _write_dockerfile "${A}" "A3"
  run "${A}/script/build.sh" --no-prune devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" != *"pruning displaced predecessor"* ]]
  _id3="$(_img_id "${TAG_PREFIX}:devel")"
  [ "${_id3}" != "${_id2}" ]

  rm -rf "${A}"
  run "${B}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  _kept="$(docker images --filter "reference=${TAG_PREFIX}:*-kept-*" --format '{{.Repository}}:{{.Tag}}')"
  [ -z "${_kept}" ]
  _assert_img_absent "${_id3}"
}

@test "unlabeled legacy image is kept once on upgrade and prune --images removes only this checkout kept tags (base#1551)" {
  _init_pair
  local _legacy_dir="${TMP_ROOT}/legacy" _legacy_id _legacy_12 _a_id _a_12
  mkdir -p "${_legacy_dir}"
  printf 'FROM alpine:3.20\nLABEL e2e.legacy="%s"\n' "${UNIQ}" > "${_legacy_dir}/Dockerfile"
  docker build -q -t "${TAG_PREFIX}:devel" "${_legacy_dir}" >/dev/null
  _legacy_id="$(_img_id "${TAG_PREFIX}:devel")"
  _legacy_12="${_legacy_id#sha256:}"
  _legacy_12="${_legacy_12:0:12}"

  run "${A}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  docker image inspect "${_legacy_id}" >/dev/null
  [ "$(_img_id "${TAG_PREFIX}:devel-kept-${_legacy_12}")" = "${_legacy_id}" ]

  _write_dockerfile "${A}" "A2"
  run "${A}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  _a_id="$(_img_id "${TAG_PREFIX}:devel")"
  _a_12="${_a_id#sha256:}"
  _a_12="${_a_12:0:12}"
  [ "$(docker images --filter "reference=${TAG_PREFIX}:*-kept-*" --format '{{.Tag}}' | wc -l)" -eq 1 ]

  run "${B}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  [ "$(_img_id "${TAG_PREFIX}:devel-kept-${_a_12}")" = "${_a_id}" ]

  sleep 2
  run _prune_images_without_host_wide_prune "${B}" --until 1s
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"intercepted docker image prune"* ]]
  docker image inspect "${TAG_PREFIX}:devel-kept-${_a_12}" >/dev/null
  docker image inspect "${TAG_PREFIX}:devel-kept-${_legacy_12}" >/dev/null
  [[ "${output}" == *"${TAG_PREFIX}:devel-kept-${_a_12}"* ]]
  [[ "${output}" == *"${A}"* ]]
  [[ "${output}" == *"${TAG_PREFIX}:devel-kept-${_legacy_12}"* ]]

  run _prune_images_without_host_wide_prune "${A}" --until 1s
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"intercepted docker image prune"* ]]
  _assert_img_absent "${TAG_PREFIX}:devel-kept-${_a_12}"
  _assert_img_absent "${TAG_PREFIX}:devel-kept-${_legacy_12}"
}

@test "identical Dockerfiles in A and B do not let B delete what A built (base#1551)" {
  _init_pair
  _write_dockerfile "${A}" "same"
  _write_dockerfile "${B}" "same"
  run "${A}/script/build.sh" devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  local _a_id
  _a_id="$(_img_id "${TAG_PREFIX}:devel")"

  run "${B}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  _write_dockerfile "${B}" "other"
  run "${B}/script/build.sh" devel
  echo "${output}"
  [ "${status}" -eq 0 ]
  docker image inspect "${_a_id}" >/dev/null
}

_add_fresh_layer() {
  local _with_layer
  _with_layer="$(awk '{ print } /^FROM devel-base AS devel$/ { print "RUN date > /built-at" }' "$1/Dockerfile")"
  printf '%s\n' "${_with_layer}" > "$1/Dockerfile"
}

@test "prune --images applies default 24h and --until age cutoff to real kept images without touching host images (base#1551)" {
  _init_pair
  _write_dockerfile "${A}" "${UNIQ}-age-A"
  _write_dockerfile "${B}" "${UNIQ}-age-B"
  _add_fresh_layer "${A}"
  run "${A}/script/build.sh" --no-cache devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  local _a_id _a_12 _a_created
  _a_id="$(_img_id "${TAG_PREFIX}:devel")"
  _a_created="$(date -d "$(docker image inspect --format '{{.Created}}' "${_a_id}")" +%s)"
  (( $(date +%s) - _a_created < 3600 ))
  _a_12="${_a_id#sha256:}"
  _a_12="${_a_12:0:12}"

  run "${B}/script/build.sh" --no-cache devel
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
  [ "$(_img_id "${TAG_PREFIX}:devel-kept-${_a_12}")" = "${_a_id}" ]

  run _prune_images_without_host_wide_prune "${A}"
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"intercepted docker image prune"* ]]
  [[ "${output}" == *"until=24h"* ]]
  docker image inspect "${TAG_PREFIX}:devel-kept-${_a_12}" >/dev/null
  [[ "${output}" == *"${TAG_PREFIX}:devel-kept-${_a_12}"* ]]

  run _prune_images_without_host_wide_prune "${A}" --until 168h
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"intercepted docker image prune"* ]]
  [[ "${output}" == *"until=168h"* ]]
  docker image inspect "${TAG_PREFIX}:devel-kept-${_a_12}" >/dev/null
  [[ "${output}" == *"${TAG_PREFIX}:devel-kept-${_a_12}"* ]]

  sleep 2
  run _prune_images_without_host_wide_prune "${A}" --until 1s
  echo "${output}"
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"intercepted docker image prune"* ]]
  [[ "${output}" == *"until=1s"* ]]
  _assert_img_absent "${TAG_PREFIX}:devel-kept-${_a_12}"
}
