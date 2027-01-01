#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/wrapper_env_clash_helper"

@test "build.sh exports NO_CACHE with spaces intact to Compose (#3140)" {
  seed_env 'NO_CACHE=release\ candidate'
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  refute_docker_ran '.* --no-cache'
  run grep -xF 'NO_CACHE=release candidate' "${COMPOSE_ENV_LOG}"
  assert_success
}

@test "build.sh expands later assignments using the empty NO_CACHE setting (#3140)" {
  seed_env 'NO_CACHE=' 'CLASH_DEFAULT=${NO_CACHE:-fallback}' 'CLASH_ALT=${NO_CACHE:+yes}'
  run_wrapper build
  assert_success
  run grep -E '^CLASH_(DEFAULT|ALT)=' "${COMPOSE_ENV_LOG}"
  assert_success
  assert_line 'CLASH_DEFAULT=fallback'
  assert_line 'CLASH_ALT='
}

@test "build.sh test passes TARGET=devel to the pre hook and builds test (#3140)" {
  seed_env 'TARGET=devel'
  write_script "${SANDBOX}/script/hooks/pre/build.sh" \
    'echo "pre TARGET=${TARGET-unset}" >> "${HOOK_LOG}"'
  printf '%s\n' 'if [[ "$1" == compose ]]; then echo "#1 DONE 0.1s"; fi' >> "${MOCK_DIR}/docker"
  run_wrapper build test
  assert_success
  assert_docker_ran 'compose .* build .*test'
  assert_equal "$(< "${HOOK_LOG}")" 'pre TARGET=devel'$'\n''post build'
}

@test "build.sh -v keeps BUILDKIT_PROGRESS=plain exported to Compose (#3140)" {
  seed_env 'BUILDKIT_PROGRESS=plain'
  run_wrapper build -v
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep -xF 'BUILDKIT_PROGRESS=plain' "${COMPOSE_ENV_LOG}"
  assert_success
}

@test "every Compose call of build, run, exec and stop gets DRY_RUN with its space and backslash (#3140)" {
  local _wrapper _calls _seen _missing=""
  seed_env 'DRY_RUN=release\ candidate\\1'
  for _wrapper in build run "run -d" "exec ls" stop; do
    : > "${COMPOSE_ENV_LOG}"
    [[ "${_wrapper}" != exec* ]] || SERVICE_RUNNING=true
    # shellcheck disable=SC2086
    run_wrapper ${_wrapper}
    assert_success
    _calls="$(grep -cxF '[compose call]' "${COMPOSE_ENV_LOG}" || true)"
    _seen="$(grep -cxF 'DRY_RUN=release candidate\1' "${COMPOSE_ENV_LOG}" || true)"
    [[ "${_calls}" -gt 0 && "${_seen}" == "${_calls}" ]] \
      || _missing+="[${_wrapper}: ${_seen} of ${_calls}]"
  done
  assert_equal "${_missing}" ""
}

@test "hooks started after .env.generated is loaded get its DRY_RUN in every wrapper (#3140)" {
  local _wrapper _kind _expected=""
  seed_env 'DRY_RUN=release\ candidate'
  for _wrapper in build run exec stop prune; do
    for _kind in pre post; do
      [[ "${_kind} ${_wrapper}" != "pre prune" ]] || continue
      write_script "${SANDBOX}/script/hooks/${_kind}/${_wrapper}.sh" \
        "echo \"${_kind} ${_wrapper} \${DRY_RUN-unset}\" >> \"\${HOOK_LOG}\""
      _expected+="${_kind} ${_wrapper} release candidate"$'\n'
    done
  done
  rm "${SANDBOX}/script/hooks/pre/prune.sh"
  for _wrapper in build run "exec ls" stop "prune -y --worktree-orphans"; do
    [[ "${_wrapper}" != exec* ]] || SERVICE_RUNNING=true
    # shellcheck disable=SC2086
    run_wrapper ${_wrapper}
    assert_success
  done
  assert_equal "$(< "${HOOK_LOG}")" "${_expected%$'\n'}"
}

@test "build.sh stops on pre hook exit 42 in a project path containing = (#3140)" {
  mv "${SANDBOX}" "${SANDBOX}=project"
  SANDBOX+="=project"
  seed_env 'TARGET=devel'
  write_script "${SANDBOX}/script/hooks/pre/build.sh" 'echo pre >> "${HOOK_LOG}"
exit 42'
  run_wrapper build
  assert_equal "${status}" 42
  assert_equal "$(< "${HOOK_LOG}")" pre
  refute_docker_ran 'compose .* build '
}

@test "build.sh test overrides BUILDKIT_PROGRESS=quiet with plain for Compose (#3140)" {
  seed_env 'BUILDKIT_PROGRESS=quiet'
  printf '%s\n' 'if [[ "$1" == compose && " $* " == *" build "* ]]; then
  echo "${BUILDKIT_PROGRESS-unset}" > "${BATS_TEST_TMPDIR}/progress"
  echo "#1 DONE 0.1s"
fi' >> "${MOCK_DIR}/docker"
  run_wrapper build test
  assert_success
  assert_docker_ran 'compose .* build .*test'
  assert_equal "$(< "${BATS_TEST_TMPDIR}/progress")" plain
}

@test "run.sh --build passes TARGET=devel to build.sh test (#3140)" {
  seed_env 'TARGET=devel'
  write_script "${SANDBOX}/script/build.sh" \
    'echo "$1 TARGET=${TARGET-unset}" >> "${BATS_TEST_TMPDIR}/build.log"'
  run_wrapper run --build
  assert_success
  assert_equal "$(< "${BATS_TEST_TMPDIR}/build.log")" 'test TARGET=devel'
}

@test "run.sh passes TARGET=devel to build.sh when the image is missing (#3140)" {
  seed_env 'TARGET=devel'
  write_script "${SANDBOX}/script/build.sh" \
    'echo "$1 TARGET=${TARGET-unset}" >> "${BATS_TEST_TMPDIR}/build.log"'
  printf '%s\n' 'if [[ "$1 ${2-}" == "image inspect" ]]; then
  [[ -s "${BATS_TEST_TMPDIR}/build.log" ]] || exit 1
fi' >> "${MOCK_DIR}/docker"
  run_wrapper run
  assert_success
  assert_equal "$(< "${BATS_TEST_TMPDIR}/build.log")" 'devel TARGET=devel'
}

@test "build.sh passes the FILE_PATH setting to the pre hook in a project path containing = (#3140)" {
  mv "${SANDBOX}" "${SANDBOX}=project"
  SANDBOX+="=project"
  seed_env 'FILE_PATH=/opt/app'
  write_script "${SANDBOX}/script/hooks/pre/build.sh" \
    'echo "pre FILE_PATH=${FILE_PATH-unset}" >> "${HOOK_LOG}"'
  run_wrapper build
  assert_success
  assert_equal "$(< "${HOOK_LOG}")" 'pre FILE_PATH=/opt/app'$'\n''post build'
}

@test "build.sh passes NO_CACHE=release to the caller-exported docker function for Compose (#3140)" {
  seed_env 'NO_CACHE=release'
  docker() {
    if [[ "$1" == compose && " $* " == *" build "* ]]; then
      echo "NO_CACHE=${NO_CACHE-unset}" >> "${BATS_TEST_TMPDIR}/caller.log"
    fi
    command docker "$@"
  }
  export -f docker
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  assert_equal "$(< "${BATS_TEST_TMPDIR}/caller.log")" 'NO_CACHE=release'
}

@test "build.sh propagates a failed pipeline in the caller-exported docker function (#3140)" {
  seed_env 'NO_CACHE=release'
  docker() {
    if [[ "$1" == compose && " $* " == *" build "* ]]; then
      echo build >> "${BATS_TEST_TMPDIR}/caller.log"
      (exit 42) | cat
    else
      command docker "$@"
    fi
  }
  export -f docker
  run_wrapper build
  assert_equal "$(< "${BATS_TEST_TMPDIR}/caller.log")" build
  assert_equal "${status}" 42
}

@test "build.sh runs a pre hook using Bash arrays without a shebang (#3140)" {
  seed_env 'TARGET=devel'
  printf '%s\n' 'words=(pre array)' 'echo "${words[*]}" >> "${HOOK_LOG}"' \
    > "${SANDBOX}/script/hooks/pre/build.sh"
  run_wrapper build
  assert_success
  assert_equal "$(< "${HOOK_LOG}")" 'pre array'$'\n''post build'
}

@test "build.sh passes build args named _child_key, _child_args and _le_wrapper to Compose next to TARGET (#3140)" {
  seed_env 'TARGET=runtime' '_child_key=alpha' '_child_args=beta' '_le_wrapper=gamma'
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep -E '^(TARGET|_child_key|_child_args|_le_wrapper)=' "${COMPOSE_ENV_LOG}"
  assert_equal "$(sort <<< "${output}")" \
    "$(printf '%s\n' TARGET=runtime _child_key=alpha _child_args=beta _le_wrapper=gamma | sort)"
}

@test "build.sh passes an empty TARGET setting to Compose and builds devel (#3140)" {
  seed_env 'TARGET='
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep '^TARGET=' "${COMPOSE_ENV_LOG}"
  assert_output 'TARGET='
}

@test "build.sh passes a TARGET setting written with export to Compose and builds devel (#3140)" {
  seed_env 'export TARGET=runtime'
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep '^TARGET=' "${COMPOSE_ENV_LOG}"
  assert_output 'TARGET=runtime'
}

@test "build.sh passes the last of two TARGET settings to Compose and builds devel (#3140)" {
  seed_env 'TARGET=runtime' 'CLASH_FIRST=${TARGET}' 'TARGET=staging' 'CLASH_LAST=${TARGET}'
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run grep -E '^(TARGET|CLASH_FIRST|CLASH_LAST)=' "${COMPOSE_ENV_LOG}"
  assert_equal "${#lines[@]}" 3
  assert_line 'TARGET=staging'
  assert_line 'CLASH_FIRST=runtime'
  assert_line 'CLASH_LAST=staging'
}

@test "stop.sh preserves caller _wrapper_child_env for the pre hook without .env.generated (#3140)" {
  [[ ! -e "${SANDBOX}/.env.generated" ]]
  export PROJECT_NAME=mockproj
  export _wrapper_child_env=caller
  write_script "${SANDBOX}/script/hooks/pre/stop.sh" \
    'echo "pre ${_wrapper_child_env-unset}" >> "${HOOK_LOG}"'
  run_wrapper stop
  assert_success
  assert_equal "$(< "${HOOK_LOG}")" 'pre caller'$'\n''post stop'
}
