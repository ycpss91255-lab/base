#!/usr/bin/env bats
#
# Unit tests for script/ci/select_runner.sh -- the pure function that says
# whether the code of this event is trusted enough for a self-hosted
# runner, base#2265 (part of base#1586).
#
# why: A wrong `true` hands a fork's code to a self-hosted runner, and a
# wrong `false` silently moves every run to the hosted pool. Each row of
# the issue's table is pinned so neither direction can drift (base#2265).

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SELECT="/source/script/ci/select_runner.sh"
  unset EVENT_NAME HEAD_REPO REPO MERGE_GROUP_SAME_REPO MERGE_GROUP_AUTHORS_TRUSTED CI_SELF_HOSTED FLEET_STUCK AUTHOR_ASSOCIATION
}

# _run_row <event> <head_repo> <repo> <merge_group_same_repo> [author_association]
# base#2501: AUTHOR_ASSOCIATION is the 5th column; omitted means unset.
_run_row() {
  if [[ -n "${5+x}" ]]; then
    EVENT_NAME="$1" HEAD_REPO="$2" REPO="$3" MERGE_GROUP_SAME_REPO="$4" AUTHOR_ASSOCIATION="$5" \
      run --separate-stderr bash "${SELECT}"
  else
    EVENT_NAME="$1" HEAD_REPO="$2" REPO="$3" MERGE_GROUP_SAME_REPO="$4" \
      run --separate-stderr bash "${SELECT}"
  fi
}

# why: A tag push is a push too; answering false would move every release run to the hosted pool (base#2265).
@test "select_runner.sh: push is trusted (base#2265)" {
  _run_row push "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
}

# why: Only someone with write access can dispatch, so the run is the owner's own code (base#2265).
@test "select_runner.sh: workflow_dispatch is trusted (base#2265)" {
  _run_row workflow_dispatch "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
}

# why: The head repository equals this one, so the code was pushed by someone with write access (base#2265).
@test "select_runner.sh: a same-repository pull_request by an OWNER is trusted (base#2265, base#2501)" {
  _run_row pull_request o/r o/r "" OWNER
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
}

# why: A fork's code on a self-hosted runner is the exact hole this script closes (base#2265).
@test "select_runner.sh: a fork pull_request is not trusted (base#2265)" {
  _run_row pull_request fork/r o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: An empty head repository proves nothing about who wrote the code, so it fails closed (base#2265).
@test "select_runner.sh: a pull_request with an empty head repository is not trusted (base#2265)" {
  _run_row pull_request "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: The only case that opens a self-hosted runner on a queue run (base#2265).
@test "select_runner.sh: a merge_group proven same-repository is trusted (base#2265)" {
  MERGE_GROUP_AUTHORS_TRUSTED=true _run_row merge_group "" o/r true
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
}

# why: A group holding a fork's pull request must stay on the hosted pool (base#2265).
@test "select_runner.sh: a merge_group proven not same-repository is not trusted (base#2265)" {
  MERGE_GROUP_AUTHORS_TRUSTED=true _run_row merge_group "" o/r false
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: A merge_group payload names no head repository, so no proof means false (base#2265).
@test "select_runner.sh: a merge_group with no proof is not trusted (base#2265)" {
  _run_row merge_group "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: A schedule is not in the listed events; the default answer is false (base#2265).
@test "select_runner.sh: schedule is not trusted (base#2265)" {
  _run_row schedule "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: An event nobody listed (issue_comment) can carry attacker text, so the default is false (base#2265).
@test "select_runner.sh: an unlisted event is not trusted (base#2265)" {
  _run_row issue_comment "" o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: A missing input must be named on stderr and answered false, never read as trusted (base#2265).
@test "select_runner.sh: unset EVENT_NAME reports it on stderr and is not trusted (base#2265)" {
  REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
  [[ "${stderr}" == "::error::select_runner: EVENT_NAME is not set" ]]
}

# why: Without REPO a same-repository comparison is meaningless, so it names the variable and answers false (base#2265).
@test "select_runner.sh: unset REPO reports it on stderr and is not trusted (base#2265)" {
  EVENT_NAME=push run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
  [[ "${stderr}" == "::error::select_runner: REPO is not set" ]]
}

# --- runs_on: CI_SELF_HOSTED master switch, base#2266 (part of base#1586) ---
#
# stdout is `trusted=...`, `runs_on=<compact JSON
# array>`. Default-on since base#2287: a trusted event with CI_SELF_HOSTED
# unset, empty or `cpu` gets the CPU fleet label set; `off`, any other value
# and every untrusted event fall back to hosted ubuntu-latest.

# _run_switch <event> <head_repo> <repo> <ci_self_hosted>
_run_switch() {
  EVENT_NAME="$1" HEAD_REPO="$2" REPO="$3" CI_SELF_HOSTED="$4" \
    run --separate-stderr bash "${SELECT}"
}

# why: The switch on with a trusted event is the only way to reach the CPU fleet (base#2266).
@test "select_runner.sh: trusted + CI_SELF_HOSTED=cpu selects the cpu fleet (base#2266)" {
  _run_switch push "" o/r cpu
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
}

# why: Default-on (owner 2026-11-28): an empty switch must reach the CPU fleet so nobody has to set a variable (base#2287).
@test "select_runner.sh: trusted + CI_SELF_HOSTED empty selects the cpu fleet (base#2287)" {
  _run_switch push "" o/r ""
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
}

# why: A variable that was never defined is the normal day-to-day state and must also reach the CPU fleet (base#2287).
@test "select_runner.sh: trusted + CI_SELF_HOSTED unset selects the cpu fleet (base#2287)" {
  EVENT_NAME=push REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
}

# why: off is the rollback path used when every CPU host is down, so a trusted event goes to hosted (base#2287).
@test "select_runner.sh: trusted + CI_SELF_HOSTED=off selects ubuntu-latest (base#2287)" {
  _run_switch push "" o/r off
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: An untrusted event stays hosted even when the switch is unset, the new default must not open it (base#2287).
@test "select_runner.sh: a fork pull_request with CI_SELF_HOSTED unset selects ubuntu-latest (base#2287)" {
  EVENT_NAME=pull_request HEAD_REPO=fork/r REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: An untrusted event stays hosted with off as well, same answer as every other value (base#2287).
@test "select_runner.sh: schedule with CI_SELF_HOSTED=off selects ubuntu-latest (base#2287)" {
  _run_switch schedule "" o/r off
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: Missing inputs fail closed to hosted even though an unset switch now means on (base#2287).
@test "select_runner.sh: unset EVENT_NAME with CI_SELF_HOSTED unset selects ubuntu-latest (base#2287)" {
  REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: gpu has no fleet here, so any value other than empty or cpu falls back (base#2287).
@test "select_runner.sh: trusted + CI_SELF_HOSTED=gpu selects ubuntu-latest (base#2266)" {
  _run_switch push "" o/r gpu
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: A fork must never get a self-hosted runner, even with the switch on (base#2266).
@test "select_runner.sh: a fork pull_request with CI_SELF_HOSTED=cpu selects ubuntu-latest (base#2266)" {
  _run_switch pull_request fork/r o/r cpu
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: An unlisted event is untrusted, so the switch cannot lift it onto self-hosted (base#2266).
@test "select_runner.sh: schedule with CI_SELF_HOSTED=cpu selects ubuntu-latest (base#2266)" {
  _run_switch schedule "" o/r cpu
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
}

# why: A missing EVENT_NAME fails closed to hosted while the error line stays as before (base#2266).
@test "select_runner.sh: unset EVENT_NAME with CI_SELF_HOSTED=cpu selects ubuntu-latest (base#2266)" {
  REPO=o/r CI_SELF_HOSTED=cpu run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  [[ "${stderr}" == "::error::select_runner: EVENT_NAME is not set" ]]
}

# why: A missing REPO fails closed to hosted while the error line stays as before (base#2266).
@test "select_runner.sh: unset REPO with CI_SELF_HOSTED=cpu selects ubuntu-latest (base#2266)" {
  EVENT_NAME=push CI_SELF_HOSTED=cpu run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  [[ "${stderr}" == "::error::select_runner: REPO is not set" ]]
}

# --- runs_on: FLEET_STUCK auto fallback, base#2316 (part of base#1586) ---
#
# FLEET_STUCK is the verdict of script/ci/fleet_stuck.sh (base#2288). `true`
# forces runs_on to hosted ubuntu-latest and prints a notice on stderr;
# `trusted` is decided by the event alone. Empty, unset and `false` change
# nothing; any other value is read as false with a warning.

# _run_stuck <event> <head_repo> <repo> <fleet_stuck>
_run_stuck() {
  EVENT_NAME="$1" HEAD_REPO="$2" REPO="$3" FLEET_STUCK="$4" AUTHOR_ASSOCIATION=OWNER \
    run --separate-stderr bash "${SELECT}"
}

# why: When the CPU fleet is stuck a trusted event must move to hosted so the run does not queue forever, and the notice tells the run page why (base#2316).
@test "select_runner.sh: trusted + FLEET_STUCK=true selects ubuntu-latest with a notice (base#2316)" {
  _run_stuck pull_request o/r o/r true
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  [[ "${stderr}" == "::notice::select_runner: cpu fleet stuck, using ubuntu-latest" ]]
}

# why: FLEET_STUCK only changes the pool, never the trust verdict, so a fork stays untrusted (base#2316).
@test "select_runner.sh: a fork pull_request + FLEET_STUCK=true stays not trusted (base#2316)" {
  _run_stuck pull_request fork/r o/r true
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  [[ "${stderr}" == "::notice::select_runner: cpu fleet stuck, using ubuntu-latest" ]]
}

# why: false is the healthy-fleet answer of fleet_stuck.sh and must behave exactly like an unset variable, with no stderr (base#2316).
@test "select_runner.sh: trusted + FLEET_STUCK=false still selects the cpu fleet (base#2316)" {
  _run_stuck push "" o/r false
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
  [[ -z "${stderr}" ]]
}

# why: An unknown value must not move runs to hosted by accident, so it is read as false and the warning names the value (base#2316).
@test "select_runner.sh: trusted + FLEET_STUCK=yes is ignored with a warning (base#2316)" {
  _run_stuck push "" o/r yes
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
  [[ "${stderr}" == "::warning::select_runner: FLEET_STUCK=yes ignored" ]]
}

# why: With the master switch off the answer is already hosted, so FLEET_STUCK=true adds only the notice and nothing else on stderr (base#2316).
@test "select_runner.sh: CI_SELF_HOSTED=off + FLEET_STUCK=true selects ubuntu-latest with only the notice (base#2316)" {
  EVENT_NAME=push REPO=o/r CI_SELF_HOSTED=off FLEET_STUCK=true \
    run --separate-stderr bash "${SELECT}"
  assert_success
  assert_equal "${#lines[@]}" 12
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  [[ "${stderr}" == "::notice::select_runner: cpu fleet stuck, using ubuntu-latest" ]]
}

# why: the runner owner admits jobs by the `cpu-cores-<N>` label, but the
# hosted fallback pool has no such label and a job that asks for it would
# queue forever. So the per-cores outputs append the label on the cpu fleet
# only (base#2499).
@test "select_runner.sh: runs_on_cpu_cores_<N> adds cpu-cores-<N> on the cpu fleet (base#2499)" {
  EVENT_NAME=push REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_line 'runs_on_cpu_cores_1=["self-hosted","linux","x64","cpu","cpu-cores-1"]'
  assert_line 'runs_on_cpu_cores_2=["self-hosted","linux","x64","cpu","cpu-cores-2"]'
  assert_line 'runs_on_cpu_cores_4=["self-hosted","linux","x64","cpu","cpu-cores-4"]'
  assert_line 'runs_on_cpu_cores_all=["self-hosted","linux","x64","cpu","cpu-cores-all"]'
}

# why: an untrusted event or CI_SELF_HOSTED=off lands on the hosted pool; no
# cores label may leak into that runs-on (base#2499).
@test "select_runner.sh: runs_on_cpu_cores_<N> stays ubuntu-latest on the hosted fallback (base#2499)" {
  EVENT_NAME=pull_request HEAD_REPO=fork/r REPO=o/r run --separate-stderr bash "${SELECT}"
  assert_success
  assert_line 'runs_on_cpu_cores_2=["ubuntu-latest"]'
  assert_line 'runs_on_cpu_cores_all=["ubuntu-latest"]'
}

# why: SF#83 要求只有 OWNER / MEMBER 的 same-repo PR 才算可信；MEMBER 與 OWNER 同為可信，
# 否則組織成員的 PR 會全部掉到 hosted（base#2501）。
@test "select_runner.sh: a same-repository pull_request by a MEMBER is trusted (base#2501)" {
  _run_row pull_request o/r o/r "" MEMBER
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
}

# why: SF#83 明訂 COLLABORATOR、CONTRIBUTOR、FIRST_TIME_CONTRIBUTOR、NONE 都算外部；
# 同一 repo 的 PR 也一樣，不能只看 head repo（base#2501）。
@test "select_runner.sh: a same-repository pull_request by a non-owner/member association is not trusted (base#2501)" {
  local _assoc
  for _assoc in COLLABORATOR CONTRIBUTOR FIRST_TIME_CONTRIBUTOR NONE; do
    _run_row pull_request o/r o/r "" "${_assoc}"
    assert_success
    assert_equal "${lines[0]}" "trusted=false"
  done
}

# why: 判斷資料不完整時一律當外部；空值與未設定都不能被當成可信（base#2501）。
@test "select_runner.sh: a same-repository pull_request with an empty or unset association is not trusted (base#2501)" {
  _run_row pull_request o/r o/r "" ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
  _run_row pull_request o/r o/r ""
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: fork PR 一律算外部；就算 author_association 是 OWNER 也不放行（base#2501）。
@test "select_runner.sh: a fork pull_request by an OWNER is still not trusted (base#2501)" {
  _run_row pull_request fork/r o/r "" OWNER
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
}

# why: 小寫或帶空白的值不是 GitHub 送出的字串，不可被寬鬆比對成可信（base#2501）。
@test "select_runner.sh: an association that is not exactly OWNER or MEMBER is not trusted (base#2501)" {
  _run_row pull_request o/r o/r "" owner
  assert_equal "${lines[0]}" "trusted=false"
  _run_row pull_request o/r o/r "" "OWNER "
  assert_equal "${lines[0]}" "trusted=false"
}

@test "select_runner.sh: push, workflow_dispatch and a proven merge_group stay trusted with no association (base#2501)" {
  _run_row push "" o/r ""
  assert_equal "${lines[0]}" "trusted=true"
  _run_row workflow_dispatch "" o/r ""
  assert_equal "${lines[0]}" "trusted=true"
  MERGE_GROUP_AUTHORS_TRUSTED=true _run_row merge_group "" o/r true
  assert_equal "${lines[0]}" "trusted=true"
}

_assert_hosted_merge_group() {
  assert_success
  assert_equal "${lines[0]}" "trusted=false"
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  local _cores
  for _cores in 1 2 4 8 16 32 64 96 all; do
    assert_line "runs_on_cpu_cores_${_cores}=[\"ubuntu-latest\"]"
  done
  assert_line "approval_required=false"
}

@test "select_runner.sh: a same-repository merge_group with trusted authors selects the cpu fleet and requires no approval (base#2547)" {
  MERGE_GROUP_AUTHORS_TRUSTED=true _run_row merge_group "" o/r true
  assert_success
  assert_equal "${lines[0]}" "trusted=true"
  assert_equal "${lines[1]}" 'runs_on=["self-hosted","linux","x64","cpu"]'
  assert_line 'runs_on_cpu_cores_1=["self-hosted","linux","x64","cpu","cpu-cores-1"]'
  assert_line 'runs_on_cpu_cores_all=["self-hosted","linux","x64","cpu","cpu-cores-all"]'
  assert_line "approval_required=false"
}

@test "select_runner.sh: a same-repository merge_group with MERGE_GROUP_AUTHORS_TRUSTED=false selects hosted and requires no approval (base#2547)" {
  MERGE_GROUP_AUTHORS_TRUSTED=false _run_row merge_group "" o/r true OWNER
  _assert_hosted_merge_group
}

@test "select_runner.sh: a same-repository merge_group with unset or empty MERGE_GROUP_AUTHORS_TRUSTED selects hosted and requires no approval (base#2547)" {
  _run_row merge_group "" o/r true
  _assert_hosted_merge_group
  MERGE_GROUP_AUTHORS_TRUSTED="" _run_row merge_group "" o/r true
  _assert_hosted_merge_group
}

# why: 外部 PR 預設改跑 GitHub hosted：COLLABORATOR 的 same-repo PR 的 runs_on 與
# runs_on_cpu_cores_<N> 都必須是 ubuntu-latest（base#2501）。
@test "select_runner.sh: a COLLABORATOR same-repository pull_request selects ubuntu-latest for runs_on and cores (base#2501)" {
  _run_row pull_request o/r o/r "" COLLABORATOR
  assert_success
  assert_equal "${lines[1]}" 'runs_on=["ubuntu-latest"]'
  assert_equal "${lines[2]}" 'runs_on_cpu_cores_1=["ubuntu-latest"]'
}

# why: SF#83 只管外部 PR。外部 PR（COLLABORATOR、fork、缺資料）才需要 owner 核准，
# select_runner 必須是這個決定的唯一來源，輸出 approval_required=true（base#2501）。
@test "select_runner.sh: an external pull_request requires approval (approval_required=true) (base#2501)" {
  _run_row pull_request o/r o/r "" COLLABORATOR
  assert_success
  assert_line 'approval_required=true'
  _run_row pull_request fork/r o/r "" OWNER
  assert_line 'approval_required=true'
  _run_row pull_request o/r o/r ""
  assert_line 'approval_required=true'
}

# why: push、merge_group、OWNER / MEMBER 的 same-repo PR、schedule 與 workflow_dispatch 都不可停在
# 核准；否則 owner 加上 required reviewer 後，所有 self-hosted job 都會卡住（base#2501）。
@test "select_runner.sh: trusted events and schedule never require approval (approval_required=false) (base#2501)" {
  _run_row push "" o/r ""
  assert_line 'approval_required=false'
  _run_row workflow_dispatch "" o/r ""
  assert_line 'approval_required=false'
  MERGE_GROUP_AUTHORS_TRUSTED=true _run_row merge_group "" o/r true
  assert_line 'approval_required=false'
  _run_row pull_request o/r o/r "" OWNER
  assert_line 'approval_required=false'
  _run_row pull_request o/r o/r "" MEMBER
  assert_line 'approval_required=false'
  _run_row schedule "" o/r ""
  assert_line 'approval_required=false'
}
