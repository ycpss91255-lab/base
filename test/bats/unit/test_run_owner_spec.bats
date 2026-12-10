#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  export LOG_FORMAT=text
  export STUB="${BATS_TEST_TMPDIR}/daemon"
  mkdir -p "${STUB}/containers" "${BATS_TEST_TMPDIR}/bin"
  : > "${STUB}/calls"
  PROJECT=base-ownerspec
  CHECKOUT=/source
  cat > "${BATS_TEST_TMPDIR}/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB}/calls"
_has() { grep -qxF -- "$2" "$1" || grep -qF -- "$2=" "$1"; }
_label() { sed -n "s|^$2=||p" "$1"; }
case "$1" in
  compose)
    shift
    _project='' _run=0 _labels=()
    while (( $# )); do
      case "$1" in
        -p) _project="$2"; shift ;;
        run) _run=1 ;;
        --label|-l) _labels+=("$2"); shift ;;
      esac
      shift
    done
    (( _run )) || exit 0
    _file="${STUB}/containers/${STUB_ID:-c$$}"
    { printf 'com.docker.compose.project=%s\n' "${_project}"
      (( ${#_labels[@]} == 0 )) || printf '%s\n' "${_labels[@]}"; } > "${_file}"
    if [[ -n "${STUB_BLOCK:-}" ]]; then
      printf '%s\n' "$$" > "${STUB}/client.pid"
      until [[ -e "${STUB}/release" ]]; do sleep 0.1; done
    fi
    rm -f "${_file}"
    ;;
  ps)
    _want=()
    while (( $# )); do
      [[ "$1" == --filter ]] && { [[ "$2" == label=* ]] && _want+=("${2#label=}"); shift; }
      shift
    done
    for _f in "${STUB}/containers"/*; do
      [[ -e "${_f}" ]] || continue
      for _w in "${_want[@]}"; do _has "${_f}" "${_w}" || continue 2; done
      printf '%s\n' "${_f##*/}"
    done
    ;;
  inspect)
    _id="${!#}" _f="${STUB}/containers/${!#}"
    [[ -e "${_f}" ]] || { echo "No such object: ${_id}" >&2; exit 1; }
    _out="$3"
    _out="${_out//'{{.Name}}'//name-${_id}}"
    _out="${_out//'{{.State.Status}}'/running}"
    while [[ "${_out}" =~ \{\{index\ \.Config\.Labels\ \"([^\"]+)\"\}\} ]]; do
      _out="${_out//"${BASH_REMATCH[0]}"/"$(_label "${_f}" "${BASH_REMATCH[1]}")"}"
    done
    printf '%s\n' "${_out}"
    ;;
  rm) rm -f "${STUB}/containers/${!#}" ;;
esac
exit 0
STUB
  chmod +x "${BATS_TEST_TMPDIR}/bin/docker"
  export PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
  export COMPOSE_PROJECT_NAME="${PROJECT}" TEST_TOOLS_IMAGE=spec:1 TEST_RESIDUE_GUARD=0
  cat > "${BATS_TEST_TMPDIR}/dispatch" <<'SH'
#!/usr/bin/env bash
source /source/script/test/test.sh
_prepare_prev_release() { :; }
_prepare_config_gen_bin() { :; }
_run_via_compose ci 0
SH
}

teardown() {
  : > "${STUB}/release"
  [[ -z "${OWNER_PID:-}" ]] || wait "${OWNER_PID}" 2>/dev/null || true
}

_start_blocked_run() {
  STUB_ID=first STUB_BLOCK=1 bash "${BATS_TEST_TMPDIR}/dispatch" > "${BATS_TEST_TMPDIR}/first.out" 2>&1 3>&- &
  OWNER_PID=$!
  local _i
  for _i in $(seq 1 200); do
    [[ -s "${STUB}/client.pid" ]] && return 0
    sleep 0.1
  done
  fail "the first run never reached docker compose run: $(cat "${BATS_TEST_TMPDIR}/first.out")"
}

_next_run() {
  STUB_ID=second run bash "${BATS_TEST_TMPDIR}/dispatch"
}

_owner_of_first() {
  sed -n 's/^base\.test\.owner=//p' "${STUB}/containers/first"
}

_container() {
  local _id="${1}"; shift
  printf '%s\n' "com.docker.compose.project=${PROJECT}" "$@" > "${STUB}/containers/${_id}"
}

_system_tree() {
  local _tree="${1}"
  mkdir -p "${_tree}/script/test"
  printf 'mod? test "script/test/justfile.test"\nmod? docker "docker.just"\n' > "${_tree}/justfile"
  printf 'build *args:\n    @true\n' > "${_tree}/docker.just"
  cp /source/script/test/justfile.test "${_tree}/script/test/justfile.test"
  printf '#!/usr/bin/env bash\nexec bash /source/script/test/test.sh "$@"\n' > "${_tree}/script/test/test.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${_tree}/script/prune.sh"
  chmod +x "${_tree}/script/test/test.sh" "${_tree}/script/prune.sh"
}

@test "the next run removes the container of a run that was killed (#2659)" {
  _start_blocked_run
  kill -KILL "${OWNER_PID}"
  wait "${OWNER_PID}" 2>/dev/null || true
  kill -KILL "$(cat "${STUB}/client.pid")"
  _next_run
  assert_success
  assert_output --partial "name-first"
  [[ ! -e "${STUB}/containers/first" ]] || fail "the killed run's container is still there"
}

@test "a concurrent run's container is left alone and not complained about (#2659)" {
  _start_blocked_run
  _next_run
  assert_success
  refute_output --partial "name-first"
  [[ -e "${STUB}/containers/first" ]] || fail "a live run's container was removed"
  : > "${STUB}/release"
  wait "${OWNER_PID}"
  OWNER_PID=''
}

@test "a pid that now belongs to another process is reported, never removed (#2659)" {
  _start_blocked_run
  local _owner
  _owner="$(_owner_of_first)"
  [[ "${_owner}" =~ ^(.*:)([0-9]+)$ ]] || fail "no owner recorded on the container: '${_owner}'"
  _container reused "base.checkout.path=${CHECKOUT}" \
    "base.test.owner=${BASH_REMATCH[1]}$(( BASH_REMATCH[2] + 1 ))"
  _next_run
  assert_success
  [[ -e "${STUB}/containers/reused" ]] || fail "a container with a reused pid was removed"
  assert_output --partial "name-reused"
  assert_output --partial "just test stop"
}

@test "an owner that cannot be judged from here is reported, never removed (#2659)" {
  local _pid
  bash -c 'exit 0' &
  _pid=$!
  wait "${_pid}"
  local _boot _ns _case _i=0
  _boot="$(cat /proc/sys/kernel/random/boot_id)"
  _ns="$(readlink /proc/self/ns/pid | tr -cd '0-9')"
  for _case in "garbage" "" "${_boot}:${_ns}:$(id -u):${_pid}:" \
    "00000000-0000-0000-0000-000000000000:${_ns}:$(id -u):${_pid}:1" \
    "${_boot}:1:$(id -u):${_pid}:1" "${_boot}:${_ns}:54321:${_pid}:1"; do
    _i=$(( _i + 1 ))
    _container "odd${_i}" "base.checkout.path=${CHECKOUT}" "base.test.owner=${_case}"
  done
  _next_run
  assert_success
  for _i in 1 2 3 4 5 6; do
    [[ -e "${STUB}/containers/odd${_i}" ]] || fail "unprovable container odd${_i} was removed"
    assert_output --partial "name-odd${_i}"
  done
  assert_output --partial "just test stop"
}

@test "a container without the base labels, or of another checkout, is never touched (#2659)" {
  _start_blocked_run
  local _owner
  _owner="$(_owner_of_first)"
  kill -KILL "${OWNER_PID}"
  wait "${OWNER_PID}" 2>/dev/null || true
  kill -KILL "$(cat "${STUB}/client.pid")"
  _container plain
  _container elsewhere "base.checkout.path=/another/checkout" "base.test.owner=${_owner}"
  _next_run
  assert_success
  [[ -e "${STUB}/containers/plain" ]] || fail "an unlabelled container was removed"
  [[ -e "${STUB}/containers/elsewhere" ]] || fail "another checkout's container was removed"
}

@test "test.sh --await-project sweeps a killed run for the recipes that drive compose themselves (#2659)" {
  _start_blocked_run
  run bash /source/script/test/test.sh --await-project
  assert_success
  [[ -e "${STUB}/containers/first" ]] || fail "a live run's container was removed"
  kill -KILL "${OWNER_PID}"
  wait "${OWNER_PID}" 2>/dev/null || true
  kill -KILL "$(cat "${STUB}/client.pid")"
  run bash /source/script/test/test.sh --await-project
  assert_success
  [[ ! -e "${STUB}/containers/first" ]] || fail "the killed run's container is still there"
}

@test "just test system labels the container it starts with its own shell as owner (#2659)" {
  command -v just >/dev/null 2>&1 \
    || skip "this test-tools image has no just (older pinned TEST_TOOLS_IMAGE)"
  local _tree="${BATS_TEST_TMPDIR}/tree"
  _system_tree "${_tree}"
  run just --justfile "${_tree}/justfile" --working-directory "${_tree}" test system
  assert_success
  run grep -E '^compose run --rm ' "${STUB}/calls"
  assert_success
  assert_output --partial "--label base.checkout.path=${CHECKOUT} "
  assert_output --regexp "--label base\.test\.owner=[0-9a-f-]{36}:[0-9]+:$(id -u):[0-9]+:[0-9]+ ci-system$"
}

@test "the dispatch hands the container the whole-run bound (#2659)" {
  SUITE_TIMEOUT=7m _next_run
  assert_success
  run grep -E '^compose .* run --rm ' "${STUB}/calls"
  assert_output --partial "-e BASE_CONTAINER_TIMEOUT=7m "
}
