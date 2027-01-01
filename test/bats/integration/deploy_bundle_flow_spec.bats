#!/usr/bin/env bats
#
# Integration test: the field-deploy generator end-to-end across components
# (ADR-00000023; ISTQB Integration level, ADR-00000018). Drives the REAL
# _setup_deploy -> _generate_deploy_bundle flow over the filesystem against a
# fixture repo (a repo-root setup.toml, a Dockerfile with a runtime stage,
# a config/<component>/deploy.manifest declaring one operator-tunable path)
# and asserts the produced OUTPUT FOLDER is correct:
# deploy/<repo>-<stage>-<version>/ with deploy.sh, a self-contained
# compose.yaml, an editable config/, a README, and image.tar.xz.
#
# This exercises the manifest -> resolve -> resolved-compose -> bundle-files
# WIRING as a flow, distinct from the isolated-function unit specs. It needs
# no real docker: a PATH-shim fakes the docker build/save/create/cp/rm calls
# (the same daemon-free pattern the unit dry-run tests use) so the real
# generator's file-writing + install path runs for real. The heavier
# build->load->compose-up->override lifecycle is the System-level sibling
# (test/bats/system/deploy_bundle_e2e_spec.bats), which needs host docker.
#
# why: The field-deploy generator end-to-end across components
# (ADR-00000023): a fixture repo (repo-root `setup.toml`, a Dockerfile with
# a `runtime` stage, a `config/<component>/deploy.manifest` declaring one
# tunable path) drives the real `_setup_deploy` -> `_generate_deploy_bundle`
# flow with a docker + xz PATH-shim (no real daemon), and asserts the
# produced output folder `deploy/<repo>-<stage>-<version>/` is correct.
# Distinct from the isolated-function unit specs: this exercises the
# manifest -> resolve -> resolved-compose -> bundle-files wiring as a flow.

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/wrapper/setup.sh

  # The repo dir basename becomes the image name (detect_image_name's
  # @basename rule), so name it deterministically.
  TMP_ROOT="$(mktemp -d)"
  REPO="${TMP_ROOT}/fielddemo"
  mkdir -p "${REPO}"
  git -C "${REPO}" init -q
  git -C "${REPO}" config user.email t@t
  git -C "${REPO}" config user.name t

  # Repo-root setup.toml (post-relocation location).
  printf '%s\n' \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    > "${REPO}/setup.toml"

  cat > "${REPO}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM devel AS runtime
CMD ["/app"]
DOCK

  # Tunable-config manifest: one operator-tunable container path for runtime.
  mkdir -p "${REPO}/config/camera"
  printf '%s\n' "[runtime]" "/etc/app/camera.yaml" \
    > "${REPO}/config/camera/deploy.manifest"

  git -C "${REPO}" add -A
  git -C "${REPO}" commit -qm init
  git -C "${REPO}" tag v0.0.1

  # docker PATH-shim: fakes the daemon calls so the real generator produces
  # a real output folder without a docker daemon. save writes the -o target
  # (real xz then compresses it); cp writes the extracted baked default.
  SHIM="$(mktemp -d)"
  cat > "${SHIM}/docker" <<'SH'
#!/usr/bin/env bash
case "$1" in
  build) exit 0 ;;
  save)
    shift
    while [[ $# -gt 0 ]]; do
      [[ "$1" == "-o" ]] && printf 'fake-image-archive\n' > "$2"
      shift
    done
    exit 0 ;;
  create) echo fakecid ; exit 0 ;;
  cp) printf 'baked-default\n' > "$3" ; exit 0 ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
SH
  chmod +x "${SHIM}/docker"

  # xz PATH-shim: the ci image has no xz; fake the compress by renaming the
  # saved (shimmed) image tar so the real generator's file path completes.
  cat > "${SHIM}/xz" <<'SH'
#!/usr/bin/env bash
_f=""
for _a in "$@"; do _f="${_a}"; done
[[ -f "${_f}" ]] && mv "${_f}" "${_f}.xz"
exit 0
SH
  chmod +x "${SHIM}/xz"

  # Run the real deploy flow (folder naming + generation) with docker shimmed.
  # Each bats test runs in its own process, so prepending the shim to PATH
  # here is scoped to this test.
  export PATH="${SHIM}:${PATH}"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  DEPLOY_RUN_STATUS="${status}"
  DEPLOY_RUN_OUTPUT="${output}"
  BUNDLE="${REPO}/deploy/fielddemo-runtime-v0.0.1"
  export TMP_ROOT REPO SHIM BUNDLE DEPLOY_RUN_STATUS DEPLOY_RUN_OUTPUT
}

teardown() {
  [[ -n "${TMP_ROOT:-}" ]] && rm -rf "${TMP_ROOT}"
  [[ -n "${SHIM:-}" ]] && rm -rf "${SHIM}"
}

# why: folder + files
@test "deploy flow: produces the version-named output folder with all bundle files (field-deploy)" {
  [ "${DEPLOY_RUN_STATUS}" -eq 0 ]
  [ -d "${BUNDLE}" ]
  [ -f "${BUNDLE}/compose.yaml" ]
  [ -x "${BUNDLE}/deploy.sh" ]
  [ -f "${BUNDLE}/README" ]
  [ -f "${BUNDLE}/image.tar.xz" ]
  [ -d "${BUNDLE}/config" ]
}

# why: self-contained compose
@test "deploy flow: the resolved compose is self-contained and pins the versioned image (field-deploy)" {
  run cat "${BUNDLE}/compose.yaml"
  assert_success
  # Fully resolved -- no compose variable interpolation survives.
  refute_output --partial '${'
  assert_output --partial "image: fielddemo:runtime-v0.0.1"
  assert_output --partial "container_name: fielddemo-runtime"
  assert_output --partial "restart: unless-stopped"
}

# why: tunable delivery
@test "deploy flow: the manifest path is delivered as an editable copy + a mount-wins bind (field-deploy)" {
  # The compose binds the tunable file over its baked default.
  run cat "${BUNDLE}/compose.yaml"
  assert_output --partial "- ./config/camera.yaml:/etc/app/camera.yaml"
  # The baked default was extracted into the editable config/ folder.
  [ -f "${BUNDLE}/config/camera.yaml" ]
  run cat "${BUNDLE}/config/camera.yaml"
  assert_output --partial "baked-default"
}

# why: launcher shape
@test "deploy flow: the thin launcher drives docker load + compose up/down (field-deploy)" {
  run cat "${BUNDLE}/deploy.sh"
  assert_success
  assert_output --partial "docker load"
  assert_output --partial "docker compose up -d"
  assert_output --partial "docker compose down"
  # No inlined docker run flags -- the compose carries everything.
  refute_output --partial "docker run"
}

@test "deploy flow: the bundle ships .env + .env.local and the restart policy end to end (#868)" {
  # Re-run the real flow over a conf that sets the [lifecycle] knobs, so the
  # resolve -> resolved-compose -> bundle wiring is exercised, not just the
  # isolated emitter.
  printf '%s\n' \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[environment]" 'env_1 = "APP_MODE=default"' \
    "[lifecycle]" 'restart = "on-failure:5"' \
    'watchdog_check = "pgrep -f my_node"' \
    "watchdog_interval = 30" \
    > "${REPO}/setup.toml"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  # The tree is now dirty, so the version stamp gains the -dirty suffix.
  local _bundle="${REPO}/deploy/fielddemo-runtime-v0.0.1-dirty"
  run cat "${_bundle}/compose.yaml"
  assert_success
  assert_output --partial 'restart: "on-failure:5"'
  refute_output --partial "restart: unless-stopped"
  # The container-bound defaults are a filled-in list the operator can read,
  # not knowledge hidden inside the image.
  run cat "${_bundle}/.env"
  assert_success
  assert_output --partial "WATCHDOG_CHECK='pgrep -f my_node'"
  assert_output --partial "WATCHDOG_INTERVAL='30'"
  assert_output --partial "APP_MODE='default'"
  # ... and the override file the operator edits ships alongside it.
  assert [ -f "${_bundle}/.env.local" ]
}

@test "deploy flow: [environment] is baked as ENV into a stage that is not named runtime (#840)" {
  # Capture the Dockerfile the generator hands to `docker build -f`, so the
  # ENV bake is observable (the generated Dockerfile lives in a temp dir).
  cat > "${SHIM}/docker" <<SH
#!/usr/bin/env bash
case "\$1" in
  build)
    shift
    while [[ \$# -gt 0 ]]; do
      [[ "\$1" == "-f" ]] && cp "\$2" "${TMP_ROOT}/build.Dockerfile"
      shift
    done
    exit 0 ;;
  save)
    shift
    while [[ \$# -gt 0 ]]; do
      [[ "\$1" == "-o" ]] && printf 'fake-image-archive\n' > "\$2"
      shift
    done
    exit 0 ;;
  create) echo fakecid ; exit 0 ;;
  cp) printf 'baked-default\n' > "\$3" ; exit 0 ;;
  rm) exit 0 ;;
  *) exit 0 ;;
esac
SH
  chmod +x "${SHIM}/docker"
  cat > "${REPO}/Dockerfile" <<'DOCK'
FROM scratch AS sys
FROM sys AS devel
FROM sys AS field
CMD ["/app"]
DOCK
  printf '%s\n' \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[environment]" 'env_1 = "ROS_DOMAIN_ID=42"' \
    > "${REPO}/setup.toml"
  # The manifest declares runtime paths only; scope it to the new stage so
  # the bundle's config extraction still has something to do.
  printf '%s\n' "[field]" "/etc/app/camera.yaml" \
    > "${REPO}/config/camera/deploy.manifest"
  run _setup_deploy --base-path "${REPO}" --stage field -y
  assert_success
  run cat "${TMP_ROOT}/build.Dockerfile"
  assert_success
  assert_output --partial 'ENV ROS_DOMAIN_ID="42"'
  # Both splices insert right after the stage's FROM line, so the window has
  # to hold both: the config bake (config/camera is a component directory)
  # and the ENV bake. Asserting them together is the point -- they must land
  # in the SAME stage, which is the agreement the shared FROM-line matcher
  # exists to guarantee.
  run grep -A 4 '^FROM sys AS field$' "${TMP_ROOT}/build.Dockerfile"
  assert_output --partial 'ENV ROS_DOMAIN_ID="42"'
  assert_output --partial 'COPY config/camera /opt/app/config/camera'
}

# why: README template
@test "deploy flow: the README names the versioned image + the tunable config workflow (field-deploy)" {
  run cat "${BUNDLE}/README"
  assert_success
  assert_output --partial "fielddemo:runtime-v0.0.1"
  assert_output --partial "config/"
}

# why: work-dir rm guard (base#1661)
@test "deploy flow: a work dir outside TMPDIR is refused, not removed (base#1661)" {
  local _sentinel="${TMP_ROOT}/sentinel"
  mkdir -p "${_sentinel}"
  printf 'keep\n' > "${_sentinel}/marker"
  mkdir -p "${TMP_ROOT}/tmproot"
  cat > "${SHIM}/mktemp" <<SH
#!/usr/bin/env bash
# Only the work-dir call (mktemp -d) gets the sentinel; any other call is real.
case " \$* " in
  *" -d "*) printf '%s\n' "${_sentinel}" ;;
  *) PATH="\${PATH#${SHIM}:}" exec mktemp "\$@" ;;
esac
SH
  chmod +x "${SHIM}/mktemp"
  rm -rf "${REPO}/deploy"
  TMPDIR="${TMP_ROOT}/tmproot" run _setup_deploy --base-path "${REPO}" --stage runtime -y
  [ "${status}" -eq 0 ]
  [ -f "${_sentinel}/marker" ]
  [[ "${output}" == *"refusing to remove unexpected work dir"* ]]
}

@test "deploy flow: re-running deploy keeps existing .env.local content and mode (#2851)" {
  [ -f "${BUNDLE}/.env.local" ]
  printf 'SITE_TOKEN=mine\n' > "${BUNDLE}/.env.local"
  chmod 600 "${BUNDLE}/.env.local"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  assert_equal "$(cat "${BUNDLE}/.env.local")" "SITE_TOKEN=mine"
  assert_equal "$(stat -c '%a' "${BUNDLE}/.env.local")" "600"
  refute [ -e "${BUNDLE}/.env.local.bak" ]
}

@test "deploy flow: re-running deploy backs up modified config/ file and prints backup path (#2851)" {
  printf 'site: mine\n' > "${BUNDLE}/config/camera.yaml"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  [ -f "${BUNDLE}/config/camera.yaml.bak" ]
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml.bak")" "site: mine"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "baked-default"
  assert_output --partial "${BUNDLE}/config/camera.yaml.bak"
}

@test "deploy flow: repeated deploy keeps earlier config/ backup and creates a new numbered backup (#2851)" {
  printf 'site: first\n' > "${BUNDLE}/config/camera.yaml"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  printf 'site: second\n' > "${BUNDLE}/config/camera.yaml"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  [ -f "${BUNDLE}/config/camera.yaml.bak" ]
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml.bak")" "site: first"
  [ -f "${BUNDLE}/config/camera.yaml.bak.1" ]
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml.bak.1")" "site: second"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "baked-default"
  assert_output --partial "${BUNDLE}/config/camera.yaml.bak.1"
}

@test "deploy flow: re-running deploy does not back up an unchanged config/ file (#2851)" {
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  refute_output --partial "camera.yaml.bak"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "baked-default"
  run find "${BUNDLE}/config" -name 'camera.yaml.bak*'
  assert_success
  assert_equal "${#lines[@]}" 0
}

@test "deploy flow: --dry-run does not modify user files or create config/ backups (#2851)" {
  printf 'SITE_TOKEN=mine\n' > "${BUNDLE}/.env.local"
  printf 'site: mine\n' > "${BUNDLE}/config/camera.yaml"
  run _setup_deploy --base-path "${REPO}" --stage runtime --dry-run
  assert_success
  assert_equal "$(cat "${BUNDLE}/.env.local")" "SITE_TOKEN=mine"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "site: mine"
  run find "${BUNDLE}/config" -name 'camera.yaml.bak*'
  assert_success
  assert_equal "${#lines[@]}" 0
}

@test "deploy flow: backup write failure exits non-zero and leaves existing bundle files untouched (#2851)" {
  printf '%s\n' "[runtime]" "/etc/app/camera.yaml" "/etc/app/lidar.yaml" \
    > "${REPO}/config/camera/deploy.manifest"
  local _out="${TMP_ROOT}/out"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_success
  printf 'SITE_TOKEN=mine\n' > "${_out}/.env.local"
  printf 'camera: mine\n' > "${_out}/config/camera.yaml"
  printf 'lidar: mine\n' > "${_out}/config/lidar.yaml"
  printf 'OLD-COMPOSE\n' > "${_out}/compose.yaml"
  cat > "${SHIM}/cp" <<SH
#!/usr/bin/env bash
for _a in "\$@"; do
  case "\${_a}" in
    */lidar.yaml.bak|*/lidar.yaml.bak.[0-9]*) exit 1 ;;
  esac
done
PATH="\${PATH#${SHIM}:}" exec cp "\$@"
SH
  chmod +x "${SHIM}/cp"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_failure
  assert_equal "$(cat "${_out}/.env.local")" "SITE_TOKEN=mine"
  assert_equal "$(cat "${_out}/config/camera.yaml")" "camera: mine"
  assert_equal "$(cat "${_out}/config/lidar.yaml")" "lidar: mine"
  assert_equal "$(cat "${_out}/compose.yaml")" "OLD-COMPOSE"
  refute [ -e "${_out}/config/lidar.yaml.bak" ]
}

@test "deploy flow: generated README documents config/ backup on bundle update (#2851)" {
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  run cat "${BUNDLE}/README"
  assert_success
  assert_output --partial ".env.local"
  assert_output --partial "config/"
  assert_output --regexp '(\.bak|[Bb]ack(ed[[:space:]]+)?up)'
}

@test "deploy flow: re-running deploy backs up only the config/ file that changed (#2851)" {
  printf '%s\n' "[runtime]" "/etc/app/camera.yaml" "/etc/app/lidar.yaml" \
    > "${REPO}/config/camera/deploy.manifest"
  local _out="${TMP_ROOT}/out"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_success
  printf 'camera: mine\n' > "${_out}/config/camera.yaml"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_success
  assert_output --partial "${_out}/config/camera.yaml.bak"
  refute_output --partial "lidar.yaml.bak"
  assert_equal "$(cat "${_out}/config/camera.yaml.bak")" "camera: mine"
  assert_equal "$(cat "${_out}/config/camera.yaml")" "baked-default"
  assert_equal "$(cat "${_out}/config/lidar.yaml")" "baked-default"
  run find "${_out}/config" -name 'lidar.yaml.bak*'
  assert_success
  assert_equal "${#lines[@]}" 0
}

@test "deploy flow: re-running deploy recreates a missing .env.local template (#2851)" {
  rm "${BUNDLE}/.env.local"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  run cat "${BUNDLE}/.env.local"
  assert_success
  assert_output --partial "ROS_DOMAIN_ID=42"
}

@test "deploy flow: a failed backup of the other config/ file also leaves every existing file untouched (#2851)" {
  printf '%s\n' "[runtime]" "/etc/app/camera.yaml" "/etc/app/lidar.yaml" \
    > "${REPO}/config/camera/deploy.manifest"
  local _out="${TMP_ROOT}/out" _f _before _after
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_success
  for _f in .env .env.local README compose.yaml deploy.sh image.tar.xz \
    config/camera.yaml config/lidar.yaml; do
    printf 'existing %s\n' "${_f}" > "${_out}/${_f}"
  done
  _before="$(cd "${_out}" && find . -type f ! -name '*.bak*' -exec sha256sum {} + | sort)"
  cat > "${SHIM}/cp" <<SH
#!/usr/bin/env bash
for _a in "\$@"; do
  case "\${_a}" in
    */camera.yaml.bak|*/camera.yaml.bak.[0-9]*) exit 1 ;;
  esac
done
PATH="\${PATH#${SHIM}:}" exec cp "\$@"
SH
  chmod +x "${SHIM}/cp"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_failure
  assert_output --partial "${_out}/config/camera.yaml.bak"
  _after="$(cd "${_out}" && find . -type f ! -name '*.bak*' -exec sha256sum {} + | sort)"
  assert_equal "${_after}" "${_before}"
  refute [ -e "${_out}/config/camera.yaml.bak" ]
}

@test "deploy flow: the built-in fallback README documents config/ backup on bundle update (#2851)" {
  mkdir -p "${TMP_ROOT}/dist/script/docker/wrapper"
  cp /source/dist/setup.toml "${TMP_ROOT}/dist/setup.toml"
  _SETUP_SCRIPT_DIR="${TMP_ROOT}/dist/script/docker/wrapper"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  run cat "${BUNDLE}/README"
  assert_success
  assert_output --partial "Self-contained deploy of the image fielddemo:runtime-v0.0.1"
  assert_output --partial ".env.local"
  assert_output --partial "config/"
  assert_output --regexp '(\.bak|[Bb]ack(ed[[:space:]]+)?up)'
}

@test "deploy flow: re-running deploy fails when existing .env.local is a directory (#2851)" {
  rm -f "${BUNDLE}/.env.local"
  mkdir "${BUNDLE}/.env.local"
  printf 'keep\n' > "${BUNDLE}/.env.local/marker"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_failure
  [ -d "${BUNDLE}/.env.local" ]
  assert_equal "$(cat "${BUNDLE}/.env.local/marker")" "keep"
}

@test "deploy flow: re-running deploy fails when existing .env.local is a broken symlink (#2851)" {
  local _missing="${TMP_ROOT}/missing/env.local"
  rm -f "${BUNDLE}/.env.local"
  ln -s "${_missing}" "${BUNDLE}/.env.local"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_failure
  [ -L "${BUNDLE}/.env.local" ]
  assert_equal "$(readlink "${BUNDLE}/.env.local")" "${_missing}"
  refute [ -e "${_missing}" ]
}

@test "deploy flow: re-running deploy keeps a valid .env.local symlink and its target content (#2851)" {
  local _target="${TMP_ROOT}/shared.env.local"
  printf 'SITE_TOKEN=linked\n' > "${_target}"
  rm -f "${BUNDLE}/.env.local"
  ln -s "${_target}" "${BUNDLE}/.env.local"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_success
  [ -L "${BUNDLE}/.env.local" ]
  assert_equal "$(readlink "${BUNDLE}/.env.local")" "${_target}"
  assert_equal "$(cat "${_target}")" "SITE_TOKEN=linked"
  assert_equal "$(cat "${BUNDLE}/.env.local")" "SITE_TOKEN=linked"
}

@test "deploy flow: mkdir failure on output dir preserves exit code rc=143 (#2851)" {
  local _out="${TMP_ROOT}/out-mkdir-fail"
  cat > "${SHIM}/mkdir" <<SH
#!/usr/bin/env bash
for _a in "\$@"; do
  if [[ "\${_a}" == "${_out}" ]]; then
    exit 143
  fi
done
PATH="\${PATH#${SHIM}:}" exec mkdir "\$@"
SH
  chmod +x "${SHIM}/mkdir"
  run _setup_deploy --base-path "${REPO}" --stage runtime --output "${_out}" -y
  assert_output --partial "rc=143"
  refute_output --partial "(rc=1)"
  assert_equal "${status}" 143
  refute [ -e "${_out}" ]
}

@test "deploy flow: backup path occupied by a directory exits non-zero and leaves existing files untouched (#2851)" {
  printf 'SITE_TOKEN=mine\n' > "${BUNDLE}/.env.local"
  printf 'site: mine\n' > "${BUNDLE}/config/camera.yaml"
  printf 'OLD-COMPOSE\n' > "${BUNDLE}/compose.yaml"
  mkdir "${BUNDLE}/config/camera.yaml.bak"
  printf 'keep-dir\n' > "${BUNDLE}/config/camera.yaml.bak/marker"
  run _setup_deploy --base-path "${REPO}" --stage runtime -y
  assert_failure
  assert_output --partial "${BUNDLE}/config/camera.yaml.bak"
  assert_equal "$(cat "${BUNDLE}/.env.local")" "SITE_TOKEN=mine"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "site: mine"
  assert_equal "$(cat "${BUNDLE}/compose.yaml")" "OLD-COMPOSE"
  [ -d "${BUNDLE}/config/camera.yaml.bak" ]
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml.bak/marker")" "keep-dir"
}

_rerun_bundle() {
  run _setup_deploy --base-path "$REPO" --stage runtime --output "$BUNDLE" -y "$@"
}

_assert_no_bundle_backups() {
  refute_output --partial ".bak"
  local backups
  backups="$(find "$BUNDLE" -name '*.bak*')"
  assert_equal "$backups" ""
}

@test "deploy flow: edited generated files are backed up and reported before replacement (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local file
  local -a files=(compose.yaml deploy.sh .env README Dockerfile.deploy)
  cp -a "$BUNDLE" "$TMP_ROOT/original"
  for file in "${files[@]}"; do
    [ -s "$BUNDLE/$file" ]
    printf '\nSITE_VALUE=private2925\n' >> "$BUNDLE/$file"
  done
  chmod 600 "$BUNDLE/.env"
  cp -a "$BUNDLE" "$TMP_ROOT/edited"
  _rerun_bundle
  assert_success
  refute_output --partial "private2925"
  for file in "${files[@]}"; do
    cmp "$TMP_ROOT/edited/$file" "$BUNDLE/$file.bak"
    assert_output --partial "$BUNDLE/$file.bak"
    if [[ "$file" == .env ]]; then
      [ -s "$BUNDLE/.env" ]
      tail -n +2 "$TMP_ROOT/original/.env" > "$TMP_ROOT/expected"
      tail -n +2 "$BUNDLE/.env" > "$TMP_ROOT/actual"
      cmp "$TMP_ROOT/expected" "$TMP_ROOT/actual"
    else
      cmp "$TMP_ROOT/original/$file" "$BUNDLE/$file"
    fi
  done
  assert_equal "$(stat -c %a "$BUNDLE/.env.bak")" 600
}

@test "deploy flow: legacy bundles preserve edits without a checksum record (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  rm -f "$BUNDLE/.generated.sha256"
  printf 'legacy\n' > "$BUNDLE/README"
  _rerun_bundle
  assert_success
  assert_output --partial "$BUNDLE/README.bak"
  assert_equal "$(cat "$BUNDLE/README.bak")" legacy
  refute [ -e "$BUNDLE/deploy.sh.bak" ]
}

@test "deploy flow: successive edits retain both numbered and original backups (#2925)" {
  local value
  for value in first second; do
    printf '%s\n' "$value" > "$BUNDLE/compose.yaml"
    _rerun_bundle
    assert_success
  done
  assert_equal "$(cat "$BUNDLE/compose.yaml.bak")" first
  assert_equal "$(cat "$BUNDLE/compose.yaml.bak.1")" second
  assert_output --partial "$BUNDLE/compose.yaml.bak.1"
}

@test "deploy flow: blocked generated backup leaves all existing files intact (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local file
  for file in compose.yaml deploy.sh .env README Dockerfile.deploy config/camera.yaml .env.local image.tar.xz; do
    printf 'edited %s\n' "$file" > "$BUNDLE/$file"
  done
  mkdir "$BUNDLE/Dockerfile.deploy.bak"
  printf 'keep\n' > "$BUNDLE/Dockerfile.deploy.bak/marker"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle
  assert_failure
  assert_output --partial "$BUNDLE/Dockerfile.deploy.bak"
  for file in "$TMP_ROOT/before/"{*,.*}; do
    if [[ -f "$file" ]]; then
      cmp "$file" "$BUNDLE/${file##*/}"
    fi
  done
  cmp "$TMP_ROOT/before/config/camera.yaml" "$BUNDLE/config/camera.yaml"
  assert_equal "$(cat "$BUNDLE/Dockerfile.deploy.bak/marker")" keep
}

@test "deploy flow: checksum record contains only verified hashes and generated filenames (#2925)" {
  printf '%s\n' '[environment]' 'env_1 = "APP_MODE=private2925"' >> "$REPO/setup.toml"
  _rerun_bundle
  assert_success
  cd "$BUNDLE" || return 1
  grep -q private2925 .env
  sha256sum -c .generated.sha256
  sha256sum compose.yaml deploy.sh .env README Dockerfile.deploy > "$TMP_ROOT/hashes"
  sort "$TMP_ROOT/hashes" > "$TMP_ROOT/expected"
  sort .generated.sha256 > "$TMP_ROOT/actual"
  cmp "$TMP_ROOT/expected" "$TMP_ROOT/actual"
}

_assert_generated_backup_docs() {
  run cat "$BUNDLE/README"
  assert_success
  assert_output --partial ".generated.sha256"
  run awk -v RS= '
    { gsub(/\.generated\.sha256/, "") }
    /[Gg]enerated|compose\.yaml/ && /[Bb]ack(s|ed)?[[:space:]]+up|[Bb]ackup|\.bak/
  ' "$BUNDLE/README"
  assert_success
  assert_output
}

@test "deploy flow: template README explains generated file backups (#2925)" {
  _assert_generated_backup_docs
}

@test "deploy flow: fallback README explains generated file backups (#2925)" {
  mkdir -p "$TMP_ROOT/dist/script/docker/wrapper"
  cp /source/dist/setup.toml "$TMP_ROOT/dist/setup.toml"
  _SETUP_SCRIPT_DIR="$TMP_ROOT/dist/script/docker/wrapper"
  _rerun_bundle
  assert_success
  _assert_generated_backup_docs
}

@test "deploy flow: changed version and settings update unedited files without backups (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  grep -q 'runtime-v0.0.1' "$BUNDLE/compose.yaml"
  refute grep -q private2925 "$BUNDLE/.env"
  printf '%s\n' '[environment]' 'env_1 = "APP_MODE=private2925"' >> "$REPO/setup.toml"
  git -C "$REPO" commit -qm update -- setup.toml
  git -C "$REPO" tag v0.0.2
  _rerun_bundle
  assert_success
  grep -q 'runtime-v0.0.2' "$BUNDLE/compose.yaml"
  grep -q private2925 "$BUNDLE/.env"
  _assert_no_bundle_backups
}

@test "deploy flow: dry run preserves edited generated files without backups (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local file
  for file in compose.yaml deploy.sh .env README Dockerfile.deploy; do
    printf 'edited\n' >> "$BUNDLE/$file"
  done
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle --dry-run
  assert_success
  _assert_no_bundle_backups
  diff -r "$TMP_ROOT/before" "$BUNDLE"
}

@test "deploy flow: skipped Dockerfile retains its checksum for later regeneration (#2925)" {
  cp "$BUNDLE/Dockerfile.deploy" "$TMP_ROOT/original"
  mv "$REPO/config" "$TMP_ROOT/config"
  _rerun_bundle
  assert_success
  _assert_no_bundle_backups
  cmp "$TMP_ROOT/original" "$BUNDLE/Dockerfile.deploy"
  grep -Fx "$(cd "$BUNDLE" && sha256sum Dockerfile.deploy)" "$BUNDLE/.generated.sha256"
  mv "$TMP_ROOT/config" "$REPO/config"
  printf '\nENV MODE=updated\n' >> "$REPO/Dockerfile"
  _rerun_bundle
  assert_success
  grep -q MODE=updated "$BUNDLE/Dockerfile.deploy"
  _assert_no_bundle_backups
}

@test "deploy flow: launcher commands ignore a broken checksum record (#2925)" {
  printf 'invalid\n' > "$BUNDLE/.generated.sha256"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$SHIM/unxz"
  chmod +x "$SHIM/unxz"
  local cmd
  for cmd in up down logs; do
    run "$BUNDLE/deploy.sh" "$cmd"
    assert_success
    refute_output --partial ".generated.sha256"
  done
  refute grep -Fq '.generated.sha256' "$BUNDLE/deploy.sh"
}

@test "deploy flow: an unreadable checksum record still backs up every edited generated file (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local file
  for file in compose.yaml deploy.sh .env README Dockerfile.deploy; do
    printf 'edited %s\n' "$file" > "$BUNDLE/$file"
  done
  printf 'not a checksum record\n' > "$BUNDLE/.generated.sha256"
  _rerun_bundle
  assert_success
  for file in compose.yaml deploy.sh .env README Dockerfile.deploy; do
    assert_output --partial "$BUNDLE/$file.bak"
    assert_equal "$(cat "$BUNDLE/$file.bak")" "edited $file"
  done
  cd "$BUNDLE" || return 1
  sha256sum -c .generated.sha256
}

@test "deploy flow: checksum record lists only the generated files that exist (#2925)" {
  mv "$REPO/config" "$TMP_ROOT/config"
  BUNDLE="$TMP_ROOT/plain"
  _rerun_bundle
  assert_success
  refute [ -e "$BUNDLE/Dockerfile.deploy" ]
  cd "$BUNDLE" || return 1
  sha256sum -c .generated.sha256
  sha256sum compose.yaml deploy.sh .env README | sort > "$TMP_ROOT/expected"
  sort .generated.sha256 > "$TMP_ROOT/actual"
  cmp "$TMP_ROOT/expected" "$TMP_ROOT/actual"
}

@test "deploy flow: a Dockerfile edited before a skipped run is backed up on regeneration (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'edited dockerfile\n' > "$BUNDLE/Dockerfile.deploy"
  mv "$REPO/config" "$TMP_ROOT/config"
  _rerun_bundle
  assert_success
  assert_equal "$(cat "$BUNDLE/Dockerfile.deploy")" "edited dockerfile"
  mv "$TMP_ROOT/config" "$REPO/config"
  _rerun_bundle
  assert_success
  assert_output --partial "$BUNDLE/Dockerfile.deploy.bak"
  assert_equal "$(cat "$BUNDLE/Dockerfile.deploy.bak")" "edited dockerfile"
  grep -q '^COPY config/camera ' "$BUNDLE/Dockerfile.deploy"
}

@test "deploy flow: a checksum record that cannot be produced leaves the bundle untouched (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'edited compose\n' > "$BUNDLE/compose.yaml"
  printf 'edited camera\n' > "$BUNDLE/config/camera.yaml"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$SHIM/sha256sum"
  chmod +x "$SHIM/sha256sum"
  _rerun_bundle
  assert_failure
  diff -r "$TMP_ROOT/before" "$BUNDLE"
}

_assert_existing_bundle_intact() {
  local path dest
  find "$TMP_ROOT/before" -mindepth 1 > "$TMP_ROOT/paths"
  while IFS= read -r path; do
    dest="$BUNDLE/${path#"$TMP_ROOT/before/"}"
    if [[ -L "$path" ]]; then
      [ -L "$dest" ]
      assert_equal "$(readlink "$path")" "$(readlink "$dest")"
    elif [[ -d "$path" ]]; then
      [ -d "$dest" ] && [ ! -L "$dest" ] || return 1
    else
      [ ! -L "$dest" ]
      cmp "$path" "$dest"
    fi
  done < "$TMP_ROOT/paths"
}

_reject_record_path() {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'edited\n' > "$BUNDLE/README"
  printf 'edited\n' > "$BUNDLE/config/camera.yaml"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle
  assert_failure
  _assert_existing_bundle_intact
  (cd "$TMP_ROOT/before" && find . | sort) > "$TMP_ROOT/expected"
  (cd "$BUNDLE" && find . | sort) > "$TMP_ROOT/actual"
  cmp "$TMP_ROOT/expected" "$TMP_ROOT/actual"
  assert_output --partial "$BUNDLE/.generated.sha256"
  assert_output --regexp "$1"
}

@test "deploy flow: reject a checksum link to .env.local before backups (#2925)" {
  printf 'LOCAL=keep\n' > "$BUNDLE/.env.local"
  ln -sf .env.local "$BUNDLE/.generated.sha256"
  _reject_record_path '[Ll]ink|[Rr]egular'
}

@test "deploy flow: reject a checksum link outside the bundle before backups (#2925)" {
  printf 'keep\n' > "$TMP_ROOT/outside"
  ln -sf "$TMP_ROOT/outside" "$BUNDLE/.generated.sha256"
  _reject_record_path '[Ll]ink|[Rr]egular'
  assert_equal "$(cat "$TMP_ROOT/outside")" keep
}

@test "deploy flow: reject a dangling checksum link before backups (#2925)" {
  ln -sf missing "$BUNDLE/.generated.sha256"
  _reject_record_path '[Ll]ink|[Rr]egular'
}

@test "deploy flow: report the checksum directory and preserve its contents (#2925)" {
  rm "$BUNDLE/.generated.sha256"
  mkdir "$BUNDLE/.generated.sha256"
  printf 'keep\n' > "$BUNDLE/.generated.sha256/marker"
  _reject_record_path '[Dd]irectory|[Rr]egular'
}

@test "deploy flow: back up and report a checksum record with a foreign entry (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local record="$BUNDLE/.generated.sha256"
  printf '%064d  local.txt\n' 0 >> "$record"
  cp "$record" "$TMP_ROOT/edited"
  _rerun_bundle
  assert_success
  cmp "$TMP_ROOT/edited" "$record.bak"
  assert_output --partial "$record.bak"
  cd "$BUNDLE" || return 1
  sha256sum -c .generated.sha256
}

@test "deploy flow: failed checksum record backup preserves every existing file (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local file
  for file in .generated.sha256 compose.yaml deploy.sh .env README Dockerfile.deploy config/camera.yaml .env.local image.tar.xz; do
    printf 'edited %s\n' "$file" > "$BUNDLE/$file"
  done
  mkdir "$BUNDLE/.generated.sha256.bak"
  printf 'keep\n' > "$BUNDLE/.generated.sha256.bak/marker"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle
  assert_failure
  assert_output --partial "$BUNDLE/.generated.sha256.bak"
  _assert_existing_bundle_intact
  diff -r "$TMP_ROOT/before/.generated.sha256.bak" "$BUNDLE/.generated.sha256.bak"
}

_check_record_hash_error() {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  printf '%s\n' '#!/usr/bin/env bash' "$1" > "$SHIM/sha256sum"
  chmod +x "$SHIM/sha256sum"
  _rerun_bundle
  assert_equal "$status" "$2"
  assert_output --partial "$BUNDLE/.generated.sha256"
  assert_output --regexp 'sha256sum|[Hh]ash|[Cc]hecksum|[Dd]igest'
  diff -r "$TMP_ROOT/before" "$BUNDLE"
}

@test "deploy flow: preserve sha256sum exit 143 and explain record failure (#2925)" {
  _check_record_hash_error 'exit 143' 143
}

@test "deploy flow: malformed sha256sum output fails with status 1 and a reason (#2925)" {
  _check_record_hash_error 'echo invalid' 1
}

@test "deploy flow: a valid checksum record updates across versions without backup (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  cp "$BUNDLE/.generated.sha256" "$TMP_ROOT/old"
  git -C "$REPO" commit --allow-empty -qm update
  git -C "$REPO" tag v0.0.2
  _rerun_bundle
  assert_success
  grep -q runtime-v0.0.2 "$BUNDLE/compose.yaml"
  _assert_no_bundle_backups
  cd "$BUNDLE" || return 1
  refute cmp -s "$TMP_ROOT/old" .generated.sha256
  sha256sum -c .generated.sha256
}

@test "deploy flow: reject a checksum FIFO before backups (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local record="$BUNDLE/.generated.sha256"
  rm "$record"
  mkfifo "$record"
  exec 9<> "$record"
  printf 'edited\n' > "$BUNDLE/README"
  printf 'edited\n' > "$BUNDLE/config/camera.yaml"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle
  exec 9>&-
  assert_failure
  [ -p "$record" ]
  rm "$record" "$TMP_ROOT/before/.generated.sha256"
  diff -r "$TMP_ROOT/before" "$BUNDLE"
  assert_output --partial "$record"
  assert_output --regexp '[Rr]egular|FIFO|fifo|[Pp]ipe'
}

_assert_record_content_backed_up() {
  local record="$BUNDLE/.generated.sha256"
  printf "$@" >> "$record"
  cp "$record" "$TMP_ROOT/edited"
  _rerun_bundle
  assert_success
  cmp "$TMP_ROOT/edited" "$record.bak"
  assert_output --partial "$record.bak"
  (cd "$BUNDLE" && sha256sum -c .generated.sha256)
  rm "$record.bak"
}

@test "deploy flow: back up a checksum record ending in unterminated user text (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  _assert_record_content_backed_up 'keep this note'
}

@test "deploy flow: back up a checksum record with an almost valid line (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local lower upper
  printf -v lower '%064d' 0
  upper="${lower//0/A}"
  _assert_record_content_backed_up '%s  README\n' "$upper"
  _assert_record_content_backed_up '%s  README\n' "${lower}0"
  _assert_record_content_backed_up '%s *README\n' "$lower"
  _assert_record_content_backed_up '%s  ./README\n' "$lower"
  _assert_record_content_backed_up '%s  README note\n' "$lower"
  _assert_record_content_backed_up '\n'
}

_reject_local_record_link() {
  printf 'LOCAL=keep\n' > "$BUNDLE/.generated.sha256"
  chmod 600 "$BUNDLE/.generated.sha256"
  ln -sf "$1" "$BUNDLE/.env.local"
  _reject_record_path '[Ll]ink|[Pp]oint|[Rr]esolv'
  assert_equal "$(stat -Lc %a "$BUNDLE/.env.local")" 600
}

@test "deploy flow: reject .env.local pointing directly to the checksum record (#2925)" {
  _reject_local_record_link .generated.sha256
}

@test "deploy flow: reject .env.local pointing through another link to the checksum record (#2925)" {
  ln -s .generated.sha256 "$BUNDLE/intermediate"
  _reject_local_record_link intermediate
}

_check_existing_file_error() {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'edited\n' > "$BUNDLE/compose.yaml"
  printf 'edited\n' > "$BUNDLE/config/camera.yaml"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  chmod +x "$SHIM/$1"
  _rerun_bundle
  assert_equal "$status" "$2"
  assert_output --partial "$3"
  assert_output --regexp "$4"
  _assert_existing_bundle_intact
}

_stub_existing_hash() {
  export HASH_ACTION="$1"
  cat > "$SHIM/sha256sum" <<'SH'
#!/usr/bin/env bash
if [[ /dev/stdin -ef "$BUNDLE/compose.yaml" ]]; then
  if [[ "$HASH_ACTION" == invalid ]]; then
    echo invalid
    exit 0
  fi
  exit 42
fi
command -p sha256sum "$@"
SH
}

@test "deploy flow: preserve sha256sum failure on an existing file (#2925)" {
  _stub_existing_hash fail
  _check_existing_file_error sha256sum 42 compose.yaml 'sha256sum|[Hh]ash|[Dd]igest|[Cc]hecksum'
}

@test "deploy flow: reject malformed sha256sum output for an existing file (#2925)" {
  _stub_existing_hash invalid
  _check_existing_file_error sha256sum 1 compose.yaml '[Ii]nvalid|[Mm]alformed|[Oo]utput|[Ff]ormat'
}

@test "deploy flow: preserve a checksum entry lookup failure (#2925)" {
  cat > "$SHIM/grep" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == -F && "$3" == "$BUNDLE/.generated.sha256" ]]; then
  exit 23
fi
command -p grep "$@"
SH
  _check_existing_file_error grep 23 "$BUNDLE/.generated.sha256" '[Rr]ead|[Ll]ookup|grep'
}

_check_local_hard_link() {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local target="$BUNDLE/$1"
  [ -f "$target" ]
  printf 'LOCAL=keep\n' > "$BUNDLE/.env.local"
  chmod 600 "$BUNDLE/.env.local"
  cp "$BUNDLE/.env.local" "$TMP_ROOT/expected"
  ln -f "$BUNDLE/.env.local" "$target"
  _rerun_bundle
  assert_success
  cmp "$TMP_ROOT/expected" "$BUNDLE/.env.local"
  assert_equal "$(stat -Lc %a "$BUNDLE/.env.local")" 600
  refute cmp -s "$TMP_ROOT/expected" "$target"
}

@test "deploy flow: preserve .env.local hard linked to compose.yaml (#2925)" {
  _check_local_hard_link compose.yaml
}

@test "deploy flow: preserve .env.local hard linked to deploy.sh (#2925)" {
  _check_local_hard_link deploy.sh
}

@test "deploy flow: preserve .env.local hard linked to .env (#2925)" {
  _check_local_hard_link .env
}

@test "deploy flow: preserve .env.local hard linked to README (#2925)" {
  _check_local_hard_link README
}

@test "deploy flow: preserve .env.local hard linked to Dockerfile.deploy (#2925)" {
  _check_local_hard_link Dockerfile.deploy
}

@test "deploy flow: preserve .env.local hard linked to .generated.sha256 (#2925)" {
  _check_local_hard_link .generated.sha256
}

@test "deploy flow: preserve .env.local hard linked to image.tar.xz (#2925)" {
  _check_local_hard_link image.tar.xz
}

@test "deploy flow: preserve .env.local hard linked to config/camera.yaml (#2925)" {
  _check_local_hard_link config/camera.yaml
}

@test "deploy flow: reject .env.local pointing to a missing checksum record (#2925)" {
  rm "$BUNDLE/.generated.sha256"
  ln -sf .generated.sha256 "$BUNDLE/.env.local"
  _reject_record_path '[Ll]ink|[Pp]oint|[Rr]esolv'
}

@test "deploy flow: reject .env.local pointing to the record when the output path has a link (#2925)" {
  ln -s "$REPO/deploy" "$TMP_ROOT/alias"
  BUNDLE="$TMP_ROOT/alias/${BUNDLE##*/}"
  _reject_local_record_link .generated.sha256
}

_check_backup_link() {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  local dest="$BUNDLE/$1" edited="$BUNDLE/$2" target="$BUNDLE/$2.bak"
  printf 'user edit\n' > "$edited"
  chmod 600 "$edited"
  [ ! -e "$target" ]
  case "$3" in
    existing) cp -p "$edited" "$target" ;;
    indirect)
      ln -s "$target" "$BUNDLE/intermediate"
      target="$BUNDLE/intermediate"
      ;;
    numbered)
      printf 'older edit\n' > "$target"
      target="$target.1"
      cp -p "$edited" "$target"
      ;;
    unrelated) target="$TMP_ROOT/missing" ;;
  esac
  ln -sf "$target" "$dest"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle
  assert_failure
  assert_output --partial "$dest"
  assert_output --regexp '[Ll]ink|[Pp]oint|[Rr]esolv|[Dd]angling|[Bb]ackup'
  diff -r --no-dereference "$TMP_ROOT/before" "$BUNDLE"
  (cd "$TMP_ROOT/before" && find . -printf '%m %p\n' | sort) > "$TMP_ROOT/expected"
  (cd "$BUNDLE" && find . -printf '%m %p\n' | sort) > "$TMP_ROOT/actual"
  cmp "$TMP_ROOT/expected" "$TMP_ROOT/actual"
}

@test "deploy flow: reject compose.yaml linked to missing README.bak (#2925)" {
  _check_backup_link compose.yaml README missing
}

@test "deploy flow: reject deploy.sh linked to missing README.bak (#2925)" {
  _check_backup_link deploy.sh README missing
}

@test "deploy flow: reject .env linked to missing README.bak (#2925)" {
  _check_backup_link .env README missing
}

@test "deploy flow: reject Dockerfile.deploy linked to missing README.bak (#2925)" {
  _check_backup_link Dockerfile.deploy README missing
}

@test "deploy flow: reject .env.local linked to missing README.bak (#2925)" {
  _check_backup_link .env.local README missing
}

@test "deploy flow: reject image.tar.xz linked to missing README.bak (#2925)" {
  _check_backup_link image.tar.xz README missing
}

@test "deploy flow: reject config/camera.yaml linked to missing README.bak (#2925)" {
  _check_backup_link config/camera.yaml README missing
}

@test "deploy flow: reject .env.local linked to missing config/camera.yaml.bak (#2925)" {
  _check_backup_link .env.local config/camera.yaml missing
}

@test "deploy flow: reject README linked to missing config/camera.yaml.bak (#2925)" {
  _check_backup_link README config/camera.yaml missing
}

@test "deploy flow: reject deploy.sh linked indirectly to missing README.bak (#2925)" {
  _check_backup_link deploy.sh README indirect
}

@test "deploy flow: reject image.tar.xz linked to existing README.bak (#2925)" {
  _check_backup_link image.tar.xz README existing
}

@test "deploy flow: reject compose.yaml linked to existing README.bak (#2925)" {
  _check_backup_link compose.yaml README existing
}

@test "deploy flow: reject compose.yaml linked to existing README.bak.1 (#2925)" {
  _check_backup_link compose.yaml README numbered
}

@test "deploy flow: reject compose.yaml linked to its own existing backup (#2925)" {
  _check_backup_link compose.yaml compose.yaml existing
}

@test "deploy flow: reject compose.yaml linked to existing .generated.sha256.bak (#2925)" {
  _check_backup_link compose.yaml .generated.sha256 existing
}

@test "deploy flow: reject image.tar.xz linked to existing config/camera.yaml.bak (#2925)" {
  _check_backup_link image.tar.xz config/camera.yaml existing
}

@test "deploy flow: reject a link to README.bak when the output path has a link (#2925)" {
  ln -s "$REPO/deploy" "$TMP_ROOT/alias"
  BUNDLE="$TMP_ROOT/alias/${BUNDLE##*/}"
  _check_backup_link compose.yaml README existing
}

@test "deploy flow: reject image.tar.xz linked to a missing unrelated file before backups (#2925)" {
  _check_backup_link image.tar.xz README unrelated
  [ ! -e "$TMP_ROOT/missing" ]
}

@test "deploy flow: keep .env.local linked to existing README.bak (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'LOCAL=keep\n' > "$BUNDLE/README.bak"
  ln -sf README.bak "$BUNDLE/.env.local"
  _rerun_bundle
  assert_success
  assert_equal "$(readlink "$BUNDLE/.env.local")" README.bak
  assert_equal "$(cat "$BUNDLE/README.bak")" LOCAL=keep
}

@test "deploy flow: update image.tar.xz through a valid link outside the bundle (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'older image\n' > "$TMP_ROOT/outside"
  ln -sf "$TMP_ROOT/outside" "$BUNDLE/image.tar.xz"
  _rerun_bundle
  assert_success
  assert_equal "$(readlink "$BUNDLE/image.tar.xz")" "$TMP_ROOT/outside"
  assert_equal "$(cat "$TMP_ROOT/outside")" fake-image-archive
}

@test "deploy flow: dry run accepts compose.yaml linked to missing README.bak (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  printf 'user edit\n' > "$BUNDLE/README"
  ln -sf README.bak "$BUNDLE/compose.yaml"
  cp -a "$BUNDLE" "$TMP_ROOT/before"
  _rerun_bundle --dry-run
  assert_success
  diff -r --no-dereference "$TMP_ROOT/before" "$BUNDLE"
}

@test "deploy flow: ignore a dangling Dockerfile.deploy link when it is not generated (#2925)" {
  [ "$DEPLOY_RUN_STATUS" -eq 0 ]
  mv "$REPO/config" "$TMP_ROOT/config"
  ln -sf missing "$BUNDLE/Dockerfile.deploy"
  _rerun_bundle
  assert_success
  assert_equal "$(readlink "$BUNDLE/Dockerfile.deploy")" missing
  [ ! -e "$BUNDLE/missing" ]
}
