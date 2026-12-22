#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_redpath_helper"

# why: A refusal or stale case passes only on the runner's own records of
# the refusal, after a run that ended the way every refusal must. Each row
# breaks exactly one part of a correct answer, and each part is a separate
# guard that would otherwise let a build that never refused (or that ran go
# on the unchecked snapshot first) pass the redpath (base#1465).
@test "config_gen_redpath.sh: a refusal, stale or rerun answer missing any part of its contract fails with that part's reason (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason _case _st="${S}/canned/stale-edit"
  for _row in rc0 rc2 stdout unregistered goparse gostep nogate nostale detail ctxwrong rerunrc; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    _case=stale-edit
    case "${_row}" in
      rc0) printf '0\n' > "${_st}.rc"; _reason=rc_zero ;;
      rc2) printf '2\n' > "${_st}.rc"; _reason=rc_not_one ;;
      stdout) printf 'gate=admission ok\n' > "${_st}.out"; _reason=stdout_not_empty ;;
      unregistered) printf 'FATAL: unregistered log body "x"\n' >> "${_st}.err"; _reason=unregistered_body ;;
      goparse) printf 'go: errors parsing go.mod:\n' >> "${_st}.err"; _reason=go_ran_before_admission ;;
      gostep) printf '#11 [test 5/9] RUN --mount=type=cache,target=/root/.cache/go-build     g=vet; go vet ./... || exit 1\n' \
          >> "${_st}.err"; _reason=go_ran_before_admission ;;
      nogate) sed -i '/"body":"config_gen_gate_admission_failed"/d' "${_st}.err"; _reason=gate_record_missing ;;
      nostale) sed -i '/"body":"config_gen_manifest_stale"/d' "${_st}.err"; _reason=stale_record_missing ;;
      detail) sed -i 's/"reason":"sha_mismatch"/"reason":"missing"/' "${_st}.err"; _reason=stale_detail_mismatch ;;
      ctxwrong) sed -i 's/"body":"config_gen_manifest_missing"/"body":"config_gen_build_failed"/' "${S}/canned/no-context.err"
        _case=no-context _reason=wrong_id ;;
      rerunrc) printf '1\n' > "${S}/canned/rerun.rc"; _case=rerun _reason=rc_not_zero ;;
    esac
    # A failing first rerun call ends the case before a second.
    RERUN_CALLS=1 _run_redpath "${_case}"
    assert_equal "${_row}:${status}" "${_row}:1"
    # Read with jq, not assert_logged_event: the unregistered row's planted
    # notice is streamed back with the case's log, which that helper refuses.
    assert_equal "${_row}:$(_case_failures)" "${_row}:${_case}|${_reason}"
  done
}

# why: A green case proves admission accepts a baseline the producer
# writes and every gate still runs after it; a call that exits non-zero,
# or that prints anything but the six ok lines, is a producer output
# admission refused or a gate that did not run (base#1465).
@test "config_gen_redpath.sh: a green case that exits non-zero or prints other than the six ok lines fails by reason (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason
  for _row in rc stdout; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      rc) printf '1\n' > "${S}/canned/rename-move.rc"; _reason=rc_not_zero ;;
      stdout) _ok_lines coverage > "${S}/canned/rename-move.out"; _reason=stdout_mismatch ;;
    esac
    _run_redpath rename-move
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:rename-move|${_reason}"
  done
}

# why: A coverage case passes only when the ratchet refused it: after
# exactly the five earlier gates, exiting exactly 1 like every refusal,
# with the coverage gate's record and the row's own event record naming the
# row's package (and file). Each row breaks one part, which would otherwise
# let a runner that crashed with another status, a ratchet that never fired,
# or one that fired the rule on another package or fragment pass (base#1465).
@test "config_gen_redpath.sh: a coverage case missing any part of its contract fails with that part's reason (base#1465)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason _case _c
  for _row in rc0 rc2 rc42 stdout unregistered gate event pkg nopkg file; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    _case=cov-lowered _c="${S}/canned/cov-lowered"
    case "${_row}" in
      rc0) printf '0\n' > "${_c}.rc"; _reason=rc_zero ;;
      rc2) printf '2\n' > "${_c}.rc"; _reason=rc_not_one ;;
      rc42) printf '42\n' > "${_c}.rc"; _reason=rc_not_one ;;
      stdout) _ok_lines "" > "${_c}.out"; _reason=stdout_mismatch ;;
      unregistered) printf 'FATAL: unregistered log body "x"\n' >> "${_c}.err"; _reason=unregistered_body ;;
      gate) sed -i 's/"body":"config_gen_gate_coverage_failed"/"body":"config_gen_gate_race_failed"/' "${_c}.err"; _reason=wrong_id ;;
      event) sed -i 's/"body":"config_gen_coverage_floor_lowered"/"body":"config_gen_coverage_floor_stale"/' "${_c}.err"
        _reason=event_record_missing ;;
      pkg) sed -i '/"body":"config_gen_coverage_floor_lowered"/s#"pkg":"[^"]*"#"pkg":"internal/zz"#' "${_c}.err"
        _reason=event_detail_mismatch ;;
      nopkg) sed -i '/"body":"config_gen_coverage_floor_lowered"/s#"pkg":"[^"]*",##' "${_c}.err"
        _reason=event_detail_mismatch ;;
      file) _case=cov-duplicate _c="${S}/canned/cov-duplicate"
        sed -i '/"body":"config_gen_coverage_floor_duplicate"/s#"file":"[^"]*"#"file":"s1z.txt"#' "${_c}.err"
        _reason=event_detail_mismatch ;;
    esac
    # The planted change must have reached the canned event record.
    case "${_row}" in
      pkg) assert grep -q '"body":"config_gen_coverage_floor_lowered".*"pkg":"internal/zz"' "${_c}.err" ;;
      nopkg) refute grep -q '"body":"config_gen_coverage_floor_lowered".*"pkg"' "${_c}.err" ;;
      file) assert grep -q '"body":"config_gen_coverage_floor_duplicate".*"file":"s1z.txt"' "${_c}.err" ;;
    esac
    _run_redpath "${_case}"
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:${_case}|${_reason}"
  done
}

# why: A mutation or sensitivity case passes only on the gate's own
# verdict for what the case planted: an uncommitted change (dirty=yes in
# the manifest the build was handed), the runner's one package failure
# record naming the planted package by pkg= with its reason and measured
# efficacy, the weak record for the planted golden, and the mapping's
# refusal record naming the planted file. Each row breaks one part, which
# would otherwise let a gate that judged another package, failed one with
# no pkg= attribution, or refused for another reason, pass the redpath
# (base#1467).
@test "config_gen_redpath.sh: a mutation or sensitivity case missing any part of its contract fails with that part's reason (base#1467)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason _case _c
  for _row in clean staged-clean measured recpkg recreason norecord tworecords weak noevent eventfile twoevents; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      clean) _case=mut-unstaged; sed -i 's/ dirty=yes / dirty=no /' "${S}/canned/${_case}.err"; _reason=not_dirty ;;
      staged-clean) _case=mut-staged; sed -i 's/ dirty=yes / dirty=no /' "${S}/canned/${_case}.err"; _reason=not_dirty ;;
      measured) _case=mut-timeout
        sed -i '/"body":"config_gen_mutation_package_failed"/s#"measured":"75.0"#"measured":"50.0"#' \
          "${S}/canned/${_case}.err"
        _reason=mutation_record_mismatch ;;
      recpkg) _case=mut-unstaged
        sed -i '/"body":"config_gen_mutation_package_failed"/s#/internal/zzmut"#/internal/zzother"#' \
          "${S}/canned/${_case}.err"
        _reason=mutation_record_mismatch ;;
      recreason) _case=mut-staged
        sed -i '/"body":"config_gen_mutation_package_failed"/s#"reason":"below"#"reason":"report"#' \
          "${S}/canned/${_case}.err"
        _reason=mutation_record_mismatch ;;
      norecord) _case=mut-untracked-lived
        sed -i '/"body":"config_gen_mutation_package_failed"/d' "${S}/canned/${_case}.err"
        _reason=mutation_record_mismatch ;;
      tworecords) _case=corpus _c="${S}/canned/corpus.err"
        grep '"body":"config_gen_mutation_package_failed"' "${_c}" > "${S}/twice"
        cat "${S}/twice" >> "${_c}"
        _reason=mutation_record_mismatch ;;
      weak) _case=sens-per-golden
        sed -i '/"body":"config_gen_corpus_sensitivity_weak"/s#"file":"[^"]*"#"file":"golden/s1/seed.golden"#' \
          "${S}/canned/${_case}.err"
        _reason=weak_records_mismatch ;;
      noevent) _case=notes; sed -i '/"body":"config_gen_mutation_unmapped"/d' "${S}/canned/${_case}.err"
        _reason=mutation_event_mismatch ;;
      eventfile) _case=notes
        sed -i '/"body":"config_gen_mutation_unmapped"/s#"file":"[^"]*"#"file":"dockerfile/config-gen/zz.txt"#' \
          "${S}/canned/${_case}.err"
        _reason=mutation_event_mismatch ;;
      twoevents) _case=notes _c="${S}/canned/notes.err"
        grep '"body":"config_gen_mutation_unmapped"' "${_c}" > "${S}/twice"
        cat "${S}/twice" >> "${_c}"
        _reason=mutation_event_mismatch ;;
    esac
    # The planted change must have reached the canned record.
    case "${_row}" in
      measured) assert grep -q '"measured":"50.0"' "${S}/canned/${_case}.err" ;;
      recpkg) assert grep -q '/internal/zzother"' "${S}/canned/${_case}.err" ;;
      recreason) assert grep -q '"body":"config_gen_mutation_package_failed".*"reason":"report"' \
        "${S}/canned/${_case}.err" ;;
      norecord) refute grep -q '"body":"config_gen_mutation_package_failed"' "${S}/canned/${_case}.err" ;;
      tworecords) assert_equal "$(grep -c '"body":"config_gen_mutation_package_failed"' "${_c}")" 2 ;;
    esac
    _run_redpath "${_case}"
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:${_case}|${_reason}"
  done
}

# why: An after-admit case passes only when the ignored-input gate refused
# it after every S1b gate: exit exactly 1, the six ok lines, the gate's
# record first, and one record of its event naming the planted file. Each
# row breaks one part (base#1467).
@test "config_gen_redpath.sh: an after-admit case missing any part of its contract fails with that part's reason (base#1467)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason _c="${S}/canned/ign"
  for _row in rc0 rc2 stdout unregistered gate event file; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      rc0) printf '0\n' > "${_c}.rc"; _reason=rc_zero ;;
      rc2) printf '2\n' > "${_c}.rc"; _reason=rc_not_one ;;
      stdout) _ok_lines coverage > "${_c}.out"; _reason=stdout_mismatch ;;
      unregistered) printf 'FATAL: unregistered log body "x"\n' >> "${_c}.err"; _reason=unregistered_body ;;
      gate) sed -i 's/"body":"config_gen_gate_ignored_failed"/"body":"config_gen_gate_mutation_failed"/' "${_c}.err"
        _reason=wrong_id ;;
      event) sed -i 's/"body":"config_gen_mutation_ignored_input"/"body":"config_gen_mutation_unmapped"/' "${_c}.err"
        _reason=event_record_missing ;;
      file) sed -i '/"body":"config_gen_mutation_ignored_input"/s#"file":"[^"]*"#"file":"dockerfile/config-gen/zz.go"#' "${_c}.err"
        _reason=after_admit_detail_mismatch ;;
    esac
    _run_redpath ign
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:ign|${_reason}"
  done
}

# why: The retro case passes only on a clean run from the empty base it
# planted that judged every package of the module and mapped every module
# file: a run that exited non-zero, printed other than the six ok lines,
# was handed a dirty manifest, refused a file as unmapped or judged another
# package set is each a gate that did not see the whole module (base#1467).
@test "config_gen_redpath.sh: a retro answer missing any part of its contract fails with that part's reason (base#1467)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _reason _c="${S}/canned/retro"
  for _row in rc stdout dirty unmapped nopkg extrapkg; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      rc) printf '1\n' > "${_c}.rc"; _reason=rc_not_zero ;;
      stdout) _ok_lines coverage > "${_c}.out"; _reason=stdout_mismatch ;;
      dirty) : > "${_c}.dirty"; _reason=not_clean ;;
      unmapped) printf '#30 1.00 cg_event config_gen_mutation_unmapped file=dockerfile/config-gen/zz.txt\n' >> "${_c}.err"
        _reason=unmapped ;;
      nopkg) sed -i '$d' "${_c}.err"; _reason=package_set_mismatch ;;
      extrapkg) printf '#30 1.00 example.com/zz no-mutants\n' >> "${_c}.err"; _reason=package_set_mismatch ;;
    esac
    _run_redpath retro
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:retro|${_reason}"
  done
}

# why: BuildKit merges the mutation gate's streams into one step log, and a
# package's verdict can land after gremlins' unfinished progress text on the
# same line. The ok row is the base#1443 ship's build log verbatim (lines
# 955-956), where the retro run judged cmd/cg-gates; the no-mutants row is
# the same two lines with the gate's other passing verdict. Each replaces
# that package's sole passing line, and the verdict is still that
# package's, so the retro case must count either form (base#1546).
@test "config_gen_redpath.sh: a retro verdict glued after gremlins' Gathering coverage progress still counts (base#1546)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _verdict _c="${S}/canned/retro.err" _pkg='github.com/ycpss91255-lab/base/dockerfile/config-gen/cmd/cg-gates'
  for _row in glued_ok glued_no_mutants; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      glued_ok) _verdict='ok efficacy=100.0' ;;
      glued_no_mutants) _verdict='no-mutants' ;;
    esac
    assert grep -qxF "#30 1.00 ${_pkg} ok efficacy=100.0" "${_c}"
    awk -v want="#30 1.00 ${_pkg} ok efficacy=100.0" -v verdict="${_verdict}" '
      $0 == want {
        print "#24 3.653 Starting..."
        print "#24 3.653 Gathering coverage... github.com/ycpss91255-lab/base/dockerfile/config-gen/cmd/cg-gates " verdict
        next
      }
      { print }' "${_c}" > "${_c}.new"
    mv "${_c}.new" "${_c}"
    refute grep -qF "#30 1.00 ${_pkg} " "${_c}"
    assert_equal "${_row}:$(grep -cF " ${_pkg} " "${_c}")" "${_row}:1"
    assert grep -qxF "#24 3.653 Gathering coverage... ${_pkg} ${_verdict}" "${_c}"
    _run_redpath retro
    assert_equal "${_row}:${status}:$(_case_failures)" "${_row}:0:"
  done
}

# why: The glued form the retro case counts is gremlins' own progress
# literal and nothing else. A line with other text before the verdict
# (a forged prefix, or progress text that already finished), or a verdict
# cut short, is not that package's verdict, so the retro case must still
# report package_set_mismatch. The partial rows run on a plain line and on
# one glued after gremlins' progress, so the glued form is held to the same
# full verdict as the plain one, and the rows cover both passing verdicts,
# ok and no-mutants (base#1546).
@test "config_gen_redpath.sh: a retro verdict after other text than gremlins' progress, or cut short, does not count (base#1546)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _line _c="${S}/canned/retro.err" _pkg='github.com/ycpss91255-lab/base/dockerfile/config-gen/cmd/cg-gates'
  for _row in forged_fail forged_done partial_digit partial_value glued_partial_digit glued_partial_value \
    forged_fail_no_mutants partial_no_mutants glued_partial_no_mutants; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    case "${_row}" in
      forged_fail) _line="#30 1.00 FAIL ${_pkg} ok efficacy=100.0" ;;
      forged_done) _line="#30 1.00 Gathering coverage... done in 1s ${_pkg} ok efficacy=100.0" ;;
      partial_digit) _line="#30 1.00 ${_pkg} ok efficacy=100" ;;
      partial_value) _line="#30 1.00 ${_pkg} ok efficacy=" ;;
      glued_partial_digit) _line="#30 1.00 Gathering coverage... ${_pkg} ok efficacy=100" ;;
      glued_partial_value) _line="#30 1.00 Gathering coverage... ${_pkg} ok efficacy=" ;;
      forged_fail_no_mutants) _line="#30 1.00 FAIL ${_pkg} no-mutants" ;;
      partial_no_mutants) _line="#30 1.00 ${_pkg} no-mutant" ;;
      glued_partial_no_mutants) _line="#30 1.00 Gathering coverage... ${_pkg} no-mutant" ;;
    esac
    assert grep -qxF "#30 1.00 ${_pkg} ok efficacy=100.0" "${_c}"
    awk -v want="#30 1.00 ${_pkg} ok efficacy=100.0" -v line="${_line}" '
      $0 == want { print line; next }
      { print }' "${_c}" > "${_c}.new"
    mv "${_c}.new" "${_c}"
    assert grep -qxF "${_line}" "${_c}"
    _run_redpath retro
    assert_equal "${_row}:${status}" "${_row}:1"
    assert_equal "${_row}:$(_case_failures)" "${_row}:retro|package_set_mismatch"
  done
}

# why: The docs-only green case is a change outside the module: the
# mutation gate must be handed the no-change marker and say it tests
# nothing, not pass because it tested something else. A green case whose
# build log lacks the line its row names fails (base#1467).
@test "config_gen_redpath.sh: a green case whose build log lacks its line fails with reason green_line_missing (base#1467)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  _redpath_repo
  : > "${S}/canned/docs-only.err"
  _run_redpath docs-only
  assert_equal "${status}" 1
  assert_equal "$(_case_failures)" "docs-only|green_line_missing"
}

# why: The six producer-state green cases plant only non-Go files, so the
# mutation gate must judge exactly the one small package that holds them,
# cmd/config-gen. The before row is the five verdict lines a real untrack
# run printed at d7abca73, when the plant sat under the module-root
# testdata/ and was mapped to every corpus importer; the none row is a gate
# that judged nothing; the after row is the one line a real run prints once
# the plant sits under cmd/config-gen/testdata/. Only the after row is the
# case's scope, so the other two must fail mutation_scope_mismatch rather
# than pass slowly or vacuously (base#1615).
@test "config_gen_redpath.sh: a producer-state green case passes only when the mutation gate judged exactly cmd/config-gen (base#1615)" {
  assert_spec_subject "${REDPATH}" "the config-gen redpath (base#1462)"
  local _row _case _want _p='github.com/ycpss91255-lab/base/dockerfile/config-gen'
  local -a _cases=(names rename-recreate untrack rename-move copies typechange)
  for _row in before none after; do
    rm -rf "${S}/repo" "${S}/canned" "${S}"/runner.* "${S}"/calls.* "${S}/nested"
    _redpath_repo
    _want=''
    for _case in "${_cases[@]}"; do
      case "${_row}" in
        before)
          printf '#22 1.076 %s ok efficacy=100.0\n' "${_p}/cmd/config-gen" > "${S}/canned/${_case}.err"
          printf '#22 173.8 %s ok efficacy=98.2\n' "${_p}/internal/locate" >> "${S}/canned/${_case}.err"
          printf '#22 255.0 %s ok efficacy=94.5\n' "${_p}/internal/schema" >> "${S}/canned/${_case}.err"
          printf '#22 257.8 %s ok efficacy=100.0\n' "${_p}/internal/tables" >> "${S}/canned/${_case}.err"
          printf '#22 259.2 %s ok efficacy=100.0\n' "${_p}/internal/testcorpus" >> "${S}/canned/${_case}.err"
          _want+="${_case}|mutation_scope_mismatch"$'\n'
          ;;
        none)
          printf '#22 1.00 mutation targets none\n' > "${S}/canned/${_case}.err"
          _want+="${_case}|mutation_scope_mismatch"$'\n'
          ;;
        after)
          printf '#22 3.643 %s ok efficacy=100.0\n' "${_p}/cmd/config-gen" > "${S}/canned/${_case}.err"
          ;;
      esac
    done
    _run_redpath "${_cases[@]}"
    assert_equal "${_row}:$(_case_failures | LC_ALL=C sort)" "${_row}:$(printf '%s' "${_want}" | LC_ALL=C sort)"
    if [[ "${_row}" == after ]]; then
      assert_equal "${_row}:${status}" "${_row}:0"
    else
      assert_equal "${_row}:${status}" "${_row}:1"
    fi
  done
}
