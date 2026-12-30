#!/usr/bin/env bats

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  source /source/dist/script/docker/lib/_lib.sh
  _die() { local event="$1"; shift; _log_err ci "$event" "display=$*"; return 1; }
  local driver=/source/script/test/drivers/workflow_concurrency.sh
  if [[ -f "$driver" ]]; then
    source "$driver"
  fi
  REPO_ROOT="$BATS_TEST_TMPDIR"
  WF_DIR="$REPO_ROOT/.github/workflows"
  mkdir -p "$WF_DIR"
}

_check() {
  set -u
  _run_workflow_concurrency
}

_clean() {
  run _check
  assert_success
  assert_output --partial "clean"
}

_collision() {
  run _check
  assert_failure
  assert_output --partial "$1"
  assert_output --partial "$2"
}

@test "workflow-concurrency: renaming CI collides with release-test-tools regardless of case" {
  cp -R /source/.github/workflows/. "$WF_DIR/"
  sed 's/^name: CI$/name: Release-Test-Tools/' /source/.github/workflows/self-test.yaml > "$WF_DIR/self-test.yaml"
  _collision self-test.yaml release-test-tools.yaml
}

@test "workflow-concurrency: current workflows have distinct prefixes" {
  cp -R /source/.github/workflows/. "$WF_DIR/"
  _clean
}

@test "workflow-concurrency: overlapping prefixes and repeated groups within one file pass" {
  cat > "$WF_DIR/a.yaml" <<'YAML'
concurrency: ci-${{ github.ref }}
jobs:
  build:
    concurrency:
      group: ci-${{ github.ref }}
YAML
  echo 'concurrency: ci-release-${{ github.ref }}' > "$WF_DIR/b.yaml"
  _clean
}

@test "workflow-concurrency: quoted job group matches a single-line yml value with comments" {
  cat > "$WF_DIR/a.yaml" <<'YAML'
jobs:
  build:
    concurrency:
      group: "Push-${{ github.sha }}" # per commit
YAML
  echo "concurrency: 'push-' # fixed" > "$WF_DIR/b.yml"
  _collision a.yaml b.yml
}

@test "workflow-concurrency: unnamed workflow uses its repository path" {
  echo 'concurrency: ${{ github.workflow }}' > "$WF_DIR/a.yml"
  echo 'concurrency: .github/workflows/a.yml' > "$WF_DIR/b.yaml"
  _collision a.yml b.yaml
}

@test "workflow-concurrency: a quoted workflow name expands without its quotes or comment" {
  cat > "$WF_DIR/a.yaml" <<'YAML'
name: "Deploy" # production
concurrency: ${{ github.workflow }}-${{ github.ref }}
YAML
  echo 'concurrency: deploy-${{ github.sha }}' > "$WF_DIR/b.yaml"
  _collision a.yaml b.yaml
}

@test "workflow-concurrency: comments, run bodies and step inputs do not define groups" {
  echo 'concurrency: shared' > "$WF_DIR/a.yaml"
  cat > "$WF_DIR/b.yaml" <<'YAML'
# concurrency: shared
jobs:
  build:
    steps:
      - run: |
          concurrency: shared
      - uses: example/action@v1
        with:
          concurrency: shared
YAML
  _clean
}

_invalid() {
  printf '%s\n' "$1" > "$WF_DIR/bad.yaml"
  run _check
  assert_failure
  assert_output --partial "bad.yaml"
  assert_output --regexp "$2"
}

@test "workflow-concurrency: a leading expression leaves no prefix" {
  _invalid 'concurrency: ${{ github.ref }}' 'prefix|empty'
}

@test "workflow-concurrency: flow mappings and block scalars fail explicitly" {
  _invalid 'concurrency: {group: ci}' 'unsupported|flow|mapping'
  _invalid $'concurrency:\n  group: >-\n    ci' 'unsupported|block|scalar'
}

_shared_variant() {
  echo 'concurrency: shared' > "$WF_DIR/a.yaml"
  printf '%s\n' "$@" > "$WF_DIR/variant.yml"
  run _check
  assert_failure
  assert_output --partial "variant.yml"
}

@test "workflow-concurrency: quoted concurrency key cannot hide a shared group" {
  _shared_variant '"concurrency": shared'
}

@test "workflow-concurrency: quoted jobs key cannot hide a shared group" {
  _shared_variant '"jobs":' '  build:' '    concurrency: shared'
}

@test "workflow-concurrency: space before the colon cannot hide a shared group" {
  _shared_variant 'concurrency : shared'
}

@test "workflow-concurrency: flow job cannot hide a shared group" {
  _shared_variant 'jobs:' '  build: {runs-on: ubuntu-latest, concurrency: shared}'
}

@test "workflow-concurrency: flow jobs mapping cannot hide a shared group" {
  _shared_variant 'jobs: {build: {runs-on: ubuntu-latest, concurrency: shared}}'
}

@test "workflow-concurrency: job concurrency key spelling cannot hide a shared group" {
  _shared_variant 'jobs:' '  build:' "    'concurrency': shared"
  _shared_variant 'jobs:' '  build:' '    concurrency : shared'
}

@test "workflow-concurrency: explicit key cannot hide a shared group" {
  _shared_variant '? concurrency' ': shared'
}

@test "workflow-concurrency: multi-line and whole-file flow mappings cannot hide a shared group" {
  _shared_variant 'jobs:' '  build: {' '    concurrency: shared }'
  _shared_variant '{concurrency: shared}'
}

@test "workflow-concurrency: quoted keys and flow mappings inside steps do not define groups" {
  echo 'concurrency: shared' > "$WF_DIR/a.yaml"
  cat > "$WF_DIR/b.yaml" <<'YAML'
jobs:
  build:
    steps:
      - {uses: example/action@v1, with: {concurrency: shared}}
      - uses: example/action@v1
        with:
          "concurrency": shared
      - run: |
          "concurrency": shared
          concurrency : shared
YAML
  _clean
}

@test "workflow-concurrency: continued or escaped group values cannot hide a shared group" {
  echo 'concurrency: sha red' > "$WF_DIR/c.yaml"
  _shared_variant 'concurrency:' '  group: sha' '    red'
  _shared_variant 'concurrency: "sha\x72ed"'
}

@test "workflow-concurrency: workflow name spelling cannot hide a shared group" {
  echo 'concurrency: sha red' > "$WF_DIR/c.yaml"
  _shared_variant '"name": Shared' 'concurrency: ${{ github.workflow }}'
  _shared_variant 'name : Shared' 'concurrency: ${{ github.workflow }}'
  _shared_variant 'name: Sha' '  red' 'concurrency: ${{ github.workflow }}'
}

@test "workflow-concurrency: missing group fails explicitly" {
  _invalid $'concurrency:\n  cancel-in-progress: true' 'group'
}

@test "workflow-concurrency: job groups that cannot be judged fail explicitly" {
  _invalid $'jobs:\n  build:\n    concurrency: {group: ci}' 'unsupported|flow|mapping'
  _invalid $'jobs:\n  build:\n    concurrency:\n      cancel-in-progress: true' 'group'
  _invalid $'jobs:\n  build:\n    concurrency: ${{ github.ref }}' 'prefix|empty'
}

@test "workflow-concurrency: an empty directory fails explicitly" {
  run _check
  assert_failure
  assert_output --partial "no workflow files"
}

_shared_pair() {
  echo 'concurrency: shared' > "$WF_DIR/a.yaml"
  echo 'concurrency: shared' > "$WF_DIR/b.yml"
}

@test "workflow-concurrency: justified sharing works in either order" {
  _shared_pair
  _WORKFLOW_CONCURRENCY_SHARED=('a.yaml|b.yml|same deployment')
  _clean
  _WORKFLOW_CONCURRENCY_SHARED=('b.yml|a.yaml|same deployment')
  _clean
}

@test "workflow-concurrency: whitespace cannot justify sharing" {
  _shared_pair
  _WORKFLOW_CONCURRENCY_SHARED=('a.yaml|b.yml|   ')
  run _check
  assert_failure
  assert_output --regexp 'reason|justification|blank'
}

@test "workflow-concurrency: three files require all three exceptions" {
  _shared_pair
  echo 'concurrency: shared' > "$WF_DIR/c.yaml"
  _WORKFLOW_CONCURRENCY_SHARED=('a.yaml|b.yml|deploy' 'c.yaml|a.yaml|deploy')
  _collision b.yml c.yaml
  _WORKFLOW_CONCURRENCY_SHARED+=('b.yml|c.yaml|deploy')
  _clean
}

@test "workflow-concurrency: lint table includes the tool" {
  local runner=/source/script/test/test.sh
  assert_spec_subject "$runner" "the lint tool table"
  run awk '/^readonly _LINT_TOOLS=\(/ {inside=1; next}
    inside && /^\)/ {exit}
    inside {sub(/#.*/, ""); print $1}' "$runner"
  assert_success
  assert_line workflow-concurrency
}

@test "workflow-concurrency: exactly one lint-static group runs the tool" {
  local workflow=/source/.github/workflows/self-test.yaml
  assert_spec_subject "$workflow" "the lint-static matrix"
  run lint_group_hits workflow-concurrency "$workflow"
  assert_success
  assert_output 1
}

@test "workflow-concurrency: failure event is registered" {
  run grep -qx ci_workflow_concurrency /source/dist/script/docker/lib/log-events.txt
  assert_success
}

@test "workflow-concurrency: dispatcher calls the driver by name" {
  local runner=/source/script/test/test.sh
  assert_spec_subject "$runner" "the lint dispatcher"
  run grep -Eq '^[[:space:]]*workflow-concurrency\)[[:space:]]*_run_workflow_concurrency' "$runner"
  assert_success
}

@test "workflow-concurrency: each standalone flag runs only this driver" {
  local args
  for args in "--lint --workflow-concurrency" "--workflow-concurrency-only"; do
    run bash -c '
      source /source/script/test/test.sh
      for f in $(declare -f _run_lint_tool | grep -oE "\b_run_[a-z_]+" | sort -u | grep -vx _run_lint_tool); do
        eval "${f}() { echo CALLED:${f}; }"
      done
      _run_via_compose() { main --ci; }
      unset GITHUB_ACTIONS
      main '"$args"'
    '
    assert_success
    assert_output "CALLED:_run_workflow_concurrency"
  done
}
