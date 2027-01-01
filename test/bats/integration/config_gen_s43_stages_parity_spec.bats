#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/wrapper/setup.sh
  [[ -x "${CONFIG_GEN_BIN}" ]]
  corpus=/source/dockerfile/config-gen/testdata/corpus/s43
  golden=/source/dockerfile/config-gen/testdata/golden/s43
}

compare_stages() {
  local src="$1" actual="${BATS_TEST_TMPDIR}/actual" err="${BATS_TEST_TMPDIR}/err"
  echo "checking ${src}"
  _parse_dockerfile_stages "${src}" > "${BATS_TEST_TMPDIR}/expected"
  "${CONFIG_GEN_BIN}" dockerfile stages "${src}" > "${actual}" 2> "${err}" || {
    cat "${err}" >&2
    return 1
  }
  [[ ! -s "${err}" ]]
  cmp -- "${BATS_TEST_TMPDIR}/expected" "${actual}"
  if [[ -n "${2:-}" ]]; then
    cmp -- "$2" "${actual}"
  fi
}

@test "dockerfile stages matches the S43 shell output and stage goldens byte for byte" {
  local src want stem
  shopt -s nullglob
  local files=("${corpus}"/*.Dockerfile)
  local goldens=("${golden}"/*.stages)
  (( ${#files[@]} > 0 ))
  (( ${#goldens[@]} >= 17 ))
  for want in "${goldens[@]}"; do
    stem="${want##*/}"
    compare_stages "${corpus}/${stem%.stages}.Dockerfile" "${want}"
  done
  for src in "${files[@]}"; do
    stem="${src##*/}"
    if [[ ! -f "${golden}/${stem%.Dockerfile}.stages" ]]; then
      compare_stages "${src}"
    fi
  done
}

@test "dockerfile stages accepts tabs and CRLF and ignores an unterminated last line" {
  local src="${BATS_TEST_TMPDIR}/Dockerfile"
  printf 'FROM\timage\tAS\tfirst\r\nFROM image AS last' > "${src}"
  compare_stages "${src}"
}

@test "dockerfile stages matches the shell for paths that are not regular files" {
  local dir="${BATS_TEST_TMPDIR}/paths" path
  mkdir "${dir}"
  printf 'FROM image AS app\n' > "${dir}/file"
  ln -s "${dir}/missing" "${dir}/dangling"
  for path in "${dir}/missing" "${dir}/file/child" "${dir}/dangling" "${dir}"; do
    compare_stages "${path}"
    [[ ! -s "${BATS_TEST_TMPDIR}/actual" ]]
  done
}
