#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/wrapper_env_clash_helper"

@test "build.sh without --dry-run builds when .env.generated has DRY_RUN=true (#3140)" {
  seed_env "DRY_RUN=true"
  run_wrapper build
  assert_success
  assert_docker_ran 'compose .* build .*devel'
  assert_hooks_ran build
  assert_compose_env DRY_RUN true
}

@test "run.sh without --dry-run runs when .env.generated has DRY_RUN=true (#3140)" {
  seed_env "DRY_RUN=true"
  run_wrapper run
  assert_success
  assert_docker_ran 'compose .* up -d devel'
  assert_docker_ran 'compose .* exec devel bash'
  assert_docker_ran 'compose .* down --remove-orphans -t 0'
  assert_hooks_ran run
  assert_compose_env DRY_RUN true
}

@test "run.sh -d without --dry-run runs when .env.generated has DRY_RUN=true (#3140)" {
  seed_env "DRY_RUN=true"
  run_wrapper run -d
  assert_success
  assert_docker_ran 'compose .* up -d devel'
  assert_hooks_ran run
  assert_compose_env DRY_RUN true
}

@test "exec.sh without --dry-run execs when .env.generated has DRY_RUN=true (#3140)" {
  export SERVICE_RUNNING=true
  seed_env "DRY_RUN=true"
  run_wrapper exec ls
  assert_success
  assert_docker_ran 'compose .* exec devel ls'
  assert_hooks_ran exec
  assert_compose_env DRY_RUN true
}

@test "stop.sh --prune without --dry-run stops and prunes when .env.generated has DRY_RUN=true (#3140)" {
  seed_env "DRY_RUN=true"
  run_wrapper stop --prune
  assert_success
  assert_docker_ran 'compose .* down --remove-orphans'
  assert_docker_ran 'network prune -f .*'
  assert_docker_ran 'image prune -f .*'
  assert_hooks_ran stop
  assert_compose_env DRY_RUN true
}

@test "prune.sh -y without --dry-run removes images when .env.generated has DRY_RUN=true (#3140)" {
  seed_env "DRY_RUN=true"
  run_wrapper prune -y --worktree-orphans
  assert_success
  assert_docker_ran 'rmi mockuser/app-gone:latest'
  assert_hooks_ran prune
}
