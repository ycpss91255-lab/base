#!/usr/bin/env bash

load "${BATS_TEST_DIRNAME}/validated_key_reach_helper"

# The fields whose value legitimately reaches no line of the bundle's
# compose.yaml, each with the reason. An entry here is a claim about
# WHERE the value goes, not permission for it to go nowhere.
declare -gA _REACH_EXEMPT=(
  [build_network]="build-time only: the bundle ships a pre-built image and carries no build: section, so a build network has nothing to configure there"
  [env_str]="rides the bundle .env, deliberately NOT compose environment: -- compose ranks environment: above env_file, so a value left there would make the operator's .env.local override silently inert (_generate_resolved_compose's header states this)"
  [watchdog_env_str]="same as env_str: the WATCHDOG_* thresholds are the operator's field-retunable knobs, so they ride .env where .env.local can override them"
)

# Print the stdin lines whose 0-based index i has i % <K> == <k>
# (base#2003): one part of the reach gate's field list.
_reach_part_of() {
  awk -v k="${1:?missing part}" -v n="${2:?missing part count}" \
    '(NR - 1) % n == k'
}

# The reach gate's title, without its part suffix (base#2003). The 4 part
# @tests below spell it out literally, because the catalogue, count and
# issueref tools read `@test` lines as text.
_REACH_TITLE='every deploy-context field can change the generated bundle compose, or is a declared exemption'

# Print n-1 when <title> is exactly "<_REACH_TITLE>, part n of 4
# (base#1094)" for n in 1..4; otherwise say so and fail (base#2003).
_reach_part_from_title() {
  local _title="${1?missing title}" _n
  for _n in 1 2 3 4; do
    if [[ "${_title}" == "${_REACH_TITLE}, part ${_n} of 4 (base#1094)" ]]; then
      echo "$(( _n - 1 ))"
      return 0
    fi
  done
  echo "not a reach-part title: ${_title}"
  return 1
}

# Print, one per line, the non-exempt fields of the context record named
# <ctx> that the reach part named by this @test's title checks
# (base#2003). Fails, saying why, when the title is not a reach-part
# title, when a stage of the selection fails, or when it selects nothing.
_reach_part_fields() {
  local -n _rpf_ctx="${1:?missing context record}"
  local _k _all _part _f
  _k="$(_reach_part_from_title "${BATS_TEST_DESCRIPTION}")" || { echo "${_k}"; return 1; }
  _all="$(set -o pipefail
    for _f in "${!_rpf_ctx[@]}"; do
      [[ -v "_REACH_EXEMPT[${_f}]" ]] || printf '%s\n' "${_f}"
    done | LC_ALL=C sort)" || { echo "listing the deploy-context fields failed"; return 1; }
  _part="$(_reach_part_of "${_k}" 4 <<< "${_all}")" || { echo "selecting reach part ${_k} failed"; return 1; }
  [[ -n "${_part}" ]] || { echo "reach part ${_k} selected no field"; return 1; }
  printf '%s\n' "${_part}"
}

# The reach check for the part this @test's title names (base#2003): each
# non-exempt field of that part must change the bundle compose.
_reach_check_part() {
  local _base_dir _refbundle="${TEMP_DIR}/reference.yaml"
  _base_dir="$(_conf_dir "${_REACH_BASE}")"
  local -A _ctx=()
  _resolve_deploy_context "${_base_dir}" _ctx

  local _sel
  _sel="$(_reach_part_fields _ctx)" || { echo "${_sel}"; return 1; }
  local -a _fields=()
  mapfile -t _fields <<< "${_sel}"

  local _f _inert="" _probe _dir _out
  for _f in "${_fields[@]}"; do
    _probe="${_REACH_PROBE[${_f}]:-}"
    [[ -n "${_probe}" ]] || continue   # the probe-completeness test owns this
    _dir="$(_conf_dir "${_probe}")"
    # A probe the bridge refuses would read as "the key changed nothing".
    run toml_bridge_parse "${_dir}/setup.toml"
    assert_success
    _out="${TEMP_DIR}/probe-${_f}.yaml"
    _reach_bundle "${_dir}" "${_out}"
    # base#2443: compare with the probe minus the field's own key, not the
    # global baseline, so a companion key cannot make the bundles differ.
    [[ -v "_REACH_REFERENCE[${_f}]" ]] || { _inert+=" ${_f}(no reference)"; continue; }
    _dir="$(_conf_dir "${_REACH_REFERENCE[${_f}]}")"
    run toml_bridge_parse "${_dir}/setup.toml"
    assert_success
    _reach_bundle "${_dir}" "${_refbundle}"
    cmp -s "${_refbundle}" "${_out}" && _inert+=" ${_f}"
  done
  [ -z "${_inert}" ] || {
    echo "deploy-context fields that cannot change the bundle compose beyond their own key:${_inert}"
    echo "each is a value the schema accepts and the emitter drops; emit it, or add a _REACH_EXEMPT row saying where it does go"
    false
  }
}
