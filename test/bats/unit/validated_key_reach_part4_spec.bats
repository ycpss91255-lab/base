#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/validated_key_reach_gate_helper"

# why: base#1094 -- part 4 of the reach gate split by base#2003. Part 1
# carries the rationale.
@test "every deploy-context field can change the generated bundle compose, or is a declared exemption, part 4 of 4 (base#1094)" {
  _reach_check_part
}
