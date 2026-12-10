#!/usr/bin/env bats
#
# config_gen_parity_spec.bats -- the parity harness of `config-gen query
# effective --format json` against `toml_bridge.py --merge`, driven by
# `.expect` sidecars (base#1857, task S8d of base#1395).
#
# why: Every fixture `<name>.toml` in a parity corpus is one chain, its
# upper layers in `<name>.toml.upper1` to `.upper9`, and carries a
# sidecar `<name>.toml.expect` beside it, one line:
#
#   accept                  both engines accept; the JSON is byte-identical
#   refuse                  both engines refuse
#   differs:<exception>     the bridge accepts, config-gen refuses
#
# script/test/config_gen_parity.sh <corpus-dir> runs both engines over each
# fixture and compares the observed outcome with the sidecar. It fails,
# naming the fixture, on a fixture with no sidecar, on an observed outcome
# that differs from the sidecar, and on a chain the bridge refuses but
# config-gen accepts. These specs drive it over scratch corpora and then
# over the real one, so a divergence can never pass unnamed.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  TESTDATA="/source/dockerfile/config-gen/testdata"
  HARNESS="/source/script/test/config_gen_parity.sh"
  S="${BATS_TEST_TMPDIR}"
  mkdir -p "${S}/c"
  if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "${CONFIG_GEN_BIN}" ]]; then
    fail "ci_config_gen_unprovisioned: CONFIG_GEN_BIN='${CONFIG_GEN_BIN:-}' is not an executable config-gen binary; script/test/test.sh _prepare_config_gen_bin must provision it (base#1857)"
  fi
  export CONFIG_GEN_BIN
}

# _fix <name> <toml-text> [<expect-line>] -- write ${S}/c/<name>.toml and,
# when an expect line is given, its sidecar ${S}/c/<name>.toml.expect.
_fix() {
  printf '%s' "${2}" > "${S}/c/${1}.toml"
  if [[ -n "${3:-}" ]]; then
    printf '%s\n' "${3}" > "${S}/c/${1}.toml.expect"
  fi
}

# why: a fixture read with no stated expectation would be judged by
# whatever outcome a default picked; the harness must name it and fail.
@test "parity harness: a fixture with no .expect sidecar fails, naming it" {
  _fix ok $'[deploy]\ngpu_runtime = "nvidia"\n' accept
  _fix nosidecar $'[deploy]\ngpu_runtime = "nvidia"\n'
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output --partial "nosidecar.toml"
  assert_output --partial "no .expect"
  refute_output --partial "ok.toml"
}

# why: a sidecar declaring accept on a chain both engines refuse is a
# verdict that differs from its sidecar; it must fail naming the fixture.
@test "parity harness: declared accept but both engines refuse fails, naming it" {
  _fix broken $'[deploy\n' accept
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output --partial "broken.toml"
  assert_output --partial "declared accept"
}

# why: the opposite direction: declared refuse on a chain both engines
# accept must also fail, or a stale refuse sidecar would hide an accepted
# chain.
@test "parity harness: declared refuse but both engines accept fails, naming it" {
  _fix fine $'[deploy]\ngpu_runtime = "nvidia"\n' refuse
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output --partial "fine.toml"
  assert_output --partial "declared refuse"
}

# why: differs:unknown-key declares the bridge accepts and config-gen
# refuses. The bridge answers {"deploy": {"bogus": 1}} rc 0 for this chain
# (observed), so the declaration is stated wrongly here as accept and the
# harness must report the divergence instead of passing it.
@test "parity harness: a divergence declared as accept fails, naming it" {
  _fix bogus $'[deploy]\nbogus = 1\n' accept
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output --partial "bogus.toml"
  assert_output --partial "declared accept"
}

# why: the control for the failures above: sidecars that match what both
# engines do (accept, refuse, differs:unknown-key) pass silently, so the
# failures are the rule firing and not a harness that refuses everything.
@test "parity harness: every sidecar matching its observed outcome passes" {
  _fix accepted $'[deploy]\ngpu_runtime = "nvidia"\n' accept
  _fix refused $'[deploy\n' refuse
  _fix diverges $'[deploy]\nbogus = 1\n' differs:unknown-key
  run bash "${HARNESS}" "${S}/c"
  assert_success
  assert_output ""
}

# why: the same harness over the real s8 corpus, so a fixture added without
# a sidecar, or one whose verdict drifts from its sidecar, fails here.
@test "parity harness: the s8 corpus passes, every file carrying its sidecar" {
  run bash "${HARNESS}" "${TESTDATA}/corpus/s8"
  assert_success
  assert_output ""
}

@test "parity harness: a fixture's .upperN files join its chain, lowest first (base#2490)" {
  _fix chained $'[gui]\nmode = "auto"\n' accept
  printf '[deploy]\ngpu_runtime = "nvidia"\n' > "${S}/c/chained.toml.upper1"
  run bash "${HARNESS}" "${S}/c"
  assert_success
  assert_output ""

  printf '[deploy]\nbogus = 1\n' > "${S}/c/chained.toml.upper2"
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output "chained.toml: declared accept but observed differs:unknown-key"

  printf '[deploy\n' > "${S}/c/chained.toml.upper1"
  run bash "${HARNESS}" "${S}/c"
  assert_failure
  assert_output "chained.toml: declared accept but observed refuse"
}
