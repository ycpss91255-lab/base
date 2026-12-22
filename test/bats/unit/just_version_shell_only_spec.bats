#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  ACCESSOR=/source/dist/script/base/just-version.sh
  ADR=/source/doc/adr/00000041-all-parsing-in-go-tui-excluded.md
  PIN="$(sed -n 's/^ARG JUST_VERSION=//p' /source/dockerfile/Dockerfile.test-tools)"
  STUBS="${BATS_TEST_TMPDIR}/stubs"
  CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${STUBS}"
  : > "${CALLS}"
  local _tool
  for _tool in docker podman config-gen go; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 127\n' \
      "${_tool}" "${CALLS}" > "${STUBS}/${_tool}"
    chmod +x "${STUBS}/${_tool}"
  done
}

_adr_section() {
  awk -v n="$1" '
    /^##/ { on = ($0 ~ "^### " n "\\. ") }
    on
  ' "${ADR}"
}

_assert_no_tool_called() {
  run cat "${CALLS}"
  assert_output ""
}

@test "ADR-00000041 section 2 names just-version.sh among what stays in shell (base#2686)" {
  run _adr_section 2
  assert_success
  assert_output --partial "stays in shell"
  assert_output --partial "dist/script/base/just-version.sh"
}

@test "just-version.sh: prints the pin without docker or config-gen (base#2686)" {
  [ -n "${PIN}" ]
  PATH="${STUBS}:${PATH}" run "${ACCESSOR}"
  assert_success
  assert_output "${PIN}"
  _assert_no_tool_called
}

@test "_just_pinned_version: sourced, prints the pin without docker or config-gen (base#2686)" {
  [ -n "${PIN}" ]
  PATH="${STUBS}:${PATH}" run bash -c "source '${ACCESSOR}' && _just_pinned_version"
  assert_success
  assert_output "${PIN}"
  _assert_no_tool_called
}
