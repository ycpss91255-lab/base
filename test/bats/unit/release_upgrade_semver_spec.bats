#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  CHECK=/source/script/release/check_upgrade_semver.sh
  WF=/source/.github/workflows/self-test.yaml
  assert_spec_subject "${WF}" "the self-test workflow carrying the release job"
  SCRATCH="$(mktemp -d)"
}

teardown() {
  cleanup_mock_dir
  [[ -n "${SCRATCH:-}" ]] && rm -rf "${SCRATCH}"
}

_require_check() {
  assert_spec_subject "${CHECK}" "the release upgrade semver precheck script"
}

_init_repo() {
  local _repo="${1}"
  mkdir -p "${_repo}"
  git -C "${_repo}" init -q
  git -C "${_repo}" config user.name test
  git -C "${_repo}" config user.email test@example.invalid
}

_rc9_upgrade_body() {
  cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
_semver_cmp() {
  local _a="${1#v}"
  local _b="${2#v}"
  local _a_core="${_a%%-*}"
  local _b_core="${_b%%-*}"
  local _a_pre=""
  local _b_pre=""
  [[ "${_a}" == *"-"* ]] && _a_pre="${_a#*-}"
  [[ "${_b}" == *"-"* ]] && _b_pre="${_b#*-}"

  if [[ "${_a_core}" != "${_b_core}" ]]; then
    local _newer
    _newer="$(printf '%s\n%s\n' "${_a_core}" "${_b_core}" | sort -V | tail -1)"
    [[ "${_newer}" == "${_a_core}" ]] && return 2 || return 1
  fi

  if [[ -z "${_a_pre}" && -z "${_b_pre}" ]]; then return 0; fi
  [[ -z "${_a_pre}" ]] && return 2
  [[ -z "${_b_pre}" ]] && return 1

  if [[ "${_a_pre}" < "${_b_pre}" ]]; then return 1; fi
  if [[ "${_a_pre}" > "${_b_pre}" ]]; then return 2; fi
  return 0
}
main() { exit 99; }
main "$@"
EOF
}

_fixed_cmp_body() {
  printf '#!/usr/bin/env bash\n_semver_cmp() {\n  return %s\n}\nmain() { exit 99; }\nmain "$@"\n' "${1}"
}

_no_cmp_body() {
  printf '#!/usr/bin/env bash\n_other_fn() {\n  return 1\n}\nmain() { exit 99; }\nmain "$@"\n'
}

_tag_commit() {
  local _repo="${1}" _tag="${2}" _rel="${3}" _fn="${4:-}" _arg="${5:-}"
  rm -f "${_repo}/upgrade.sh" \
    "${_repo}/downstream/script/base/upgrade.sh" \
    "${_repo}/dist/script/base/upgrade.sh"
  if [[ -n "${_rel}" ]]; then
    mkdir -p "$(dirname -- "${_repo}/${_rel}")"
    if [[ -n "${_arg}" ]]; then
      "${_fn}" "${_arg}" > "${_repo}/${_rel}"
    else
      "${_fn}" > "${_repo}/${_rel}"
    fi
  fi
  git -C "${_repo}" add -A
  git -C "${_repo}" commit -q --allow-empty -m "release ${_tag}"
  git -C "${_repo}" tag "${_tag}"
}

_run_check() {
  local _repo="${1}"
  if (( $# >= 2 )); then
    ( cd "${_repo}" && "${CHECK}" "${2}" )
  else
    ( cd "${_repo}" && "${CHECK}" )
  fi
}

@test "check_upgrade_semver.sh: rejects v0.43.0-rc10 against real v0.43.0-rc9 comparator and names it on stderr" {
  _require_check
  local _repo="${SCRATCH}/rc9"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.43.0-rc9 dist/script/base/upgrade.sh _rc9_upgrade_body

  run --separate-stderr _run_check "${_repo}" v0.43.0-rc10
  assert_failure
  assert_stderr_contains "v0.43.0-rc9"

  run --separate-stderr _run_check "${_repo}" refs/tags/v0.43.0-rc10
  assert_failure
  assert_stderr_contains "v0.43.0-rc9"
}

@test "check_upgrade_semver.sh: passes v0.43.0, v0.43.1-rc1, v0.44.0-rc1 and refs/tags/ form without mutating repo" {
  _require_check
  local _repo="${SCRATCH}/pass"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.41.0 upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.42.0-rc1 downstream/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.42.0-rc2 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.43.0-rc9 dist/script/base/upgrade.sh _rc9_upgrade_body

  local _head_before _tags_before _t
  _head_before="$(git -C "${_repo}" rev-parse HEAD)"
  _tags_before="$(git -C "${_repo}" tag -l)"

  for _t in v0.43.0 refs/tags/v0.43.0 v0.43.1-rc1 v0.44.0-rc1; do
    run --separate-stderr _run_check "${_repo}" "${_t}"
    assert_success
  done

  assert_equal "$(git -C "${_repo}" rev-parse HEAD)" "${_head_before}"
  assert_equal "$(git -C "${_repo}" tag -l)" "${_tags_before}"
  assert_equal "$(git -C "${_repo}" status --porcelain)" ""
}

@test "check_upgrade_semver.sh: lists every offending tag instead of stopping at the first" {
  _require_check
  local _repo="${SCRATCH}/multi"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.43.0-rc2 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.43.0-rc5 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.43.0-rc9 dist/script/base/upgrade.sh _rc9_upgrade_body

  run --separate-stderr _run_check "${_repo}" v0.43.0-rc10
  assert_failure
  assert_stderr_contains "v0.43.0-rc2" "v0.43.0-rc5" "v0.43.0-rc9"
  refute_stderr_contains "v0.42.0"
}

@test "check_upgrade_semver.sh: skips newer or equal tags, tags below v0.41.0, and non-version tags" {
  _require_check
  local _repo="${SCRATCH}/filter"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.40.0 upgrade.sh _fixed_cmp_body 2
  _tag_commit "${_repo}" v0.41.0-rc1 upgrade.sh _fixed_cmp_body 2
  _tag_commit "${_repo}" dev-broken ""
  _tag_commit "${_repo}" v0.41.0 upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.42.1 dist/script/base/upgrade.sh _fixed_cmp_body 2
  _tag_commit "${_repo}" v0.42.10 dist/script/base/upgrade.sh _fixed_cmp_body 2
  _tag_commit "${_repo}" v0.43.0-rc9 dist/script/base/upgrade.sh _fixed_cmp_body 2

  run --separate-stderr _run_check "${_repo}" v0.42.1
  assert_success

  run --separate-stderr _run_check "${_repo}" v0.42.2
  assert_failure
  assert_stderr_contains "v0.42.1"
  refute_stderr_contains "v0.42.10" "v0.43.0-rc9" "v0.40.0" "v0.41.0-rc1"
}

@test "check_upgrade_semver.sh: reads upgrade.sh from all three historical paths" {
  _require_check
  local _repo _tag _rel _target
  local -a _cases=(
    "root|v0.41.0|upgrade.sh|v0.41.1"
    "downstream|v0.42.0-rc1|downstream/script/base/upgrade.sh|v0.42.0"
    "dist|v0.42.0-rc2|dist/script/base/upgrade.sh|v0.42.0"
  )
  local _entry _name
  for _entry in "${_cases[@]}"; do
    IFS='|' read -r _name _tag _rel _target <<< "${_entry}"
    _repo="${SCRATCH}/path-${_name}-pass"
    _init_repo "${_repo}"
    _tag_commit "${_repo}" "${_tag}" "${_rel}" _fixed_cmp_body 1
    run --separate-stderr _run_check "${_repo}" "${_target}"
    assert_success

    _repo="${SCRATCH}/path-${_name}-fail"
    _init_repo "${_repo}"
    _tag_commit "${_repo}" "${_tag}" "${_rel}" _fixed_cmp_body 2
    run --separate-stderr _run_check "${_repo}" "${_target}"
    assert_failure
    assert_stderr_contains "${_tag}"
  done
}

@test "check_upgrade_semver.sh: accepts only exit code 1 from _semver_cmp and refuses 0, 2, or other statuses" {
  _require_check
  local _code _repo
  for _code in 0 2 3; do
    _repo="${SCRATCH}/rc-${_code}"
    _init_repo "${_repo}"
    _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _fixed_cmp_body "${_code}"
    run --separate-stderr _run_check "${_repo}" v0.42.1
    assert_failure
    assert_stderr_contains "v0.42.0"
  done

  _repo="${SCRATCH}/rc-1"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _fixed_cmp_body 1
  run --separate-stderr _run_check "${_repo}" v0.42.1
  assert_success
}

@test "check_upgrade_semver.sh: fails on stderr when no eligible older tag exists" {
  _require_check
  local _repo="${SCRATCH}/empty"
  _init_repo "${_repo}"
  git -C "${_repo}" commit -q --allow-empty -m "init"
  run --separate-stderr _run_check "${_repo}" v0.43.0
  assert_failure
  [[ -n "${stderr}" ]] || fail "expected refusal reason on stderr"

  _repo="${SCRATCH}/too-old"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.40.0 upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.41.0-rc1 upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" dev-1 ""
  run --separate-stderr _run_check "${_repo}" v0.43.0
  assert_failure
  [[ -n "${stderr}" ]] || fail "expected refusal reason on stderr"

  _repo="${SCRATCH}/not-older"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.43.0 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_repo}" v0.44.0 dist/script/base/upgrade.sh _rc9_upgrade_body
  run --separate-stderr _run_check "${_repo}" v0.43.0
  assert_failure
  [[ -n "${stderr}" ]] || fail "expected refusal reason on stderr"
}

@test "check_upgrade_semver.sh: fails on stderr when upgrade.sh is missing or defines no _semver_cmp" {
  _require_check
  local _repo="${SCRATCH}/no-file"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 ""
  run --separate-stderr _run_check "${_repo}" v0.42.1
  assert_failure
  assert_stderr_contains "v0.42.0"

  _repo="${SCRATCH}/no-fn"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _no_cmp_body
  run --separate-stderr _run_check "${_repo}" v0.42.1
  assert_failure
  assert_stderr_contains "v0.42.0"
}

@test "check_upgrade_semver.sh: rejects missing or invalid tag names on stderr" {
  _require_check
  local _repo="${SCRATCH}/bad-tag"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _rc9_upgrade_body

  run --separate-stderr _run_check "${_repo}"
  assert_failure
  [[ -n "${stderr}" ]] || fail "expected usage error on stderr"

  local _t
  for _t in v1.0 v0.43.0-rc0 refs/heads/v0.43.0 v0.43.0-rc.1; do
    run --separate-stderr _run_check "${_repo}" "${_t}"
    assert_failure
    [[ -n "${stderr}" ]] || fail "expected format error on stderr for ${_t}"
  done
}
