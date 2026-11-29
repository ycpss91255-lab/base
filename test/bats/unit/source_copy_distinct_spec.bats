#!/usr/bin/env bats
#
# source_copy_distinct_spec.bats -- copy_source_distinct (base#2450, part of base#1416)
#
# why: kcov keys bash coverage on file CONTENT, so a byte-identical copy of a
# script shares coverage with the original: lines the copy ran are credited to
# the original, and which lines depends on run order. copy_source_distinct
# copies like `cp -a` and appends a marker to every *.sh so the copy no
# longer collides with the original.
#
# The kcov cases nest a kcov inside the suite, so they carry kcov-fragile and
# skip under COVERAGE=1 (same convention as _coverage_skip_audit's tags).

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  ORIG_DIR="${BATS_TEST_TMPDIR}/orig"
  COPY_DIR="${BATS_TEST_TMPDIR}/copy"
  mkdir -p "${ORIG_DIR}"
}

# _write_x_sh <dir> -- the fixed 5-line fixture from the issue.
_write_x_sh() {
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'if [[ "${1:-}" == a ]]; then' \
    '  echo BRANCH_A' \
    'else' \
    '  echo BRANCH_B' \
    'fi' > "${1}/x.sh"
  chmod +x "${1}/x.sh"
}

# _write_runner <order> -- runs orig/x.sh a and copy/x.sh b in the given
# order (orig_first | copy_first). Kept outside the kcov include path.
_write_runner() {
  mkdir -p "${BATS_TEST_TMPDIR}/runner"
  RUNNER="${BATS_TEST_TMPDIR}/runner/run.sh"
  if [[ "${1}" == orig_first ]]; then
    printf '%s\n' '#!/usr/bin/env bash' \
      "\"${ORIG_DIR}/x.sh\" a" \
      "\"${COPY_DIR}/x.sh\" b" > "${RUNNER}"
  else
    printf '%s\n' '#!/usr/bin/env bash' \
      "\"${COPY_DIR}/x.sh\" b" \
      "\"${ORIG_DIR}/x.sh\" a" > "${RUNNER}"
  fi
  chmod +x "${RUNNER}"
}

# _measure <outdir> -- kcov the runner, include path = orig dir only.
_measure() {
  kcov --bash-method=PS4 --include-path="${ORIG_DIR}" "${1}" \
    "${RUNNER}" > "${1}.log" 2>&1
}

# _covered_lines <outdir> -- sorted line numbers of orig/x.sh with hits > 0.
_covered_lines() {
  local _rep
  _rep="$(find "${1}" -type f -name cobertura.xml | LC_ALL=C sort | head -n 1)"
  [[ -n "${_rep}" ]] || return 1
  awk '
    match($0, /<line number="[0-9]+" hits="[0-9]+"/) {
      s = substr($0, RSTART, RLENGTH)
      n = s; sub(/.*number="/, "", n); sub(/".*/, "", n)
      h = s; sub(/.*hits="/, "", h); sub(/".*/, "", h)
      if (h + 0 > 0) { print n + 0 }
    }
  ' "${_rep}" | LC_ALL=C sort -n -u
}

# bats test_tags=kcov-fragile
# why: control. Plain cp -a gives a byte-identical copy, and kcov credits the
# copy's BRANCH_B line (5) to the original.
@test "control: cp -a copy leaks line 5 into orig coverage (base#2450)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "nested kcov (base#2450)"
  _write_x_sh "${ORIG_DIR}"
  cp -a "${ORIG_DIR}" "${COPY_DIR}"
  _write_runner orig_first
  _measure "${BATS_TEST_TMPDIR}/out"
  run _covered_lines "${BATS_TEST_TMPDIR}/out"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'2\n3\n5' ]
}

# bats test_tags=kcov-fragile
# why: the helper must make the original cover only its own lines 2 and 3
# when the original runs first; the control above shows plain cp -a does not.
@test "copy_source_distinct: orig first -> orig covers only lines 2,3 (base#2450)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "nested kcov (base#2450)"
  _write_x_sh "${ORIG_DIR}"
  copy_source_distinct "${ORIG_DIR}" "${COPY_DIR}"
  _write_runner orig_first
  _measure "${BATS_TEST_TMPDIR}/out"
  run _covered_lines "${BATS_TEST_TMPDIR}/out"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'2\n3' ]
}

# bats test_tags=kcov-fragile
# why: same expectation with the copy run first, so the result does not depend
# on run order (base#1416).
@test "copy_source_distinct: copy first -> orig covers only lines 2,3 (base#2450)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "nested kcov (base#2450)"
  _write_x_sh "${ORIG_DIR}"
  copy_source_distinct "${ORIG_DIR}" "${COPY_DIR}"
  _write_runner copy_first
  _measure "${BATS_TEST_TMPDIR}/out"
  run _covered_lines "${BATS_TEST_TMPDIR}/out"
  [ "${status}" -eq 0 ]
  [ "${output}" = $'2\n3' ]
}

# why: pins what the helper changes (only *.sh in the copy) and what it leaves
# alone (the source and non-sh files).
@test "copy_source_distinct: appends marker to *.sh only, leaves src and other files (base#2450)" {
  printf 'echo 1\n' > "${ORIG_DIR}/a.sh"
  printf 'readme\n' > "${ORIG_DIR}/README"
  mkdir -p "${ORIG_DIR}/sub"
  printf 'echo 2\n' > "${ORIG_DIR}/sub/b.sh"
  run copy_source_distinct "${ORIG_DIR}" "${COPY_DIR}"
  [ "${status}" -eq 0 ]
  [ "$(cat "${COPY_DIR}/a.sh")" = $'echo 1\n\n# kcov-distinct (base#1416)' ]
  [ "$(cat "${COPY_DIR}/sub/b.sh")" = $'echo 2\n\n# kcov-distinct (base#1416)' ]
  cmp "${ORIG_DIR}/README" "${COPY_DIR}/README"
  [ "$(cat "${ORIG_DIR}/a.sh")" = 'echo 1' ]
  [ "$(wc -c < "${ORIG_DIR}/a.sh")" -eq 7 ]
  [ "$(wc -c < "${COPY_DIR}/a.sh")" -eq 36 ]
}
