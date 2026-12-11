#!/usr/bin/env bats
#
# mutation_roster_rows_spec.bats -- the committed required-kill roster,
# script/test/mutation_required/, read row by row: every row is in the
# five-column contract, applies to exactly one region of its subject,
# passes the runner's own validation, and carries a narrowing witness.
#
# why a spec of its own: every case here reads a committed row against its
# subject's bytes in /source, so a row whose spec were this file would read
# PINNED from these cases whatever its own test does. The last case of
# mutation_roster_spec.bats refuses such a row.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  MR="/source/script/test/drivers/mutation_required.sh"
  S="${BATS_TEST_TMPDIR}"
  # Out of /source: a worktree checkout's .git there names a host path the
  # container does not mount.
  cd "${S}"
  unset COMPOSE_PROJECT_NAME MUTATION_REQUIRED_JOBS MUTATION_REQUIRED_PROBE \
    GIT_DIR GIT_INDEX_FILE GIT_WORK_TREE PER_TEST_TIMEOUT
}

# ── fixtures ────────────────────────────────────────────────────────────────

# _decode <text> -- the contract's three escapes, decoded independently of
# the driver; non-zero on any other escape.
_decode() {
  # One step per escape, not per character, so a long <old> costs one parameter
  # expansion per escape rather than one loop turn per character (base#2412).
  local _rest="${1}" _out=""
  while [[ "${_rest}" == *'\'* ]]; do
    _out+="${_rest%%\\*}"
    _rest="${_rest#*\\}"
    case "${_rest:0:1}" in
      '\') _out+='\' ;;
      t) _out+=$'\t' ;;
      n) _out+=$'\n' ;;
      *) return 1 ;;
    esac
    _rest="${_rest:1}"
  done
  printf '%s' "${_out}${_rest}"
}

# _split_row <line> -- the row's TAB-separated fields into _F[0..], empties
# kept, with no subprocess (base#2412). `read` would fold an empty <new> into
# its neighbour, as TAB is IFS whitespace.
_split_row() {
  local _rest="${1}"
  _F=()
  while [[ "${_rest}" == *$'\t'* ]]; do
    _F+=("${_rest%%$'\t'*}")
    _rest="${_rest#*$'\t'}"
  done
  _F+=("${_rest}")
}

# _row_verdict <work-dir> <subject> -- one row's --apply and its diff, run in
# the background; writes a failure message to <work-dir>/.verdict, nothing on
# a row that changed exactly one region.
_row_verdict() {
  local _work="${1}" _subj="${2}" _id _hunks=0 _dl
  _id="$(< "${_work}/.id")"
  if ! ( cd "${_work}" && bash "${MR}" --apply "${_subj}" .old .new ); then
    printf "row '%s': --apply refused against /source/%s" "${_id}" "${_subj}" > "${_work}/.verdict"
    return 0
  fi
  while IFS= read -r _dl; do
    [[ "${_dl}" == '@@'* ]] && _hunks=$(( _hunks + 1 ))
  done < <(diff -U0 "${_work}/.orig" "${_work}/${_subj}" || true)
  [[ "${_hunks}" == 1 ]] \
    || printf "row '%s': --apply changed %s regions of %s, not one" "${_id}" "${_hunks}" "${_subj}" > "${_work}/.verdict"
}

_spec_names() {
  sed -nE 's/^@test "(.*)" \{$/\1/p' "${1}"
}

# ── the committed roster ────────────────────────────────────────────────────

# why: The roster already holds 166 rows from S1b, S1c, S1d, S1g and S1h in a
# four-column `sed -i` form, and the runner's contract is the declarative
# five-column one. Adopting them means every committed row is in that
# contract, applies through the runner's own --apply to exactly one changed
# region, and survives the runner's validation pass -- a contract that
# rejects or mis-splits the committed rows fails here, as does a roster that
# lost one of them on the way.
@test "roster: every committed row is a five-column row that --apply changes in exactly one region (base#1461)" {
  assert_spec_subject_dir /source/script/test/mutation_required "the committed roster"
  local _f _line _n=0 _id _subj _old _new _work _base
  local -a _pids=()
  local -a _F
  local -A _ids=()
  for _f in /source/script/test/mutation_required/*.tsv; do
    _base="${_f##*/}"
    _base="${_base%.tsv}"
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
      [[ -z "${_line}" || "${_line}" == '#'* ]] && continue
      _n=$(( _n + 1 ))
      _split_row "${_line}"
      _id="${_F[0]}"
      _subj="${_F[1]}"
      _old="${_F[3]-}"
      _new="${_F[4]-}"
      (( ${#_F[@]} == 5 || ${#_F[@]} == 6 )) \
        || fail "${_base}.tsv: row '${_id}' is not <id> TAB <subject> TAB <spec> TAB <old> TAB <new> [TAB <witness>]: ${_line}"
      _ids["${_base}:${_id}"]=1
      _work="${S}/adopt/${_n}"
      mkdir -p "${_work}/${_subj%/*}"
      cp -p "/source/${_subj}" "${_work}/${_subj}"
      # The pristine copy is the diff baseline, not /source: a concurrent
      # writer to the live tree must not supply half the verdict (base#965).
      cp -p "${_work}/${_subj}" "${_work}/.orig"
      _decode "${_old}" > "${_work}/.old" || fail "row '${_id}': old carries an escape outside \\\\ \\t \\n"
      _decode "${_new}" > "${_work}/.new" || fail "row '${_id}': new carries an escape outside \\\\ \\t \\n"
      printf '%s\n' "${_id}" > "${_work}/.id"
      # The --apply runs are independent per row, so they run side by side;
      # each writes its verdict to its own file, read below (base#2412).
      _row_verdict "${_work}" "${_subj}" &
      _pids+=("$!")
      if (( ${#_pids[@]} >= 8 )); then
        wait "${_pids[0]}" || true
        _pids=("${_pids[@]:1}")
      fi
    done < "${_f}"
  done
  # Not a bare `wait`: bats' own per-test timer is a child of this shell.
  (( ${#_pids[@]} == 0 )) || wait "${_pids[@]}" || true
  local _v
  for (( _v = 1; _v <= _n; _v++ )); do
    [[ -s "${S}/adopt/${_v}/.verdict" ]] || continue
    fail "$(< "${S}/adopt/${_v}/.verdict")"
  done
  (( _n >= 166 )) || fail "the roster has ${_n} rows; S1a's 2 seeds and the 164 of S1b, S1c, S1d, S1g and S1h are 166"
  local _want
  for _want in \
    s1b:runner-step-status s1b:runner-usage-unknown s1b:redpath-control \
    s1b:coverage-profile-missing s1b:spec-workflow-env-keys \
    s1c:scan-unsupported-byte s1c:oracle-pin-missing s1c:read-gomod-target \
    s1c:pins-commit-final-newline s1c:reader-marker-target-event \
    s1d:base-pr-mergebase s1d:base-origin-missing s1d:base-main-push-missing \
    s1d:usage-unknown-option s1d:publish-restore-failed-keep \
    s1d:logger-caller-frame s1d:redpath-git-copy \
    s1g:corpus-root-guard s1g:corpus-root-forward \
    s1h:override-verbatim s1h:build-exit s1h:build-fold s1h:digest-content \
    s1h:digest-failure-status; do
    [[ -n "${_ids[${_want}]:-}" ]] || fail "the roster lost row ${_want}"
  done
  local _c
  for _c in s1b:24 s1c:117 s1d:38 s1g:2 s1h:12 s1a:2; do
    [[ "$(grep -cvE '^(#|$)' "/source/script/test/mutation_required/${_c%%:*}.tsv")" == "${_c##*:}" ]] \
      || fail "${_c%%:*}.tsv does not hold its ${_c##*:} rows"
  done
}

# why: A seed row names its subject, but what it must disable is one guard:
# setup_cmd.sh's refusal of a non-regular-file apply output and
# setup_conf.sh's refusal of a local layer not named *.toml. A row that
# mutated any other line of either file would still go red somewhere in the
# spec and read PINNED. So each seed's decoded <old> must be the `if` whose
# body logs that guard's refusal event, holding the guard's own test, and
# its decoded <new> must be the same `if` made never-true.
@test "roster: each S1a seed row disables the guard it is named for (base#1461)" {
  local _id _subj _test _event _line _old _new _ind _after _rows=0
  local _tsv=/source/script/test/mutation_required/s1a.tsv
  while IFS='|' read -r _id _subj _test _event; do
    _line="$(awk -F'\t' -v id="${_id}" '!/^#/ && $1 == id' "${_tsv}")"
    [[ -n "${_line}" ]] || fail "s1a.tsv has no row ${_id}"
    [[ "$(cut -f2 <<< "${_line}")" == "${_subj}" ]] \
      || fail "row ${_id} does not mutate ${_subj}"
    _old="$(_decode "$(cut -f4 <<< "${_line}")")" || fail "row ${_id}: bad escape in old"
    _new="$(_decode "$(cut -f5 <<< "${_line}")")" || fail "row ${_id}: bad escape in new"
    [[ "${_old}" =~ ^([[:space:]]*)if\ .*\;\ then$ ]] \
      || fail "row ${_id}: old is not one if-guard line: ${_old}"
    _ind="${BASH_REMATCH[1]}"
    [[ "${_old}" == *"${_test}"* ]] \
      || fail "row ${_id}: old does not carry the guard's test '${_test}': ${_old}"
    assert_equal "${_new}" "${_ind}if false; then"
    # The line right after <old> in the subject is the guard's body: it has
    # to be the refusal this row is named for.
    _after="$(awk -v o="${_old}" 'f { print; exit } $0 == o { f = 1 }' "/source/${_subj}")"
    [[ "${_after}" == *"_log_err "*" ${_event}"* ]] \
      || fail "row ${_id}: the guard after old does not log ${_event}: ${_after}"
    _rows=$(( _rows + 1 ))
  done <<'SEEDS'
setup-cmd-non-regular-file|dist/script/docker/lib/setup_cmd.sh|[[ ! -f "${_d}" ]]|apply_output_unusable
setup-conf-toml-suffix|dist/script/docker/lib/setup_conf.sh|"${_p}" != *.toml|conf_local_override_unusable
SEEDS
  assert_equal "${_rows}" 2
}

# why: The runner's own validation over the committed roster, not the
# spec's re-reading of it: a contract the runner reads differently from the
# documented one (a lost empty <new>, a decoder that is not the three
# escapes) refuses a committed row here.
@test "roster: the runner's validation pass accepts every committed row (base#1461)" {
  run --separate-stderr env LOG_FORMAT=json bash "${MR}" --check --root /source
  assert_success
  [[ "${stderr}" != *mutation_required_row_invalid* ]] \
    || fail "the runner refused a committed row: ${stderr}"
  [[ "${stderr}" != *mutation_required_roster_empty* ]] \
    || fail "the runner saw no rows in the committed roster: ${stderr}"
}

# why: A row with a witness runs its unmutated baseline and its mutated
# pass under that filter alone, so its cost is its own tests and no other
# row's (base#1582). That holds only if every committed row has a witness,
# and a witness that selects all of its spec's tests (empty, '.*') or none
# of them (a renamed @test) brings the whole-spec pass back. So every row's
# sixth column, read as the bats name regex it is, matches at least one and
# fewer than all of the @test names grepped from its spec's own lines.
@test "roster: every committed row carries a witness that selects some but not all of its spec's tests (base#1582)" {
  local _f _line _id _spec _wit _name _hit _all _bad="" _base _key
  local -a _F
  # A spec's @test names are read once, and a (spec, witness) pair counted
  # once, however many rows share it (base#2412).
  local -A _names=() _counts=()
  for _f in /source/script/test/mutation_required/*.tsv; do
    _base="${_f##*/}"
    _base="${_base%.tsv}"
    while IFS= read -r _line || [[ -n "${_line}" ]]; do
      [[ -z "${_line}" || "${_line}" == '#'* ]] && continue
      _split_row "${_line}"
      _id="${_base}:${_F[0]}"
      _spec="${_F[2]}"
      _wit="${_F[5]-}"
      if [[ -z "${_wit}" ]]; then
        _bad+="${_id}: no witness"$'\n'
        continue
      fi
      if [[ -z "${_names[${_spec}]+x}" ]]; then
        _names["${_spec}"]="$(_spec_names "/source/${_spec}")"
      fi
      _key="${_spec}"$'\t'"${_wit}"
      if [[ -z "${_counts[${_key}]+x}" ]]; then
        _hit=0 _all=0
        while IFS= read -r _name; do
          _all=$(( _all + 1 ))
          [[ "${_name}" =~ ${_wit} ]] && _hit=$(( _hit + 1 ))
        done <<< "${_names[${_spec}]}"
        _counts["${_key}"]="${_hit} ${_all}"
      fi
      read -r _hit _all <<< "${_counts[${_key}]}"
      (( _hit >= 1 && _hit < _all )) \
        || _bad+="${_id}: witness '${_wit}' selects ${_hit} of ${_all} tests of ${_spec}"$'\n'
    done < "${_f}"
  done
  [[ -z "${_bad}" ]] || fail "rows without a narrowing witness:"$'\n'"$(head -n 5 <<< "${_bad}")"$'\n'"($(grep -c . <<< "${_bad}") rows)"
}

@test "roster: the test names the witness check reads are the names bats counts and filters on (base#1585)" {
  local _spec _names _name _re _escaped=0
  local -a _specs=()
  mapfile -t _specs < <(cat /source/script/test/mutation_required/*.tsv \
    | awk -F '\t' '$0 != "" && substr($0, 1, 1) != "#" { print $3 }' | LC_ALL=C sort -u)
  (( ${#_specs[@]} > 0 )) || fail "the committed roster names no spec"
  for _spec in "${_specs[@]}"; do
    _names="$(_spec_names "/source/${_spec}")"
    run --separate-stderr bats --count "/source/${_spec}"
    assert_success
    assert_equal "${_spec}: ${output}" "${_spec}: $(grep -c . <<< "${_names}")"
    while IFS= read -r _name; do
      [[ "${_name}" == *'\'* ]] || continue
      _escaped=$(( _escaped + 1 ))
      _re="$(sed 's/[][\\.*^$()+?{}|]/\\&/g' <<< "${_name}")"
      run --separate-stderr bats --count --filter "^${_re}\$" "/source/${_spec}"
      assert_success
      assert_equal "${_name}: ${output}" "${_name}: 1"
    done <<< "${_names}"
  done
  (( _escaped > 0 )) || fail "no roster spec has a test name with a backslash, so the escaped form is not compared"
}
