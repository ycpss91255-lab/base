#!/usr/bin/env bats
#
# Unit tests for script/ci/reclaim.sh -- the CI-host garbage collector.
#
# These assertions are made against the SCRIPT, not against a CI
# environment. `runs-on: ubuntu-latest` hands every job a fresh
# single-tenant VM, so no run on the current CI can exhibit either failure
# this script exists to prevent: one run deleting a CONCURRENT run's
# artifacts, and a killed runner leaving artifacts nobody collects. A fake
# docker daemon (a PATH shim reading a state file) is what lets a test put
# two runs' artifacts on ONE host and assert the boundary between them.
#
# State-file rows are `kind|id|name|run-label|age-seconds`; the shim
# records every argv it is handed, so a test can assert not only what was
# removed but what command was never issued at all.
#
# Refs
#
# why: Ownership-scoped CI-host garbage collection (`script/ci/reclaim.sh`,
# #900). `runs-on: ubuntu-latest` gives every job a fresh single-tenant VM,
# so no run on the current CI can exhibit either failure the collector
# exists to prevent -- one run deleting a concurrent run's artifacts, and a
# killed runner leaving artifacts nobody collects. A fake docker daemon (a
# PATH shim over a state file) is what puts two runs' artifacts on ONE host
# so the boundary between them can be asserted at all.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"

  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR

  SANDBOX="${TEMP_DIR}/repo"
  mkdir -p "${SANDBOX}/script/ci"

  # A COPY, not a symlink: the script resolves its own directory through
  # readlink, which on a symlink would jump back to the real tree and
  # reach the real prune.sh instead of the recording stub below.
  cp /source/script/ci/reclaim.sh "${SANDBOX}/script/ci/reclaim.sh"
  chmod +x "${SANDBOX}/script/ci/reclaim.sh"
  RECLAIM="${SANDBOX}/script/ci/reclaim.sh"

  PRUNE_CALLS="${TEMP_DIR}/prune-calls"
  export PRUNE_CALLS
  : > "${PRUNE_CALLS}"
  cat > "${SANDBOX}/script/prune.sh" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${PRUNE_CALLS}"
EOS
  chmod +x "${SANDBOX}/script/prune.sh"

  DOCKER_STATE="${TEMP_DIR}/docker-state"
  DOCKER_CALLS="${TEMP_DIR}/docker-calls"
  DOCKER_REMOVED="${TEMP_DIR}/docker-removed"
  export DOCKER_STATE DOCKER_CALLS DOCKER_REMOVED
  : > "${DOCKER_STATE}"
  : > "${DOCKER_CALLS}"
  : > "${DOCKER_REMOVED}"

  BIN_DIR="${TEMP_DIR}/bin"
  mkdir -p "${BIN_DIR}"
  cat > "${BIN_DIR}/docker" <<'EOS'
#!/usr/bin/env bash
# Fake docker daemon. Understands exactly the surface reclaim.sh uses:
# the four `ls` verbs (quiet + label-filtered or id|name), the three
# `inspect --format {{.Created}}` verbs, and the four remove verbs.
set -u
printf '%s\n' "$*" >> "${DOCKER_CALLS}"

_kind=""; _sub=""
case "${1-}" in
  ps)        _kind=container; shift ;;
  images)    _kind=image; shift ;;
  network)   _kind=network; shift; _sub="${1-}"; shift ;;
  volume)    _kind=volume; shift; _sub="${1-}"; shift ;;
  container) _kind=container; shift; _sub="${1-}"; shift ;;
  image)     _kind=image; shift; _sub="${1-}"; shift ;;
  rm)        _kind=container; _sub=rm; shift ;;
  rmi)       _kind=image; _sub=rm; shift ;;
  *)         exit 0 ;;
esac

_quiet=false; _filter=""; _fmt=""
_args=()
while (( $# )); do
  case "${1}" in
    -q|-aq) _quiet=true; shift ;;
    --filter) _filter="${2}"; shift 2 ;;
    --format) _fmt="${2}"; shift 2 ;;
    -*) shift ;;
    *) _args+=("${1}"); shift ;;
  esac
done

if [[ "${_sub}" == "inspect" ]]; then
  _now="$(date +%s)"
  for _id in "${_args[@]-}"; do
    [[ -z "${_id}" ]] && continue
    _row="$(grep -- "^${_kind}|${_id}|" "${DOCKER_STATE}")" || exit 1
    _age="$(printf '%s' "${_row}" | cut -d'|' -f5)"
    if [[ "${_fmt}" == *LastTagTime* ]]; then
      # Column 6 is the optional local-obtained age. Real daemon formats
      # (measured, base#2416): a Go time string with a zone abbreviation, and
      # the zero value for an image never tagged locally. "bad" is emitted
      # verbatim to stand for a value the sweep cannot parse.
      _obtained="$(printf '%s' "${_row}" | cut -d'|' -f6)"
      if [[ -z "${_obtained}" ]]; then
        echo "0001-01-01 00:00:00 +0000 UTC"
      elif [[ "${_obtained}" == bad ]]; then
        echo "not-a-time"
      else
        date -u -d "@$(( _now - _obtained + 28800 ))" "+%Y-%m-%d %H:%M:%S.138602701 +0800 CST"
      fi
      continue
    fi
    # Real .Created is RFC 3339 with a numeric offset and nanoseconds.
    date -u -d "@$(( _now - _age ))" +%Y-%m-%dT%H:%M:%S.586752909+00:00
  done
  exit 0
fi

if [[ "${_sub}" == "rm" ]]; then
  for _id in "${_args[@]-}"; do
    [[ -z "${_id}" ]] && continue
    printf '%s %s\n' "${_kind}" "${_id}" >> "${DOCKER_REMOVED}"
  done
  exit 0
fi

# Any remaining verb is a listing.
while IFS='|' read -r _k _id _name _label _age; do
  [[ "${_k}" == "${_kind}" ]] || continue
  if [[ -n "${_filter}" ]]; then
    _lf="${_filter#label=}"
    if [[ "${_lf}" == *=* ]]; then
      [[ "${_label}" == "${_lf#*=}" ]] || continue
    else
      [[ -n "${_label}" ]] || continue
    fi
  fi
  if [[ "${_quiet}" == true ]]; then
    printf '%s\n' "${_id}"
  else
    printf '%s|%s\n' "${_id}" "${_name}"
  fi
done < "${DOCKER_STATE}"
EOS
  chmod +x "${BIN_DIR}/docker"
  export PATH="${BIN_DIR}:${PATH}"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# _state <kind> <id> <name> <run-label> <age-seconds> [<obtained-age-seconds>]
# age = content .Created; obtained = .Metadata.LastTagTime (empty = unset).
_state() {
  printf '%s|%s|%s|%s|%s|%s\n' "${1}" "${2}" "${3}" "${4}" "${5}" "${6-}" >> "${DOCKER_STATE}"
}

_removed() {
  cat "${DOCKER_REMOVED}"
}

# ── scope is mandatory ─────────────────────────────────────────────

@test "reclaim.sh --help exits 0 and shows usage" {
  run bash "${RECLAIM}" --help
  assert_success
  assert_output --partial "reclaim.sh"
}

@test "reclaim.sh with no scope refuses (a scopeless sweep is the trap)" {
  run bash "${RECLAIM}"
  assert_failure 2
  run cat "${DOCKER_REMOVED}"
  assert_output ""
}

@test "reclaim.sh rejects a --stale window that is not a duration" {
  run bash "${RECLAIM}" --stale forever
  assert_failure 2
}

# ── layer 1: exact, per-run teardown ───────────────────────────────

@test "reclaim.sh --run removes this run's artifacts across all four kinds" {
  _state image     img1 "test-tools:ci-1001-1"          1001-1 60
  _state container ctr1 "base-ci-1001-1-ci-1"           ""     60
  _state network   net1 "ci-e2e_test-ci-1001-1_default" ""     60
  _state volume    vol1 "base-ci-1001-1_cache"          ""     60

  run bash "${RECLAIM}" --run 1001-1
  assert_success
  run _removed
  assert_line "image img1"
  assert_line "container ctr1"
  assert_line "network net1"
  assert_line "volume vol1"
}

@test "reclaim.sh --run leaves a CONCURRENT run's artifacts alone (the trap)" {
  # The failure the current CI cannot exhibit: two runs on ONE host. A
  # blanket prune would take both rows; ownership scoping takes one.
  _state image     mine   "test-tools:ci-1001-1" 1001-1 60
  _state image     theirs "test-tools:ci-1002-1" 1002-1 60
  _state container minec  "base-ci-1001-1-ci-1"  ""     60
  _state container theirc "base-ci-1002-1-ci-1"  ""     60

  run bash "${RECLAIM}" --run 1001-1
  assert_success
  run _removed
  assert_line "image mine"
  assert_line "container minec"
  refute_line "image theirs"
  refute_line "container theirc"
}

@test "reclaim.sh --run with a per-job key spares sibling jobs on the same host" {
  # why: Jobs of one run share a docker host. With a per-job key (<run>-<attempt>-<slug>) a finishing job removes only its own containers; coverage-3 must not match coverage-4 or coverage-30 (digit boundary), base#2328.
  _state container mine  "ci-42-1-coverage-3"  "" 60
  _state container other "ci-42-1-coverage-4"  "" 60
  _state container ten   "ci-42-1-coverage-30" "" 60

  run bash "${RECLAIM}" --run 42-1-coverage-3
  assert_success
  run _removed
  assert_line "container mine"
  refute_line "container other"
  refute_line "container ten"
}

@test "reclaim.sh --run does not mistake attempt 10 for attempt 1" {
  # `ci-1001-1` is a string prefix of `ci-1001-10`; a substring match
  # would let a re-running job delete the attempt that is still live.
  _state image a1  "test-tools:ci-1001-1"  "" 60
  _state image a10 "test-tools:ci-1001-10" "" 60

  run bash "${RECLAIM}" --run 1001-1
  assert_success
  run _removed
  assert_line "image a1"
  refute_line "image a10"
}

# _owns <name> <key> -- run reclaim.sh's own _name_owned_by predicate. The
# script runs main on load and is not sourceable, so the function text is
# lifted out of the shipped file rather than re-implemented here.
_owns() {
  eval "$(sed -n '/^_name_owned_by() {$/,/^}$/p' /source/script/ci/reclaim.sh)"
  _name_owned_by "${1}" "${2}"
}

@test "_name_owned_by: a run-level key does not own a per-job image name" {
  # why: key `100000-1` matched `ci-100000-1-bats-unit-1-12`, so a run-level job's --run deleted sibling jobs' images, base#2415.
  run _owns "test-tools:ci-100000-1-bats-unit-1-12" "100000-1"
  assert_failure
}

# why: guards the base#2415 fix against over-narrowing; a run-level key must keep owning its own run-level names, including a `-ci-` marker suffix.
@test "_name_owned_by: a run-level key still owns its own names" {
  run _owns "test-tools:ci-100000-1" "100000-1"
  assert_success
  run _owns "ci-100000-1:tag" "100000-1"
  assert_success
  run _owns "base-ci-1001-1-ci-1" "1001-1"
  assert_success
}

# why: the digit boundary and exact per-job matching must survive the run-level narrowing, base#2415.
@test "_name_owned_by: attempt 10 is not attempt 1, per-job keys stay exact" {
  run _owns "test-tools:ci-100000-10" "100000-1"
  assert_failure
  run _owns "test-tools:ci-100000-1-bats-unit-1-12" "100000-1-bats-unit-1-12"
  assert_success
  run _owns "test-tools:ci-100000-1-bats-unit-1-12" "100000-1-bats-unit-2-12"
  assert_failure
}

@test "reclaim.sh --run with a run-level key spares a per-job image by name" {
  # why: the per-job image is found by name only here (no ownership label), so the name predicate alone decides; per-job key still removes it, base#2415.
  _state image perjob "test-tools:ci-100000-1-bats-unit-1-12" "" 60

  run bash "${RECLAIM}" --run 100000-1
  assert_success
  run _removed
  # nothing is removed, so the output is empty and `lines` is unset (refute_line would abort under set -u)
  assert_output ""

  run bash "${RECLAIM}" --run 100000-1-bats-unit-1-12
  assert_success
  run _removed
  assert_line "image perjob"
}

@test "reclaim.sh --run finds an artifact by its ownership label alone" {
  # The loaded test-tools image is the artifact compose does not track:
  # cleanup has to be able to ask whose it is, not only what it is called.
  _state image labelled "some/unrelated-name:latest" 1001-1 60

  run bash "${RECLAIM}" --run 1001-1
  assert_success
  run _removed
  assert_line "image labelled"
}

@test "reclaim.sh --run never issues a blanket prune" {
  _state image img1 "test-tools:ci-1001-1" 1001-1 60

  run bash "${RECLAIM}" --run 1001-1
  assert_success
  run cat "${DOCKER_CALLS}"
  refute_output --partial "system prune"
  refute_output --partial "image prune"
  refute_output --partial "volume prune"
  refute_output --partial "builder prune"
  run cat "${PRUNE_CALLS}"
  assert_output ""
}

@test "reclaim.sh --dry-run reports without removing anything" {
  _state image img1 "test-tools:ci-1001-1" 1001-1 60

  run bash "${RECLAIM}" --run 1001-1 --dry-run
  assert_success
  assert_output --partial "img1"
  run cat "${DOCKER_REMOVED}"
  assert_output ""
}

# ── layer 2: age-based backstop ────────────────────────────────────

@test "reclaim.sh --stale collects a killed runner's leftovers" {
  # Nothing removes these on the normal path: the job that made them died
  # before its own teardown step could run.
  _state image     old "test-tools:ci-1001-1" 1001-1 90000
  _state container oldc "base-ci-1001-1-ci-1" ""     90000

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_line "image old"
  assert_line "container oldc"
}

@test "reclaim.sh --stale spares an in-flight run inside the window" {
  # A concurrent job's artifacts are young. Sweeping them is exactly the
  # damage the unique naming was protecting against.
  _state image young "test-tools:ci-1002-1" 1002-1 600
  _state image old   "test-tools:ci-1001-1" 1001-1 90000

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_line "image old"
  refute_line "image young"
}

@test "reclaim.sh --stale spares the current run even when its clock says old" {
  _state image mine "test-tools:ci-1001-1" 1001-1 90000

  run bash "${RECLAIM}" --run 1001-1 --stale 30h
  assert_success
  # The --run pass already took it; the stale pass must not be what
  # decides, so a run whose own artifacts predate the window (a long
  # re-run chain) is never swept out from under itself.
  run cat "${DOCKER_CALLS}"
  refute_output --partial "system prune"
}

@test "reclaim.sh --stale ignores artifacts that are not CI-owned" {
  # A developer's or another tenant's image on the same host carries
  # neither the label nor the run-keyed name.
  _state image other "ollama/ollama:latest" "" 900000

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  refute_output --partial "image other"
}

@test "reclaim.sh --stale delegates the unowned classes to prune.sh with the same window" {
  # Dangling images / unattached networks / builder cache carry no
  # ownership marker, but docker's own prune verbs skip anything in use,
  # so the sibling wrapper is the right primitive for them.
  run bash "${RECLAIM}" --stale 12h
  assert_success
  run cat "${PRUNE_CALLS}"
  assert_output --partial "--all"
  assert_output --partial "--until 12h"
}

@test "reclaim.sh --stale never touches volumes" {
  # A volume holds state, an image does not. The age of a volume is no
  # evidence about who owns it, so the backstop refuses the class.
  _state volume oldvol "base-ci-1001-1_cache" 1001-1 900000

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  refute_output --partial "volume oldvol"
}

# ── layer 2: image age is the time this host obtained it, base#2416 ──

@test "reclaim.sh --stale spares a freshly re-tagged image whose content Created is old" {
  # why: an artifact image keeps its old .Created; the per-job re-tag inherits it, so Created alone swept an image the job had just loaded, base#2416.
  _state image fresh "test-tools:ci-1002-1-job" 1002-1 46800 60

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_output ""
}

# why: the fix must not turn the sweep off; an image idle on both clocks is still reclaimed, base#2416.
@test "reclaim.sh --stale still removes an idle CI image old on both clocks" {
  _state image idle "test-tools:ci-1001-1-job" 1001-1 46800 46800

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_line "image idle"
}

# why: an image with no recorded obtained time must still be aged, by .Created, not skipped, base#2416.
@test "reclaim.sh --stale falls back to Created when the obtained time is empty" {
  _state image noobt "test-tools:ci-1001-1-job" 1001-1 46800 ""

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_line "image noobt"
}

# why: an unparseable obtained time must be reported, not silently skipped, base#2416.
@test "reclaim.sh --stale warns when an image obtained time cannot be parsed" {
  _state image weird "test-tools:ci-1001-1-job" 1001-1 46800 bad

  run bash "${RECLAIM}" --stale 12h
  assert_success
  assert_output --partial "weird"
  assert_output --partial "WARN"
}

# why: only images age by the obtained time; containers and networks keep .Created, base#2416.
@test "reclaim.sh --stale keeps judging containers and networks by .Created" {
  # A recent column 6 must not rescue a container or network: only images carry an obtained time.
  _state container oldc "base-ci-1001-1-ci-1"           "" 46800 60
  _state network   oldn "ci-e2e_test-ci-1001-1_default" "" 46800 60

  run bash "${RECLAIM}" --stale 12h
  assert_success
  run _removed
  assert_line "container oldc"
  assert_line "network oldn"
}

# why: the stale sweep preview path must keep exiting 0 with the new inspect formats, base#2416.
@test "reclaim.sh --dry-run --stale 12h exits 0 and removes nothing" {
  _state image idle "test-tools:ci-1001-1-job" 1001-1 46800 46800

  run bash "${RECLAIM}" --dry-run --stale 12h
  assert_success
  run cat "${DOCKER_REMOVED}"
  assert_output ""
}
