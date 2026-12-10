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

_deploy_again() {
  run _setup_deploy --base-path "${REPO}" --stage runtime -y "$@"
}

_new_build_content() {
  sed -i "s/fake-image-archive/image-${1}/; s/baked-default/default-${1}/" "${SHIM}/docker"
}

_bundle_state() {
  ( cd "${BUNDLE}" && find . -type f ! -name '*.bak*' ! -path './base-deploy.*' -exec sha256sum {} + | sort -k 2 )
}

_assert_no_staging() {
  run find "${REPO}/deploy" -name 'base-deploy.*'
  assert_output ""
}

@test "deploy flow: deploying again keeps an edited .env.local and says so (base#2851)" {
  printf 'SITE_TOKEN=mine\n' > "${BUNDLE}/.env.local"
  _new_build_content 2
  _deploy_again
  assert_success
  assert_equal "$(cat "${BUNDLE}/.env.local")" "SITE_TOKEN=mine"
  assert_output --partial "${BUNDLE}/.env.local"
  assert_equal "$(cat "${BUNDLE}/image.tar.xz")" "image-2"
}

@test "deploy flow: deploying again saves an edited config file under a new name each time (base#2851)" {
  local _file="${BUNDLE}/config/camera.yaml"
  printf 'site: mine\n' > "${_file}"
  _deploy_again
  assert_success
  run grep -rl "site: mine" "${BUNDLE}/config"
  assert_output "${_file}.bak"
  assert_equal "$(cat "${_file}")" "baked-default"

  printf 'site: again\n' > "${_file}"
  _deploy_again
  assert_success
  assert_output --partial "${_file}.bak.1"
  assert_equal "$(cat "${_file}.bak.1")" "site: again"
  assert_equal "$(cat "${_file}.bak")" "site: mine"
}

@test "deploy flow: deploying again updates an unedited bundle without a backup (base#2851)" {
  sed -i 's/fake-image-archive/image-2/' "${SHIM}/docker"
  _deploy_again
  assert_success
  assert_equal "$(cat "${BUNDLE}/image.tar.xz")" "image-2"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "baked-default"
  run find "${BUNDLE}" -name '*.bak*'
  assert_output ""
  _new_build_content 3
  sed -i 's/image-2/image-3/' "${SHIM}/docker"
  _deploy_again
  assert_success
  assert_equal "$(cat "${BUNDLE}/image.tar.xz")" "image-3"
  assert_equal "$(cat "${BUNDLE}/config/camera.yaml")" "default-3"
}

@test "deploy flow: nothing in the bundle changes when a backup cannot be written (base#2851)" {
  local _before
  printf 'site: mine\n' > "${BUNDLE}/config/camera.yaml"
  mkdir "${BUNDLE}/config/camera.yaml.bak"
  _before="$(_bundle_state)"
  _new_build_content 2
  _deploy_again
  assert_equal "$(_bundle_state)" "${_before}"
  assert_failure
  _assert_no_staging
}

@test "deploy flow: a target that is not a file is refused before anything changes (base#2851)" {
  local _before
  rm "${BUNDLE}/README"
  mkdir "${BUNDLE}/README"
  printf 'notes\n' > "${BUNDLE}/README/notes"
  _before="$(_bundle_state)"
  _new_build_content 2
  _deploy_again
  assert_equal "$(_bundle_state)" "${_before}"
  assert_failure
  assert_output --partial "${BUNDLE}/README"
  _assert_no_staging
}

@test "deploy flow: a failure while replacing files puts the old files back (base#2851)" {
  local _before _name _mv
  _mv="$(command -v mv)"
  for _name in compose.yaml README image.tar.xz; do
    cat > "${SHIM}/mv" <<SH
#!/usr/bin/env bash
if [[ "\${!#}" == "${BUNDLE}/${_name}" && "\${*: -2:1}" == */new/* ]]; then
  echo "mv: no space left" >&2
  exit 1
fi
exec ${_mv} "\$@"
SH
    chmod +x "${SHIM}/mv"
    _new_build_content 2
    printf 'SITE_TOKEN=mine\n' > "${BUNDLE}/.env.local"
    _before="$(_bundle_state)"
    _deploy_again
    assert_equal "$(_bundle_state)" "${_before}"
    assert_failure
    assert_output --partial "no space left"
    _assert_no_staging
  done
}

@test "deploy flow: TERM or KILL while the new bundle is copied leaves the old one whole (base#2851)" {
  local _before _sig
  REAL_CP="$(command -v cp)"
  export REAL_CP
  cat > "${SHIM}/cp" <<'SH'
#!/usr/bin/env bash
if [[ -n "${CP_SIGNAL:-}" && "$1" == "-a" ]]; then
  src="${*: -2:1}"
  "${REAL_CP}" -a "${src%/.}/compose.yaml" "${src%/.}/image.tar.xz" "${!#}"
  kill -s "${CP_SIGNAL}" "${PPID}"
  sleep 1
  exit 1
fi
exec "${REAL_CP}" "$@"
SH
  chmod +x "${SHIM}/cp"
  _new_build_content 2
  _before="$(_bundle_state)"
  for _sig in TERM KILL; do
    run env CP_SIGNAL="${_sig}" bash -c '
      source /source/dist/script/docker/wrapper/setup.sh
      set -euo pipefail
      _setup_deploy --base-path "$1" --stage runtime -y' _ "${REPO}"
    assert_equal "$(_bundle_state)" "${_before}"
    assert_failure
  done
  _deploy_again
  assert_success
  assert_equal "$(cat "${BUNDLE}/image.tar.xz")" "image-2"
  _assert_no_staging
}

@test "deploy flow: a first deploy that fails while copying leaves no output folder (base#2851)" {
  REAL_CP="$(command -v cp)"
  export REAL_CP
  cat > "${SHIM}/cp" <<'SH'
#!/usr/bin/env bash
[[ "$1" != "-a" ]] || exit 1
exec "${REAL_CP}" "$@"
SH
  chmod +x "${SHIM}/cp"
  _deploy_again --output "${REPO}/deploy/fresh"
  assert_failure
  assert [ ! -e "${REPO}/deploy/fresh" ]
}

@test "deploy flow: the bundle README says where an edited config file is kept (base#2851)" {
  run cat "${BUNDLE}/README"
  assert_output --partial "config/<file>.bak"
}

@test "deploy flow: a new output folder is private and an existing one keeps its mode (base#2851)" {
  assert_equal "$(stat -c %a "${BUNDLE}")" "700"
  chmod 750 "${BUNDLE}"
  _deploy_again
  assert_success
  assert_equal "$(stat -c %a "${BUNDLE}")" "750"
}

@test "deploy flow: deploy fails when the new files cannot be listed (base#2851)" {
  local _before _rc
  _new_build_content 2
  _before="$(_bundle_state)"
  for _rc in 1 0; do
    printf '#!/usr/bin/env bash\nexit %s\n' "${_rc}" > "${SHIM}/find"
    chmod +x "${SHIM}/find"
    _deploy_again
    rm "${SHIM}/find"
    assert_failure
    assert_equal "$(_bundle_state)" "${_before}"
    _assert_no_staging
  done
}
