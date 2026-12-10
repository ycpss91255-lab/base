#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  LIB="/source/dist/script/docker/lib/tool_image.sh"
}

_display() {
  run bash -c 'source "$1"; shift
    _demo_tool_image_display() { printf "[%s]" "$#" "$@"; }
    _TOOL_IMAGE_LIB[demo]=/lib/dir
    "$@"' _ "${LIB}" "$@"
  assert_success
}

@test "tool-image: the display callback gets kind, image, path, two empty fields and the lib dir (base#2626)" {
  _display _tool_image_display demo no_root
  assert_output "display=[6][no_root][][][][][/lib/dir]"
  _display _tool_image_display demo no_dockerfile "" "/a b/Dockerfile"
  assert_output "display=[6][no_dockerfile][][/a b/Dockerfile][][][/lib/dir]"
  _display _tool_image_display demo building "img:1" "/a b/Dockerfile"
  assert_output "display=[6][building][img:1][/a b/Dockerfile][][][/lib/dir]"
}

@test "tool-image: the build-failed display passes the status and the builder output to the callback (base#2626)" {
  _display _tool_image_build_failed_display demo "img:1" "/a b/Dockerfile" 3 "two words  *"
  assert_output "display=[6][build_failed][img:1][/a b/Dockerfile][3][two words  *][/lib/dir]"
  _display _tool_image_build_failed_display demo "img:1" "/a b/Dockerfile" 1 ""
  assert_output "display=[6][build_failed][img:1][/a b/Dockerfile][1][][/lib/dir]"
}

@test "tool-image: a failed build reports the image, path, status and one-line builder output (base#2626)" {
  create_mock_dir
  mock_cmd docker 'case "$1" in image) exit 1 ;; build) printf "first\nsecond\n"; exit 7 ;; esac'
  mkdir -p "${BATS_TEST_TMPDIR}/sub/dist" "${BATS_TEST_TMPDIR}/sub/ctx"
  : > "${BATS_TEST_TMPDIR}/sub/.version"
  : > "${BATS_TEST_TMPDIR}/sub/Dockerfile"
  run bash -c 'source "$1"
    _config_gen_tool_image_display() { printf "[%s]" "$@"; }
    _log_info() { :; }
    _log_err() { printf "%s\n" "$@"; }
    tool_image_define config_gen config-gen "$2/dist" Dockerfile ctx O_VAR M_VAR
    tool_image_ensure config_gen img:1' _ "${LIB}" "${BATS_TEST_TMPDIR}/sub"
  cleanup_mock_dir
  assert_failure 1
  assert_line "display=[build_failed][img:1][${BATS_TEST_TMPDIR}/sub/Dockerfile][7][first second][${BATS_TEST_TMPDIR}/sub/dist]"
  assert_line "status=7"
}
