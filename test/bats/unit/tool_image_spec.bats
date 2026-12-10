#!/usr/bin/env bats
#
# tool_image_spec.bats -- lib/tool_image.sh, the shared resolve/ensure/build
# path for a tool image built from the vendored subtree (base#1466).
#
# why: the TOML bridge provisions its image from the shipped Dockerfile
# under a content-digest tag; the config generator needs the same, with a
# build context that is NOT the Dockerfile's directory and a build target.
# tool_image.sh holds that logic once, parameterised by a profile:
#
#   tool_image_define <ns> <repo> <lib_dir> <dockerfile_rel> <context_rel>
#                     <override_var> <memo_var> [build_arg...]
#
# These cases drive a fake ns `demo` whose context is a sibling directory of
# its Dockerfile, so a helper that used the Dockerfile's own directory, or
# hard-coded a tool's override or memo name, goes red here. The bridge's own
# behaviour stays pinned, unchanged, by toml_bridge_spec.bats.
#
# docker is a mock that records its argv. Unit level (ADR-00000018).

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  ROOT=/source
  unset DEMO_IMAGE TOML_BRIDGE_IMAGE
  export TOML_BRIDGE_FORCE_DOCKER=1
}

teardown() {
  cleanup_mock_dir || true
}

# _seed_demo_subtree
#   A vendored subtree with its own lib copy (whose event registry also
#   carries the demo ns's ids), the bridge's inputs, and a demo tool:
#   dockerfile/Dockerfile.demo whose context is dockerfile/demo-ctx.
#   DEMO_PRELUDE sources the helper and defines the demo profile and its
#   display callback, for a `bash -c` to start from.
_seed_demo_subtree() {
  SUB="${BATS_TEST_TMPDIR}/consumer/vendored"
  mkdir -p "${SUB}/dist/script/docker" "${SUB}/dockerfile/demo-ctx"
  cp -a "${ROOT}/dist/script/docker/lib" "${SUB}/dist/script/docker/lib"
  cp -a "${ROOT}/dockerfile/Dockerfile.toml-bridge" "${SUB}/dockerfile/"
  cp -a "${ROOT}/dockerfile/toml_bridge.py" "${SUB}/dockerfile/"
  printf 'FROM scratch\nCOPY . .\n' > "${SUB}/dockerfile/Dockerfile.demo"
  printf 'payload v1\n' > "${SUB}/dockerfile/demo-ctx/payload.txt"
  printf 'v0.0.0-test\n' > "${SUB}/.version"
  LIB="${SUB}/dist/script/docker/lib"
  printf '\ndemo_building\ndemo_build_failed\ndemo_built_concurrently\ndemo_unprovisionable\n' \
    >> "${LIB}/log-events.txt"
  DEMO_DF="${SUB}/dockerfile/Dockerfile.demo"
  DEMO_CTX="${SUB}/dockerfile/demo-ctx"
  DEMO_PRELUDE="source '${LIB}/tool_image.sh'
_demo_tool_image_display() { printf 'DEMO-DISPLAY kind=%s image=%s' \"\$1\" \"\$2\"; }
tool_image_define demo demo-img '${LIB}' dockerfile/Dockerfile.demo dockerfile/demo-ctx DEMO_IMAGE _DEMO_RESOLVED --build-arg X=1
"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  : > "${DOCKER_LOG}"
}

# _mock_docker [present|absent|fail]
_mock_docker() {
  local _mode="${1:-absent}"
  create_mock_dir
  mock_cmd "docker" \
    'printf "%s\n" "$*" >> "${DOCKER_LOG}"
     case "$1" in
       image) [[ "'"${_mode}"'" == present ]] && exit 0; exit 1 ;;
       build) [[ "'"${_mode}"'" == fail ]] && { echo "boom" >&2; exit 3; }; exit 0 ;;
       *) exit 1 ;;
     esac'
}

_demo_expected_tag() {
  local _h
  _h="$(bash -c "source '${LIB}/log.sh' && source '${LIB}/project_reclaim.sh' \
    && _reclaim_tool_dockerfile_hash '${DEMO_DF}' '${DEMO_CTX}'")"
  printf 'demo-img:%s\n' "${_h:0:12}"
}

_demo_derive() {
  bash -c "${DEMO_PRELUDE}
tool_image_derive demo"
}

# why: the context is a profile field used by the digest: the tag is
#      `<repo>:` + 12 hex over the Dockerfile and <context_rel>, it follows
#      an edit inside the context, and ignores one beside it.
@test "tool-image: the derived tag is keyed on the profile's context, not the Dockerfile's directory" {
  _seed_demo_subtree
  run _demo_derive
  assert_success
  assert_output --regexp '^demo-img:[0-9a-f]{12}$'
  assert_output "$(_demo_expected_tag)"
  local _t0="${output}"

  printf 'unrelated\n' > "${SUB}/dockerfile/sibling.txt"
  run _demo_derive
  assert_success
  assert_output "${_t0}"

  printf 'payload v2\n' > "${DEMO_CTX}/payload.txt"
  run _demo_derive
  assert_success
  refute_output "${_t0}"
}

# why: the same context field drives the build, and the build args sit
#      between the -f and the context; the build record goes to stderr.
@test "tool-image: an absent image is built from the profile's context with its build args" {
  _seed_demo_subtree
  _mock_docker absent

  LOG_FORMAT=json run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo || exit 7
printf '%s\n' \"\${_DEMO_RESOLVED}\" >&2"
  assert_success
  assert_output ""
  local _tag
  _tag="$(_demo_expected_tag)"
  assert_stderr_contains "${_tag}"
  assert_logged_event demo_building "image=${_tag}" "path=${DEMO_DF}" \
    "DEMO-DISPLAY kind=building"
  run cat "${DOCKER_LOG}"
  assert_line "image inspect ${_tag}"
  assert_line "build -t ${_tag} -f ${DEMO_DF} --build-arg X=1 ${DEMO_CTX}"
}

# why: the override and memo are the profile's variables, not a tool's
#      literal names: a non-empty override wins verbatim with no docker
#      call, and the memo is the named global.
@test "tool-image: the profile's override variable is used verbatim, with no docker call" {
  _seed_demo_subtree
  _mock_docker absent

  run --separate-stderr bash -c "export DEMO_IMAGE=pinned/demo:1
${DEMO_PRELUDE}
tool_image_resolve demo || exit 7
printf '%s\n' \"\${_DEMO_RESOLVED}\""
  assert_success
  assert_output "pinned/demo:1"
  run cat "${DOCKER_LOG}"
  assert_output ""
}

# why: the memo variable is a profile field; a helper that memoised under
#      a fixed name would make two tools share one slot. A second resolve
#      in the same shell reads the profile's variable and asks docker
#      nothing.
@test "tool-image: the profile's memo variable holds the resolution for the shell" {
  _seed_demo_subtree
  _mock_docker present

  run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo || exit 7
tool_image_resolve demo || exit 8
printf '%s\n' \"\${_DEMO_RESOLVED}\""
  assert_success
  assert_output "$(_demo_expected_tag)"
  assert_equal "$(grep -c '^image inspect' "${DOCKER_LOG}")" 1
}

# why: the shim's display callback writes the text; the helper owns the
#      event id, attributes and the folded builder output, and returns 1.
@test "tool-image: a failed build carries the display callback text and returns 1" {
  _seed_demo_subtree
  _mock_docker fail

  LOG_FORMAT=json run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo"
  assert_refusal 1 demo_build_failed "path=${DEMO_DF}" "status=3" \
    "DEMO-DISPLAY kind=build_failed"
}

# _mock_docker_race <inspect_ok_from>
#   build always fails; `image inspect` fails before its <inspect_ok_from>th
#   call and succeeds from that call on (2 = a sibling job finishes the
#   image during our build; 99 = the image never appears).
_mock_docker_race() {
  local _ok_from="${1:?}"
  export DOCKER_INSPECT_COUNT="${BATS_TEST_TMPDIR}/inspect.count"
  : > "${DOCKER_INSPECT_COUNT}"
  create_mock_dir
  mock_cmd "docker" \
    'printf "%s\n" "$*" >> "${DOCKER_LOG}"
     case "$1" in
       image) echo x >> "${DOCKER_INSPECT_COUNT}"
              (( $(wc -l < "${DOCKER_INSPECT_COUNT}") >= '"${_ok_from}"' )) && exit 0
              exit 1 ;;
       build) echo "#12 ERROR: image already exists" >&2; exit 1 ;;
       *) exit 1 ;;
     esac'
}

# why: jobs on one CPU host share a docker daemon; the tag is a digest of
#      the inputs, so when our build loses the naming race the image a
#      sibling built is the same image. A failed build followed by a
#      successful inspect is success, reported as an INFO event on stderr
#      and not as <ns>_build_failed (base#2320).
@test "tool-image: a failed build whose image then exists returns 0 as <ns>_built_concurrently" {
  _seed_demo_subtree
  _mock_docker_race 2

  LOG_FORMAT=json run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo"
  assert_success
  assert_output ""
  local _tag
  _tag="$(_demo_expected_tag)"
  assert_logged_event demo_built_concurrently "image=${_tag}"
  refute_stderr_contains demo_build_failed
  assert_equal "$(grep -c '^build ' "${DOCKER_LOG}")" 1
  assert_equal "$(grep -c '^image inspect' "${DOCKER_LOG}")" 2
}

# why: the re-inspect must not turn every failure into success: when the
#      image is still absent after the failed build the refusal is the
#      unchanged <ns>_build_failed with status 1 (base#2320).
@test "tool-image: a failed build whose image is still absent stays <ns>_build_failed" {
  _seed_demo_subtree
  _mock_docker_race 99

  LOG_FORMAT=json run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo"
  assert_refusal 1 demo_build_failed "path=${DEMO_DF}" "status=1" \
    "DEMO-DISPLAY kind=build_failed"
  refute_stderr_contains demo_built_concurrently
}

_mock_docker_error() {
  local _cmd="${1:?}" _text="${2:?}"
  export DOCKER_ERROR_TEXT="${_text}"
  create_mock_dir
  mock_cmd "docker" \
    'printf "%s\n" "$*" >> "${DOCKER_LOG}"
     if [[ "'"${_cmd}"'" == any || "$1" == "'"${_cmd}"'" ]]; then
       printf "%s\n" "${DOCKER_ERROR_TEXT}" >&2
       exit '"${3:-1}"'
     fi
     [[ "$1" == image ]] && exit 1
     exit 0'
}

_assert_bridge_docker_refusal() {
  local _event="${1:?}" _fix="${2:?}"
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image"
  assert_refusal 1 "${_event}" "${_fix}"
  assert_equal "$(printf '%s\n' "${stderr}" | grep -c .)" 1
  refute_stderr_contains TOML_BRIDGE_IMAGE
  run grep -c '^build' "${DOCKER_LOG}"
  assert_output 0
}

@test "tool-image: no permission on the docker socket is named with its fix before any build (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error any "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  _assert_bridge_docker_refusal docker_permission "docker group"
  : > "${DOCKER_LOG}"
  _mock_docker_error any 'Got permission denied while trying to connect to the Docker daemon socket at unix:///var/run/docker.sock: Get "http://%2Fvar%2Frun%2Fdocker.sock/v1.24/images/x/json": dial unix /var/run/docker.sock: connect: permission denied'
  _assert_bridge_docker_refusal docker_permission "docker group"
}

@test "tool-image: a docker daemon that is not running is named with its fix before any build (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error any "failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct and if the daemon is running: dial unix /var/run/docker.sock: connect: no such file or directory"
  _assert_bridge_docker_refusal docker_daemon "start Docker"
  : > "${DOCKER_LOG}"
  _mock_docker_error any "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?"
  _assert_bridge_docker_refusal docker_daemon "start Docker"
}

@test "tool-image: docker that is not installed is named with its fix (base#2700)" {
  _seed_demo_subtree
  _mock_docker absent
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
command() { [[ \"\$*\" == '-v docker' ]] && return 1; builtin command \"\$@\"; }
_toml_bridge_resolve_image"
  assert_refusal 1 docker_missing "install Docker"
  refute_stderr_contains TOML_BRIDGE_IMAGE
  assert_equal "$(cat "${DOCKER_LOG}")" ""
}

@test "tool-image: a base image that cannot be downloaded is named with its fix (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error build 'ERROR: failed to solve: python:3.13-alpine: failed to resolve source metadata for docker.io/library/python:3.13-alpine: failed to do request: Head "https://registry-1.docker.io/v2/library/python/manifests/3.13-alpine": dial tcp: lookup registry-1.docker.io: no such host'
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image"
  assert_refusal 1 toml_bridge_build_failed "status=1" \
    "docker pull docker.io/library/python:3.13-alpine"
  refute_stderr_contains TOML_BRIDGE_IMAGE
}

@test "tool-image: a pinned parser image that cannot be downloaded names the pin and the fix (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error run "docker: Error response from daemon: pull access denied for pinned/bridge, repository does not exist or may require 'docker login'" 125
  printf '[gui]\nmode = "auto"\n' > "${BATS_TEST_TMPDIR}/in.toml"
  LOG_FORMAT=json run --separate-stderr bash -c "export TOML_BRIDGE_IMAGE=pinned/bridge:1
source '${LIB}/toml_bridge.sh'
toml_bridge_parse '${BATS_TEST_TMPDIR}/in.toml' --kv"
  assert_equal "${status}" 125
  assert_logged_event docker_pull_failed "image=pinned/bridge:1" "TOML_BRIDGE_IMAGE"
}

@test "tool-image: the docker access message names the address docker was asked at (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error any "failed to connect to the docker API at unix:///run/user/1000/docker.sock; check if the path is correct and if the daemon is running: dial unix /run/user/1000/docker.sock: connect: no such file or directory"
  LOG_FORMAT=text run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image"
  assert_failure
  assert_stderr_contains "unix:///run/user/1000/docker.sock cannot be reached"
}

@test "tool-image: docker refusing access during the build is named instead of the parser (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error build "ERROR: permission denied while trying to connect to the docker API at unix:///var/run/docker.sock"
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image"
  assert_refusal 1 docker_permission "docker group"
  refute_stderr_contains toml_bridge_build_failed TOML_BRIDGE_IMAGE
}

@test "tool-image: a docker error nobody recognises still reaches the build (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error image "Error response from daemon: something new"
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image && docker_access_require build"
  assert_success
  refute_stderr_contains docker_permission docker_daemon docker_missing
  run grep -c '^build' "${DOCKER_LOG}"
  assert_output 1
}

@test "tool-image: a failed merge with a pinned parser image names the pin (base#2700)" {
  _seed_demo_subtree
  _mock_docker_error run "docker: Error response from daemon: pull access denied for pinned/bridge" 125
  printf '[gui]\nmode = "auto"\n' > "${BATS_TEST_TMPDIR}/in.toml"
  LOG_FORMAT=json run --separate-stderr bash -c "export TOML_BRIDGE_IMAGE=pinned/bridge:1
source '${LIB}/toml_bridge.sh'
toml_bridge_merge --kv '${BATS_TEST_TMPDIR}/in.toml'"
  assert_equal "${status}" 125
  assert_logged_event docker_pull_failed "image=pinned/bridge:1" "variable=TOML_BRIDGE_IMAGE"
}

@test "tool-image: a failed parser run is not blamed on the download when the image is there (base#2700)" {
  _seed_demo_subtree
  local _toml="${BATS_TEST_TMPDIR}/in.toml"
  printf '[gui]\nmode = "auto"\n' > "${_toml}"
  create_mock_dir
  mock_cmd "docker" '[[ "$1" == run ]] && exit "${RUN_RC}"; exit 0'
  LOG_FORMAT=json run --separate-stderr env RUN_RC=125 TOML_BRIDGE_IMAGE=pinned/bridge:1 \
    bash -c "source '${LIB}/toml_bridge.sh'; toml_bridge_parse '${_toml}' --kv"
  assert_equal "${status}" 125
  refute_stderr_contains docker_pull_failed
  _mock_docker_error run "toml-bridge: not valid TOML" 1
  LOG_FORMAT=json run --separate-stderr env TOML_BRIDGE_IMAGE=pinned/bridge:1 \
    bash -c "source '${LIB}/toml_bridge.sh'; toml_bridge_parse '${_toml}' --kv"
  assert_equal "${status}" 1
  refute_stderr_contains docker_pull_failed
}

@test "tool-image: a failed run of the parser image built here is not blamed on a pin (base#2700)" {
  _seed_demo_subtree
  printf '[gui]\nmode = "auto"\n' > "${BATS_TEST_TMPDIR}/in.toml"
  create_mock_dir
  mock_cmd "docker" '[[ "$1" == run ]] && exit 125; [[ "$1" == image && -z "${3:-}" ]] && exit 1; exit 0'
  LOG_FORMAT=json run --separate-stderr bash -c "source '${LIB}/toml_bridge.sh'
toml_bridge_parse '${BATS_TEST_TMPDIR}/in.toml' --kv"
  assert_equal "${status}" 125
  refute_stderr_contains docker_pull_failed
}

@test "tool-image: the docker access messages exist in every supported language (base#2700)" {
  _seed_demo_subtree
  run bash -c "source '${LIB}/toml_bridge.sh'
for _cause in missing permission daemon pull pinned; do
  for _LANG in en zh-TW zh-CN ja; do
    _m=\"\$(_docker_access_msg \"\${_cause}\")\"
    [[ -n \"\${_m}\" ]] || echo \"empty \${_LANG} \${_cause}\"
    printf '%s\n' \"\${_m}\"
  done
done | sort | uniq -c | awk '\$1 != 1 || /empty/'"
  assert_success
  assert_output ""
}

# why: the event id is built from the ns, so every tool refuses under
#      its own name, with the shim's display text and the missing path.
@test "tool-image: a missing Dockerfile refuses as <ns>_unprovisionable" {
  _seed_demo_subtree
  _mock_docker present
  rm -f "${DEMO_DF}"

  LOG_FORMAT=json run --separate-stderr bash -c "${DEMO_PRELUDE}
tool_image_resolve demo"
  assert_refusal 1 demo_unprovisionable "path=${DEMO_DF}" \
    "DEMO-DISPLAY kind=no_dockerfile"
}

# why: TOML_BRIDGE_IMAGE set but empty counts as unset, as it does today:
#      the bridge derives and inspects. Pinned here because the bridge now
#      reaches the override through the helper.
@test "tool-image: the bridge with TOML_BRIDGE_IMAGE= derives and inspects" {
  _seed_demo_subtree
  _mock_docker present

  run --separate-stderr bash -c "export TOML_BRIDGE_IMAGE=
source '${LIB}/toml_bridge.sh'
_toml_bridge_resolve_image || exit 7
printf '%s\n' \"\${_TOML_BRIDGE_RESOLVED}\""
  assert_success
  assert_output --regexp '^toml-bridge:[0-9a-f]{12}$'
  local _tag="${output}"
  run cat "${DOCKER_LOG}"
  assert_line "image inspect ${_tag}"
}

# why: the bridge's functions are wrappers over the helper, so the bridge
#      and the helper name the same tag.
@test "tool-image: the toml_bridge wrapper and tool_image_derive toml_bridge agree" {
  _seed_demo_subtree
  run bash -c "source '${LIB}/toml_bridge.sh'
a=\"\$(_toml_bridge_derive_image)\" || exit 7
b=\"\$(tool_image_derive toml_bridge)\" || exit 8
[[ \"\${a}\" == \"\${b}\" ]] || { echo \"differ: \${a} \${b}\"; exit 9; }
printf '%s\n' \"\${a}\""
  assert_success
  assert_output --regexp '^toml-bridge:[0-9a-f]{12}$'
}
