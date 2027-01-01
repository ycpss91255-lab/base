#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/wrapper_env_clash_helper"

@test "build.sh --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  seed_env "DRY_RUN=false"
  run_wrapper build --dry-run
  assert_success
  assert_output --regexp '\[dry-run\] docker compose .* build .*devel'
  assert_nothing_changed
}

@test "run.sh --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  seed_env "DRY_RUN=false"
  run_wrapper run --dry-run
  assert_success
  assert_output --regexp '\[dry-run\] docker compose .* up -d devel'
  assert_nothing_changed
}

@test "run.sh -d --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  seed_env "DRY_RUN=false"
  run_wrapper run -d --dry-run
  assert_success
  assert_output --regexp '\[dry-run\] docker compose .* up -d devel'
  assert_nothing_changed
}

@test "exec.sh --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  export SERVICE_RUNNING=true
  seed_env "DRY_RUN=false"
  run_wrapper exec --dry-run ls
  assert_success
  assert_output --regexp '\[dry-run\] docker compose .* exec devel ls'
  assert_nothing_changed
}

@test "stop.sh --prune --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  seed_env "DRY_RUN=false"
  run_wrapper stop --prune --dry-run
  assert_success
  assert_output --regexp '\[dry-run\] docker compose .* down --remove-orphans'
  assert_output --partial '[dry-run] docker network prune -f'
  assert_output --partial '[dry-run] docker image prune -f'
  assert_nothing_changed
}

@test "prune.sh -y --dry-run changes nothing when .env.generated has DRY_RUN=false (#3140)" {
  seed_env "DRY_RUN=false"
  run_wrapper prune -y --worktree-orphans --dry-run
  assert_success
  assert_output --partial '[dry-run] docker rmi mockuser/app-gone:latest'
  assert_nothing_changed
}

@test "prune.sh --dry-run changes nothing when .env.generated has DRY_RUN=false and ASSUME_YES=true (#3140)" {
  seed_env "DRY_RUN=false" "ASSUME_YES=true"
  run_wrapper prune --worktree-orphans --dry-run
  assert_success
  assert_output --partial '[dry-run] docker rmi mockuser/app-gone:latest'
  assert_nothing_changed
}
