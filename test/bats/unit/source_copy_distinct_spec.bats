#!/usr/bin/env bats
#
# source_copy_distinct_spec.bats -- `copy_source_distinct` (test_helper.bash)
# makes a spec's copy of a source tree differ from the original, so kcov does
# not credit the copy's run to the original file (base#2450, part of base#1416).
#
# why: kcov keys bash coverage by file CONTENT, so a byte-identical copy
# shares its coverage record with the original and what the original is
# credited depends on run order. `copy_source_distinct <src> <dst>` is
# `cp -a` plus a trailing marker on every `*.sh` under <dst>; the kcov cases
# measure that the marker removes both the cross-credit and the order
# dependence (base#2450).

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  command -v kcov >/dev/null || \
    fail "no kcov in this image -- the instrument these tests measure is missing."

  FIX="${BATS_TEST_TMPDIR}/fix"
  ORIG="${FIX}/orig"
  COPY="${FIX}/copy"
  mkdir -p "${ORIG}"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'if [[ "${1:-}" == a ]]; then' \
    '  echo BRANCH_A' \
    'else' \
    '  echo BRANCH_B' \
    'fi' > "${ORIG}/x.sh"
  # line 3 = the `a` branch, line 5 = the `else` branch (base#2450)
  chmod +x "${ORIG}/x.sh"
}

# _measure_order <first> <second>
#   Run orig/x.sh with `a` and copy/x.sh with `b` in the given order
#   (orig-first | copy-first) under a nested kcov that only includes
#   ${ORIG}; the report lands in ${OUT_DIR}.
_measure_order() {
  local _order="${1:?BUG: _measure_order expects an order}"
  local -a _method
  mapfile -t _method < <(
    source /source/script/test/drivers/bats.sh
    declare -a _m
    _kcov_bash_method_args _m
    printf '%s\n' "${_m[@]}"
  )
  (( ${#_method[@]} > 0 )) || fail "_kcov_bash_method_args gave no --bash-method"
  local _runner="${BATS_TEST_TMPDIR}/runner-${_order}.sh"
  if [[ "${_order}" == orig-first ]]; then
    printf '%s\n' '#!/usr/bin/env bash' \
      "bash '${ORIG}/x.sh' a >/dev/null" \
      "bash '${COPY}/x.sh' b >/dev/null" > "${_runner}"
  else
    printf '%s\n' '#!/usr/bin/env bash' \
      "bash '${COPY}/x.sh' b >/dev/null" \
      "bash '${ORIG}/x.sh' a >/dev/null" > "${_runner}"
  fi
  chmod +x "${_runner}"
  OUT_DIR="${BATS_TEST_TMPDIR}/out-${_order}"
  rm -rf "${OUT_DIR}"
  env -u BASH_ENV -u BASH_XTRACEFD -u KCOV_BASH_XTRACEFD -u LD_PRELOAD \
    kcov "${_method[@]}" --include-path="${ORIG}" "${OUT_DIR}" "${_runner}" \
    >/dev/null 2>&1 || fail "kcov refused to run the runner"
  REPORT="$(find "${OUT_DIR}" -name codecov.json -path '*runner*' -print -quit)"
  [[ -n "${REPORT}" ]] || fail "kcov wrote no codecov.json under ${OUT_DIR}"
}

# _hit_lines
#   Space-joined line numbers of orig/x.sh whose hits are above 0.
_hit_lines() {
  yq -p=json -r '.coverage | to_entries | .[] | select(.key | test("/orig/x.sh$")) | .value | to_entries | .[] | select((.value | tonumber) > 0) | .key' "${REPORT}" \
    | sort -n | tr '\n' ' '
}

# bats test_tags=kcov-fragile
# why: control group -- a plain cp -a copy is credited to the original
@test "kcov: a cp -a copy run after orig credits orig line 5 (control, base#2450)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "nested kcov cannot run inside the coverage run (base#2450)"
  cp -a "${ORIG}" "${COPY}"
  _measure_order orig-first
  local _lines
  _lines="$(_hit_lines)"
  [[ " ${_lines}" == *" 2 "* && " ${_lines}" == *" 3 "* && " ${_lines}" == *" 5 "* ]] || fail \
    "expected orig/x.sh lines 2, 3, 5 all hit with a cp -a copy, got: ${_lines}"
}

# bats test_tags=kcov-fragile
# why: with copy_source_distinct the copy no longer shares orig's record,
# in either run order
@test "kcov: copy_source_distinct keeps orig line 5 at 0 hits in both orders (base#2450)" {
  [ "${COVERAGE:-0}" = 1 ] && skip "nested kcov cannot run inside the coverage run (base#2450)"
  copy_source_distinct "${ORIG}" "${COPY}"
  _measure_order orig-first
  local _first
  _first="$(_hit_lines)"
  _measure_order copy-first
  local _second
  _second="$(_hit_lines)"
  [[ "${_first}" == "2 3 " ]] || fail "orig-first: expected hit lines '2 3 ', got '${_first}'"
  [[ "${_second}" == "${_first}" ]] || fail \
    "copy-first hit lines '${_second}' differ from orig-first '${_first}'"
}

# why: the helper only adds a marker to *.sh; every other byte, and the source tree, stay as they were
@test "copy_source_distinct appends the marker to every *.sh and nothing else (base#2450)" {
  local _src="${BATS_TEST_TMPDIR}/src" _dst="${BATS_TEST_TMPDIR}/dst"
  mkdir -p "${_src}/sub"
  printf 'echo 1\n' > "${_src}/a.sh"
  printf 'echo 2\n' > "${_src}/sub/b.sh"
  printf 'readme\n' > "${_src}/README"

  run copy_source_distinct "${_src}" "${_dst}"
  assert_success

  [[ "$(cat "${_dst}/a.sh")" == $'echo 1\n\n# kcov-distinct (base#1416)' ]] || fail "a.sh: $(cat "${_dst}/a.sh")"
  [[ "$(cat "${_dst}/sub/b.sh")" == $'echo 2\n\n# kcov-distinct (base#1416)' ]] || fail "sub/b.sh: $(cat "${_dst}/sub/b.sh")"
  cmp "${_src}/README" "${_dst}/README"
  [[ "$(cat "${_src}/a.sh")" == "echo 1" ]] || fail "src a.sh was modified"
  [[ "$(cat "${_src}/sub/b.sh")" == "echo 2" ]] || fail "src sub/b.sh was modified"
}
