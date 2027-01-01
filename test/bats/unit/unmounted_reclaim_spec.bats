#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  load "${BATS_TEST_DIRNAME}/downstream_image_helper"
  _downstream_setup
  export MOUNTS="${TEMP_DIR}/mounts"
  printf '/|aaaa0001|11\n' > "${MOUNTS}"
  unset TROUBLE TROUBLE_PATH BASE_RECLAIM_AUTO BASE_RECLAIM_GRACE BASE_TOOL_TAGS_KEEP DOCKER_HOST
  KEPT=()
  _install_path_tools
}

teardown() {
  chmod -R u+rwX "${TEMP_DIR}"
  rm -rf "${TEMP_DIR}"
}

_install_path_tools() {
  local _tool
  for _tool in realpath readlink ls; do
    {
      printf '#!/usr/bin/env bash\nREAL=%q\n' "$(command -v "${_tool}")"
      cat <<'EOS'
source "${BASH_SOURCE[0]%/*}/trouble"
exec "${REAL}" "$@"
EOS
    } > "${BIN_DIR}/${_tool}"
    chmod +x "${BIN_DIR}/${_tool}"
  done
  cat > "${BIN_DIR}/trouble" <<'EOS'
_path="${!#}"
if [[ -n "${TROUBLE:-}" && "${_path%/}/" == "${TROUBLE_PATH}/"* ]]; then
  if [[ "${TROUBLE}" == hang ]]; then
    trap '' TERM
    exec sleep 60
  fi
  printf "%s: cannot access '%s': %s\n" "${0##*/}" "${_path}" "${TROUBLE}" >&2
  exit 1
fi
EOS
  cat > "${BIN_DIR}/stat" <<'EOS'
#!/usr/bin/env bash
set -u
source "${BASH_SOURCE[0]%/*}/trouble"
_mount=/ _fsid="" _dev=""
while IFS='|' read -r _m _f _d; do
  [[ "${_path%/}/" == "${_m%/}/"* ]] || continue
  (( ${#_m} >= ${#_mount} )) || continue
  _mount="${_m}" _fsid="${_f}" _dev="${_d}"
done < "${MOUNTS}"
_fs=0
for _a in "$@"; do
  [[ "${_a}" == --file-system || "${_a}" =~ ^-[a-zA-Z]*f ]] && _fs=1
done
_args=()
for _a in "${@:1:$#-1}"; do
  if (( _fs )); then
    _a="${_a//'%i'/"${_fsid}"}"
  else
    _a="${_a//'%m'/"${_mount}"}"
    _a="${_a//'%d'/"${_dev}"}"
  fi
  _args+=("${_a}")
done
exec "${REAL_STAT}" "${_args[@]}" "${_path}"
EOS
  chmod +x "${BIN_DIR}/stat"
}

_mount() {
  printf '/|aaaa0001|11\n%s|%s|%s\n' "$1" "$2" "$3" > "${MOUNTS}"
}

_unmount() {
  printf '/|aaaa0001|11\n' > "${MOUNTS}"
}

_site() {
  local _slug _label="${1//$'\n'/\\n}"
  _slug="isaac-$(_hash8 "$1")"
  _checkout "$1" "${_slug}"
  _build "$1"
  SITE=("${_slug}_default" "alice/${_slug}:devel" "${_slug}-smoke:latest")
  _network "${SITE[0]}" "${_label}"
  _image "${SITE[1]}" "${_label}"
  _image "${SITE[2]}" "${_label}"
}

_assert_uncertain() {
  local _name _line
  assert_success
  _assert_removed
  refute_output --regexp 'would (remove|retire)'
  for _name in "${KEPT[@]}"; do
    refute_output --partial "docker rmi ${_name}"
    _line="$(grep -F -- "${_name}" <<< "${output}")" || fail "not listed: ${_name}"
    _line="${_line//"${_name}"/}"
    [[ "${_line,,}" =~ $1 ]] || fail "no reason for ${_name}: ${_line}"
  done
}

_assert_uncertain_in_both_modes() {
  _prune --dry-run
  _assert_uncertain "$1"
  _prune
  _assert_uncertain "$1"
}

@test "prune keeps what an unmounted disk held when its mount point is gone too (base#1598)" {
  local _disk="${WS}/my disk"
  _mount "${_disk}" d15c0001 71
  _site "${_disk}/repo"
  KEPT+=("${SITE[@]}")
  local -a _repo=("network:${SITE[0]}" "${SITE[@]:1}")
  _site "${_disk}"
  KEPT+=("${SITE[@]}")
  mv "${_disk}" "${TEMP_DIR}/detached"
  _unmount
  _assert_uncertain_in_both_modes 'mount'
  mv "${TEMP_DIR}/detached" "${_disk}"
  rm -rf "${_disk:?}/repo"
  _mount "${_disk}" d15c0001 71
  _prune
  assert_success
  _assert_removed "${_repo[@]}"
}

@test "prune keeps what an unmounted disk held when its empty mount point is left (base#1598)" {
  local _disk="${WS}/disk"
  _mount "${_disk}" d15c0001 71
  _site "${_disk}/deep/re"$'\n'"po"
  KEPT=("${SITE[@]}")
  rm -rf "${_disk}"
  mkdir "${_disk}"
  _unmount
  _assert_uncertain_in_both_modes 'mount'
  _mount "${_disk}" d15c0001 71
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "prune keeps what a disk held when another disk is mounted in its place (base#1598)" {
  local _disk="${WS}/disk"
  _mount "${_disk}" d15c0001 71
  _site "${_disk}/repo"
  KEPT=("${SITE[@]}")
  rm -rf "${_disk}/repo"
  _mount "${_disk}" d15c0002 71
  _assert_uncertain_in_both_modes 'file ?system|fsid|fs id|device|disk'
  _mount "${_disk}" d15c0001 71
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "prune tells disks apart by device number when the filesystem id reads zero (base#1598)" {
  local _disk="${WS}/disk"
  _mount "${_disk}" 0 71
  _site "${_disk}/repo"
  KEPT=("${SITE[@]}")
  rm -rf "${_disk}/repo"
  _mount "${_disk}" 0 72
  _assert_uncertain_in_both_modes 'file ?system|fsid|fs id|device|disk'
  _mount "${_disk}" 0 71
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "prune keeps what a disk holds while reading it returns an error (base#1598)" {
  local _disk="${WS}/disk" _error _reason='cannot|could not|unable|unavailable|error|unconfirmed|unreadable|access'
  _mount "${_disk}" d15c0001 71
  _site "${_disk}/here"
  local -a _here=("${SITE[@]}")
  _site "${_disk}/gone"
  rm -rf "${_disk}/gone"
  export TROUBLE TROUBLE_PATH
  for _error in 'Input/output error' 'Stale file handle'; do
    TROUBLE="${_error}"
    TROUBLE_PATH="${_disk}"
    KEPT=("${SITE[@]}" "${_here[@]}")
    _assert_uncertain_in_both_modes "${_reason}"
    TROUBLE_PATH="${_disk}/gone"
    KEPT=("${SITE[@]}")
    _assert_uncertain_in_both_modes "${_reason}"
  done
  TROUBLE=""
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "prune keeps what a silent disk holds and still finishes within 30 seconds (base#1598)" {
  local _disk="${WS}/disk" _n _opt
  _mount "${_disk}" d15c0001 71
  for _n in 1 2 3 4 5 6 7; do
    _site "${_disk}/repo${_n}"
    KEPT+=("${SITE[@]}")
    (( _n == 1 )) || rm -rf "${_disk}/repo${_n}"
  done
  export TROUBLE=hang TROUBLE_PATH="${_disk}"
  for _opt in --dry-run ''; do
    run timeout -s KILL 30 bash "${RUNNER}/prune.sh" --orphan-projects ${_opt:+"${_opt}"}
    _assert_uncertain 'cannot|could not|unable|unavailable|timed? ?out|no (answer|response)|unconfirmed|unreadable|access'
  done
  _site "${WS}/plain"
  rm -rf "${WS}/plain"
  run timeout -s KILL 30 bash "${RUNNER}/prune.sh" --orphan-projects
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "prune keeps a network that has no checkout record and says why (base#1598)" {
  _network forgotten_default "${WS}/forgotten"
  KEPT=(forgotten_default)
  _assert_uncertain_in_both_modes 'record'
  run env -u HOME -u XDG_STATE_HOME bash "${RUNNER}/prune.sh" --orphan-projects
  _assert_uncertain 'record|state'
  _site "${WS}/known"
  rm -rf "${WS}/known"
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[@]:1}"
}

@test "a damaged record keeps its own network and not the network of another checkout (base#1598)" {
  _site "${WS}/broken"
  local _file _broken="${SITE[0]}"
  _file="$(grep -rlFx -- "${WS}/broken" "${XDG_STATE_HOME}")"
  echo garbage > "${_file}"
  _site "${WS}/sound"
  rm -rf "${WS}/broken" "${WS}/sound"
  _prune --dry-run
  assert_success
  _assert_removed
  _assert_line_has "${_broken}" record
  _prune
  assert_success
  _assert_removed "network:${SITE[0]}"
  _assert_line_has "${_broken}" record
}

@test "stop and automatic prune count uncertain networks without naming them (base#1598)" {
  local _disk="${WS}/disk" _count='1 labelled network.*kept 1 whose checkout status could not be confirmed'
  _mount "${_disk}" d15c0001 71
  _site "${_disk}/repo"
  rm -rf "${_disk}"
  _unmount
  run bash "${RUNNER}/stop.sh"
  assert_success
  _assert_removed
  assert_line --regexp "${_count}"
  refute_output --partial "${SITE[0]}"
  BASE_RECLAIM_AUTO=true _prune
  assert_success
  _assert_removed
  assert_line --regexp "${_count}"
  refute_output --partial "${SITE[0]}"
}

@test "below a directory it may enter but not list prune collects the network and smoke image only (base#1598)" {
  local -a _cmd=(bash "${RUNNER}/prune.sh" --orphan-projects)
  mkdir "${WS}/guarded"
  _site "${WS}/guarded/repo"
  rm -rf "${WS}/guarded/repo"
  if [[ "$(id -u)" -eq 0 ]]; then
    chown -R nobody "${TEMP_DIR}"
    _cmd=(su -s /bin/bash nobody -c "bash '${RUNNER}/prune.sh' --orphan-projects")
  fi
  chmod 111 "${WS}/guarded"
  run "${_cmd[@]}"
  chmod 700 "${WS}/guarded"
  assert_success
  _assert_removed "network:${SITE[0]}" "${SITE[2]}"
  _assert_line_has "${SITE[1]}" access
}

@test "only the targets that read generated settings use the configured daemon (base#1598)" {
  local _daemon=unix:///caller.sock
  export DOCKER_HOST="${_daemon}"
  echo 'broken line' >> "${RUNNER}/.env.generated"
  run bash "${RUNNER}/prune.sh" --all --volumes -y
  assert_success
  _checkout "${WS}/other" runner
  echo DOCKER_HOST=unix:///configured.sock >> "${WS}/other/.env.generated"
  : > "${DOCKER_DB}/calls"
  run bash "${WS}/other/prune.sh" --all --volumes -y --worktree-orphans --workspace "${WS}" --orphan-projects
  assert_success
  run grep -v '^unix:///configured.sock ' "${DOCKER_DB}/calls"
  assert_output "${_daemon} network prune -f --filter until=10m
${_daemon} image prune -f --filter until=24h
${_daemon} builder prune -f --filter until=24h
${_daemon} volume prune -f"
  grep -F 'unix:///configured.sock images ' "${DOCKER_DB}/calls"
  grep -F 'unix:///configured.sock network ls ' "${DOCKER_DB}/calls"
}

@test "generated settings do not change how many tooling tags the caller keeps (base#1598)" {
  local _keep
  _image test-tools:0123456789ab - 60
  _image test-tools:0123456789ac - 120
  printf '%s\n' BASE_TOOL_TAGS_KEEP=0 DOCKER_HOST=unix:///configured.sock >> "${RUNNER}/.env.generated"
  mkdir -p "${RUNNER}/script/hooks/post"
  cat > "${RUNNER}/script/hooks/post/prune.sh" <<'HOOK'
#!/usr/bin/env bash
printf '%s %s\n' "${DOCKER_HOST:-unset}" "${BASE_TOOL_TAGS_KEEP-unset}" > "${DOCKER_DB}/settings"
HOOK
  chmod +x "${RUNNER}/script/hooks/post/prune.sh"
  for _keep in unset 2; do
    [[ "${_keep}" == unset ]] || export BASE_TOOL_TAGS_KEEP="${_keep}"
    _prune --tool-tags
    assert_success
    _assert_removed
    assert_equal "$(cat "${DOCKER_DB}/settings")" "unix:///configured.sock ${_keep}"
  done
}

_install_compose_probe() {
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
[[ "$1" == compose ]] || exit 0
printf '%s\n' "${BASE_CHECKOUT_PATH:-unset}" > "${DOCKER_DB}/label"
rm -rf "${DOCKER_DB}/state"
[[ ! -d "${XDG_STATE_HOME}" ]] || cp -r "${XDG_STATE_HOME}" "${DOCKER_DB}/state"
[[ -z "${REPORTS:-}" ]] || rm -rf "${REPORTS}"
exit "${COMPOSE_STATUS:-0}"
EOS
}

_test_sh() {
  run env TEST_TOOLS_IMAGE=test-tools:spec COMPOSE_PROJECT_NAME=base-spec IMAGE_NAME=caller \
    LINT_ONLY=1 TEST_RESIDUE_GUARD=0 bash -c '
      source /source/script/test/test.sh
      "$@"
    ' _ "$@"
}

@test "test.sh records the labelled checkout before it asks compose for anything (base#1598)" {
  local _record
  _install_compose_probe
  _test_sh _run_via_compose ci 0
  assert_success
  assert_equal "$(cat "${DOCKER_DB}/label")" /source
  _record="$(grep -rlFx -- /source "${DOCKER_DB}/state")"
  grep -Fx -- base-spec-smoke "${_record}"
  mkdir -p "${WS}/reports/coverage"
  export REPORTS="${WS}/reports/coverage"
  _test_sh _clean_coverage "${WS}/reports"
  assert_success
  assert_equal "$(cat "${DOCKER_DB}/label")" "${WS}/reports"
  _record="$(grep -rlFx -- "${WS}/reports" "${DOCKER_DB}/state")"
  grep -Fx -- base-spec-smoke "${_record}"
}

@test "test.sh only warns when it cannot record the checkout (base#1598)" {
  local _status
  _install_compose_probe
  touch "${TEMP_DIR}/file"
  export XDG_STATE_HOME="${TEMP_DIR}/file/state" COMPOSE_STATUS
  for _status in 0 7; do
    COMPOSE_STATUS="${_status}"
    _test_sh _run_via_compose ci 0
    assert_equal "${status}" "${_status}"
    assert_equal "$(cat "${DOCKER_DB}/label")" /source
    assert_output --regexp 'WARN.*(record|checkout)'
  done
}
