#!/usr/bin/env bats
#
# validated_key_reach_spec.bats -- a key the schema accepts has to reach
# the artifact it is a setting for.
#
# base#1094 measured five keys that `_schema_validate` accepted and
# nothing downstream consumed, so the operator's setting silently did
# nothing. Two of the five were "never emitted anywhere" (`[network] pid`
# outside `host`, and the whole of `[logging]` in the field-deploy
# bundle); two were "emitted, then overruled by another key with no
# diagnostic" (`[resources] shm_size` under the shipped `ipc = host`, and
# `[network] mode` beside a `network_name`); one was "the validator
# cannot express the value at all" (`[deploy] dri_groups`).
#
# why: Covers base#1094 -- the keys that validate and then never reach
# the emitted artifact. The DERIVED gate here is the one that matters:
# `_resolve_deploy_context` is the code's own declaration of which
# config values the field bundle is built from, so its populated record
# IS the population, and every field of it has to be able to change the
# generated bundle under SOME configuration. A per-key assertion naming
# today's five would stay green while the sixth grew. The explicit tests
# in validated_key_explicit_spec.bats cover the three defects a
# reachability check cannot see: a value that reaches one tier and not
# the other, and a value another key silently overrules.
#
# The two tiers are the dev compose (`generate_compose_yaml`) and the
# field-deploy bundle (`_generate_resolved_compose`). They are separate
# emitters over the same config, which is why base#1094's `[logging]`
# gap existed at all -- one of them called `_emit_logging_block` and the
# other had never heard of it.

bats_require_minimum_version 1.5.0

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

# True when <text> has a line starting with `[stage:` (a stage override table
# header, base#2444); `[stage:` mid-line is not one.
_reach_has_stage_table() {
  [[ $'\n'"${1}" == *$'\n[stage:'* ]]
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
    # base#2444: `[stage:<stage>]` in a conf dir changes the compose by
    # itself, so a probe or reference carrying one makes any field read live.
    if _reach_has_stage_table "${_probe}" ||
      _reach_has_stage_table "${_REACH_REFERENCE[${_f}]:-}"; then
      _inert+=" ${_f}(probe ${_f} carries a stage override table)"
      continue
    fi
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

# Run the reach check for the part holding <field>, with deploy.sh
# sourced again after the sed -E expression <expr> rewrote it (base#2443).
# The rewrite is checked to have changed the file, so a drifted pattern
# fails loudly instead of testing nothing.
_reach_check_mutated() {
  local _field="${1:?missing field}" _expr="${2:?missing sed expression}"
  local _src=/source/dist/script/docker/lib/deploy.sh
  local _mut="${TEMP_DIR}/deploy-mutated.sh"
  sed -E "${_expr}" "${_src}" > "${_mut}"
  if cmp -s "${_src}" "${_mut}"; then
    echo "mutation changed nothing: ${_expr}"
    return 1
  fi
  local -A _ctx=()
  _resolve_deploy_context "$(_conf_dir "${_REACH_BASE}")" _ctx
  local _t='every deploy-context field can change the generated bundle compose, or is a declared exemption'
  local _n _sel
  for _n in 1 2 3 4; do
    _sel="$(BATS_TEST_DESCRIPTION="${_t}, part ${_n} of 4 (base#1094)" _reach_part_fields _ctx)" || continue
    if grep -qx "${_field}" <<< "${_sel}"; then
      # base#2443: deploy.sh returns at once when its double-source guard is
      # set (setup() already sourced it), so the mutated copy would never
      # replace the functions; clear the guard first.
      unset _DOCKER_LIB_DEPLOY_SOURCED
      # shellcheck disable=SC1090
      source "${_mut}"
      BATS_TEST_DESCRIPTION="${_t}, part ${_n} of 4 (base#1094)" _reach_check_part
      return
    fi
  done
  echo "no reach part holds ${_field}"
  return 1
}

# ════════════════════════════════════════════════════════════════════
# The reference table (base#2443)
# ════════════════════════════════════════════════════════════════════

# why: base#2443 -- a probe is compared with a reference that differs from
# it by the field's own key alone, so a companion key the probe needs to
# make the field live (`ipc = "shareable"` for `shm_size`, `mode = "bridge"`
# for `network_name`) is in BOTH and cannot make the bundles differ. The
# two literals are typed here, not read from the table.
@test "every reach probe has a reference that is the probe without the field's own key (base#2443)" {
  local _f _bad=""
  for _f in "${!_REACH_PROBE[@]}"; do
    [[ -v "_REACH_REFERENCE[${_f}]" ]] || { _bad+=" ${_f}(no reference)"; continue; }
    [[ "${_REACH_REFERENCE[${_f}]}" != "${_REACH_PROBE[${_f}]}" ]] || _bad+=" ${_f}(same as probe)"
    # every reference line is a probe line: the reference only drops
    [ -z "$(comm -13 <(sort <<< "${_REACH_PROBE[${_f}]}") <(sort <<< "${_REACH_REFERENCE[${_f}]}"))" ] \
      || _bad+=" ${_f}(reference adds a line)"
  done
  [ -z "${_bad}" ] || { echo "bad references:${_bad}"; false; }

  local _shm="${_REACH_REFERENCE[shm_size]}"
  [[ "${_shm}" == *'ipc = "shareable"'* ]]
  [[ "${_shm}" != *shm_size* ]]
  local _net="${_REACH_REFERENCE[network_name]}"
  [[ "${_net}" == *'mode = "bridge"'* ]]
  [[ "${_net}" != *network_name* ]]
}

# why: base#2443 -- mutation A. With `shm_size` never emitted, the bundle
# still differs from the global baseline through `ipc: shareable`, so the
# old check stayed green; against the reference it must go red and say
# which field.
@test "a bundle that drops shm_size fails the reach check naming shm_size (base#2443)" {
  run _reach_check_mutated shm_size 's/^( *local _shm=).*/\1""/'
  assert_failure
  assert_output --partial 'shm_size'
}

# why: base#2443 -- mutation B. With the network name replaced by a
# constant, `net_mode` already differs from the baseline, so the old
# check stayed green for `network_name`; against the reference it must
# go red and say which field.
@test "a bundle that ignores network_name fails the reach check naming network_name (base#2443)" {
  run _reach_check_mutated network_name '/networks:|== "bridge"/ s/\$\{_eff_net_name\}/probenet/g'
  assert_failure
  assert_output --partial 'network_name'
}

# Run the reach check for the part holding <field> with the current
# _REACH_PROBE / _REACH_REFERENCE tables (base#2444).
_reach_check_field_part() {
  local _field="${1:?missing field}"
  local -A _ctx=()
  _resolve_deploy_context "$(_conf_dir "${_REACH_BASE}")" _ctx
  local _n _sel
  for _n in 1 2 3 4; do
    _sel="$(BATS_TEST_DESCRIPTION="${_REACH_TITLE}, part ${_n} of 4 (base#1094)" _reach_part_fields _ctx)" || continue
    if grep -qx "${_field}" <<< "${_sel}"; then
      BATS_TEST_DESCRIPTION="${_REACH_TITLE}, part ${_n} of 4 (base#1094)" _reach_check_part
      return
    fi
  done
  echo "no reach part holds ${_field}"
  return 1
}

# ════════════════════════════════════════════════════════════════════
# A probe carries no stage override table (base#2444)
# ════════════════════════════════════════════════════════════════════

# why: base#2444 -- `_generate_resolved_compose` reads `[stage:<stage>]`
# from the conf dir, so a probe carrying one changes the compose by that
# table alone and the field under test reads as live. The probe text is
# refused before any bundle is generated.
@test "a reach probe carrying a stage override table fails naming the field (base#2444)" {
  _REACH_PROBE[pid_mode]+='[stage:runtime]
network.pid = "container:probe0"
'
  run _reach_check_field_part pid_mode
  assert_failure
  assert_output --partial 'probe pid_mode carries a stage override table'
}

# why: base#2444 -- the reference is compared with the probe, so a stage
# table in the reference is the same hole; it is refused under the same
# message.
@test "a reach reference carrying a stage override table fails naming the field (base#2444)" {
  _REACH_REFERENCE[pid_mode]+='[stage:runtime]
network.pid = "container:probe0"
'
  run _reach_check_field_part pid_mode
  assert_failure
  assert_output --partial 'probe pid_mode carries a stage override table'
}

# why: base#2444 -- the issue refuses a line matching `^\[stage:`, so
# `[stage:` appearing mid-line (here inside a comment) is not a stage
# override table: the field is judged by the normal comparison and the
# stage message is absent.
@test "a reach probe with [stage: only mid-line is not a stage override table (base#2444)" {
  _REACH_PROBE[pid_mode]+='# note: see [stage:runtime] in the docs
'
  run _reach_check_field_part pid_mode
  assert_success
  refute_output --partial 'stage override table'
}

# why: base#2444 -- mutation C. With the bundle ignoring the context's
# `pid_mode` and the probe carrying a `[stage:runtime]` pid override, the
# override alone made the bundles differ and the field stayed `ok`; the
# stage-table check must turn it red and say pid_mode and stage override.
@test "a bundle that ignores pid_mode behind a stage override fails the reach check (base#2444)" {
  _REACH_PROBE[pid_mode]+='[stage:runtime]
network.pid = "container:probe0"
'
  run _reach_check_mutated pid_mode '/_pid_mode_emits/ s/&& printf.*/\&\& true/'
  assert_failure
  assert_output --partial 'pid_mode'
  assert_output --partial 'stage override'
}

# ════════════════════════════════════════════════════════════════════
# gpu_runtime_mode does not depend on Jetson detection (base#2445)
# ════════════════════════════════════════════════════════════════════

# why: base#2445 -- the reference is the probe minus the field's key, so for
# `gpu_runtime_mode` it fell back to `gpu_runtime = auto`, which
# `_resolve_runtime` turns into `nvidia` on a Jetson. The reference must pin
# `gpu_runtime = "off"` itself, and differ from the probe in that one value
# only. The two literals are typed here, not read from the table.
@test "the gpu_runtime_mode reference pins gpu_runtime off and differs from the probe in that value alone (base#2445)" {
  local _ref="${_REACH_REFERENCE[gpu_runtime_mode]}"
  [[ "${_ref}" == *'gpu_runtime = "off"'* ]]
  [[ "${_REACH_PROBE[gpu_runtime_mode]}" == *'gpu_runtime = "nvidia"'* ]]
  [ "${_ref//gpu_runtime = \"off\"/gpu_runtime = \"nvidia\"}" = "${_REACH_PROBE[gpu_runtime_mode]}" ]
}

# why: base#2445 -- mutation D. With `_detect_jetson` forced true (a Jetson
# host), the old reference (no gpu_runtime key, so `auto`) resolved to
# `runtime: nvidia` just like the probe and the gpu_runtime_mode part went
# `not ok`. The reference must stay free of `runtime:` and the part must
# pass, so the verdict no longer depends on the machine it runs on.
@test "the gpu_runtime_mode reach part passes when _detect_jetson says Jetson (base#2445)" {
  _detect_jetson() { return 0; }
  local _dir
  _dir="$(_conf_dir "${_REACH_PROBE[gpu_runtime_mode]}")"
  _reach_bundle "${_dir}" "${TEMP_DIR}/jetson-probe.yaml"
  _dir="$(_conf_dir "${_REACH_REFERENCE[gpu_runtime_mode]}")"
  _reach_bundle "${_dir}" "${TEMP_DIR}/jetson-reference.yaml"
  grep -q '^ *runtime: nvidia$' "${TEMP_DIR}/jetson-probe.yaml"
  run ! grep -q 'runtime:' "${TEMP_DIR}/jetson-reference.yaml"
  run _reach_check_field_part gpu_runtime_mode
  assert_success
  refute_output --partial 'gpu_runtime_mode'
}

# ════════════════════════════════════════════════════════════════════
# The derived gate
# ════════════════════════════════════════════════════════════════════

# why: base#1094 -- `_resolve_deploy_context`'s populated record is the
# code's own declaration of which config values the field bundle is
# built from, so holding the probe table equal to it is what stops this
# gate from quietly covering 23 of 24 fields. Measured on 0faacb57: 24
# fields.
@test "every deploy-context field has a reach probe, and every probe names a field (base#1094)" {
  local -A _ctx=()
  _resolve_deploy_context "$(_conf_dir "${_REACH_BASE}")" _ctx
  (( ${#_ctx[@]} > 0 )) || { echo "the deploy context resolved to nothing"; false; }

  local _f _missing="" _orphan=""
  for _f in "${!_ctx[@]}"; do
    [[ -v "_REACH_PROBE[${_f}]" ]] || _missing+=" ${_f}"
  done
  for _f in "${!_REACH_PROBE[@]}"; do
    [[ -v "_ctx[${_f}]" ]] || _orphan+=" ${_f}"
  done
  [ -z "${_missing}" ] || {
    echo "deploy-context fields with no reach probe:${_missing}"
    false
  }
  [ -z "${_orphan}" ] || {
    echo "probes naming no deploy-context field:${_orphan}"
    false
  }
}

# why: base#1094 -- the defect's exact shape: a key validates, the
# resolver reads it into the context, and the emitter never consumes it,
# so the operator's setting does nothing and nothing says so. `pid_mode`
# and the two `[logging]` fields were in that state. The population is
# derived from the context record, so a field added tomorrow and then
# dropped by the emitter fails here; the alternative -- naming today's
# fields -- is the assertion that would have passed all through
# base#1094.
# Split into 4 parts (base#2003) so no one @test runs past the per-test
# timeout under coverage. Each part checks the fields `_reach_part_of`
# assigns it; a field with no probe is the probe-completeness test's job.
@test "every deploy-context field can change the generated bundle compose, or is a declared exemption, part 1 of 4 (base#1094)" {
  _reach_check_part
}

# why: base#1094 -- part 2 of the reach gate split by base#2003. Part 1
# carries the rationale.
@test "every deploy-context field can change the generated bundle compose, or is a declared exemption, part 2 of 4 (base#1094)" {
  _reach_check_part
}

# why: base#1094 -- part 3 of the reach gate split by base#2003. Part 1
# carries the rationale.
@test "every deploy-context field can change the generated bundle compose, or is a declared exemption, part 3 of 4 (base#1094)" {
  _reach_check_part
}

# why: base#1094 -- part 4 of the reach gate split by base#2003. Part 1
# carries the rationale.
@test "every deploy-context field can change the generated bundle compose, or is a declared exemption, part 4 of 4 (base#1094)" {
  _reach_check_part
}

# why: base#2003 -- the reach gate runs in parts so no one @test runs
# past the per-test timeout under coverage, and a part is the fields at
# index i with i % K == k. Over a worked literal, so a constant part, a
# dropped index, or an index counted from 1 each gives other lines.
@test "a reach part is every K-th field from its index (base#2003)" {
  local _in
  _in="$(printf '%s\n' a b c d e f)"
  run _reach_part_of 0 4 <<< "${_in}"
  assert_success
  assert_output "$(printf '%s\n' a e)"
  run _reach_part_of 1 4 <<< "${_in}"
  assert_success
  assert_output "$(printf '%s\n' b f)"
  run _reach_part_of 2 4 <<< "${_in}"
  assert_success
  assert_output "c"
  run _reach_part_of 3 4 <<< "${_in}"
  assert_success
  assert_output "d"
}

# why: base#2003 -- each reach part takes its part from its own title,
# and only a title equal to one of the 4 exact reach-part titles gives
# one. The titles are typed here rather than read from the constant, so
# a drift between the two fails. A copy-edited title, a trailing word, a
# part outside 1..4 and a title with no part are each refused.
@test "a reach part number comes only from an exact reach-part title (base#2003)" {
  local _t='every deploy-context field can change the generated bundle compose, or is a declared exemption'
  run _reach_part_from_title "${_t}, part 1 of 4 (base#1094)"
  assert_success
  assert_output "0"
  run _reach_part_from_title "${_t}, part 4 of 4 (base#1094)"
  assert_success
  assert_output "3"

  local _bad
  for _bad in \
    "copy-edited reach title, part 2 of 4 (base#1094)" \
    "${_t}, part 2 of 4 (base#1094) x" \
    "${_t}, part 5 of 4 (base#1094)" \
    "${_t} (base#1094)"; do
    run _reach_part_from_title "${_bad}"
    assert_failure
    refute_output --regexp '^[0-9]+$'
  done
}

# why: base#2003 -- a part @test only runs if it is registered. Bats
# refuses two tests with one title in a file, and every part takes its
# part from an exact title, so 4 registered exact titles are parts 1..4
# once each. Counted through bats' own --count and --filter, so a
# deleted part makes the count 3.
@test "the four reach parts are registered once each (base#2003)" {
  run bats --count --filter "^${_REACH_TITLE}, part [1-4] of 4 \\(base#1094\\)\$" "${BATS_TEST_FILENAME}"
  assert_success
  assert_output "4"
}

# why: base#2003 -- the 4 parts together have to check every non-exempt
# field exactly once. Each part's fields come from `_reach_part_fields`
# under that part's own title, the same call the part @tests make, so a
# selection that hands every part the same index repeats one part and
# drops the other three, and the sorted union differs from the field list.
@test "the four reach parts together select every non-exempt field once (base#2003)" {
  local -A _ctx=()
  _resolve_deploy_context "$(_conf_dir "${_REACH_BASE}")" _ctx
  local _t='every deploy-context field can change the generated bundle compose, or is a declared exemption'
  local _n _sel _got="" _f _want
  for _n in 1 2 3 4; do
    _sel="$(BATS_TEST_DESCRIPTION="${_t}, part ${_n} of 4 (base#1094)" _reach_part_fields _ctx)" \
      || { echo "part ${_n}: ${_sel}"; false; }
    _got+="${_sel}"$'\n'
  done
  _want="$(for _f in "${!_ctx[@]}"; do
    [[ -v "_REACH_EXEMPT[${_f}]" ]] || printf '%s\n' "${_f}"
  done | LC_ALL=C sort)"
  [ -n "${_want}" ] || { echo "the deploy context has no non-exempt field"; false; }
  assert_equal "$(printf '%s' "${_got}" | LC_ALL=C sort)" "${_want}"
}

# why: base#2003 -- a part whose field selection fails, or selects
# nothing, has checked nothing, so it has to fail rather than report a
# pass over zero fields. The selection's last stage is replaced here by
# one that prints a valid field and then fails -- so only its exit status
# can fail the part -- and by one that prints nothing.
@test "a reach part fails when its field selection fails or selects nothing (base#2003)" {
  local _t='every deploy-context field can change the generated bundle compose, or is a declared exemption, part 1 of 4 (base#1094)'
  _reach_part_of() { head -n 1; return 1; }
  BATS_TEST_DESCRIPTION="${_t}" run _reach_check_part
  assert_failure
  assert_output --partial 'selecting reach part 0 failed'
  _reach_part_of() { :; }
  BATS_TEST_DESCRIPTION="${_t}" run _reach_check_part
  assert_failure
  assert_output --partial 'reach part 0 selected no field'
}

# why: base#1094 -- an exemption is a claim about where the value goes,
# and an unexplained one is the hole this gate exists to close. Mirrors
# schema.sh's SCHEMA_FREEFORM reason rule.
@test "every reach exemption names a deploy-context field and carries a reason (base#1094)" {
  local -A _ctx=()
  _resolve_deploy_context "$(_conf_dir "${_REACH_BASE}")" _ctx
  local _k _bad=""
  for _k in "${!_REACH_EXEMPT[@]}"; do
    [[ -v "_ctx[${_k}]" ]] || _bad+=" ${_k}(no such field)"
    [[ -n "${_REACH_EXEMPT[${_k}]}" ]] || _bad+=" ${_k}(no reason)"
  done
  [ -z "${_bad}" ] || { echo "bad exemptions:${_bad}"; false; }
}
