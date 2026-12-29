#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export LOG_FORMAT=text XDG_STATE_HOME="${TEMP_DIR}/state" DOCKER_LOG="${TEMP_DIR}/calls"
  export FILE_PATH="${TEMP_DIR}/here" IMAGES="${TEMP_DIR}/images"
  mkdir -p "${FILE_PATH}" "${TEMP_DIR}/other" "${TEMP_DIR}/bin" "${IMAGES}"
  : > "${DOCKER_LOG}"
  cat > "${TEMP_DIR}/run_lib.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
"$@"
EOS
  cat > "${TEMP_DIR}/bin/docker" <<'EOS'
#!/usr/bin/env bash
ref="${!#}" key="${!#//[\/:]/_}"
case "$1 ${2-}" in
  "image ls") for f in "${IMAGES}"/*; do [[ -e "${f}" ]] && sed -n 3p "${f}"; done; exit 0 ;;
  "image inspect")
    [[ -f "${IMAGES}/${key}" ]] || key="$(cd "${IMAGES}" && grep -lxF -- "${ref}" * | head -n 1)"
    [[ -f "${IMAGES}/${key}" ]] || exit 1
    case "$*" in
      *Labels*) sed -n 2p "${IMAGES}/${key}" ;;
      *RepoTags*) printf '%s\n' "${OTHER_TAGS-}" ;;
      *) sed -n 1p "${IMAGES}/${key}" ;;
    esac
    exit 0 ;;
esac
echo "$*" >> "${DOCKER_LOG}"
[[ "$1" != "${FAIL_VERB:-none}" ]]
EOS
  chmod +x "${TEMP_DIR}/bin/docker"
  export PATH="${TEMP_DIR}/bin:${PATH}"
  HERE="$(_lib _checkout_id 2>/dev/null || true)"
  THERE="$(FILE_PATH="${TEMP_DIR}/other" _lib _checkout_id 2>/dev/null || true)"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

_lib() {
  bash "${TEMP_DIR}/run_lib.sh" "$@"
}

_image() { printf '%s\n' "$2" "$3" "$1" > "${IMAGES}/${1//[\/:]/_}"; }

_state() {
  mkdir -p "${XDG_STATE_HOME}/base-docker/${1%/*}"
  printf '%s\n' "$2" > "${XDG_STATE_HOME}/base-docker/$1"
}

@test "a checkout id is stable, differs per path, and follows a symlink (base#1551)" {
  ln -s "${FILE_PATH}" "${TEMP_DIR}/link"
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  assert_equal "$(FILE_PATH="${TEMP_DIR}/link" _lib _checkout_id)" "${HERE}"
  refute [ "${HERE}" = "${THERE}" ]
}

@test "a checkout id matches the first 32 SHA-256 digits of host and physical path (base#1551)" {
  local host="" digest
  [[ ! -r /etc/machine-id ]] || host="$(cat /etc/machine-id)"
  [[ -n "${host}" ]] || host="$(uname -n)"
  digest="$(printf '%s\n' "${host}" "$(realpath "${FILE_PATH}")" | sha256sum)"
  run _lib _checkout_id
  assert_success
  assert_output "${digest:0:32}"
}

@test "a checkout id differs per host (base#1551)" {
  [[ ! -s /etc/machine-id ]] || skip "this host has a machine-id, so the name fallback is not used"
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  printf '#!/usr/bin/env bash\necho elsewhere\n' > "${TEMP_DIR}/bin/uname"
  chmod +x "${TEMP_DIR}/bin/uname"
  refute [ "$(_lib _checkout_id)" = "${HERE}" ]
}

@test "without a usable state directory nothing is written and nothing fails (base#1551)" {
  cd "${TEMP_DIR}"
  XDG_STATE_HOME=relative run _lib _write_checkout_state checkouts/x
  assert_success
  assert [ ! -e "${TEMP_DIR}/relative" ]
  HOME="${TEMP_DIR}/home" XDG_STATE_HOME="" run _lib _write_checkout_state checkouts/x
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/home/.local/state/base-docker/checkouts/x")" "${FILE_PATH}"
  : > "${TEMP_DIR}/file"
  XDG_STATE_HOME="${TEMP_DIR}/file" run _lib _write_checkout_state checkouts/x
  assert_success
  refute_output
}

@test "only this checkout's label, or one whose directory is gone, counts as built here (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _label
  for _label in "" "<no value>" "${HERE}0" "${THERE}"; do
    _image t:own sha256:aaaaaaaaaaaa1 "${_label}"
    run _lib _built_here t:own
    assert_failure
  done
  _image t:own sha256:aaaaaaaaaaaa1 "${HERE}0"
  run _lib _owner_text t:own
  assert_output "does not record which directory built it"
  _image t:own sha256:aaaaaaaaaaaa1 "${HERE}"
  _lib _built_here t:own
  _image t:own sha256:aaaaaaaaaaaa1 "${THERE}"
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"
  run _lib _built_here t:own
  assert_failure
  _state "checkouts/${THERE}" "${TEMP_DIR}/gone"
  _lib _built_here t:own
}

@test "an image docker could not keep is reported, not listed as kept (base#1551)" {
  _image r:devel sha256:aaaaaaaaaaaa1 ""
  cat > "${TEMP_DIR}/run_both.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_foreign_images r:devel
_report_held_images
EOS
  FAIL_VERB=tag run bash "${TEMP_DIR}/run_both.sh"
  assert_success
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  refute_output --partial "docker rmi"
}

@test "an image that keeps another tag, or is absent, needs no kept tag (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _image r:devel sha256:aaaaaaaaaaaa1 ""
  OTHER_TAGS=r:v1 run _lib _hold_foreign_images r:devel
  assert_success
  run _lib _hold_foreign_images r:absent
  assert_success
  _image r:mine sha256:bbbbbbbbbbbb2 "${HERE}"
  run _lib _hold_foreign_images r:mine
  assert_success
  assert [ ! -s "${DOCKER_LOG}" ]
  run _lib _hold_foreign_images r:devel
  assert_equal "$(cat "${DOCKER_LOG}")" "tag sha256:aaaaaaaaaaaa1 r:devel-kept-aaaaaaaaaaaa"
}

@test "a build releases kept tags of its own and of the current image only (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _image r:devel sha256:cccccccccccc3 "${HERE}"
  _image r:devel-kept-aaaaaaaaaaaa sha256:aaaaaaaaaaaa1 "${HERE}"
  _image r:devel-kept-bbbbbbbbbbbb sha256:bbbbbbbbbbbb2 "${THERE}"
  _image r:devel-kept-cccccccccccc sha256:cccccccccccc3 ""
  _state kept/aaaaaaaaaaaa "${TEMP_DIR}/other"
  run _lib _release_held_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-aaaaaaaaaaaa
rmi r:devel-kept-cccccccccccc"
  assert [ ! -e "${XDG_STATE_HOME}/base-docker/kept/aaaaaaaaaaaa" ]
}

@test "prune removes what this directory built or kept and lists the rest (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _image r:a-kept-aaaaaaaaaaaa sha256:aaaaaaaaaaaa1 "${HERE}"
  _image r:a-kept-bbbbbbbbbbbb sha256:bbbbbbbbbbbb2 "${THERE}"
  _image r:a-kept-cccccccccccc sha256:cccccccccccc3 ""
  _image r:a-kept-dddddddddddd sha256:dddddddddddd4 ""
  _image r:my-kept-copy sha256:eeeeeeeeeeee5 "${HERE}"
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"
  _state kept/bbbbbbbbbbbb "${FILE_PATH}"
  _state kept/cccccccccccc "${FILE_PATH}"
  _state kept/dddddddddddd "${TEMP_DIR}/other"
  DRY_RUN=true run _lib _prune_held_images r
  assert_success
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ -e "${XDG_STATE_HOME}/base-docker/kept/cccccccccccc" ]
  FAIL_VERB=rmi run _lib _prune_held_images r
  assert_success
  assert [ -e "${XDG_STATE_HOME}/base-docker/kept/cccccccccccc" ]
  : > "${DOCKER_LOG}"
  run _lib _prune_held_images r
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:a-kept-aaaaaaaaaaaa
rmi r:a-kept-cccccccccccc"
  assert_output --partial "r:a-kept-bbbbbbbbbbbb (built by ${TEMP_DIR}/other)"
  assert_output --partial "r:a-kept-dddddddddddd (does not record which directory built it)"
  assert [ ! -e "${XDG_STATE_HOME}/base-docker/kept/cccccccccccc" ]
  rm "${IMAGES}"/*
  run _lib _prune_held_images r
  refute_output
}
