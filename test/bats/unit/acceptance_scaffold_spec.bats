#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  local _subject="/source/script/ci/acceptance.sh"
  assert_spec_subject "${_subject}" "acceptance.sh under test"
  CHECKOUT="${BATS_TEST_TMPDIR}/checkout"
  BIN_DIR="${BATS_TEST_TMPDIR}/bin"
  export SEEN_DIR="${BATS_TEST_TMPDIR}/seen"
  mkdir -p "${CHECKOUT}/script/ci" "${CHECKOUT}/dist/script/base" \
    "${CHECKOUT}/.github" "${BIN_DIR}" "${SEEN_DIR}" "${BATS_TEST_TMPDIR}/tmp"
  cp "${_subject}" "${CHECKOUT}/script/ci/acceptance.sh"
  printf 'v0.0.0-spec\n' > "${CHECKOUT}/.version"
  printf '*.log\n' > "${CHECKOUT}/.gitignore"
  printf 'workflow\n' > "${CHECKOUT}/.github/ci.yaml"
  ln -s .version "${CHECKOUT}/version-link"
  _write_fake_init
  _write_fake_docker_and_just
}

_write_fake_init() {
  cat > "${CHECKOUT}/dist/script/base/init.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cp -a .base "${SEEN_DIR}/base"
mkdir -p script
for name in build run exec stop setup_tui; do
  ln -s ../.base/.version "script/${name}.sh"
done
ln -s .base/.version justfile
touch Dockerfile compose.yaml setup.toml
EOF
  chmod +x "${CHECKOUT}/dist/script/base/init.sh"
}

_write_fake_docker_and_just() {
  printf '#!/usr/bin/env bash\nexit 0\n' > "${BIN_DIR}/docker"
  cat > "${BIN_DIR}/just" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${SEEN_DIR}/just.calls"
exit 77
EOF
  chmod +x "${BIN_DIR}/docker" "${BIN_DIR}/just"
}

_make_git_dir() {
  mkdir -p "${CHECKOUT}/.git/refs/heads"
  printf 'ref: refs/heads/main\n' > "${CHECKOUT}/.git/HEAD"
}

_run_acceptance() {
  run env LC_ALL=C CI_RUN_KEY="3285-1" TEST_TOOLS_IMAGE="test-tools:spec" \
    TMPDIR="${BATS_TEST_TMPDIR}/tmp" PATH="${BIN_DIR}:${PATH}" \
    bash "${CHECKOUT}/script/ci/acceptance.sh"
}

_assert_scaffolded_without_git() {
  [[ -d "${SEEN_DIR}/base" ]] \
    || fail "acceptance.sh stopped before it ran init.sh (exit ${status}): ${output:0:600}"
  [[ -f "${SEEN_DIR}/just.calls" ]] \
    || fail "acceptance.sh did not continue past the scaffold (exit ${status}): ${output}"
  [[ "${status}" -eq 77 ]] \
    || fail "expected the stop injected after the scaffold (77), got ${status}: ${output}"
  [[ ! -e "${SEEN_DIR}/base/.git" && ! -L "${SEEN_DIR}/base/.git" ]] \
    || fail ".base/ still carries .git"
  rm -rf "${CHECKOUT}/.git"
  run diff -r --no-dereference "${CHECKOUT}" "${SEEN_DIR}/base"
  assert_success
  assert_output ""
  [[ -x "${SEEN_DIR}/base/dist/script/base/init.sh" ]] \
    || fail "init.sh lost its executable bit in .base/"
}

@test "acceptance scaffold: leaves .git out of .base/ when .git is a directory (#3285)" {
  _make_git_dir
  _run_acceptance
  _assert_scaffolded_without_git
}

@test "acceptance scaffold: leaves .git out of .base/ when .git is a worktree file (#3285)" {
  printf 'gitdir: /nonexistent/.git/worktrees/spec\n' > "${CHECKOUT}/.git"
  _run_acceptance
  _assert_scaffolded_without_git
}

@test "acceptance scaffold: stops with the reason when a file outside .git cannot be copied (#3285)" {
  _make_git_dir
  head -c 4194304 /dev/zero > "${CHECKOUT}/too-large.bin"
  trap '' XFSZ
  ulimit -f 1024
  _run_acceptance
  [[ "${status}" -ne 0 ]] || fail "acceptance.sh exited 0 after a failed copy"
  assert_output --partial "too-large.bin"
  [[ ! -e "${SEEN_DIR}/base" && ! -e "${SEEN_DIR}/just.calls" ]] \
    || fail "acceptance.sh continued after a failed copy: ${output}"
}

teardown() {
  _stop_remover
}

_remove_from_git_once_copied() {
  local _dir="${CHECKOUT}/.git/$1" _name="$2"
  mkdir -p "${_dir}"
  touch "${_dir}/${_name}" "${_dir}/${_name}".{1..5000}
  (
    cd "${_dir}" || exit 1
    until find "${BATS_TEST_TMPDIR}/tmp" -name "${_name}*" -print -quit | grep -q .; do
      [[ ! -e "${BATS_TEST_TMPDIR}/remover.stop" ]] || exit 0
    done
    rm -f "${_name}" "${_name}".{1..5000}
  ) > /dev/null 2>&1 3>&- &
  REMOVER_PID=$!
}

_stop_remover() {
  [[ -n "${REMOVER_PID:-}" ]] || return 0
  touch "${BATS_TEST_TMPDIR}/remover.stop"
  wait "${REMOVER_PID}" || true
  REMOVER_PID=""
}

@test "acceptance scaffold: continues when .git lock files vanish during the copy (#3285)" {
  _make_git_dir
  _remove_from_git_once_copied . index.lock
  _run_acceptance
  _stop_remover
  _assert_scaffolded_without_git
}

@test "acceptance scaffold: continues when other files inside .git vanish during the copy (#3285)" {
  _make_git_dir
  _remove_from_git_once_copied objects/ab tmp_obj
  _run_acceptance
  _stop_remover
  _assert_scaffolded_without_git
}
