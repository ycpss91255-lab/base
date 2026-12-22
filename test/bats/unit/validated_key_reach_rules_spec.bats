#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/validated_key_reach_gate_helper"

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
