#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  load "${BATS_TEST_DIRNAME}/downstream_image_helper"
  _downstream_setup
}

teardown() {
  chmod -R u+rwX "${TEMP_DIR}"
  rm -rf "${TEMP_DIR}"
}

@test "_compose_project hands compose the physical path of its own checkout, whatever the caller exported (base#1598)" {
  _checkout "${WS}/real" isaac-real
  ln -s "${WS}/real" "${WS}/link"
  BASE_CHECKOUT_PATH=/somewhere/else _build "${WS}/link"
  run cat "${DOCKER_DB}/compose"
  assert_output --partial "checkout=${WS}/real args="
}

@test "_compose_project keeps one record per checkout and writes none on a dry run (base#1598)" {
  _checkout "${WS}/rec" isaac-rec
  export FAKE_MOUNT=/mnt/record-disk FAKE_FSID=c0ffee01
  DRY_RUN=true _build "${WS}/rec"
  run find "${XDG_STATE_HOME}" -type f
  refute_output --partial "${XDG_STATE_HOME}/"
  _build "${WS}/rec"
  run grep -rlF -- "${WS}/rec" "${XDG_STATE_HOME}"
  assert_success
  assert_equal "${#lines[@]}" 1
  local _record="${lines[0]}" _want
  for _want in /mnt/record-disk c0ffee01 alice/isaac-rec; do
    run grep -F -- "${_want}" "${_record}"
    assert_success
  done
  _build "${WS}/rec"
  run find "${XDG_STATE_HOME}" -type f
  assert_output "${_record}"
}

@test "_compose_project keeps the record under HOME when XDG_STATE_HOME is unset (base#1598)" {
  _checkout "${WS}/rec" isaac-rec
  unset XDG_STATE_HOME
  _build "${WS}/rec"
  run grep -rlF -- "${WS}/rec" "${HOME}/.local/state"
  assert_success
}

@test "prune --orphan-projects keeps an image whose checkout sat on another mount point (base#1598)" {
  FAKE_MOUNT="${WS}" _gone_image unmounted
  _prune
  _assert_removed
  export FAKE_MOUNT="${WS}"
  _prune
  _assert_removed "${REF}"
}

@test "prune --orphan-projects keeps an image whose checkout sat on another filesystem (base#1598)" {
  FAKE_FSID=0ddba11 _gone_image otherdisk
  _prune
  _assert_removed
  export FAKE_FSID=0ddba11
  _prune
  _assert_removed "${REF}"
}

@test "prune --orphan-projects keeps an image whose parent directory it may not enter (base#1598)" {
  mkdir -p "${WS}/private"
  _gone_image private/deep
  local -a _cmd=(bash "${RUNNER}/prune.sh" --orphan-projects)
  if [[ "$(id -u)" -eq 0 ]]; then
    chown -R nobody "${TEMP_DIR}"
    _cmd=(su -s /bin/bash nobody -c "bash '${RUNNER}/prune.sh' --orphan-projects")
  fi
  chmod 000 "${WS}/private"
  run "${_cmd[@]}"
  chmod 700 "${WS}/private"
  _assert_removed
  run "${_cmd[@]}"
  _assert_removed "${REF}"
}

@test "prune --orphan-projects keeps an image whose checkout has no record (base#1598)" {
  local _path="${WS}/unrecorded"
  _image "alice/isaac-unrecorded-$(_hash8 "${_path}"):devel" "${_path}"
  _prune
  assert_success
  _assert_removed
  _assert_retained "alice/isaac-unrecorded-$(_hash8 "${_path}"):devel" 'no .*record|missing .*record|unrecorded checkout|record (missing|not found)'
}

_assert_retained() {
  local _line
  assert_success
  _assert_removed
  refute_output --partial "docker rmi $1"
  assert_equal "$(grep -Fc -- "$1" <<< "${output}")" 1
  _line="$(grep -F -- "$1" <<< "${output}")"
  _line="${_line/"$1"/}"
  [[ "${_line,,}" =~ $2 ]]
}

@test "prune --orphan-projects keeps an image whose record is damaged (base#1598)" {
  local _junk _f
  _gone_image damaged
  for _junk in '' 'garbage'; do
    while IFS= read -r _f; do
      printf '%s' "${_junk}" > "${_f}"
    done < <(find "${XDG_STATE_HOME}" -type f)
    _prune
    _assert_removed
  done
}

@test "prune --orphan-projects keeps every tag of an image a container uses, running or stopped (base#1598)" {
  local _state _id _second
  _gone_image used
  _second="${REF%:*}:test"
  _id="$(printf '%s' "${REF}" | _sha)"
  _image "${_second}" "${GONE}" 86400 31000000000 31GB "${_id}"
  for _state in running exited; do
    : > "${DOCKER_DB}/containers"
    _container "${REF}" "${_state}"
    _prune
    assert_success
    _assert_removed
  done
}

@test "prune --orphan-projects keeps the image when it cannot ask which containers use it (base#1598)" {
  _gone_image asked '' 60
  DOCKER_FAIL=ps-image _prune
  _assert_removed
  _prune
  assert_success
  _assert_removed "${REF}"
}

@test "prune --orphan-projects keeps an image another checkout's record also names (base#1598)" {
  _gone_image shared
  _checkout "${WS}/sharer" "$(basename "${REF%:*}")"
  _build "${WS}/sharer"
  _prune
  assert_success
  _assert_removed
  refute_output --partial "docker rmi ${REF}"
}

@test "prune --orphan-projects keeps an image named by a record it cannot rule out (base#1598)" {
  _gone_image shared
  _checkout "${WS}/offline" "$(basename "${REF%:*}")"
  FAKE_MOUNT=/mnt/offline _build "${WS}/offline"
  rm -rf "${WS}/offline"
  _prune
  assert_success
  _assert_removed
  refute_output --partial "docker rmi ${REF}"
}

@test "prune --orphan-projects only lists an image whose name does not prove its checkout (base#1598)" {
  local _name _ref
  local -a _refs=()
  for _name in isaac isaac-plain isaac-deadbeef "isaac-$(_hash8 "${WS}/short7" | cut -c1-7)"; do
    _gone_image "short7" "${_name}"
    _refs+=("${REF}")
  done
  _image alice/isaac-nolabel:devel -
  _image alice/isaac-nopath:devel ''
  _prune
  assert_success
  _assert_removed
  for _ref in "${_refs[@]}"; do
    _assert_line_has "${_ref}" 31GB
    _assert_line_has "docker rmi ${_ref}"
  done
  refute_output --partial isaac-nolabel
  refute_output --partial isaac-nopath
}

@test "a moved checkout keeps its image once a wrapper ran at the new path (base#1598)" {
  local _old="${WS}/old" _new="${WS}/new" _name
  _name="isaac-old-$(_hash8 "${_old}")"
  _checkout "${_old}" "${_name}"
  _build "${_old}"
  _image "alice/${_name}:devel" "${_old}"
  mv "${_old}" "${_new}"
  _build "${_new}"
  run bash "${_new}/stop.sh"
  assert_success
  _assert_removed
  run bash "${_new}/prune.sh" --orphan-projects
  assert_success
  _assert_removed
}

_gone_smoke() {
  GONE="${WS}/basecopy"
  REF=base-deadbeef1234-smoke:latest
  mkdir -p "${GONE}"
  printf 'PROJECT_NAME=base-deadbeef1234\n' > "${GONE}/.env.generated"
  _build "${GONE}"
  rm -rf "${GONE}"
  _image "${REF}" "${GONE}" "$@"
}

_sweep() {
  run bash -c 'source /source/dist/script/docker/lib/project_reclaim.sh; _reclaim_orphan_projects 6h'
}

@test "the scoped reclaim keeps a smoke image whose checkout has no record (base#1598)" {
  _image base-deadbeef1234-smoke:latest "${WS}/unrecorded"
  _sweep
  assert_success
  _assert_removed
}

@test "the scoped reclaim keeps a smoke image whose checkout sat on another mount point (base#1598)" {
  FAKE_MOUNT="${WS}" _gone_smoke
  _sweep
  assert_success
  _assert_removed
  export FAKE_MOUNT="${WS}"
  _sweep
  _assert_removed "${REF}"
}

@test "stop removes no downstream image and prints one line with the count, size and command (base#1598)" {
  _gone_image first
  _gone_image second '' 86400 2000000000 2GB
  _gone_image plain isaac-plain
  run bash "${RUNNER}/stop.sh"
  assert_success
  _assert_removed
  assert_equal "$(grep -c -- '--orphan-projects' <<< "${output}")" 1
  assert_line --regexp '(^|[^0-9])2([^0-9].*)?[^0-9]33(\.0+)? ?GB.*--orphan-projects'
}

@test "stop prints no hint when only an unproven image is left (base#1598)" {
  _gone_image plain isaac-plain
  run bash "${RUNNER}/stop.sh"
  assert_success
  _assert_removed
  refute_output --partial '--orphan-projects'
}

@test "stop keeps its exit status when the image queries fail (base#1598)" {
  local _what
  _gone_image first
  for _what in images image-inspect ps-image; do
    DOCKER_FAIL="${_what}" run bash "${RUNNER}/stop.sh"
    assert_success
    _assert_removed
    refute_output --partial '--orphan-projects'
  done
}

@test "prune --orphan-projects removes a proven image at once and prints its name, size and path (base#1598)" {
  _gone_image first '' 60
  local _first="${REF}" _first_path="${GONE}"
  _gone_image second "isaac-second-$(_hash12_newline "${WS}/second")" 60 2000000000 2GB
  _checkout "${WS}/alive" "isaac-alive-$(_hash8 "${WS}/alive")"
  _build "${WS}/alive"
  _image "alice/isaac-alive-$(_hash8 "${WS}/alive"):devel" "${WS}/alive"
  _prune
  assert_success
  _assert_removed "${_first}" "${REF}"
  _assert_line_has "${_first}" 31GB "${_first_path}"
  _assert_line_has "${REF}" 2GB "${GONE}"
}

@test "prune --orphan-projects removes an image whose other record is a deleted checkout too (base#1598)" {
  _gone_image twice '' 60
  _checkout "${WS}/twin" "$(basename "${REF%:*}")"
  _build "${WS}/twin"
  rm -rf "${WS}/twin"
  _prune
  assert_success
  _assert_removed "${REF}"
}

@test "prune --orphan-projects --dry-run names exactly what the real run removes (base#1598)" {
  _gone_image used '' 60
  local _used="${REF}"
  _container "${_used}" exited
  _gone_image plain isaac-plain 60
  local _listed="${REF}"
  _gone_image proven '' 60
  _prune --dry-run
  assert_success
  _assert_removed
  _assert_line_has "${REF}" 31GB "${GONE}"
  _assert_line_has "docker rmi ${_listed}"
  refute_output --partial "${_used}"
  _prune
  assert_success
  _assert_removed "${REF}"
  _assert_line_has "docker rmi ${_listed}"
  refute_output --partial "${_used}"
}

@test "prune --orphan-projects keeps an image unless it may both read and enter the parent directory (base#1598)" {
  local _mode
  local -a _cmd=(bash "${RUNNER}/prune.sh" --orphan-projects)
  export FAKE_MOUNT=/mnt/same
  mkdir -p "${WS}/guarded"
  _gone_image guarded/deep
  if [[ "$(id -u)" -eq 0 ]]; then
    chown -R nobody "${TEMP_DIR}"
    _cmd=(su -s /bin/bash nobody -c "bash '${RUNNER}/prune.sh' --orphan-projects")
  fi
  for _mode in 000 111 444; do
    chmod "${_mode}" "${WS}/guarded"
    run "${_cmd[@]}"
    chmod 700 "${WS}/guarded"
    _assert_removed
  done
  run "${_cmd[@]}"
  _assert_removed "${REF}"
}

@test "prune --orphan-projects offers no command for an unproven image that may still be wanted (base#1598)" {
  local _name
  _checkout "${WS}/alive" isaac-alive
  _build "${WS}/alive"
  _image alice/isaac-alive:devel "${WS}/alive"
  _gone_image used isaac-used
  _container "${REF}" exited
  _gone_image shared isaac-shared
  _checkout "${WS}/sharer" isaac-shared
  _build "${WS}/sharer"
  FAKE_MOUNT=/mnt/offline _gone_image offline isaac-offline
  _image alice/isaac-unrecorded:devel "${WS}/unrecorded"
  _gone_image plain isaac-plain
  _prune
  assert_success
  _assert_removed
  _assert_line_has "docker rmi ${REF}"
  for _name in alive used shared offline unrecorded; do
    refute_output --partial "docker rmi alice/isaac-${_name}"
  done
}

@test "a moved checkout keeps its image when stop is the first wrapper run at the new path (base#1598)" {
  local _old="${WS}/old" _new="${WS}/new" _name
  _name="isaac-old-$(_hash8 "${_old}")"
  _checkout "${_old}" "${_name}"
  _build "${_old}"
  _image "alice/${_name}:devel" "${_old}"
  mv "${_old}" "${_new}"
  run bash "${_new}/stop.sh"
  assert_success
  _assert_removed
  run bash "${_new}/prune.sh" --orphan-projects
  assert_success
  _assert_removed
}

@test "stop counts only the images prune would remove (base#1598)" {
  _gone_image used '' 86400 5000000000 5GB
  _container "${REF}" exited
  _gone_image shared '' 86400 7000000000 7GB
  _checkout "${WS}/sharer" "$(basename "${REF%:*}")"
  _build "${WS}/sharer"
  _gone_image proven
  run bash "${RUNNER}/stop.sh"
  assert_success
  _assert_removed
  assert_line --regexp '(^|[^0-9])1([^0-9].*)?[^0-9]31(\.0+)? ?GB.*--orphan-projects'
}

@test "prune ignores DRY_RUN in generated settings during preview (base#1598)" {
  _gone_image preview
  echo DRY_RUN=false >> "${RUNNER}/.env.generated"
  _prune --dry-run
  assert_success
  _assert_removed
  _assert_line_has "${REF}" 31GB "${GONE}"
}

@test "prune honors explicit grace over generated settings (base#1598)" {
  _gone_smoke 600
  echo GRACE_OVERRIDE=1s >> "${RUNNER}/.env.generated"
  _prune --grace 6h
  assert_success
  _assert_removed
}

@test "generated settings cannot opt into tool tag cleanup (base#1598)" {
  echo DO_TOOL_TAGS=true >> "${RUNNER}/.env.generated"
  _prune
  assert_success
  refute_output --partial 'tool tags:'
  refute_output --partial 'tooling tags:'
}

@test "automatic prune skips products but scans networks and retires old smoke (base#1598)" {
  _gone_image product
  local _product="${REF}"
  _gone_image manual isaac-plain
  FAKE_MOUNT=/mnt/old _gone_image uncertain isaac-uncertain
  _gone_smoke 172800
  BASE_RECLAIM_AUTO=true _prune --grace 6h
  assert_success
  assert_output --partial 'labelled network(s)'
  _assert_removed "${REF}"
  refute_output --partial alice/isaac-plain
  refute_output --partial alice/isaac-uncertain
  refute_output --partial "${_product}"
}

@test "prune explains inaccessible parents in preview and manual runs (base#1598)" {
  local _mode _opt
  local -a _cmd
  mkdir "${WS}/private"
  _gone_image private/deep
  if [[ "$(id -u)" == 0 ]]; then
    chown -R nobody "${TEMP_DIR}"
  fi
  for _mode in 111 444; do
    for _opt in --dry-run ''; do
      _cmd=(bash "${RUNNER}/prune.sh" --orphan-projects ${_opt:+"${_opt}"})
      if [[ "$(id -u)" == 0 ]]; then
        _cmd=(su -s /bin/bash nobody -c "bash '${RUNNER}/prune.sh' --orphan-projects ${_opt}")
      fi
      chmod "${_mode}" "${WS}/private"
      run "${_cmd[@]}"
      chmod 700 "${WS}/private"
      _assert_retained "${REF}" 'permission|access|read|enter|search|travers'
    done
  done
}

@test "prune explains uncertain storage and missing records but stop stays quiet (base#1598)" {
  FAKE_MOUNT=/mnt/old _gone_image detached
  local _mount="${REF}"
  FAKE_FSID=deadbeef _gone_image disk
  local _disk="${REF}" _opt
  _image alice/missing:devel "${WS}/absent"
  _image alice/live:devel "${RUNNER}"
  run bash "${RUNNER}/stop.sh"
  assert_success
  _assert_removed
  refute_output --partial "${_mount}"
  refute_output --partial "${_disk}"
  refute_output --partial alice/missing
  for _opt in --dry-run ''; do
    _prune ${_opt:+"${_opt}"}
    refute_output --partial alice/live
    _assert_retained "${_mount}" mount
    _assert_retained "${_disk}" 'file ?system|fsid|fs id|device'
    _assert_retained alice/missing:devel 'no .*record|missing .*record|record (missing|not found)'
  done
}

@test "prune explains failed container and image queries on both runs (base#1598)" {
  local _opt
  _gone_image query
  for _opt in --dry-run ''; do
    DOCKER_FAIL=ps-image _prune ${_opt:+"${_opt}"}
    _assert_retained "${REF}" 'container|docker ps|ancestor'
    DOCKER_FAIL=image-inspect _prune ${_opt:+"${_opt}"}
    _assert_retained "${REF}" 'inspect|metadata|image (facts|data)|read .*image'
  done
}

@test "prune reports how many images it scanned kept and could not inspect (base#1598)" {
  _gone_image broken
  DOCKER_FAIL=image-inspect _prune
  _assert_removed
  assert_line --regexp '1 (labelled |labeled )?image|scanned[ =:]+1'
  assert_line --regexp '1 .*unreadable|1 .*could not|unreadable[ =:]+1|failed[ =:]+1|could not read 1'
  LOG_FORMAT=json DOCKER_FAIL=image-inspect _prune
  assert_line --regexp '"reclaim_image_scan".*"(unreadable|failed|inspect_failed)"[ ]*:[ ]*"?1'
  _image alice/live:devel "${RUNNER}"
  _prune --dry-run
  assert_success
  assert_line --regexp '2 (labelled |labeled )?image|scanned[ =:]+2'
  assert_line --regexp 'keeping 1|1 kept|kept[ =:]+1|1 retained'
}

@test "prune warns once about damaged or unknown records and keeps products (base#1598)" {
  _gone_image first
  local _file _bad
  _file="$(find "${XDG_STATE_HOME}" -type f)"
  _gone_image second
  _bad="${_file%/*}/unknown"
  touch "${_bad}"
  _prune
  _assert_removed
  assert_equal "$(grep -Eic 'warn.*(unknown|invalid|unrecognized|unexpected|malformed|bad)' <<< "${output}")" 1
  rm "${_bad}"
  echo garbage > "${_file}"
  _prune
  _assert_removed
  assert_equal "$(grep -Eic 'warn.*(invalid|damaged|corrupt|malformed|bad|incomplete)' <<< "${output}")" 1
}

@test "prune continues network and tool cleanup when checkout state cannot be written (base#1598)" {
  local _state
  _gone_image protected
  touch "${TEMP_DIR}/file"
  for _state in relative "${TEMP_DIR}/file/state"; do
    XDG_STATE_HOME="${_state}" _prune --tool-tags
    _assert_removed
    assert_output --regexp '[Ww][Aa][Rr][Nn].*(record|state|checkout)'
    assert_output --partial 'labelled network(s)'
    assert_output --partial 'tooling tags:'
    assert_success
  done
}

@test "automatic reclaim respects custom smoke grace and checkout evidence (base#1598)" {
  local _path="${WS}/custom"
  mkdir "${_path}"
  echo PROJECT_NAME=myproj > "${_path}/.env.generated"
  _build "${_path}"
  rm -rf "${_path}"
  _image myproj-smoke:latest "${_path}" 600
  _image forgotten-smoke:latest "${WS}/forgotten"
  _image alice/myproj-smoke:latest "${_path}"
  _sweep
  assert_success
  _assert_removed
  : > "${DOCKER_DB}/images"
  _image myproj-smoke:latest "${_path}" 86400
  _image alice/myproj-smoke:latest "${_path}"
  _sweep
  assert_success
  _assert_removed myproj-smoke:latest
}

@test "interrupted record writes do not block proven removals (base#1598)" {
  local _file
  _gone_image proven
  _file="$(find "${XDG_STATE_HOME}" -type f)"
  echo partial > "${_file%/*}/.record.abcdefgh"
  _prune
  assert_success
  _assert_removed "${REF}"
}

@test "one prune reads each checkout record only once across images (base#1598)" {
  local _file
  _gone_image first
  local _first="${REF}"
  _gone_image second
  local _second="${REF}"
  _gone_image returning
  _build "${RUNNER}"
  export REAL_CAT DOCKER_REVIVE="${REF}"
  REAL_CAT="$(command -v cat)"
  cat > "${BIN_DIR}/cat" <<'EOS'
#!/usr/bin/env bash
for arg in "$@"; do
  if [[ "${arg}" == "${XDG_STATE_HOME}/"* ]]; then
    printf '%s\n' "${arg}" >> "${DOCKER_DB}/reads"
  fi
done
exec "${REAL_CAT}" "$@"
EOS
  chmod +x "${BIN_DIR}/cat"
  _prune
  assert_success
  _assert_removed "${_first}" "${_second}"
  while IFS= read -r _file; do
    assert_equal "$(grep -Fxc -- "${_file}" "${DOCKER_DB}/reads")" 1
  done < <(find "${XDG_STATE_HOME}" -type f)
}

@test "prune keeps a proven image when its records are readable but not writable (base#1598)" {
  local _dir
  local -a _cmd=(bash "${RUNNER}/prune.sh" --orphan-projects)
  _gone_image proven
  _dir="$(dirname "$(find "${XDG_STATE_HOME}" -type f)")"
  if [[ "$(id -u)" == 0 ]]; then
    chown -R nobody "${TEMP_DIR}"
    _cmd=(su -s /bin/bash nobody -c "bash '${RUNNER}/prune.sh' --orphan-projects")
  fi
  chmod 555 "${_dir}"
  run "${_cmd[@]}"
  chmod 755 "${_dir}"
  _assert_removed
  assert_output --regexp 'WARN.*(record|state|checkout)'
  assert_output --partial 'labelled network(s)'
  assert_success
  run "${_cmd[@]}"
  assert_success
  _assert_removed "${REF}"
}

@test "prune explains an image whose size alone cannot be read (base#1598)" {
  local _opt
  _gone_image partial
  for _opt in --dry-run ''; do
    DOCKER_FAIL=image-size _prune ${_opt:+"${_opt}"}
    _assert_retained "${REF}" 'size|inspect|metadata|image (facts|data)|read .*image'
  done
}

@test "project prune protects the expanded quoted image name (base#1598)" {
  _gone_image quoted
  local _repo="${REF%:*}"
  printf 'DOCKER_HUB_USER=alice\nPRODUCT=%s\nexport IMAGE_NAME="${PRODUCT}" # current\n' "${_repo#*/}" > "${RUNNER}/.env.generated"
  _prune
  _assert_removed
  assert_success
  local _record
  _record="$(grep -rlFx -- "${RUNNER}" "${XDG_STATE_HOME}")"
  grep -Fx -- "${_repo}" "${_record}"
}

@test "project prune clears inherited image name without replacing the existing claim (base#1598)" {
  _build "${RUNNER}"
  export IMAGE_NAME=caller
  printf 'DOCKER_HUB_USER=alice\nIMAGE_NAME=""\n' > "${RUNNER}/.env.generated"
  _image alice/runner:devel "${RUNNER}"
  _prune
  _assert_removed
  assert_success
  grep -rFx -- alice/runner "${XDG_STATE_HOME}"
}

@test "project prune rejects malformed settings before deletion or record replacement (base#1598)" {
  _gone_image invalid
  _build "${RUNNER}"
  local _before
  _before="$(find "${XDG_STATE_HOME}" -type f -exec sha256sum {} + | sort)"
  printf 'IMAGE_NAME=changed\nbroken line\n' >> "${RUNNER}/.env.generated"
  export LOG_FORMAT=json
  _prune
  _assert_removed
  assert_failure
  assert_output --partial env_line_invalid
  assert_equal "$(find "${XDG_STATE_HOME}" -type f -exec sha256sum {} + | sort)" "${_before}"
}

@test "project prune honors both previous and current claims in preview and execution (base#1598)" {
  _gone_image previous
  local _old="${REF}" _repo="${REF%:*}"
  printf 'DOCKER_HUB_USER=alice\nIMAGE_NAME=%s\n' "${_repo#*/}" > "${RUNNER}/.env.generated"
  _build "${RUNNER}"
  _gone_image current
  _repo="${REF%:*}"
  printf 'DOCKER_HUB_USER=alice\nIMAGE_NAME=%s\n' "${_repo#*/}" > "${RUNNER}/.env.generated"
  _prune --dry-run
  _assert_removed
  assert_success
  refute_output --partial "${_old}"
  refute_output --partial "${REF}"
  _prune
  _assert_removed
  assert_success
}

@test "project prune explains a nonempty relative checkout label in both modes (base#1598)" {
  _image alice/relative:devel relative/path
  _prune --dry-run
  _assert_retained alice/relative:devel 'relative|absolute|invalid|path|label'
  _prune
  _assert_retained alice/relative:devel 'relative|absolute|invalid|path|label'
}

@test "project prune keeps the image an earlier record claims after the image name is cleared (base#1598)" {
  _gone_image earlier
  local _repo="${REF%:*}"
  printf 'DOCKER_HUB_USER=alice\nIMAGE_NAME=%s\n' "${_repo#*/}" > "${RUNNER}/.env.generated"
  _build "${RUNNER}"
  printf 'DOCKER_HUB_USER=alice\nIMAGE_NAME=""\n' > "${RUNNER}/.env.generated"
  export IMAGE_NAME=caller
  _prune --dry-run
  _assert_removed
  assert_success
  refute_output --partial "${REF}"
  _prune
  _assert_removed
  assert_success
}

@test "project prune protects the local image name when the owner is cleared despite caller value (base#1598)" {
  local _path="${WS}/ownerless" _name _ref _opt
  _name="isaac-ownerless-$(_hash8 "${_path}")"
  _ref="local/${_name}:devel"
  _checkout "${_path}" "${_name}"
  printf 'DOCKER_HUB_USER=\nIMAGE_NAME=%s\n' "${_name}" > "${_path}/.env.generated"
  _build "${_path}"
  rm -rf "${_path}"
  _image "${_ref}" "${_path}"
  printf 'DOCKER_HUB_USER=""\nIMAGE_NAME=%s\n' "${_name}" > "${RUNNER}/.env.generated"
  export DOCKER_HUB_USER=alice
  for _opt in --dry-run ''; do
    _prune ${_opt:+"${_opt}"}
    _assert_removed
    assert_success
    refute_output --partial "${_ref}"
  done
}

@test "project preview stops on malformed settings before naming any image (base#1598)" {
  _gone_image unparsed
  printf 'broken line\n' >> "${RUNNER}/.env.generated"
  export LOG_FORMAT=json
  _prune --dry-run
  _assert_removed
  assert_failure
  assert_output --partial env_line_invalid
  refute_output --partial "${REF}"
}

@test "project prune explains a checkout path that is now a broken link (base#1598)" {
  local _opt
  _gone_image replaced
  ln -s "${TEMP_DIR}/detached/replaced" "${GONE}"
  for _opt in --dry-run ''; do
    _prune ${_opt:+"${_opt}"}
    _assert_retained "${REF}" 'link|target|cannot (confirm|resolve|tell)|not .*confirm'
  done
}

@test "automatic prune exports generated settings to hooks while keeping caller mode and grace (base#1598)" {
  _gone_image product
  local _product="${REF}"
  _gone_smoke 28800
  export BASE_RECLAIM_AUTO=true BASE_RECLAIM_GRACE=12h
  unset DOCKER_HOST
  printf '%s\n' BASE_RECLAIM_AUTO=false BASE_RECLAIM_GRACE=1s DOCKER_HOST=unix:///configured.sock >> "${RUNNER}/.env.generated"
  mkdir -p "${RUNNER}/script/hooks/post"
  cat > "${RUNNER}/script/hooks/post/prune.sh" <<'HOOK'
#!/usr/bin/env bash
printf '%s %s %s\n' "${DOCKER_HOST:-unset}" "${BASE_RECLAIM_AUTO:-unset}" "${BASE_RECLAIM_GRACE:-unset}" > "${DOCKER_DB}/settings"
HOOK
  chmod +x "${RUNNER}/script/hooks/post/prune.sh"
  _prune
  _assert_removed
  assert_success
  refute_output --partial "${_product}"
  assert_equal "$(cat "${DOCKER_DB}/settings")" 'unix:///configured.sock true 12h'
}

@test "manual prune exports generated settings but keeps the default mode and grace and its own count (base#1598)" {
  _gone_image plain isaac-plain
  local _listed="${REF}"
  _gone_smoke 600
  _image test-tools:0123456789ab - 60
  unset BASE_RECLAIM_AUTO BASE_RECLAIM_GRACE DOCKER_HOST
  printf '%s\n' BASE_RECLAIM_AUTO=true BASE_RECLAIM_GRACE=1s KEEP_OVERRIDE=0 DOCKER_HOST=unix:///configured.sock >> "${RUNNER}/.env.generated"
  mkdir -p "${RUNNER}/script/hooks/post"
  cat > "${RUNNER}/script/hooks/post/prune.sh" <<'HOOK'
#!/usr/bin/env bash
printf '%s %s %s\n' "${DOCKER_HOST:-unset}" "${BASE_RECLAIM_AUTO:-unset}" "${BASE_RECLAIM_GRACE:-unset}" > "${DOCKER_DB}/settings"
HOOK
  chmod +x "${RUNNER}/script/hooks/post/prune.sh"
  _prune --tool-tags --keep 1
  _assert_removed
  assert_success
  _assert_line_has "docker rmi ${_listed}"
  assert_equal "$(cat "${DOCKER_DB}/settings")" 'unix:///configured.sock unset unset'
}

@test "the image sweep refuses an empty grace and keeps a recent smoke image (base#1598)" {
  _gone_smoke 60
  run bash -c 'source /source/dist/script/docker/lib/project_reclaim.sh; _reclaim_orphan_images ""'
  _assert_removed
  assert_failure
}
