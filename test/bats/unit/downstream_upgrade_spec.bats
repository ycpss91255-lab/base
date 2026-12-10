#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SCRIPT=/source/script/ci/downstream_upgrade.sh
  assert_spec_subject "${SCRIPT}" "the downstream upgrade check"
  FAKE="${BATS_TEST_TMPDIR}/base"
  BIN="${BATS_TEST_TMPDIR}/bin"
  export GIT_CONFIG_GLOBAL=/dev/null
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
  export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
  unset GITHUB_STEP_SUMMARY
  export CI_RUN_KEY=100000-1
}

_fake_base() {
  mkdir -p "${FAKE}/script/ci" "${FAKE}/dist/script/base" "${BIN}"
  cp "${SCRIPT}" "${FAKE}/script/ci/downstream_upgrade.sh"
  cat > "${FAKE}/dist/script/base/init.sh" <<'EOF'
#!/usr/bin/env bash
mkdir -p script/hooks/pre
printf '#!/usr/bin/env bash\n[[ "$2" != network.port ]] || echo "${3%%%%:*}" > .git/port\n' > script/setup.sh
printf '#!/usr/bin/env bash\n[[ "${E2E_STUB_BREAK:-}" != build ]] || exit 7\n./script/hooks/pre/build.sh\n' > script/build.sh
printf '#!/usr/bin/env bash\n' | tee script/run.sh > script/stop.sh
cat > script/exec.sh <<'EOS'
#!/usr/bin/env bash
case "$*" in
  'printenv E2E_SETUP') echo from-setup ;;
  'printenv E2E_LOCAL') echo from-local ;;
  'cat /data/probe') echo from-host ;;
  df*) if [[ "${E2E_STUB_BREAK:-}" == shm ]]; then echo 64; else echo 256; fi ;;
esac
EOS
chmod +x script/*.sh
EOF
  cat > "${FAKE}/dist/script/base/upgrade.sh" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == v99.0.0 && "$(cat .base/.version)" != v0.43.0-rc9 ]]; then
  case "${E2E_STUB_FLOOR:-}" in
    refuse) exit 1 ;;
    dirty) touch leftover; exit 1 ;;
  esac
fi
echo "$1" > .base/.version
git commit -q --no-verify -am upgrade
EOF
  cat > "${BIN}/docker" <<'EOF'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  'ps --filter') echo running ;;
  'port running') echo "0.0.0.0:$(cat .git/port)" ;;
esac
EOF
  chmod +x "${FAKE}"/dist/script/base/*.sh "${FAKE}"/script/ci/*.sh "${BIN}/docker"
  echo v0.0.1 > "${FAKE}/.version"
  git -C "${FAKE}" init -q -b main
  git -C "${FAKE}" add -A
  git -C "${FAKE}" commit -q -m base
  git -C "${FAKE}" tag v0.43.0-rc9
  git -C "${FAKE}" tag v0.42.0
  PATH="${BIN}:${PATH}"
}

# desc: With no argument both release starting points run and every step passes
# why: The release check is one command whose table covers every start version
@test "downstream_upgrade: no argument upgrades from every listed release and exits 0 (base#772)" {
  _fake_base
  run "${FAKE}/script/ci/downstream_upgrade.sh"
  assert_success
  assert_line --partial '| from:v0.43.0-rc9 | nothing is left behind | pass |'
  assert_line --partial '| from:v0.42.0 | nothing is left behind | pass |'
  refute_output --partial '| FAIL'
}

# desc: A setting that does not reach the container is a FAIL row and exit 1
# why: The table must name the broken setting while later checks still run
@test "downstream_upgrade: a setting missing in the container fails that row and the run (base#772)" {
  _fake_base
  E2E_STUB_BREAK=shm run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.43.0-rc9
  assert_failure 1
  assert_line --partial '| from:v0.43.0-rc9 | shm_size is applied | FAIL (exit 1) |'
  assert_line --partial '| from:v0.43.0-rc9 | nothing is left behind | pass |'
}

# desc: A failed build in one scenario still lets the next scenario run
# why: One run has to report every start version, not stop at the first
@test "downstream_upgrade: a failed scenario does not hide the next one (base#772)" {
  _fake_base
  E2E_STUB_BREAK=build run "${FAKE}/script/ci/downstream_upgrade.sh"
  assert_failure 1
  assert_line --partial '| from:v0.43.0-rc9 | build test | FAIL (exit 7) |'
  assert_line --partial '| from:v0.42.0 | build test | FAIL (exit 7) |'
}

# desc: v0.42.0 goes to v0.43.0-rc9 first and from there to the candidate
# why: v0.43.0 is the oldest version the candidate has to upgrade directly (base#2818)
@test "downstream_upgrade: v0.42.0 reaches the candidate through v0.43.0-rc9 (base#772)" {
  _fake_base
  E2E_STUB_FLOOR=refuse run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.42.0
  assert_success
  assert_line --partial '| from:v0.42.0 | upgrade to v0.43.0-rc9 first | pass |'
  assert_line --partial '| from:v0.42.0 | upgrade with the installed upgrade.sh | pass |'
  refute_output --partial 'direct upgrade is refused'
}

# desc: A candidate with the support floor has to refuse v0.42.0 and change nothing
# why: A refusal that leaves files behind, or no refusal, breaks an old downstream repo
@test "downstream_upgrade: a candidate with the support floor must refuse v0.42.0 cleanly (base#772)" {
  _fake_base
  echo '# require_support_floor' >> "${FAKE}/dist/script/base/init.sh"
  git -C "${FAKE}" commit -q -am floor
  E2E_STUB_FLOOR=refuse run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.42.0
  assert_success
  assert_line --partial '| from:v0.42.0 | direct upgrade is refused, repo unchanged | pass |'
  E2E_STUB_FLOOR=dirty run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.42.0
  assert_failure 1
  assert_line --partial '| from:v0.42.0 | direct upgrade is refused, repo unchanged | FAIL (exit 1) |'
  run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.42.0
  assert_failure 1
  assert_line --partial '| from:v0.42.0 | direct upgrade is refused, repo unchanged | FAIL (exit 1) |'
}

# desc: The table is also appended to the job summary file
# why: A release run is read from its summary page
@test "downstream_upgrade: the table is appended to GITHUB_STEP_SUMMARY (base#772)" {
  _fake_base
  export GITHUB_STEP_SUMMARY="${BATS_TEST_TMPDIR}/summary.md"
  run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.42.0
  assert_success
  run cat "${GITHUB_STEP_SUMMARY}"
  assert_line --partial '| from:v0.42.0 | upgrade with the installed upgrade.sh | pass |'
}

# desc: An unknown scenario, a missing run key and a missing tag all exit 2
# why: A check that could not run must never read as a passed one
@test "downstream_upgrade: bad usage, no run key and an absent tag exit 2 (base#772)" {
  _fake_base
  run "${FAKE}/script/ci/downstream_upgrade.sh" nope
  assert_failure 2
  assert_output --partial "unknown scenario 'nope'"
  run "${FAKE}/script/ci/downstream_upgrade.sh" from:v0.1.0
  assert_failure 2
  assert_output --partial 'tag v0.1.0 is not in this checkout'
  unset CI_RUN_KEY
  run "${FAKE}/script/ci/downstream_upgrade.sh"
  assert_failure 2
  assert_output --partial 'CI_RUN_KEY is required'
}

# desc: The recipe forwards its scenarios, sets a run key and reclaims by it
# why: The release check has to work as one command on a developer host
@test "just test downstream-upgrade: passes the scenarios on and reclaims its own run key (base#772)" {
  local _r="${BATS_TEST_TMPDIR}/j" _key
  mkdir -p "${_r}/script/test" "${_r}/script/ci"
  cp /source/justfile "${_r}/justfile"
  cp /source/script/test/justfile.test "${_r}/script/test/justfile.test"
  printf '#!/usr/bin/env bash\necho "run key=${CI_RUN_KEY:-} args=$*" >> calls\nexit 1\n' > "${_r}/script/ci/downstream_upgrade.sh"
  printf '#!/usr/bin/env bash\necho "reclaim $*" >> calls\n' > "${_r}/script/ci/reclaim.sh"
  chmod +x "${_r}"/script/ci/*.sh
  unset CI_RUN_KEY
  run bash -c "cd '${_r}' && just test downstream-upgrade from:v1.0.0 from:v2.0.0"
  assert_failure
  _key="$(sed -n 's/^run key=\([0-9]*-[0-9]*\) args=.*/\1/p' "${_r}/calls")"
  assert [ -n "${_key}" ]
  run cat "${_r}/calls"
  assert_line --index 0 "run key=${_key} args=from:v1.0.0 from:v2.0.0"
  assert_line --index 1 "reclaim --run ${_key}"
}

# desc: The hosted job checks out every tag and runs the recipe with no argument
# why: A shallow checkout has no release to start from, and an argument would drop scenarios
@test "self-test.yaml: downstream-upgrade fetches the tags and runs every scenario (base#772)" {
  local _job='.jobs."downstream-upgrade"'
  run yq -r "${_job}.steps[] | select(.uses == \"actions/checkout*\") | .with.\"fetch-depth\"" /source/.github/workflows/self-test.yaml
  assert_output 0
  run yq -r "${_job}.steps[-1].run" /source/.github/workflows/self-test.yaml
  assert_output 'just test downstream-upgrade'
}
