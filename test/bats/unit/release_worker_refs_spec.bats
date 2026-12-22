#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  assert_spec_subject /source/script/release/worker_refs.sh \
    "the release step that moves base's own workflow refs"
  BASE="${BATS_TEST_TMPDIR}/base"
  mkdir -p "${BASE}/.github" "${BASE}/script/release" "${BASE}/dist/script/base"
  cp -R /source/.github/workflows "${BASE}/.github/"
  cp /source/.version /source/justfile "${BASE}/"
  cp /source/script/release/worker_refs.sh /source/script/release/tag_format.sh \
    /source/script/release/justfile.release "${BASE}/script/release/"
  cp /source/dist/script/base/upstream.sh "${BASE}/dist/script/base/"
  REFS="${BASE}/script/release/worker_refs.sh"
  # shellcheck disable=SC1091
  source "${BASE}/dist/script/base/upstream.sh"
  ROOT="${BATS_TEST_TMPDIR}/repo"
  WF_DIR="${ROOT}/.github/workflows"
  mkdir -p "${WF_DIR}"
}

_version() { printf '%s\n' "$1" > "${ROOT}/.version"; }

_workflow() {
  local _file="$1"
  shift
  {
    printf 'jobs:\n'
    printf '  call:\n'
    printf '%s\n' "$@"
  } > "${WF_DIR}/${_file}"
}

@test "worker_refs.sh: the real workflows follow a changed .version and nothing else moves (base#2196)" {
  local _old _file _found _n=0
  _old="$(< "${BASE}/.version")"
  cp "${BASE}"/.github/workflows/*.y*ml "${WF_DIR}/"
  _version v9.9.9-rc7
  run "${REFS}" "${ROOT}"
  assert_success
  for _file in "${WF_DIR}"/*.y*ml; do
    _found="$(grep -E "^[[:space:]]*uses:[[:space:]]*[\"']?${BASE_UPSTREAM_SLUG}/" "${_file}" || true)"
    if [[ -n "${_found}" ]]; then
      _n=$(( _n + 1 ))
      run grep -vE '@v9\.9\.9-rc7$' <<< "${_found}"
      assert_failure 1
    fi
    run diff <(sed "s%^\([[:space:]]*uses: ${BASE_UPSTREAM_SLUG}/.*\)@${_old}\$%\1@v9.9.9-rc7%" \
      "${BASE}/.github/workflows/${_file##*/}") "${_file}"
    assert_success
  done
  [ "${_n}" -ge 1 ] || fail "no workflow names a base workflow, so nothing was checked"
}

@test "worker_refs.sh: the checked-in workflows are already at .version (base#2196)" {
  cp "${BASE}"/.github/workflows/*.y*ml "${WF_DIR}/"
  cp "${BASE}/.version" "${ROOT}/.version"
  run "${REFS}" "${ROOT}"
  assert_success
  run diff -r "${BASE}/.github/workflows" "${WF_DIR}"
  assert_success
}

@test "worker_refs.sh: moves between a release and an rc in both directions, and twice is the same as once (base#2196)" {
  local _v _first
  _workflow a.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v0.43.0-rc9"
  for _v in v0.43.0 v0.44.0-rc1 v0.43.1; do
    _version "${_v}"
    run "${REFS}" "${ROOT}"
    assert_success
    assert_output "worker refs: 1 at ${_v}"
    run grep -c "build-worker.yaml@${_v}\$" "${WF_DIR}/a.yaml"
    assert_output 1
    _first="$(< "${WF_DIR}/a.yaml")"
    run "${REFS}" "${ROOT}"
    assert_success
    assert_equal "$(< "${WF_DIR}/a.yaml")" "${_first}"
  done
}

@test "worker_refs.sh: rewrites quoted, commented, list-item and .yml refs (base#2196)" {
  _version v1.2.3
  _workflow a.yml \
    "    uses: \"${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0\"" \
    "    uses: '${BASE_UPSTREAM_SLUG}/.github/workflows/release-worker.yaml@v1.0.0'  # v1.0.0" \
    "    - uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/publish-worker.yml@v1.0.0 # keep"
  run "${REFS}" "${ROOT}"
  assert_success
  assert_output "worker refs: 3 at v1.2.3"
  run cat "${WF_DIR}/a.yml"
  assert_line "    uses: \"${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.2.3\""
  assert_line "    uses: '${BASE_UPSTREAM_SLUG}/.github/workflows/release-worker.yaml@v1.2.3'  # v1.0.0"
  assert_line "    - uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/publish-worker.yml@v1.2.3 # keep"
}

@test "worker_refs.sh: leaves other repositories, local calls, comments and run text alone (base#2196)" {
  local _before
  _version v1.2.3
  _workflow keep.yaml \
    "    # uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0" \
    "    uses: actions/checkout@v1.0.0" \
    "    uses: ${BASE_UPSTREAM_SLUG}-fork/.github/workflows/build-worker.yaml@v1.0.0" \
    "    uses: ./.github/workflows/build-worker.yaml" \
    "    run: echo uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  _workflow move.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  _before="$(< "${WF_DIR}/keep.yaml")"
  run "${REFS}" "${ROOT}"
  assert_success
  assert_equal "$(< "${WF_DIR}/keep.yaml")" "${_before}"
}

@test "worker_refs.sh: a ref that is not a version tag is refused and no file changes (base#2196)" {
  local _ref _before
  _version v1.2.3
  _workflow a.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  _before="$(< "${WF_DIR}/a.yaml")"
  for _ref in main v1 v1.2 v1.2.3-rc0 0123456789abcdef0123456789abcdef01234567; do
    _workflow b.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/release-worker.yaml@${_ref}"
    run "${REFS}" "${ROOT}"
    assert_failure 1
    assert_output --partial "b.yaml"
    assert_output --partial "release-worker.yaml@${_ref}"
    assert_equal "$(< "${WF_DIR}/a.yaml")" "${_before}"
  done
}

@test "worker_refs.sh: a missing or malformed .version is refused and no file changes (base#2196)" {
  local _bad _before
  _workflow a.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  _before="$(< "${WF_DIR}/a.yaml")"
  run "${REFS}" "${ROOT}"
  assert_failure 1
  assert_output --partial ".version"
  for _bad in '' 1.2.3 v1.2 'v1.2.3 x'; do
    _version "${_bad}"
    run "${REFS}" "${ROOT}"
    assert_failure 1
    assert_output --partial ".version"
    assert_equal "$(< "${WF_DIR}/a.yaml")" "${_before}"
  done
}

@test "worker_refs.sh: finding no base workflow ref is an error, not a silent pass (base#2196)" {
  _version v1.2.3
  _workflow a.yaml "    uses: actions/checkout@v1.0.0"
  run "${REFS}" "${ROOT}"
  assert_failure 1
  assert_output --partial "no ref"
}

@test "worker_refs.sh: a workflow that cannot be read is an error and no file changes (base#2196)" {
  local _before
  _version v1.2.3
  _workflow a.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  _before="$(< "${WF_DIR}/a.yaml")"
  mkdir "${WF_DIR}/b.yaml"
  run "${REFS}" "${ROOT}"
  assert_failure 1
  assert_equal "$(< "${WF_DIR}/a.yaml")" "${_before}"
}

@test "worker_refs.sh: without an argument it works on its own checkout (base#2196)" {
  mkdir -p "${ROOT}/script/release" "${ROOT}/dist/script/base"
  cp "${BASE}/script/release/worker_refs.sh" "${BASE}/script/release/tag_format.sh" "${ROOT}/script/release/"
  cp "${BASE}/dist/script/base/upstream.sh" "${ROOT}/dist/script/base/"
  _version v1.2.3
  _workflow a.yaml "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/build-worker.yaml@v1.0.0"
  cd "${BATS_TEST_TMPDIR}"
  run "${ROOT}/script/release/worker_refs.sh"
  assert_success
  run grep -c 'build-worker.yaml@v1.2.3$' "${WF_DIR}/a.yaml"
  assert_output 1
}

@test "worker_refs.sh: an unknown option or a second argument exits 2 (base#2196)" {
  run "${REFS}" --bogus
  assert_failure 2
  run "${REFS}" "${ROOT}" extra
  assert_failure 2
  run "${REFS}" --help
  assert_success
  assert_output --partial "just release worker-refs"
}

@test "just release worker-refs runs worker_refs.sh with its arguments unsplit (base#2196)" {
  command -v just > /dev/null 2>&1 \
    || skip "this test-tools image has no just (older pinned TEST_TOOLS_IMAGE)"
  local _dir="${BATS_TEST_TMPDIR}/just"
  mkdir -p "${_dir}/script/release"
  cp "${BASE}/justfile" "${_dir}/justfile"
  cp "${BASE}/script/release/justfile.release" "${_dir}/script/release/justfile.release"
  cat > "${_dir}/script/release/worker_refs.sh" <<'STUB'
#!/usr/bin/env bash
printf 'n=%s\n' "$#"
printf 'ARG[%s]\n' "$@"
STUB
  chmod +x "${_dir}/script/release/worker_refs.sh"
  run just --justfile "${_dir}/justfile" --working-directory "${_dir}" \
    release worker-refs 'two words'
  assert_success
  assert_line "n=1"
  assert_line "ARG[two words]"
  run just --justfile "${_dir}/justfile" --working-directory "${_dir}" release
  assert_success
  assert_output --regexp 'worker-refs.*\.version'
}

@test "the release order moves the workflow refs after .version and before the release commit (base#2196)" {
  local _s _i=0 _bump=-1 _refs=-1 _commit=-1
  local -a _steps=()
  mapfile -t _steps < <(sed -n 's/^#[[:space:]]*\([0-9]\+\)\.[[:space:]]*/\1 /p' \
    "${BASE}/script/release/justfile.release")
  for _s in "${_steps[@]}"; do
    [[ "${_s}" == *"bump"*".version"* ]] && _bump="${_i}"
    [[ "${_s}" == *"just release worker-refs"* ]] && _refs="${_i}"
    [[ "${_s}" == *"commit"* ]] && _commit="${_i}"
    _i=$(( _i + 1 ))
  done
  [ "${_bump}" -ge 0 ] || fail "no ordered step bumps .version"
  [ "${_refs}" -ge 0 ] || fail "no ordered step runs just release worker-refs"
  (( _bump < _refs )) || fail "worker-refs is step ${_refs}, the .version bump ${_bump}"
  (( _refs < _commit )) || fail "worker-refs is step ${_refs}, the release commit ${_commit}"
}
