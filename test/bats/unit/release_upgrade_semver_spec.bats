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

@test "check_upgrade_semver.sh: uses dist/script/base/upgrade.sh when a root forwarder upgrade.sh is also present" {
  _require_check
  local _repo="${SCRATCH}/forwarder"
  _init_repo "${_repo}"
  mkdir -p "${_repo}/dist/script/base"
  _no_cmp_body > "${_repo}/upgrade.sh"
  _rc9_upgrade_body > "${_repo}/dist/script/base/upgrade.sh"
  git -C "${_repo}" add -A
  git -C "${_repo}" commit -q -m "release v0.43.0-rc9"
  git -C "${_repo}" tag v0.43.0-rc9

  run --separate-stderr _run_check "${_repo}" v0.43.0
  assert_success

  run --separate-stderr _run_check "${_repo}" v0.43.0-rc10
  assert_failure
  assert_stderr_contains "v0.43.0-rc9"
}

@test "check_upgrade_semver.sh: fails and names every uncheckable tag even when other older tags pass" {
  _require_check
  local _repo="${SCRATCH}/mixed-file"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.41.1 upgrade.sh _fixed_cmp_body 1
  _tag_commit "${_repo}" v0.42.0 ""
  _tag_commit "${_repo}" v0.42.1 dist/script/base/upgrade.sh _fixed_cmp_body 1
  run --separate-stderr _run_check "${_repo}" v0.42.9
  assert_failure
  assert_stderr_contains "v0.42.0"

  _repo="${SCRATCH}/mixed-fn"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.41.1 upgrade.sh _fixed_cmp_body 1
  _tag_commit "${_repo}" v0.42.0 dist/script/base/upgrade.sh _no_cmp_body
  _tag_commit "${_repo}" v0.42.1 dist/script/base/upgrade.sh _fixed_cmp_body 1
  run --separate-stderr _run_check "${_repo}" v0.42.9
  assert_failure
  assert_stderr_contains "v0.42.0"

  _repo="${SCRATCH}/mixed-all"
  _init_repo "${_repo}"
  _tag_commit "${_repo}" v0.42.0 ""
  _tag_commit "${_repo}" v0.42.1 dist/script/base/upgrade.sh _no_cmp_body
  _tag_commit "${_repo}" v0.42.2 dist/script/base/upgrade.sh _fixed_cmp_body 2
  _tag_commit "${_repo}" v0.42.3 dist/script/base/upgrade.sh _fixed_cmp_body 1
  run --separate-stderr _run_check "${_repo}" v0.42.9
  assert_failure
  assert_stderr_contains "v0.42.0" "v0.42.1" "v0.42.2"
}

_release_step_index() {
  local _field="${1}" _re="${2}"
  STEP_FIELD="${_field}" STEP_RE="${_re}" yq \
    '[.jobs.release.steps | to_entries | .[] | select((.value[strenv(STEP_FIELD)] // "") | test(strenv(STEP_RE))) | .key][0] // ""' \
    "${WF}"
}

_release_step_run() {
  STEP_I="${1}" yq '.jobs.release.steps[env(STEP_I)].run // ""' "${WF}"
}

_release_step_continue_on_error() {
  STEP_I="${1}" yq '.jobs.release.steps[env(STEP_I)]["continue-on-error"] // false' "${WF}"
}

_write_release_step_script() {
  local _idx="${1}" _tag="${2}" _wd="${3}" _out="${4}"
  local _run _env_lines _entry _k _v
  _run="$(_release_step_run "${_idx}" | canonical_expr)"
  _env_lines="$(STEP_I="${_idx}" yq '(.jobs.release.steps[env(STEP_I)].env // {}) | to_entries | .[] | .key + "=" + (.value | tostring)' "${WF}" | canonical_expr)"
  {
    printf 'export GITHUB_REF_NAME=%q\n' "${_tag}"
    printf 'export GITHUB_REF=%q\n' "refs/tags/${_tag}"
    while IFS= read -r _entry; do
      [[ -n "${_entry}" ]] || continue
      _k="${_entry%%=*}"
      _v="${_entry#*=}"
      _v="${_v//\$\{\{ github.ref_name \}\}/${_tag}}"
      _v="${_v//\$\{\{ github.ref \}\}/refs/tags/${_tag}}"
      printf 'export %s=%q\n' "${_k}" "${_v}"
    done <<< "${_env_lines}"
    printf 'cd %q\n' "${_wd}"
    _run="${_run//\$\{\{ github.ref_name \}\}/${_tag}}"
    _run="${_run//\$\{\{ github.ref \}\}/refs/tags/${_tag}}"
    printf '%s\n' "${_run}"
  } > "${_out}"
}

_make_stub_check() {
  local _wd="${1}" _log="${2}" _rc="${3}"
  mkdir -p "${_wd}/script/release"
  cat > "${_wd}/script/release/check_upgrade_semver.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\${1:-}" > "${_log}"
exit ${_rc}
EOF
  chmod +x "${_wd}/script/release/check_upgrade_semver.sh"
}

@test "self-test.yaml: release job fetches refs/tags/v* with depth 1 after verify-tag-on-main and checks upgrade semver before creating Release" {
  local _verify _fetch _check _publish _fetch_code _fetch_ln _check_ln
  _verify="$(_release_step_index run 'script/ci/verify-tag-on-main\.sh')"
  _fetch="$(_release_step_index run '(?s)git[[:space:]]+fetch.*refs/tags/v\*')"
  _check="$(_release_step_index run 'script/release/check_upgrade_semver\.sh')"
  _publish="$(_release_step_index uses '^softprops/action-gh-release@')"

  [[ -n "${_verify}" ]] || fail "no release step runs script/ci/verify-tag-on-main.sh"
  [[ -n "${_publish}" ]] || fail "no softprops/action-gh-release step in release job"
  [[ -n "${_fetch}" ]] || fail "no release step fetches refs/tags/v*"
  [[ -n "${_check}" ]] || fail "no release step runs script/release/check_upgrade_semver.sh"

  (( _verify < _fetch )) || fail "tag fetch step (${_fetch}) must run after verify-tag-on-main (${_verify})"
  (( _fetch <= _check )) || fail "tag fetch step (${_fetch}) must run before check_upgrade_semver.sh (${_check})"
  (( _check < _publish )) || fail "check_upgrade_semver.sh step (${_check}) must run before Create GitHub Release (${_publish})"

  [[ "$(_release_step_continue_on_error "${_fetch}")" != "true" ]] || fail "tag fetch step must not set continue-on-error: true"
  [[ "$(_release_step_continue_on_error "${_check}")" != "true" ]] || fail "semver check step must not set continue-on-error: true"

  _fetch_code="$(_release_step_run "${_fetch}" | strip_comments)"
  [[ "${_fetch_code}" =~ --depth(=|[[:space:]]+)1 ]] || fail "tag fetch step must pass --depth=1"
  [[ "${_fetch_code}" == *'refs/tags/v*'* ]] || fail "tag fetch step must fetch refs/tags/v*"
  if [[ "${_fetch_code}" =~ (^|[[:space:]])--tags([[:space:]]|$) ]]; then
    fail "tag fetch step must fetch only refs/tags/v*, not --tags"
  fi
  if (( _fetch == _check )); then
    _fetch_ln="$(printf '%s\n' "${_fetch_code}" | grep -nE 'git[[:space:]]+fetch' | cut -d: -f1)"
    _check_ln="$(printf '%s\n' "${_fetch_code}" | grep -nF 'script/release/check_upgrade_semver.sh' | cut -d: -f1)"
    (( ${_fetch_ln%%$'\n'*} < ${_check_ln%%$'\n'*} )) || fail "git fetch must precede check_upgrade_semver.sh within the step"
  fi
}

@test "self-test.yaml: release job passes depth 1 and refs/tags/v* to git fetch and stops when fetch fails" {
  local _fetch _args
  _fetch="$(_release_step_index run '(?s)git[[:space:]]+fetch.*refs/tags/v\*')"
  [[ -n "${_fetch}" ]] || fail "no release step fetches refs/tags/v*"

  _make_stub_check "${SCRATCH}/wd-fetch" "${SCRATCH}/check.args" 0
  create_mock_dir
  mock_cmd git "printf '%s\n' \"\$*\" >> \"${SCRATCH}/git.args\"; exit 0"
  _write_release_step_script "${_fetch}" v0.43.0-rc10 "${SCRATCH}/wd-fetch" "${BATS_TEST_TMPDIR}/fetch_step.sh"

  run bash --noprofile --norc -eo pipefail "${BATS_TEST_TMPDIR}/fetch_step.sh"
  assert_success
  _args="$(cat "${SCRATCH}/git.args")"
  [[ "${_args}" =~ fetch ]] || fail "git fetch was not invoked: ${_args}"
  [[ "${_args}" =~ --depth(=|[[:space:]]+)1 ]] || fail "git fetch missing --depth=1: ${_args}"
  [[ "${_args}" == *'refs/tags/v*'* ]] || fail "git fetch missing refs/tags/v*: ${_args}"
  if [[ "${_args}" =~ (^|[[:space:]])--tags([[:space:]]|$) ]]; then
    fail "git fetch must not use --tags: ${_args}"
  fi

  rm -f "${SCRATCH}/check.args"
  mock_cmd git 'exit 128'
  run bash --noprofile --norc -eo pipefail "${BATS_TEST_TMPDIR}/fetch_step.sh"
  assert_failure
  [[ ! -f "${SCRATCH}/check.args" ]] || fail "check_upgrade_semver.sh ran even though git fetch failed"
}

@test "self-test.yaml: release job passes the pushed tag to check_upgrade_semver.sh and stops when it refuses" {
  local _check _seen
  _check="$(_release_step_index run 'script/release/check_upgrade_semver\.sh')"
  [[ -n "${_check}" ]] || fail "no release step runs script/release/check_upgrade_semver.sh"

  create_mock_dir
  mock_cmd git 'exit 0'

  _make_stub_check "${SCRATCH}/wd-fail" "${SCRATCH}/seen-fail.tag" 1
  _write_release_step_script "${_check}" v0.43.0-rc10 "${SCRATCH}/wd-fail" "${BATS_TEST_TMPDIR}/check_fail.sh"
  run bash --noprofile --norc -eo pipefail "${BATS_TEST_TMPDIR}/check_fail.sh"
  assert_failure
  _seen="$(cat "${SCRATCH}/seen-fail.tag")"
  [[ "${_seen}" == "v0.43.0-rc10" || "${_seen}" == "refs/tags/v0.43.0-rc10" ]] \
    || fail "expected pushed tag v0.43.0-rc10, got '${_seen}'"

  _make_stub_check "${SCRATCH}/wd-pass" "${SCRATCH}/seen-pass.tag" 0
  _write_release_step_script "${_check}" v0.44.0 "${SCRATCH}/wd-pass" "${BATS_TEST_TMPDIR}/check_pass.sh"
  run bash --noprofile --norc -eo pipefail "${BATS_TEST_TMPDIR}/check_pass.sh"
  assert_success
  _seen="$(cat "${SCRATCH}/seen-pass.tag")"
  [[ "${_seen}" == "v0.44.0" || "${_seen}" == "refs/tags/v0.44.0" ]] \
    || fail "expected pushed tag v0.44.0, got '${_seen}'"
}

_annotate_tag() {
  local _repo="${1}" _tag="${2}"
  git -C "${_repo}" tag -f -a -m "release ${_tag}" "${_tag}" "${_tag}^{commit}" >/dev/null
}

_shallow_tag_checkout() {
  local _origin="${1}" _wd="${2}" _tag="${3}"
  _init_repo "${_wd}"
  git -C "${_wd}" remote add origin "file://${_origin}"
  git -C "${_wd}" fetch -q --no-tags --depth=1 origin "+refs/tags/${_tag}:refs/tags/${_tag}"
  git -C "${_wd}" checkout -q "refs/tags/${_tag}"
}

@test "self-test.yaml: release job tag fetch leaves every published v* tag readable in a shallow checkout" {
  local _fetch _origin="${SCRATCH}/origin" _wd="${SCRATCH}/wd-real" _t
  _fetch="$(_release_step_index run '(?s)git[[:space:]]+fetch.*refs/tags/v\*')"
  [[ -n "${_fetch}" ]] || fail "no release step fetches refs/tags/v*"

  _init_repo "${_origin}"
  _tag_commit "${_origin}" v0.41.0 upgrade.sh _rc9_upgrade_body
  _tag_commit "${_origin}" dev-1 ""
  _tag_commit "${_origin}" v0.43.0-rc9 dist/script/base/upgrade.sh _rc9_upgrade_body
  _tag_commit "${_origin}" v0.43.0 dist/script/base/upgrade.sh _rc9_upgrade_body
  for _t in v0.41.0 dev-1 v0.43.0-rc9 v0.43.0; do
    _annotate_tag "${_origin}" "${_t}"
  done
  _shallow_tag_checkout "${_origin}" "${_wd}" v0.43.0
  assert_equal "$(git -C "${_wd}" tag -l)" "v0.43.0"

  _make_stub_check "${_wd}" "${SCRATCH}/real.args" 0
  _write_release_step_script "${_fetch}" v0.43.0 "${_wd}" "${BATS_TEST_TMPDIR}/fetch_real.sh"
  run bash --noprofile --norc -eo pipefail "${BATS_TEST_TMPDIR}/fetch_real.sh"
  assert_success

  assert_equal "$(git -C "${_wd}" tag -l | sort)" "$(printf '%s\n' v0.41.0 v0.43.0 v0.43.0-rc9)"
  assert_equal "$(git -C "${_wd}" show refs/tags/v0.41.0:upgrade.sh)" "$(_rc9_upgrade_body)"
  assert_equal "$(git -C "${_wd}" show refs/tags/v0.43.0-rc9:dist/script/base/upgrade.sh)" "$(_rc9_upgrade_body)"
}

@test "self-test.yaml: release job runs the tag fetch and the upgrade semver check for every version tag without an if condition" {
  local _fetch _check _i
  _fetch="$(_release_step_index run '(?s)git[[:space:]]+fetch.*refs/tags/v\*')"
  _check="$(_release_step_index run 'script/release/check_upgrade_semver\.sh')"
  [[ -n "${_fetch}" ]] || fail "no release step fetches refs/tags/v*"
  [[ -n "${_check}" ]] || fail "no release step runs script/release/check_upgrade_semver.sh"

  for _i in "${_fetch}" "${_check}"; do
    assert_equal "$(STEP_I="${_i}" yq '.jobs.release.steps[env(STEP_I)] | has("if")' "${WF}")" "false"
  done
}
