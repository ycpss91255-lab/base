#!/usr/bin/env bash

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  RUNNER="/source/script/test/config_gen_gates.sh"
  REDPATH="/source/script/test/config_gen_redpath.sh"
  DOCKERFILE="/source/dockerfile/Dockerfile.config-gen"
  S="${BATS_TEST_TMPDIR}"
  mkdir -p "${S}/bin"
}
