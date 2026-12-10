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

load "${BATS_TEST_DIRNAME}/validated_key_reach_gate_helper"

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

# why: base#2003 -- a part @test only runs if it is registered. Every part
# takes its part from an exact title, counted over every reach spec through
# bats' own --count and --filter, so a deleted part makes the count 3.
@test "the four reach parts are registered once each (base#2003)" {
  local _n
  local -a _specs=("${BATS_TEST_DIRNAME}"/validated_key_reach*_spec.bats)
  run bats --count --filter "^${_REACH_TITLE}, part [1-4] of 4 \\(base#1094\\)\$" "${_specs[@]}"
  assert_success
  assert_output "4"
  for _n in 1 2 3 4; do
    run bats --count --filter "^${_REACH_TITLE}, part ${_n} of 4 \\(base#1094\\)\$" "${_specs[@]}"
    assert_success
    assert_output "1"
  done
  run grep -rlF --include='*.bats' --exclude='validated_key_reach*_spec.bats' \
    "@test \"${_REACH_TITLE}, part " "${BATS_TEST_DIRNAME}/.."
  assert_equal "${status}" 1
}
