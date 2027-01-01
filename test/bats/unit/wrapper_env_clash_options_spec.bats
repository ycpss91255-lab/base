#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/wrapper_env_clash_helper"

@test "prune.sh still asks before removing images when .env.generated has ASSUME_YES=true (#3140)" {
  seed_env "ASSUME_YES=true"
  run_wrapper prune --worktree-orphans
  assert_failure 1
  assert_output --partial 'remove 1 image(s)? [y/N]'
  refute_docker_ran 'rmi '
}

@test "prune.sh -y does not ask when .env.generated has ASSUME_YES=false (#3140)" {
  seed_env "ASSUME_YES=false"
  run_wrapper prune -y --worktree-orphans
  assert_success
  assert_docker_ran 'rmi mockuser/app-gone:latest'
}

@test "prune.sh keeps its own owner when .env.generated has OWNER_OVERRIDE (#3140)" {
  seed_env "OWNER_OVERRIDE=someone"
  run_wrapper prune --worktree-orphans --dry-run
  assert_success
  assert_output --partial '[dry-run] docker rmi mockuser/app-gone:latest'
}

@test "stop.sh does not prune when .env.generated has DO_PRUNE=true (#3140)" {
  seed_env "DO_PRUNE=true"
  run_wrapper stop
  assert_success
  assert_docker_ran 'compose .* down --remove-orphans'
  refute_docker_ran '(network|image) prune'
  assert_compose_env DO_PRUNE true
}

@test "stop.sh --prune prunes when .env.generated has DO_PRUNE=false (#3140)" {
  seed_env "DO_PRUNE=false"
  run_wrapper stop --prune
  assert_success
  assert_docker_ran 'network prune -f .*'
  assert_docker_ran 'image prune -f .*'
  assert_compose_env DO_PRUNE false
}

@test "stop.sh passes no extra down arguments when .env.generated has PASSTHROUGH (#3140)" {
  seed_env "PASSTHROUGH=-v"
  run_wrapper stop
  assert_success
  assert_docker_ran 'compose .* down --remove-orphans'
}

@test "stop.sh does not list containers when .env.generated has VERBOSE=true (#3140)" {
  seed_env "VERBOSE=true"
  run_wrapper stop --dry-run
  assert_success
  refute_output --partial 'No containers found for project'
}

@test "build.sh builds the requested target when .env.generated has TARGET=devel (#3140)" {
  seed_env "TARGET=devel"
  run_wrapper build runtime
  assert_success
  assert_docker_ran 'compose .* build .*runtime'
  assert_compose_env TARGET devel
}

@test "run.sh runs the requested target when .env.generated has TARGET=devel (#3140)" {
  seed_env "TARGET=devel"
  run_wrapper run -d -t runtime
  assert_success
  assert_docker_ran 'compose .* up -d runtime'
  assert_compose_env TARGET devel
}

@test "exec.sh enters the requested target when .env.generated has TARGET=devel (#3140)" {
  export SERVICE_RUNNING=true
  seed_env "TARGET=devel"
  run_wrapper exec -t runtime ls
  assert_success
  assert_docker_ran 'compose .* exec runtime ls'
  assert_compose_env TARGET devel
}

@test "build.sh, run.sh and exec.sh keep the default target when .env.generated has TARGET=runtime (#3140)" {
  export SERVICE_RUNNING=true
  seed_env "TARGET=runtime"
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  run_wrapper run -d
  assert_success
  assert_docker_ran 'compose .* up -d devel'
  run_wrapper exec ls
  assert_success
  assert_docker_ran 'compose .* exec devel ls'
  assert_compose_env TARGET runtime
}

@test "build.sh uses the cache when .env.generated has NO_CACHE=true (#3140)" {
  seed_env "NO_CACHE=true"
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  refute_docker_ran '.* --no-cache'
  assert_compose_env NO_CACHE true
}

@test "build.sh --no-cache skips the cache when .env.generated has NO_CACHE=false (#3140)" {
  seed_env "NO_CACHE=false"
  run_wrapper build --no-cache
  assert_success
  assert_docker_ran 'compose .* build --no-cache .*devel'
  assert_compose_env NO_CACHE false
}

@test "build.sh removes the replaced image when .env.generated has NO_PRUNE=true (#3140)" {
  seed_env "NO_PRUNE=true"
  run_wrapper build --dry-run
  assert_success
  assert_output --partial '[dry-run] docker rmi <old-id-of mockuser/mockimg:devel if displaced>'
}

@test "build.sh --no-prune keeps the replaced image when .env.generated has NO_PRUNE=false (#3140)" {
  seed_env "NO_PRUNE=false"
  run_wrapper build --no-prune --dry-run
  assert_success
  refute_output --partial 'docker rmi'
}

@test "build.sh keeps the test-tools image when .env.generated has CLEAN_TOOLS=true (#3140)" {
  seed_env "CLEAN_TOOLS=true"
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  refute_docker_ran 'rmi '
  assert_compose_env CLEAN_TOOLS true
}

@test "build.sh --clean-tools removes the test-tools image when .env.generated has CLEAN_TOOLS=false (#3140)" {
  seed_env "CLEAN_TOOLS=false"
  run_wrapper build --clean-tools
  assert_success
  assert_docker_ran 'rmi test-tools:v9.9.9-test'
  assert_compose_env CLEAN_TOOLS false
}

@test "run.sh -d stays in the background when .env.generated has DETACH=false (#3140)" {
  seed_env "DETACH=false"
  run_wrapper run -d
  assert_success
  assert_docker_ran 'compose .* up -d devel'
  refute_docker_ran 'compose .* exec '
  assert_compose_env DETACH false
}

@test "run.sh stays in the foreground when .env.generated has DETACH=true (#3140)" {
  seed_env "DETACH=true"
  run_wrapper run
  assert_success
  assert_docker_ran 'compose .* exec devel bash'
  assert_docker_ran 'compose .* down --remove-orphans -t 0'
  assert_compose_env DETACH true
}

@test "run.sh removes the container on exit when .env.generated has NO_RM=true (#3140)" {
  seed_env "NO_RM=true"
  run_wrapper run
  assert_success
  assert_docker_ran 'compose .* down --remove-orphans -t 0'
  assert_hooks_ran run
  assert_compose_env NO_RM true
}

@test "run.sh --no-rm keeps the container when .env.generated has NO_RM=false (#3140)" {
  seed_env "NO_RM=false"
  run_wrapper run --no-rm
  assert_success
  assert_docker_ran 'compose .* exec devel bash'
  refute_docker_ran 'compose .* down '
  assert_compose_env NO_RM false
}

@test "run.sh runs build.sh test only when --build is given, whatever PRE_BUILD .env.generated has (#3140)" {
  export BUILD_LOG="${BATS_TEST_TMPDIR}/build.log"
  : > "${BUILD_LOG}"
  rm "${SANDBOX}/build.sh"
  write_script "${SANDBOX}/build.sh" 'echo "build.sh $*" >> "${BUILD_LOG}"'
  seed_env "PRE_BUILD=true"
  run_wrapper run -d
  assert_success
  assert_equal "$(< "${BUILD_LOG}")" ""
  assert_compose_env PRE_BUILD true
  : > "${COMPOSE_ENV_LOG}"
  seed_env "PRE_BUILD=false"
  run_wrapper run -d --build
  assert_success
  assert_equal "$(< "${BUILD_LOG}")" "build.sh test"
  assert_compose_env PRE_BUILD false
}

@test "run.sh opens bash when .env.generated has CMD_ARGS (#3140)" {
  seed_env "CMD_ARGS=reboot"
  run_wrapper run
  assert_success
  assert_docker_ran 'compose .* exec devel bash'
}

@test "every wrapper keeps the -C directory when .env.generated has FILE_PATH (#3140)" {
  export SERVICE_RUNNING=true
  local _wrapper _args
  seed_env "FILE_PATH=/opt/app"
  while read -r _wrapper _args; do
    : > "${DOCKER_LOG}"
    : > "${COMPOSE_ENV_LOG}"
    # shellcheck disable=SC2086
    run bash "/source/dist/script/docker/wrapper/${_wrapper}.sh" -C "${SANDBOX}" ${_args} < /dev/null
    assert_success
    if [[ "${_wrapper}" == prune ]]; then
      assert_docker_ran 'rmi mockuser/app-gone:latest'
    else
      assert_docker_ran "compose .*-f ${SANDBOX}/compose.yaml --env-file ${SANDBOX}/.env.generated .*"
      assert_compose_env FILE_PATH /opt/app
    fi
  done <<'EOF'
build
run -d
exec ls
stop
prune -y --worktree-orphans
EOF
}

@test "exec.sh --lang keeps the requested language when .env.generated has _LANG (#3140)" {
  seed_env "_LANG=en"
  run_wrapper exec --lang zh-TW ls
  assert_failure 1
  assert_output --partial "服務 'devel'（專案 'mockproj'）未在執行中。"
}

@test "docker compose sees the configured value over the caller's for names the wrappers use (#3140)" {
  export SERVICE_RUNNING=true
  local _name _wrapper
  local -a _names=(DRY_RUN RUN_SETUP TARGET ASSUME_YES DO_PRUNE NO_CACHE NO_PRUNE
    CLEAN_TOOLS NO_RM PRE_BUILD VERBOSE)
  for _name in "${_names[@]}"; do
    export "${_name}=ambient"
  done
  seed_env "${_names[@]/%/=configured}"
  for _wrapper in build "run -d" "exec ls" stop; do
    : > "${COMPOSE_ENV_LOG}"
    # shellcheck disable=SC2086
    run_wrapper ${_wrapper}
    assert_success
    for _name in "${_names[@]}"; do
      assert_compose_env "${_name}" configured
    done
  done
}

@test "values the wrappers read from .env.generated win over the caller's environment (#3140)" {
  export IMAGE_NAME=ambient DOCKER_HUB_USER=ambient WS_PATH=/ambient PROJECT_NAME=ambient
  export BUILD_NETWORK=ambient TARGET_ARCH=ambient FOO=ambient
  seed_env "BUILD_NETWORK=host" "TARGET_ARCH=arm64" "FOO=bar"
  run_wrapper build
  assert_success
  assert_docker_ran 'build --build-arg TARGETARCH=arm64 --network host .*'
  assert_docker_ran 'image inspect .* mockuser/mockimg:devel'
  assert_docker_ran 'compose -p mockproj .* build .*devel'
  run grep -xF 'FOO=bar' "${COMPOSE_ENV_LOG}"
  assert_success
  run_wrapper prune --worktree-orphans --dry-run
  assert_success
  assert_output --partial "owner=mockuser, workspace=${WORKSPACE}"
}
