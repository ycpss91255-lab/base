#!/usr/bin/env bats
#
# Unit tests for check-base-version.sh — the per-repo base version
# monitor shipped via the subtree. Two surfaces:
#
#   * `compare <local> <remote>` — pure semver comparison, no network.
#     Exit 0 when <remote> is strictly newer (this repo is behind).
#   * `run` — full flow: resolve the local .base/.version, query base's
#     releases/latest, dedupe open tracking issues, file one when behind.
#
# `gh` is stubbed via mock_cmd so `run` never touches the network. The
# stub dispatches on "$1:$2" and reads its fixtures from MOCK_* env vars
# so each test can vary latest-release / existing-issues without
# rewriting the stub body.
#
# why: Version-compare + issue-open logic of the pull-based base version
# monitor: semver ordering (numeric, not lexical), a missing leading `v`,
# and the `run` path that opens exactly one labelled tracking issue per
# target version (dedup on an already-open one, no issue when up to date,
# loud failure on an empty API answer).

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  create_mock_dir

  SCRIPT="/source/dist/script/base/check-base-version.sh"

  # Deterministic local version via env override (the real script walks
  # up to .base/.version; tests pin it to a temp file instead).
  VERSION_FILE="${BATS_TEST_TMPDIR}/.version"
  export BASE_VERSION_FILE="${VERSION_FILE}"
  export MONITOR_LABEL="base-upgrade"

  export MOCK_CALLS="${BATS_TEST_TMPDIR}/gh-calls"
  : > "${MOCK_CALLS}"
  export MOCK_CREATED_LABELS_FILE="${BATS_TEST_TMPDIR}/gh-created-labels"
  : > "${MOCK_CREATED_LABELS_FILE}"
}

teardown() { cleanup_mock_dir; }

_stub_gh() {
  mock_cmd "gh" '
case "$1:$2" in
  api:*)        printf "%s\n" "${MOCK_LATEST}" ;;
  issue:list)   printf "%s" "${MOCK_EXISTING:-}"
                # Opt-in late write (${MOCK_EXISTING_LATE_FILE}): titles
                # that arrive only after a reader which stops reading has
                # already left, so the write finds no reader. `exec` so
                # the SIGPIPE becomes the exit status of this stub.
                if [[ -n "${MOCK_EXISTING_LATE_FILE:-}" ]]; then
                  sleep 0.2
                  exec cat "${MOCK_EXISTING_LATE_FILE}"
                fi
                ;;
  label:list)
    printf "label-list %s\n" "$*" >> "${MOCK_CALLS}"
    if [[ -n "${MOCK_LABEL_LIST_FAIL:-}" ]]; then
      printf "%s\n" "${MOCK_LABEL_LIST_ERR:-gh label list failed}" >&2
      exit 1
    fi
    _limit=30
    _search=""
    _i=3
    while (( _i <= $# )); do
      _arg="${!_i}"
      case "${_arg}" in
        --limit|-L)
          _i=$(( _i + 1 ))
          _limit="${!_i:-30}"
          ;;
        --limit=*)
          _limit="${_arg#--limit=}"
          ;;
        -L[0-9]*)
          _limit="${_arg#-L}"
          ;;
        --search|-S)
          _i=$(( _i + 1 ))
          _search="${!_i:-}"
          ;;
        --search=*)
          _search="${_arg#--search=}"
          ;;
        -S?*)
          _search="${_arg#-S}"
          ;;
      esac
      _i=$(( _i + 1 ))
    done
    _emitted=0
    _search_lc="${_search,,}"
    if [[ -n "${MOCK_LABELS:-}" ]]; then
      while IFS= read -r _lbl || [[ -n "${_lbl}" ]]; do
        [[ -n "${_lbl}" ]] || continue
        if [[ -n "${_search_lc}" && "${_lbl,,}" != *"${_search_lc}"* ]]; then
          continue
        fi
        (( _emitted < _limit )) || break
        printf "%s\n" "${_lbl}"
        _emitted=$(( _emitted + 1 ))
      done < <(printf "%s" "${MOCK_LABELS}")
    fi
    if [[ -n "${MOCK_LABELS_LATE_FILE:-}" ]]; then
      sleep 0.2
      exec cat "${MOCK_LABELS_LATE_FILE}"
    fi
    ;;
  label:create)
    printf "label-create %s\n" "$*" >> "${MOCK_CALLS}"
    if [[ -n "${MOCK_LABEL_CREATE_FAIL:-}" ]]; then
      printf "%s\n" "${MOCK_LABEL_CREATE_ERR:-gh label create failed}" >&2
      exit 1
    fi
    _i=3
    _end_flags=0
    _created=""
    while (( _i <= $# )); do
      _arg="${!_i}"
      if (( _end_flags )); then
        _created="${_arg}"
        break
      fi
      case "${_arg}" in
        --) _end_flags=1 ;;
        --color|-c|--description|-d|--repo|-R) _i=$(( _i + 1 )) ;;
        --color=*|--description=*|--repo=*|--force|-f) ;;
        -*) ;;
        *) _created="${_arg}"; break ;;
      esac
      _i=$(( _i + 1 ))
    done
    if [[ -n "${_created}" && -n "${MOCK_CREATED_LABELS_FILE:-}" ]]; then
      printf "%s\n" "${_created}" >> "${MOCK_CREATED_LABELS_FILE}"
    fi
    ;;
  issue:create)
    printf "create %s\n" "$*" >> "${MOCK_CALLS}"
    if [[ -n "${MOCK_REQUIRE_LABEL:-}" ]]; then
      _i=3
      _req_label=""
      while (( _i <= $# )); do
        _arg="${!_i}"
        case "${_arg}" in
          --label|-l)
            _i=$(( _i + 1 ))
            _req_label="${!_i:-}"
            break
            ;;
          --label=*)
            _req_label="${_arg#--label=}"
            break
            ;;
        esac
        _i=$(( _i + 1 ))
      done
      _req_lc="${_req_label,,}"
      _has_label=0
      if [[ -n "${MOCK_LABELS:-}" ]]; then
        while IFS= read -r _lbl || [[ -n "${_lbl}" ]]; do
          [[ -n "${_lbl}" ]] || continue
          if [[ "${_lbl,,}" == "${_req_lc}" ]]; then
            _has_label=1
            break
          fi
        done < <(printf "%s" "${MOCK_LABELS}")
      fi
      if (( ! _has_label )) && [[ -n "${MOCK_CREATED_LABELS_FILE:-}" && -f "${MOCK_CREATED_LABELS_FILE}" ]]; then
        while IFS= read -r _lbl || [[ -n "${_lbl}" ]]; do
          [[ -n "${_lbl}" ]] || continue
          if [[ "${_lbl,,}" == "${_req_lc}" ]]; then
            _has_label=1
            break
          fi
        done < "${MOCK_CREATED_LABELS_FILE}"
      fi
      if (( ! _has_label )); then
        printf "could not add label: '\''%s'\'' not found\n" "${_req_label}" >&2
        exit 1
      fi
    fi
    printf "https://x/issues/1\n"
    ;;
  *)            printf "unexpected gh %s\n" "$*" >&2; exit 9 ;;
esac
'
}

# ════════════════════════════════════════════════════════════════════
# compare — pure semver, numeric per-field (not lexical)
# ════════════════════════════════════════════════════════════════════

@test "compare: newer minor is behind (v0.41.0 < v0.42.0)" {
  run bash "${SCRIPT}" compare v0.41.0 v0.42.0
  assert_success
}

@test "compare: equal versions are not behind" {
  run bash "${SCRIPT}" compare v0.41.0 v0.41.0
  assert_failure
}

@test "compare: older remote is not behind" {
  run bash "${SCRIPT}" compare v0.42.0 v0.41.0
  assert_failure
}

@test "compare: newer patch is behind" {
  run bash "${SCRIPT}" compare v0.41.0 v0.41.1
  assert_success
}

@test "compare: numeric not lexical (v0.9.7 < v0.10.0)" {
  run bash "${SCRIPT}" compare v0.9.7 v0.10.0
  assert_success
}

@test "compare: newer major is behind (v0.41.0 < v1.0.0)" {
  run bash "${SCRIPT}" compare v0.41.0 v1.0.0
  assert_success
}

@test "compare: tolerates a missing leading v" {
  run bash "${SCRIPT}" compare 0.41.0 0.42.0
  assert_success
}

@test "compare: an rc number with a leading zero is read as decimal (base#2683)" {
  run bash "${SCRIPT}" compare v0.43.0-rc08 v0.43.0-rc9
  assert_success
  assert_output ""
}

@test "compare: a suffix other than rcN orders neither way and prints nothing (base#2683)" {
  run bash "${SCRIPT}" compare v0.43.0-rc9 v0.43.0-beta
  assert_failure 1
  assert_output ""
  run bash "${SCRIPT}" compare v0.43.0-beta v0.43.0-rc9
  assert_failure 1
  assert_output ""
}

@test "compare: every pair in the shared version order (base#2683)" {
  local -a _versions
  mapfile -t _versions < /source/test/fixtures/version_order.txt
  (( ${#_versions[@]} >= 24 ))
  local _i _j _want _got _bad=0
  for _i in "${!_versions[@]}"; do
    for _j in "${!_versions[@]}"; do
      _want=1
      (( _j > _i )) && _want=0
      _got=0
      bash "${SCRIPT}" compare "${_versions[_i]}" "${_versions[_j]}" || _got=$?
      if (( _got != _want )); then
        echo "compare ${_versions[_i]} ${_versions[_j]}: exit ${_got}, want ${_want}"
        _bad=$((_bad + 1))
      fi
    done
  done
  assert_equal "${_bad}" 0
}

# ════════════════════════════════════════════════════════════════════
# run — end-to-end with stubbed gh
# ════════════════════════════════════════════════════════════════════

@test "run: behind -> opens a tracking issue naming the target version" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  assert_output --partial "v0.42.0"

  run cat "${MOCK_CALLS}"
  assert_output --partial "create"
  assert_output --partial "v0.42.0"
}

@test "run: opened issue carries the base-upgrade label" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  run cat "${MOCK_CALLS}"
  assert_output --partial "base-upgrade"
}

@test "run: up to date -> no issue created" {
  echo "v0.42.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  [ ! -s "${MOCK_CALLS}" ]
}

@test "run: a repo on an rc is told when that version is released (base#2683)" {
  echo "v0.43.0-rc9" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.43.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  run cat "${MOCK_CALLS}"
  assert_output --partial "upgrade v0.43.0-rc9 -> v0.43.0"
}

@test "run: a repo on an rc ahead of the latest release gets no issue (base#2683)" {
  echo "v0.43.0-rc7" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  [ ! -s "${MOCK_CALLS}" ]
}

@test "run: existing open issue for the target -> skip (dedup)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" \
         MOCK_EXISTING="chore: .base behind base — upgrade v0.41.0 -> v0.42.0"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  [ ! -s "${MOCK_CALLS}" ]
}

@test "run: a gh still listing titles cannot make the dedupe gate miss an open issue (#905)" {
  # `gh issue list ... | <reader>` where the reader stops reading: it
  # leaves on the matching title, the gh still writing the rest of the
  # list takes SIGPIPE and exits 141, check-base-version.sh's file-scope
  # `pipefail` makes 141 the pipeline's status, and the `if` reads an
  # ALREADY-OPEN tracking issue as absent. The monitor then files a
  # second one -- and it runs weekly in every downstream repo, so the
  # duplicate is filed again on every poll until someone upgrades.
  echo "v0.41.0" > "${VERSION_FILE}"
  # Trailing newline on the early half: the late half is a separate
  # title, not a continuation of this one.
  export MOCK_LATEST="v0.42.0" \
         MOCK_EXISTING="chore: .base behind base — upgrade v0.41.0 -> v0.42.0
"
  export MOCK_EXISTING_LATE_FILE="${BATS_TEST_TMPDIR}/gh-issue-list.late"
  printf '%s\n' "chore: unrelated open issue" > "${MOCK_EXISTING_LATE_FILE}"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  assert_output --partial "already open"
  [ ! -s "${MOCK_CALLS}" ]
}

# _just_recipe_defined <word>... -> 0 iff `just <word>...` resolves in the
# justfile layering a CONSUMER actually gets: <repo>/justfile is a symlink
# to script/justfile (dist/script/justfile), and each leading word has to be
# a namespace that file's `mod?` lines register, with the last word a recipe
# in the namespace justfile that was walked to. `mod?` paths are
# repo-root-relative, and in a consumer every one of them is a symlink back
# into dist/, so dist/ is where the real file is read from.
_just_recipe_defined() {
  local _file="/source/dist/script/justfile"
  local _rel _word
  while (( $# > 1 )); do
    _word="${1}"; shift
    _rel="$(sed -nE "s/^mod\\??[[:space:]]+${_word}[[:space:]]+'([^']+)'.*/\\1/p" \
      "${_file}" | head -n1)"
    [[ -n "${_rel}" ]] || return 1
    _file="/source/dist/${_rel}"
    [[ -f "${_file}" ]] || return 1
  done
  grep -qE "^${1}([[:space:]]|:)" "${_file}"
}

# why: the command the monitor tells a human to run has to be a recipe
@test "run: the filed issue names an upgrade command a consumer's justfile defines (#1111)" {
  # The monitor's whole output is one issue in someone else's repo, and the
  # only actionable line in it is the command. `just upgrade` is not a
  # recipe in the layering a consumer gets -- that namespace is `base` --
  # so the reminder answered its own instruction with
  # `error: justfile does not contain recipe 'upgrade'`.
  #
  # Resolved against the shipped justfiles rather than compared to a string
  # copied out of the script: the justfiles are the independent source of
  # truth for what `just` accepts, so a later namespace rename turns this
  # red instead of agreeing with the stale body.
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _line
  _line="$(grep -m1 -E '^just[[:space:]]' "${MOCK_CALLS}")" \
    || { echo "the filed issue body names no 'just' command"; return 1; }

  # Drop `just` itself and the version argument; what is left is the
  # namespace path plus the recipe.
  local -a _words=() _path=()
  local _word
  read -r -a _words <<< "${_line}"
  for _word in "${_words[@]:1}"; do
    [[ "${_word}" =~ ^v?[0-9] ]] && continue
    _path+=("${_word}")
  done
  (( ${#_path[@]} > 0 )) \
    || { echo "no recipe words in: ${_line}"; return 1; }

  _just_recipe_defined "${_path[@]}" \
    || { echo "'just ${_path[*]}' is not a recipe a consumer's justfile defines"; return 1; }
}

@test "run: empty latest from API -> fails without creating an issue" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="" MOCK_EXISTING=""
  _stub_gh

  run bash "${SCRIPT}" run
  assert_failure
  [ ! -s "${MOCK_CALLS}" ]
}

_first_call_line() {
  local _prefix="$1" _line _n=0
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    _n=$(( _n + 1 ))
    if [[ "${_line}" == "${_prefix}"* ]]; then
      printf '%s\n' "${_n}"
      return 0
    fi
  done < "${MOCK_CALLS}"
  return 1
}

@test "run: behind with missing label -> creates base-upgrade label before opening issue (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="" MOCK_REQUIRE_LABEL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _create_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _create_line="$(_first_call_line "label-create ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _create_line ))
  (( _create_line < _issue_line ))

  run cat "${MOCK_CREATED_LABELS_FILE}"
  assert_output "base-upgrade"

  run grep -E '^label-create ' "${MOCK_CALLS}"
  assert_success
  assert_output --regexp '(^|[[:space:]])(--color(=|[[:space:]])|-c([[:space:]]|[^[:space:]]))'
  assert_output --regexp '(^|[[:space:]])(--description(=|[[:space:]])|-d([[:space:]]|[^[:space:]]))'
  refute_output --regexp '(^|[[:space:]])(--force|-f)([[:space:]]|$)'

  run grep -E '^create issue create ' "${MOCK_CALLS}"
  assert_success
  assert_output --partial "--label base-upgrade"
}

@test "run: custom MONITOR_LABEL -> creates and uses the custom label name (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MONITOR_LABEL="custom-base-sync"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="base-upgrade" MOCK_REQUIRE_LABEL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _create_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _create_line="$(_first_call_line "label-create ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _create_line ))
  (( _create_line < _issue_line ))

  run cat "${MOCK_CREATED_LABELS_FILE}"
  assert_output "custom-base-sync"

  run grep -E '^create issue create ' "${MOCK_CALLS}"
  assert_success
  assert_output --partial "--label custom-base-sync"
}

@test "run: partial-match label name does not count as existing (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABELS=$'base-upgrade-old\nmy-base-upgrade'
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _create_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _create_line="$(_first_call_line "label-create ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _create_line ))
  (( _create_line < _issue_line ))

  run cat "${MOCK_CREATED_LABELS_FILE}"
  assert_output "base-upgrade"
}

@test "run: label create failure -> prints reason and succeeds when issue opens (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="other"
  export MOCK_LABEL_CREATE_FAIL=1
  export MOCK_LABEL_CREATE_ERR="HTTP 403: label creation denied"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  assert_output --partial "${MOCK_LABEL_CREATE_ERR}"
  _first_call_line "label-list "
  _first_call_line "label-create "
  run grep -E '^create issue create .*--label base-upgrade( |$)' "${MOCK_CALLS}"
  assert_success
}

@test "run: incomplete label list -> still opens issue when label already exists (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="other"
  export MOCK_LABEL_CREATE_FAIL=1
  export MOCK_LABEL_CREATE_ERR="label \"base-upgrade\" already exists"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  assert_output --partial "${MOCK_LABEL_CREATE_ERR}"
  _first_call_line "label-list "
  _first_call_line "label-create "
  run grep -E '^create issue create .*--label base-upgrade( |$)' "${MOCK_CALLS}"
  assert_success
}

@test "run: multiple labels -> passes original value to issue without creating a combined label (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="other"
  export MONITOR_LABEL="base-upgrade,maintenance"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  run grep -E '^label-create .*base-upgrade,maintenance' "${MOCK_CALLS}"
  assert_failure 1
  run grep -E '^create issue create .*--label base-upgrade,maintenance( |$)' "${MOCK_CALLS}"
  assert_success
}

@test "run: behind with existing label -> queries labels without recreating and opens issue (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABELS=$'bug\nbase-upgrade\nenhancement'
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _issue_line ))
  run _first_call_line "label-create "
  assert_failure
  [ ! -s "${MOCK_CREATED_LABELS_FILE}" ]

  run grep -E '^create issue create ' "${MOCK_CALLS}"
  assert_success
  assert_output --partial "--label base-upgrade"
}

@test "run: label existence check is case-insensitive (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABELS="Base-Upgrade"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _issue_line ))
  run _first_call_line "label-create "
  assert_failure
  [ ! -s "${MOCK_CREATED_LABELS_FILE}" ]
}

@test "run: label list uses a limit above 30 so later labels are found (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  local _i _labels=""
  for _i in $(seq -w 1 30); do
    _labels+="base-upgrade-${_i}"$'\n'
  done
  _labels+="base-upgrade"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="${_labels}" MOCK_REQUIRE_LABEL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _issue_line ))
  run _first_call_line "label-create "
  assert_failure
  [ ! -s "${MOCK_CREATED_LABELS_FILE}" ]
}

@test "run: a gh still listing labels cannot make the label check miss an existing label (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABELS=$'base-upgrade\n'
  export MOCK_LABELS_LATE_FILE="${BATS_TEST_TMPDIR}/gh-label-list.late"
  printf '%s\n' "unrelated-label" > "${MOCK_LABELS_LATE_FILE}"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _list_line _issue_line
  _list_line="$(_first_call_line "label-list ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _list_line < _issue_line ))
  run _first_call_line "label-create "
  assert_failure
  [ ! -s "${MOCK_CREATED_LABELS_FILE}" ]
}

@test "run: label create failure -> prints reason and propagates issue create failure (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABEL_CREATE_FAIL=1
  export MOCK_LABEL_CREATE_ERR="HTTP 403: Resource not accessible by integration"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_failure
  assert_output --partial "HTTP 403: Resource not accessible by integration"

  assert_output --partial "could not add label:"
  _first_call_line "label-list "
  _first_call_line "label-create "
  _first_call_line "create issue create "
}

@test "run: label list failure -> prints reason, skips label creation and propagates issue create failure (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABEL_LIST_FAIL=1
  export MOCK_LABEL_LIST_ERR="HTTP 500: Internal Server Error"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_failure
  assert_output --partial "HTTP 500: Internal Server Error"

  assert_output --partial "could not add label:"
  _first_call_line "label-list "
  run _first_call_line "label-create "
  assert_failure
  _first_call_line "create issue create "
}

@test "run: up to date -> does not invoke any gh label command (#3021)" {
  echo "v0.42.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS=""
  export MOCK_LABEL_LIST_FAIL=1 MOCK_LABEL_CREATE_FAIL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  [ ! -s "${MOCK_CALLS}" ]
}

@test "run: existing open issue -> does not invoke any gh label command (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_LABELS=""
  export MOCK_EXISTING="chore: .base behind base — upgrade v0.41.0 -> v0.42.0"
  export MOCK_LABEL_LIST_FAIL=1 MOCK_LABEL_CREATE_FAIL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  [ ! -s "${MOCK_CALLS}" ]
}

@test "run: label list failure -> skips label creation and succeeds when issue opens (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS=""
  export MOCK_LABEL_LIST_FAIL=1
  export MOCK_LABEL_LIST_ERR="HTTP 502: Bad Gateway"
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success
  assert_output --partial "HTTP 502: Bad Gateway"

  run _first_call_line "label-list "
  assert_success
  run _first_call_line "label-create "
  assert_failure
  run _first_call_line "create issue create "
  assert_success
  [ ! -s "${MOCK_CREATED_LABELS_FILE}" ]
}

@test "run: an uppercase MONITOR_LABEL matches an existing lowercase label (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MONITOR_LABEL="Base-Upgrade"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_LABELS="base-upgrade" MOCK_REQUIRE_LABEL=1
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  run _first_call_line "label-list "
  assert_success
  run _first_call_line "label-create "
  assert_failure
  run grep -E '^create issue create ' "${MOCK_CALLS}"
  assert_success
  assert_output --partial "--label Base-Upgrade"
}

@test "run: a label name containing the wanted name as one word does not count as existing (#3021)" {
  echo "v0.41.0" > "${VERSION_FILE}"
  export MOCK_LATEST="v0.42.0" MOCK_EXISTING="" MOCK_REQUIRE_LABEL=1
  export MOCK_LABELS=$'base-upgrade old\nold base-upgrade'
  _stub_gh

  run bash "${SCRIPT}" run
  assert_success

  local _create_line _issue_line
  _create_line="$(_first_call_line "label-create ")"
  _issue_line="$(_first_call_line "create issue create ")"
  (( _create_line < _issue_line ))

  run cat "${MOCK_CREATED_LABELS_FILE}"
  assert_output "base-upgrade"
}
