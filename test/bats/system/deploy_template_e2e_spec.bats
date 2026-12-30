#!/usr/bin/env bats

setup() {
  export BATS_NO_PARALLELIZE_WITHIN_FILE=true

  if [[ ! -S /var/run/docker.sock ]]; then
    skip "system test: /var/run/docker.sock not mounted (run via 'just test system')"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    skip "system test: docker CLI not present"
  fi
  if ! docker compose version >/dev/null 2>&1; then
    skip "system test: docker compose plugin not present"
  fi
  if ! command -v xz >/dev/null 2>&1; then
    skip "system test: xz not present"
  fi

  export LOG_FORMAT=text
  export WRAPPER_TRANSCRIPT=false

  local _align="/tmp/base-deploy-e2e"
  mkdir -p "${_align}"
  find "${_align}" -maxdepth 1 -type d -name 'tpl-*' -mmin +120 \
    -exec rm -rf {} + >/dev/null 2>&1 || true
  TMP_ROOT="$(mktemp -d "${_align}/tpl-XXXXXX")"
  local _uniq
  _uniq="$(printf '%s' "${TMP_ROOT##*/tpl-}" | tr '[:upper:]' '[:lower:]')"
  REPO="${TMP_ROOT}/deploytpl-${_uniq}"
  mkdir -p "${REPO}/.base" "${REPO}/script"

  cp -a /source/dist "${REPO}/.base/dist"
  cp -a /source/dockerfile "${REPO}/.base/dockerfile"
  cp -a /source/.version "${REPO}/.base/.version"
  local _src_ver
  _src_ver="$(tr -d '[:space:]' < "${REPO}/.base/.version")"
  MISSING_TOOLS_VER="${_src_ver}-notools-${_uniq}"
  printf '%s\n' "${MISSING_TOOLS_VER}" > "${REPO}/.base/.version"

  ln -s "../.base/dist/script/docker/wrapper/setup.sh" "${REPO}/script/setup.sh"
  cp -a /source/dist/dockerfile/entrypoint.sh "${REPO}/script/entrypoint.sh"
  chmod +x "${REPO}/script/entrypoint.sh"

  printf '%s\n' \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    > "${REPO}/setup.toml"

  awk '
    /^# FROM \$\{BASE_IMAGE\} AS runtime-base$/ { on = 1 }
    on {
      sub(/^# /, "")
      if ($0 == "#") $0 = ""
      if (/^COPY --from=builder /) next
      if ($0 == "CMD [\"bash\"]") {
        print "CMD [\"sleep\", \"infinity\"]"
        on = 0
        next
      }
      print
      next
    }
    { print }
  ' /source/dist/dockerfile/Dockerfile > "${REPO}/Dockerfile"

  FIXTURE_TAG="v1.0.0"
  git -C "${REPO}" init -q
  git -C "${REPO}" config user.email e2e@test
  git -C "${REPO}" config user.name e2e
  git -C "${REPO}" add -A
  git -C "${REPO}" commit -qm "template e2e fixture"
  git -C "${REPO}" tag "${FIXTURE_TAG}"

  local _repo_name="${REPO##*/}"
  BUNDLE="${REPO}/deploy/${_repo_name}-runtime-${FIXTURE_TAG}"
  CNAME="${_repo_name}-runtime"
  IMAGE="${_repo_name}:runtime-${FIXTURE_TAG}"
  export TMP_ROOT REPO BUNDLE CNAME IMAGE FIXTURE_TAG MISSING_TOOLS_VER

  docker rm -f "${CNAME}" >/dev/null 2>&1 || true
}

teardown() {
  if [[ -n "${BUNDLE:-}" && -f "${BUNDLE}/deploy.sh" ]]; then
    "${BUNDLE}/deploy.sh" down >/dev/null 2>&1 || true
  fi
  [[ -n "${CNAME:-}" ]] && docker rm -f "${CNAME}" >/dev/null 2>&1 || true
  [[ -n "${IMAGE:-}" ]] && docker rmi -f "${IMAGE}" >/dev/null 2>&1 || true
  [[ -n "${TMP_ROOT:-}" ]] && rm -rf "${TMP_ROOT}"
}

@test "field-deploy template e2e: setup deploy -y builds shipped runtime without TEST_TOOLS_IMAGE and deploy.sh up keeps container running (#2696)" {
  grep -q '^FROM runtime-base AS runtime$' "${REPO}/Dockerfile"
  grep -q '^FROM \${TEST_TOOLS_IMAGE} AS test-tools-stage$' "${REPO}/Dockerfile"

  run bash -c 'cd "$1" && env -u TEST_TOOLS_IMAGE ./script/setup.sh deploy -y' _ "${REPO}"
  [ "${status}" -eq 0 ] || { echo "setup deploy failed (status=${status}):"; echo "${output}"; false; }

  [ -d "${BUNDLE}" ]
  [ -f "${BUNDLE}/image.tar.xz" ]
  [ -f "${BUNDLE}/compose.yaml" ]
  [ -x "${BUNDLE}/deploy.sh" ]

  run docker image inspect "test-tools:${MISSING_TOOLS_VER}"
  [ "${status}" -ne 0 ] || { echo "unexpected tools image test-tools:${MISSING_TOOLS_VER} exists"; false; }

  run "${BUNDLE}/deploy.sh" up
  [ "${status}" -eq 0 ] || { echo "deploy.sh up failed (status=${status}):"; echo "${output}"; false; }

  run docker ps --filter "name=^/${CNAME}$" --filter "status=running" --format '{{.Names}}'
  [ "${status}" -eq 0 ] && [ "${output}" = "${CNAME}" ] || { echo "container not running: ${output}"; false; }

  sleep 2

  run docker ps --filter "name=^/${CNAME}$" --filter "status=running" --format '{{.Names}}'
  [ "${status}" -eq 0 ] && [ "${output}" = "${CNAME}" ] || { echo "container did not stay running: ${output}"; false; }

  run docker exec "${CNAME}" true
  [ "${status}" -eq 0 ] || { echo "docker exec failed: ${output}"; false; }

  run "${BUNDLE}/deploy.sh" down
  [ "${status}" -eq 0 ] || { echo "deploy.sh down failed: ${output}"; false; }
}
