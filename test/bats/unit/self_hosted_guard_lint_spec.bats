#!/usr/bin/env bats
#
# Unit tests for script/test/drivers/self_hosted_guard.sh -- the "a job
# that can land on a self-hosted runner must be guarded to same-repository
# events" lint.
#
# The org registers a self-hosted runner at ORG level, in the Default
# runner group, visibility `all`, `allows_public_repositories: true`, on a
# workstation shared with unrelated tenants. This repo is public. So a
# fork PR whose workflow reaches that machine is arbitrary code execution
# on hardware -- a different question from secrets, which fork PRs already
# cannot read.
#
# What is under test is NOT "does today's tree carry the condition" (a
# hand-applied `if:` on today's jobs decays at job N+1). It is the
# ELIGIBILITY RULE, which is what makes the requirement mechanical:
#
#   A job is self-hosted-eligible unless the lint can PROVE every label
#   its `runs-on` resolves to is a reserved GitHub-hosted label
#   (ubuntu-* / windows-* / macos-*, which GitHub will not let a
#   self-hosted runner claim). Unproven defaults to eligible.
#
# So the cases below are mostly "a NEW job spelled this way, with no
# guard, fails" -- the regression that a hand-maintained roster cannot
# catch. Detection runs against a controlled temp REPO_ROOT so the spec is
# independent of the live tree; the last section drives the REAL tree to
# prove today's workflows pass, and pins the three jobs that are eligible
# today. Shape mirrors i18n_orphan_lint_spec.bats /
# early_close_reader_lint_spec.bats.

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  # Source the driver in isolation (not test.sh, which makes REPO_ROOT
  # readonly). The driver references the REPO_ROOT global + _die; provide
  # both so the function runs against a controlled scratch tree.
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/_lib.sh
  _die() { local _ev="${1}"; shift; _log_err ci "${_ev}" "display=$*"; return 1; }
  # shellcheck disable=SC1091
  source /source/script/test/drivers/self_hosted_guard.sh

  SCRATCH="$(mktemp -d)"
  mkdir -p "${SCRATCH}/.github/workflows"
  REPO_ROOT="${SCRATCH}"
}

teardown() {
  [[ -n "${SCRATCH:-}" ]] && rm -rf "${SCRATCH}"
}

# _workflow <name> <line>... -- create a workflow fixture.
_workflow() {
  local _name="${1}"; shift
  printf '%s\n' "$@" > "${SCRATCH}/.github/workflows/${_name}"
}

# The canonical guard, as the block form a job would paste.
_guard_lines() {
  printf '%s\n' \
    "    if: >-" \
    "      github.event_name != 'pull_request' &&" \
    "      github.event_name != 'merge_group' ||" \
    "      github.event.pull_request.head.repo.full_name == github.repository"
}

# base#2501 (SF#83): the fail-closed condition a job that needs the gate job
# must carry, written from the issue text and not derived from the lint. The
# gate job is `approval`, its classify job is `classify`.
_fail_closed_if() {
  printf '%s\n' \
    "    if: >-" \
    "      !cancelled() &&" \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success')"
}

# A classify job and the gate job that needs it, as a fixture prefix.
_gate_lines() {
  printf '%s\n' \
    '  classify:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: true' \
    '  approval:' \
    '    needs: [classify]' \
    "    if: needs.classify.outputs.approval_required == 'true'" \
    '    environment: self-hosted-approval' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: true'
}

# ════════════════════════════════════════════════════════════════════
# The eligibility rule: a NEW job that can reach a self-hosted runner
# and carries no guard must FAIL
# ════════════════════════════════════════════════════════════════════

@test "self-hosted guard: FAILS on a new job with a literal self-hosted runs-on" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  heavy:' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"self-hosted"* ]]
}

@test "self-hosted guard: FAILS on a new job whose runs-on is a label array" {
  # The real registration shape: the org's runner carries
  # self-hosted,Linux,X64,gpu, and a job targets it by listing labels.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  gpu-build:' \
    '    runs-on: [self-hosted, gpu]' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job gpu-build"* ]]
  [[ "${output}" == *"'self-hosted'"* ]]
}

@test "self-hosted guard: FAILS on the block-sequence runs-on form" {
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  gpu-build:' \
    '    runs-on:' \
    '      - self-hosted' \
    '      - gpu' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job gpu-build"* ]]
}

@test "self-hosted guard: FAILS on a runner GROUP, which has no hosted reading" {
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  grouped:' \
    '    runs-on:' \
    '      group: workstations' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"runner group"* ]]
}

@test "self-hosted guard: FAILS when a literal matrix contributes a non-hosted label" {
  # The likeliest migration shape: an existing platform matrix gains one
  # self-hosted entry. The runs-on line does not change at all, so a
  # roster keyed on job names or on the runs-on text would miss it.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  build:' \
    '    strategy:' \
    '      matrix:' \
    '        include:' \
    '          - platform: linux/amd64' \
    '            runner: ubuntu-latest' \
    '          - platform: linux/arm64' \
    '            runner: self-hosted' \
    '    runs-on: ${{ matrix.runner }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job build"* ]]
  [[ "${output}" == *"'self-hosted'"* ]]
}

@test "self-hosted guard: FAILS when the matrix is computed at runtime (fromJSON)" {
  # Unprovable, therefore eligible. The label set comes from a script the
  # lint does not execute, so no static reading can rule out a
  # self-hosted label appearing there tomorrow.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  build:' \
    '    needs: compute-matrix' \
    '    strategy:' \
    '      matrix: ${{ fromJSON(needs.compute-matrix.outputs.matrix) }}' \
    '    runs-on: ${{ matrix.runner }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"computed at runtime"* ]]
}

@test "self-hosted guard: FAILS when runs-on is a caller-supplied input expression" {
  _workflow "wf.yaml" \
    'on:' \
    '  workflow_call:' \
    'jobs:' \
    '  build:' \
    '    runs-on: ${{ inputs.runner }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"not knowable here"* ]]
}

@test "self-hosted guard: FAILS when runs-on reads a matrix key the job never declares" {
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  build:' \
    '    strategy:' \
    '      matrix:' \
    '        platform: [linux/amd64]' \
    '    runs-on: ${{ matrix.runner }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no literal value"* ]]
}

@test "self-hosted guard: FAILS on a job calling a REMOTE reusable workflow" {
  # The callee picks the machine and the callee is not in this tree, so
  # the caller has to carry the guard. A LOCAL call is exempt (next
  # section) because the callee's own jobs are checked in place.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  delegated:' \
    '    uses: other-org/other-repo/.github/workflows/build.yaml@v1'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"remote reusable workflow"* ]]
}

@test "self-hosted guard: FAILS on a bare hostname label" {
  # Neither self-hosted nor a reserved family: a runner registered under
  # its own hostname is the shape an ad-hoc migration reaches for first.
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  build:' \
    '    runs-on: C01013328' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"C01013328"* ]]
}

# why: base#2501. 失敗訊息要直接給出可貼上的修法（綁定 self-hosted-approval
# environment），而不是只指向文件；沒人能照做的守衛最後會被繞過。
@test "self-hosted guard: names the self-hosted-approval environment to add in the failure message (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  build:' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"environment: self-hosted-approval"* ]]
}

# ════════════════════════════════════════════════════════════════════
# The eligibility rule: what must NOT be flagged
# ════════════════════════════════════════════════════════════════════

@test "self-hosted guard: PASSES a literal GitHub-hosted runs-on with no guard" {
  # The rule must not demand the condition of hosted-only jobs: guarding
  # them would skip them for fork PRs, which is how a required check goes
  # vacuously green.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  lint:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"clean"* ]]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

# why: base#2286. classify 的 runs_on_cpu 已由 select_runner.sh 依事件決定
# runner，fork PR 仍落在 hosted，所以這個 runs-on 不需要再加 guard。
@test "self-hosted guard: PASSES an unguarded runs-on from classify runs_on_cpu (base#2286)" {
  # select_runner.sh gives the cpu fleet only to a trusted event with
  # CI_SELF_HOSTED=cpu and ubuntu-latest otherwise (base#2265, base#2266),
  # so a fork PR still runs on a hosted runner. Guarding the job would skip
  # it for forks, so the lint must not demand the guard here.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  build:' \
    '    needs: classify' \
    '    runs-on: ${{ fromJSON(needs.classify.outputs.runs_on_cpu) }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

# why: base#2286. 只有 runs_on_cpu 被認作已守衛；其他 classify 輸出仍須 guard，
# 否則放寬會漏掉真正未守衛的 self-hosted runs-on。
@test "self-hosted guard: FAILS an unguarded runs-on from any other classify output (base#2286)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  build:' \
    '    needs: classify' \
    '    runs-on: ${{ fromJSON(needs.classify.outputs.runs_on_gpu) }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job build"* ]]
  [[ "${output}" == *"is the expression"* ]]
}

@test "self-hosted guard: PASSES the arm + amd hosted families and a windows/macos runner" {
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  a:' \
    '    runs-on: ubuntu-24.04-arm' \
    '    steps:' \
    '      - run: make' \
    '  b:' \
    '    runs-on: windows-latest' \
    '    steps:' \
    '      - run: make' \
    '  c:' \
    '    runs-on: macos-14' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"3 job(s)"* ]]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

@test "self-hosted guard: PASSES a literal matrix that resolves entirely to hosted labels" {
  # The self-test acceptance job's real shape. Resolving the matrix is
  # what keeps this job out of the eligible set, and therefore keeps it
  # running for fork PRs.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  acceptance:' \
    '    strategy:' \
    '      matrix:' \
    '        include:' \
    '          - platform: linux/amd64' \
    '            runner: ubuntu-latest' \
    '          - platform: linux/arm64' \
    '            runner: ubuntu-24.04-arm' \
    '    runs-on: ${{ matrix.runner }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

@test "self-hosted guard: PASSES a LOCAL reusable-workflow call" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  worker-selftest:' \
    '    uses: ./.github/workflows/build-worker.yaml' \
    '    with:' \
    '      image_name: fixture'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
}

# why: base#2171. A reusable workflow has to name its next level by full path,
# so a call by this repo's own slug to a workflow this tree ships is the same
# in-tree callee a `./` call names, and its jobs are checked where they are.
@test "self-hosted guard: PASSES a call by this repo's own slug to a workflow the tree ships (base#2171)" {
  mkdir -p "${SCRATCH}/dist/script/base"
  cp /source/dist/script/base/upstream.sh "${SCRATCH}/dist/script/base/upstream.sh"
  # shellcheck disable=SC1091
  source /source/dist/script/base/upstream.sh
  _workflow "callee.yaml" \
    'on:' \
    '  workflow_call:' \
    'jobs:' \
    '  build:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: make'
  _workflow "wf.yaml" \
    'on:' \
    '  workflow_call:' \
    'jobs:' \
    '  call-build:' \
    "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/callee.yaml@v1.2.3"
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

# why: base#2171. The exemption is for a callee whose jobs this run checks. A
# file the tree does not carry, or a tree that defines no slug, proves nothing.
@test "self-hosted guard: FAILS a call by this repo's own slug to a workflow the tree does not ship (base#2171)" {
  mkdir -p "${SCRATCH}/dist/script/base"
  cp /source/dist/script/base/upstream.sh "${SCRATCH}/dist/script/base/upstream.sh"
  # shellcheck disable=SC1091
  source /source/dist/script/base/upstream.sh
  _workflow "wf.yaml" \
    'on:' \
    '  workflow_call:' \
    'jobs:' \
    '  call-build:' \
    "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/gone.yaml@v1.2.3"
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"remote reusable workflow"* ]]

  _workflow "wf.yaml" \
    'on:' \
    '  workflow_call:' \
    'jobs:' \
    '  call-build:' \
    "    uses: ${BASE_UPSTREAM_SLUG}/.github/workflows/wf.yaml@v1.2.3"
  rm "${SCRATCH}/dist/script/base/upstream.sh"
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"remote reusable workflow"* ]]
}

# why: base#2501. self-hosted job 需要 gate job（只在外部 PR 綁 self-hosted-approval），
# 所以不需要再靠 if: 守衛；這是外部 PR 能用 self-hosted 的唯一正規路徑。
@test "self-hosted guard: PASSES an eligible job that needs the approval gate job (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    "$(_fail_closed_if)" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"1 self-hosted-eligible, all guarded"* ]]
}

# why: base#2501. gate job（block 形式 needs、折行 if:）與 job 自己的 if: 閘門並存
# （build-worker 的形狀）時仍要通過，檢查看的是 needs 與 approval_required，不是整段 if: 文字。
@test "self-hosted guard: PASSES a gate-needing job that also keeps its own if: gate (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  classify:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: true' \
    '  approval:' \
    '    needs:' \
    '      - classify' \
    '    if: >-' \
    "      needs.classify.outputs.approval_required == 'true'" \
    '    environment: self-hosted-approval' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: true' \
    '  heavy:' \
    '    needs: [path-filter, classify, approval]' \
    '    if: >-' \
    "      !cancelled() &&" \
    "      needs.path-filter.outputs.code_changed == 'true' &&" \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success')" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"1 self-hosted-eligible, all guarded"* ]]
}

# why: base#2501. 只看 head repo 的舊守衛放行 COLLABORATOR 的 same-repo PR，與 SF#83
# 衝突；單靠它不能再算守衛（沒有 environment 也沒有共用判斷）。
@test "self-hosted guard: FAILS a job guarded only by the same-repo head check (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  heavy:' \
    "$(_guard_lines)" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
}

@test "self-hosted guard: FAILS an eligible job whose if: is a near-miss reword" {
  # `github.repository_owner` is the trap: it passes for every fork
  # inside the same org, which is not the property being asserted. Only
  # the canonical expression counts.
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  heavy:' \
    '    if: github.repository_owner == ${{ github.event.pull_request.head.repo.owner.login }}' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
}

# why: The first slice of base#1587: the old canon passed this fixture
# (lint exit 0), so a queue run could put a group holding fork-authored
# code on a self-hosted runner. Leaving the canon unchanged fails here.
@test "self-hosted guard: FAILS a merge_group job guarded only by the pull_request-only fork check (base#1587)" {
  # A merge_group payload carries no pull_request object, so the old
  # `github.event_name != 'pull_request' || ...` guard is true on every
  # queue run and lets a group holding fork-authored code reach the
  # self-hosted runner. That guard must no longer satisfy the lint.
  _workflow "wf.yaml" \
    'on:' \
    '  merge_group:' \
    '    types: [checks_requested]' \
    'jobs:' \
    '  heavy:' \
    '    runs-on: [self-hosted, gpu]' \
    '    if: >-' \
    "      github.event_name != 'pull_request' ||" \
    '      github.event.pull_request.head.repo.full_name == github.repository' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
}

@test "self-hosted guard: an unrelated job-level if: does not satisfy the guard" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  heavy:' \
    "    if: needs.classify.outputs.code_changed == 'true'" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
}

# ════════════════════════════════════════════════════════════════════
# Non-vacuity: the lint must not pass by scanning nothing
# ════════════════════════════════════════════════════════════════════

@test "self-hosted guard: FAILS when the workflow directory is missing" {
  rm -rf "${SCRATCH}/.github"
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"vacuously"* ]]
}

@test "self-hosted guard: FAILS when the workflow directory holds no workflow" {
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"vacuously"* ]]
}

@test "self-hosted guard: FAILS when the workflows parse to zero jobs" {
  # A reader regression would otherwise report zero violations forever,
  # in silence -- the same failure mode the guard exists to prevent, one
  # level up.
  _workflow "wf.yaml" \
    'on:' \
    '  push:' \
    'permissions:' \
    '  contents: read'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"no job at all"* ]]
}

@test "self-hosted guard: scans every workflow in the directory, not a named list" {
  # A workflow added tomorrow is covered without editing the driver.
  _workflow "clean.yaml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  lint:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: make'
  _workflow "later.yml" \
    'on:' \
    '  push:' \
    'jobs:' \
    '  heavy:' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"later.yml"* ]]
}

# why: base#2499. runs_on_cpu_cores_<N> 與 runs_on_cpu 同樣由 select_runner.sh
# 依事件決定 runner（只多附加 cpu-cores label），所以直接寫在 runs-on 與放在
# matrix runner 的兩種用法都不需要 guard。
@test "self-hosted guard: PASSES an unguarded runs-on from classify runs_on_cpu_cores_<N>, direct and via matrix (base#2499)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  build:' \
    '    needs: classify' \
    '    runs-on: ${{ fromJSON(needs.classify.outputs.runs_on_cpu_cores_4) }}' \
    '    steps:' \
    '      - run: make' \
    '  shard:' \
    '    needs: classify' \
    '    runs-on: ${{ fromJSON(matrix.runner) }}' \
    '    strategy:' \
    '      matrix:' \
    '        include:' \
    '          - runner: ${{ needs.classify.outputs.runs_on_cpu_cores_1 }}' \
    '          - runner: '"'"'["ubuntu-24.04-arm"]'"'"'' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

# why: base#2501。pull_request_target 在 base 分支的上下文跑且帶 secrets，絕不能排到
# self-hosted；就算 job 綁了 environment 也一樣，因為核准與否都不該讓 PR 的程式碼進到那台機器。
@test "self-hosted guard: FAILS a pull_request_target job that uses a self-hosted label, even with an environment (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request_target:' \
    'jobs:' \
    '  heavy:' \
    '    environment: self-hosted-approval' \
    '    runs-on: [self-hosted, linux]' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"pull_request_target"* ]]
}

# why: base#2501。workflow_run 同樣由外部 PR 間接觸發，規則與 pull_request_target 相同。
@test "self-hosted guard: FAILS a workflow_run job that uses a self-hosted label, even with an environment (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  workflow_run:' \
    '    workflows: [CI]' \
    '    types: [completed]' \
    'jobs:' \
    '  heavy:' \
    '    environment: self-hosted-approval' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"workflow_run"* ]]
}

# why: base#2501。pull_request_target 的 job 用 classify 的 runs_on_cpu 也可能解析成
# self-hosted fleet，所以同樣不可。
@test "self-hosted guard: FAILS a pull_request_target job whose runs-on is the classify cpu fleet (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request_target:' \
    'jobs:' \
    '  build:' \
    '    needs: classify' \
    '    runs-on: ${{ fromJSON(needs.classify.outputs.runs_on_cpu) }}' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job build"* ]]
  [[ "${output}" == *"pull_request_target"* ]]
}

# why: base#2501。規則只擋 self-hosted；pull_request_target 的純 hosted job（例如貼標籤）
# 不能被誤擋，否則整條 lint 會變成不能用。
@test "self-hosted guard: PASSES a pull_request_target job that runs on a literal hosted label (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request_target:' \
    'jobs:' \
    '  label:' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"0 self-hosted-eligible"* ]]
}

# why: base#2501。這是 AC4 要的 red 測試：同一份 workflow 只差一個 job 缺少
# environment，lint 必須由綠轉紅，並指名缺少判斷的那個 job。
@test "self-hosted guard: FAILS when one of two jobs loses its gate job (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  ok:' \
    '    needs: [classify, approval]' \
    "$(_fail_closed_if)" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make' \
    '  missing:' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job missing"* ]]
  [[ "${output}" != *"job ok"* ]]
}

# why: base#2501。無條件的 environment 會讓 push / merge_group / owner 自己的 PR 全部停在核准；
# SF#83 只閘外部 PR。GitHub 文件對空的 environment 運算式沒有說明，所以不能靠「運算式為空」，
# 這是 red 測試：self-hosted job 直接綁字面 environment 必須失敗。
@test "self-hosted guard: FAILS a self-hosted job that binds the approval environment unconditionally (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  heavy:' \
    '    environment: self-hosted-approval' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"unconditional"* ]]
}

# why: base#2501。文件記載的做法：只在外部 PR 才執行、綁 environment 的 gate job，
# self-hosted job needs 它；trusted 事件 gate 被略過，self-hosted job 照跑。
@test "self-hosted guard: PASSES a self-hosted job that needs a conditional approval gate job (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    "$(_fail_closed_if)" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
}

# why: base#2501。gate job 本身若無條件綁 environment，等於每個事件都停在核准，
# 只是把問題搬到 gate；必須有讀 approval_required 的 if:。
@test "self-hosted guard: FAILS an approval gate job with no if: on approval_required (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    '  approval:' \
    '    environment: self-hosted-approval' \
    '    runs-on: ubuntu-latest' \
    '    steps:' \
    '      - run: true' \
    '  heavy:' \
    '    needs: [approval]' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job approval"* ]]
}

# why: base#2501 (SF#83) fail-open。舊條件只排除 approval 的 failure / cancelled；
# approval-classify 失敗時 approval 被略過（skipped），self-hosted job 照跑，
# 外部 PR 程式碼就在 self-hosted 上執行。這個條件必須被判為違規，且訊息指名該 job。
@test "self-hosted guard: FAILS a gate-needing job whose if: lets a classify failure through (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    '    if: >-' \
    "      !cancelled() &&" \
    "      needs.approval.result != 'failure' &&" \
    "      needs.approval.result != 'cancelled'" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"fail-closed"* ]]
}

# why: base#2501。需要 gate 的 job 若沒有 if:，預設是 success()，gate 在每個 trusted 事件
# 都被略過，job 就跟著被略過；一定要有 !cancelled() 加 fail-closed 條件。
@test "self-hosted guard: FAILS a gate-needing job with no if: at all (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"!cancelled()"* ]]
}

# why: base#2501。fail-closed 條件齊全但少了 !cancelled()：只要 gate 被略過，
# 隱含的 success() 讓 job 在所有 trusted 事件都被略過，這是 AC 第 3 點的 red 測試。
@test "self-hosted guard: FAILS a gate-needing job whose if: lacks !cancelled() (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    '    if: >-' \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success')" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"!cancelled()"* ]]
}

# why: base#2501。有 !cancelled() 與 approval 成功檢查，但沒要求 classify 成功：
# classify 失敗時 approval_required 為空字串（不等於 'true'），條件成立，仍然 fail-open。
@test "self-hosted guard: FAILS a gate-needing job whose if: never requires the classify job to succeed (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    '    if: >-' \
    "      !cancelled() &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success')" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"fail-closed"* ]]
}

# why: base#2501。有 !cancelled() 與 classify 成功，但外部 PR 的 approval 結果沒被要求為 success
# （只排除 failure）：approval 被略過 / 逾時等非 success 結果會放行，必須判為違規。
@test "self-hosted guard: FAILS a gate-needing job whose if: never requires the approval job to succeed (base#2501)" {
  _workflow "wf.yaml" \
    'on:' \
    '  pull_request:' \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    '    if: >-' \
    "      !cancelled() &&" \
    "      needs.classify.result == 'success' &&" \
    "      needs.approval.result != 'failure'" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"fail-closed"* ]]
}

_gated_job() {
  local _on="${1}"; shift
  _workflow "wf.yaml" \
    'on:' \
    "  ${_on}:" \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    "$@" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
}

_assert_guard_refuses_heavy() {
  run _run_self_hosted_guard
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"job heavy"* ]]
  [[ "${output}" == *"${1}"* ]]
}

@test "self-hosted guard: FAILS a fail-closed if: with a || term after it (base#1594)" {
  _gated_job pull_request \
    "$(_fail_closed_if) ||" \
    "      github.event_name == 'push'"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS a fail-closed if: wrapped whole and widened with || (base#1594)" {
  _gated_job pull_request \
    '    if: >-' \
    "      (!cancelled() &&" \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success')) || always()"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS an approval term that carries a third || term (base#1594)" {
  _gated_job pull_request \
    '    if: >-' \
    "      !cancelled() &&" \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success' ||" \
    "      github.event_name == 'merge_group')"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS a negated group that only contains the fail-closed terms (base#1594)" {
  _gated_job pull_request \
    '    if: >-' \
    "      !(!cancelled() &&" \
    "      needs.classify.result == 'success' &&" \
    "      (needs.classify.outputs.approval_required != 'true' ||" \
    "      needs.approval.result == 'success'))"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS fail-closed terms that sit only inside a string (base#1594)" {
  _gated_job pull_request \
    "    if: \"!cancelled() && github.ref != ' && needs.classify.result == 'success' && needs.approval.result == 'success' && '\""
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS an if: that is only partly inside an expression (base#1594)" {
  _gated_job pull_request \
    "    if: \${{ !cancelled() }} && needs.classify.result == 'success' && needs.approval.result == 'success'"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: PASSES the fail-closed if: inside one whole expression, in double quotes (base#1594)" {
  _gated_job pull_request \
    "    if: \"\${{ !cancelled() && needs.classify.result == 'success' && needs.approval.result == 'success' }}\""
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"1 self-hosted-eligible, all guarded"* ]]
}

@test "self-hosted guard: reads the approval verdict from the job the gate names, not from its first need (base#1594)" {
  local _gate _verdict
  for _verdict in path-filter classify; do
    _gate="$(printf '%s\n' \
      'on:' \
      '  pull_request:' \
      'jobs:' \
      '  path-filter:' \
      '    runs-on: ubuntu-latest' \
      "$(_gate_lines | sed 's/needs: \[classify\]/needs: [path-filter, classify]/')")"
    _workflow "wf.yaml" \
      "${_gate}" \
      '  heavy:' \
      '    needs: [path-filter, classify, approval]' \
      '    if: >-' \
      "      !cancelled() &&" \
      "      needs.path-filter.result == 'success' &&" \
      "      needs.classify.result == 'success' &&" \
      "      (needs.${_verdict}.outputs.approval_required != 'true' ||" \
      "      needs.approval.result == 'success')" \
      '    runs-on: self-hosted' \
      '    steps:' \
      '      - run: make'
    if [[ "${_verdict}" == classify ]]; then
      run _run_self_hosted_guard
      [ "${status}" -eq 0 ]
    else
      _assert_guard_refuses_heavy "needs.classify.outputs.approval_required"
    fi
  done
}

_fork_guard_if() {
  printf '%s\n' \
    "$(_fail_closed_if) &&" \
    "      (github.event_name != 'pull_request' &&" \
    "      github.event_name != 'merge_group' ||" \
    "      github.event.pull_request.head.repo.full_name == github.repository${1:-})"
}

@test "self-hosted guard: FAILS a gated job with no fork guard where a merge group can run it (base#1594)" {
  local _on
  for _on in merge_group workflow_call; do
    _gated_job "${_on}" "$(_fail_closed_if)"
    _assert_guard_refuses_heavy "fork guard"
  done
}

@test "self-hosted guard: PASSES a gated job with the fork guard where a merge group can run it (base#1594)" {
  local _on
  for _on in merge_group workflow_call; do
    _gated_job "${_on}" "$(_fork_guard_if)"
    run _run_self_hosted_guard
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"1 self-hosted-eligible, all guarded"* ]]
  done
}

@test "self-hosted guard: PASSES the fork guard widened by the proven merge group term, nested in another group (base#1594)" {
  _gated_job workflow_call \
    "$(_fail_closed_if) &&" \
    "      (needs.classify.outputs.code_changed == 'true' &&" \
    "      (github.event_name != 'pull_request' &&" \
    "      github.event_name != 'merge_group' ||" \
    "      github.event.pull_request.head.repo.full_name == github.repository ||" \
    "      github.event_name == 'merge_group' &&" \
    "      inputs.merge_group_same_repo == 'true'))"
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
  [[ "${output}" == *"1 self-hosted-eligible, all guarded"* ]]
}

@test "self-hosted guard: FAILS the fork guard widened by any other || term (base#1594)" {
  local _on _extra
  for _on in pull_request merge_group workflow_call; do
    for _extra in \
      " || github.event_name == 'merge_group'" \
      " || github.event_name == 'merge_group' && inputs.merge_group_same_repo != 'false'" \
      " || github.event_name == 'merge_group' && inputs.merge_group_same_repo == 'true' || inputs.force" \
      " || always()"; do
      _gated_job "${_on}" "$(_fork_guard_if "${_extra}")"
      _assert_guard_refuses_heavy "fork guard"
    done
  done
}

_GUARD_TERMS="!cancelled() && needs.classify.result == 'success' && needs.approval.result == 'success'"

_if_line() {
  _gated_job pull_request '    if: >-' "      ${1}"
}

@test "self-hosted guard: FAILS fail-closed terms inside an index expression (base#1594)" {
  _if_line "!github.event['action' && ${_GUARD_TERMS} && 'action']"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS fail-closed terms in a group compared with another group (base#1594)" {
  _if_line "(github.ref && ${_GUARD_TERMS} && github.ref) == (false)"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS fail-closed terms followed by an unclosed group (base#1594)" {
  _if_line "${_GUARD_TERMS} && (github.ref"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS fail-closed terms between two expressions (base#1594)" {
  _if_line "\${{ github.ref }} && ${_GUARD_TERMS} && \${{ github.ref }}"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS fail-closed terms after an expression that already closed (base#1594)" {
  _if_line "\${{ github.ref }} && ${_GUARD_TERMS} && github.ref }}"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS an expression whose block scalar keeps its last newline (base#1594)" {
  local _style
  for _style in '|' '>' '|+' '>+' '|2' '>2+'; do
    _gated_job pull_request "    if: ${_style}" "      \${{ ${_GUARD_TERMS} }}"
    _assert_guard_refuses_heavy "top-level &&"
  done
}

@test "self-hosted guard: PASSES an expression whose block scalar strips its last newline (base#1594)" {
  local _style
  for _style in '|-' '>-' '>2-' '>-2'; do
    _gated_job pull_request "    if: ${_style}" "      \${{ ${_GUARD_TERMS} }}"
    run _run_self_hosted_guard
    [ "${status}" -eq 0 ]
  done
  _gated_job pull_request '    if: |' "      ${_GUARD_TERMS}"
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
}

@test "self-hosted guard: FAILS a !cancelled() term widened with || (base#1594)" {
  _if_line "(!cancelled() || always()) && needs.classify.result == 'success' && needs.approval.result == 'success'"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS a classify success term widened with || (base#1594)" {
  _if_line "!cancelled() && (needs.classify.result == 'success' || always()) && needs.approval.result == 'success'"
  _assert_guard_refuses_heavy "top-level &&"
}

_gated_on() {
  _workflow "wf.yaml" \
    "${1}" \
    'jobs:' \
    "$(_gate_lines)" \
    '  heavy:' \
    '    needs: [classify, approval]' \
    "$(_fail_closed_if)" \
    '    runs-on: self-hosted' \
    '    steps:' \
    '      - run: make'
}

@test "self-hosted guard: FAILS a gated job with no fork guard when the triggers cannot be read (base#1594)" {
  local _on
  for _on in \
    $'on:\n  - merge_group' \
    $'on:\n- merge_group' \
    $'on:\n    merge_group:' \
    $'on:\n    push:\n    merge_group:' \
    $'on:\n  "merge_group":' \
    $'on:\n  push:\n  "merge_group":' \
    $'on:\n  push:\n  ? merge_group' \
    $'on:\n  push:\n  merge_group :' \
    $'on:\n  [push,\n   merge_group]' \
    $'on: [push,\n  merge_group]' \
    $'on: [push,\n     merge_group]' \
    $'on:\n  merge_group' \
    $'on: {push: {}, "merge_group": {}}' \
    $'on: *triggers' \
    $'on: !!str merge_group' \
    $'on : merge_group' \
    $'? on\n: merge_group' \
    $'name: ci'; do
    _gated_on "${_on}"
    echo "# ${_on//$'\n'/ / }"
    _assert_guard_refuses_heavy "fork guard"
  done
}

@test "self-hosted guard: PASSES a gated job with no fork guard when every trigger is read and none runs a merge group (base#1594)" {
  local _on
  for _on in \
    $'on: push' \
    $'"on": "push"' \
    $'on: [push, \'workflow_dispatch\'] # two' \
    $'on: # both\n  # first\n  push:\n    branches:\n      - main\n\n  workflow_dispatch:'; do
    _gated_on "${_on}"
    echo "# ${_on//$'\n'/ / }"
    run _run_self_hosted_guard
    [ "${status}" -eq 0 ]
  done
}

@test "self-hosted guard: PASSES an index expression beside the fail-closed terms (base#1594)" {
  _if_line "github.event['action'] != 'closed' && ${_GUARD_TERMS}"
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
}

@test "self-hosted guard: FAILS fail-closed terms inside an expression that never closes (base#1594)" {
  _if_line "\${{ github.ref && ${_GUARD_TERMS} && github.ref"
  _assert_guard_refuses_heavy "top-level &&"
}

_INLINE_TERMS="needs.classify.result == 'success' && needs.approval.result == 'success' && !cancelled()"

@test "self-hosted guard: FAILS a continued plain scalar (base#2936)" {
  _gated_job pull_request "    if: ${_INLINE_TERMS}" "      || always()"
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS a continued double-quoted scalar (base#2936)" {
  _gated_job pull_request "    if: \"github.ref != '' && ${_GUARD_TERMS} &&" \
    "      github.ref != '' || always()\""
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS guard terms in a YAML comment (base#2936)" {
  _gated_job pull_request "    if: always() # && ${_GUARD_TERMS} && x"
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS an escaped disjunction (base#2936)" {
  _gated_job pull_request "    if: \"${_GUARD_TERMS} && github.ref \\x7c\\x7c always()\""
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS a disjunction after an inline tab (base#2936)" {
  _gated_job pull_request "    if: ${_INLINE_TERMS}"$'\t'"|| always()"
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS a disjunction after a folded block tab (base#2936)" {
  _if_line "${_GUARD_TERMS}"$'\t'"|| always()"
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS when yq cannot run (base#2936)" {
  yq() { return 127; }
  _gated_job pull_request "    if: ${_INLINE_TERMS}"
  _assert_guard_refuses_heavy "yq could not read"
}

@test "self-hosted guard: PASSES safe inline terms (base#2936)" {
  _gated_job pull_request "    if: ${_INLINE_TERMS}"
  run _run_self_hosted_guard
  [ "${status}" -eq 0 ]
}

@test "self-hosted guard: FAILS inline terms with a trailing comment (base#2936)" {
  _gated_job pull_request "    if: ${_INLINE_TERMS} # note"
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS an escaped conjunction after inline terms (base#2936)" {
  _gated_job pull_request "    if: \"${_INLINE_TERMS} \\x26\\x26 true\""
  _assert_guard_refuses_heavy "top-level &&"
}

@test "self-hosted guard: FAILS a fork guard negated after a tab (base#2936)" {
  _gated_job merge_group "$(_fork_guard_if)"$'\t'"== false"
  _assert_guard_refuses_heavy "if: >-"
}

@test "self-hosted guard: FAILS a workflow yq cannot parse (base#2936)" {
  _gated_job pull_request "    if: ${_INLINE_TERMS}" '    name: "unterminated'
  _assert_guard_refuses_heavy "yq could not read"
}
