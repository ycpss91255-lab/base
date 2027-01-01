#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  local subject="/source/script/ci/acceptance.sh"
  assert_spec_subject "${subject}" "acceptance.sh under test"
  export STATE="${BATS_TEST_TMPDIR}"
  CHECKOUT="${STATE}/checkout"
  mkdir -p "${CHECKOUT}/script/ci" "${CHECKOUT}/dist/script/base" "${STATE}/bin"
  cp "${subject}" "${CHECKOUT}/script/ci/"
  printf 'v1.2.3\n' > "${STATE}/original"
  cp "${STATE}/original" "${CHECKOUT}/.version"
  cat > "${CHECKOUT}/dist/script/base/init.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
mkdir -p script
for name in build run exec stop setup_tui; do
  ln -s ../.base/.version "script/${name}.sh"
done
ln -s .base/.version justfile
touch Dockerfile compose.yaml setup.toml
EOF
  _write_just
  _write_docker
  chmod +x "${STATE}/bin/"{just,docker}
}

_write_just() {
  cat > "${STATE}/bin/just" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ "$*" == "docker build test" ]] || exit 41
if [[ -v TEST_TOOLS_IMAGE ]]; then
  cp .base/.version "${STATE}/after"
  exit 42
fi
[[ "${NO_TAG:-}" != yes ]] || exit "${BUILD_STATUS}"
tag="test-tools:$(tr -d '[:space:]' < .base/.version)"
echo "${tag}" > "${STATE}/built"
echo "own-${CI_RUN_KEY}" > "${STATE}/${tag}"
exit "${BUILD_STATUS:-0}"
EOF
}

_write_docker() {
  cat > "${STATE}/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
case "$*" in
  "build "*) exit 0 ;;
  "run "*"--entrypoint toml-bridge "*)
    cat >/dev/null
    echo other > "${STATE}/test-tools:v1.2.3"
    cat "${STATE}/${!#}" > "${STATE}/used"
    if [[ "${BAD_OUTPUT:-}" == yes ]]; then
      echo wrong
    else
      echo '{"a": 1, "t": {"b": "x"}}'
    fi
    ;;
  "image inspect "*|"inspect "*)
    cat "${STATE}/${!#}"
    ;;
  "image rm "*|"rmi "*)
    [[ "$1" != image ]] || shift
    [[ $# == 2 && "$2" == test-tools:* ]] || exit 43
    if [[ "${RM_FAIL:-}" == yes ]]; then
      echo "removal denied" >&2
      exit 44
    fi
    if [[ ! -e "${STATE}/$2" ]]; then
      echo "Error response from daemon: No such image: $2" >&2
      exit 1
    fi
    rm -- "${STATE}/$2"
    ;;
  *) exit 45 ;;
esac
EOF
}

_run_acceptance() {
  local key="$1"
  shift
  run env CI_RUN_KEY="${key}" TEST_TOOLS_IMAGE=test-tools:pinned \
    PATH="${STATE}/bin:${PATH}" "$@" bash "${CHECKOUT}/script/ci/acceptance.sh"
}

_assert_clean() {
  [[ -s "${STATE}/built" ]]
  [[ ! -e "${STATE}/$(<"${STATE}/built")" ]]
  [[ "$(<"${STATE}/test-tools:v1.2.3")" == other ]]
}

@test "acceptance tooling: runs its own image after another checkout replaces the shared tag (#3307)" {
  _run_acceptance first
  [[ "${status}" == 42 ]]
  local used
  used="$(cat "${STATE}/used")"
  [[ "${used}" == own-first ]] || fail "expected own-first, got ${used}"
}

@test "acceptance tooling: distinct run keys build distinct reclaimable tags (#3307)" {
  _run_acceptance first
  [[ "${status}" == 42 ]]
  local first
  first="$(cat "${STATE}/built")"
  _run_acceptance second
  [[ "${status}" == 42 ]]
  [[ "${first}" == test-tools:v1.2.3-ci-first ]]
  [[ "$(<"${STATE}/built")" == test-tools:v1.2.3-ci-second ]]
}

@test "acceptance tooling: removes only its own tag after a matching result (#3307)" {
  _run_acceptance first
  [[ "${status}" == 42 ]]
  _assert_clean
}

@test "acceptance tooling: cleans up on bridge mismatch and preserves failure (#3307)" {
  _run_acceptance first BAD_OUTPUT=yes
  [[ "${status}" == 1 ]]
  _assert_clean
}

@test "acceptance tooling: cleans up when the build fails after tagging (#3307)" {
  _run_acceptance first BUILD_STATUS=46
  [[ "${status}" == 46 ]]
  [[ -s "${STATE}/built" ]]
  [[ ! -e "${STATE}/$(<"${STATE}/built")" ]]
}

@test "acceptance tooling: reports tag and removal error without changing exit status (#3307)" {
  _run_acceptance first RM_FAIL=yes BUILD_STATUS=46
  [[ "${status}" == 46 ]]
  [[ "${output}" == *"removal denied"* ]]
  [[ "${output}" == *"$(<"${STATE}/built")"* ]]
}

@test "acceptance tooling: builds unpinned and leaves both version files intact (#3307)" {
  _run_acceptance first
  [[ "${status}" == 42 ]]
  [[ -s "${STATE}/built" ]]
  cmp "${STATE}/original" "${STATE}/after"
  cmp "${STATE}/original" "${CHECKOUT}/.version"
}

@test "acceptance tooling: rejects unexpected bridge output (#3307)" {
  _run_acceptance first BAD_OUTPUT=yes
  [[ "${status}" == 1 ]]
  [[ "${output}" == *"toml-bridge printed 'wrong'"* ]]
}

@test "acceptance tooling: removal failure does not fail a passing check (#3307)" {
  _run_acceptance first RM_FAIL=yes
  [[ "${status}" == 42 ]]
  [[ "${output}" == *"removal denied"* ]]
}

@test "acceptance tooling: a build that never tagged is not a removal error (#3307)" {
  _run_acceptance first NO_TAG=yes BUILD_STATUS=46
  [[ "${status}" == 46 ]]
  [[ ! -e "${STATE}/built" ]]
  [[ "${output}" != *"No such"* ]]
}
