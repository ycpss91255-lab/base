#!/usr/bin/env bash
# drivers/catalog_description.sh - per-tool driver for the self-test dispatcher.
#
# Sourced library (no main): test.sh sources this near the top, after
# _lib.sh, so the _log_* / _die helpers are available. Provides
# _run_catalog_description.
#
# Contract: runs INSIDE the ci (test-tools) container where test.sh
# invokes it. References ${REPO_ROOT} (a global exported by test.sh).
# Follows drivers/home_literal.sh / drivers/changelog_entry.sh conventions
# (sourced lib, uses ${REPO_ROOT}, _log_* / _die, no main).
#
# The RULE, and the worked contrast, are base#922's and are ported here
# rather than re-derived; base#976 was the first implementation of them,
# against the catalogue rather than against the specs, and is superseded.
#
# A description does not duplicate the test name. This tree's `@test`
# names are long and already say WHAT is asserted; a description says why
# the case matters. Compare:
#
#   name: build.sh test: a fully CACHED verification stage is not reported
#         as a pass
#   desc: The load-bearing case: every check CACHED reports that nothing ran
#
# A `-` loses the second half, which is the half a reader cannot
# reconstruct later.
#
# THE CONVENTION, which matters more than this lint. The description
# answers WHY THIS CASE MATTERS -- what it defends, whether it is the
# load-bearing one, what breaks if it goes. It does NOT restate what the
# test does; the name already does that, at length. A field
# people do not know how to fill produces filler:
#
#   # why: fails on an unterminated allow-begin
#   @test "_run_changelog_entry: FAILS on an unterminated allow-begin" {
#
# which is WORSE than nothing, because it looks like information and
# passes this lint. The convention is the primary defence and this lint is
# only the floor; it is stated for spec authors in doc/test/unit.md's "How
# this catalogue is maintained" section, and repeated in the failure
# message below, because the moment somebody meets the rule is the moment
# they need to know how to satisfy it.
#
# Mechanically detecting restatement -- high token overlap between name
# and description -- was considered and NOT built. The two above differ by
# a rewording, not by a measurable distance, so the rule would fire on
# honest short descriptions and miss reworded filler; a guard whose false
# positives are the good rows teaches people to write around it. That is a
# judgement a reviewer makes.
#
# ── What this lint reads, and why it is the SPEC and not the catalogue ──
#
# The population is `^@test` over the spec trees. That is the whole
# suite, derived from a checkout, and it cannot be opted out of: base#976
# scanned doc/test/*.md instead, where a section that answered with a
# `| Category | Tests |` summary or with prose took its tests out of a
# REQUIRED field with both gates green -- 606 tests on the tree this
# replaced it on (measured 2026-09-03), plus 893 more in sections with no
# table at all. With the description at the test there is no shape to hide
# behind.
#
# The MARKER READER is shared with the generator (../spec-markers.sh), not
# copied: one `# why:` block has exactly one correct reading, and a second
# copy of that loop would agree on the day it was pasted and drift after.
# What is deliberately NOT shared is the SCAN -- which files are in scope.
# That is where leaning on the generator goes vacuous: a lint that
# inherits the generator's idea of the population agrees, by construction,
# that a spec the generator has stopped seeing has nothing to check. So
# the scan is this driver's own, and it is the whole spec tree rather than
# the five globs the catalogues happen to cover.
#
# Non-vacuity: an unusable scan root, or a scan that finds no spec files
# at all, DIES rather than reporting clean.

_CATALOG_DESC_DRIVER_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" \
  && pwd -P)"
readonly _CATALOG_DESC_DRIVER_DIR

# The marker reader, shared rather than copied. Sourcing is side-effect
# free: spec-markers.sh guards its `set -euo pipefail` on being run
# directly and defines no readonly globals, so a second source (the
# generator reaches it too) is a no-op.
# shellcheck source=script/test/spec-markers.sh
source "${_CATALOG_DESC_DRIVER_DIR}/../spec-markers.sh"

# ── Catalog description lint ─────────────────────────────────────────────────

# The spec trees, repo-root-relative. This driver's OWN scan: see the
# header on why it is not the generator's doc-to-glob map.
readonly _CATALOG_DESC_SCAN_GLOBS=(
  'test/bats/**/*_spec.bats'
  'dist/test/bats/smoke/**/*.bats'
)

# The written-out non-answers, matched case-insensitively on the whole
# trimmed marker. `nil`, `none`, `tbd`, `todo` and `unknown` carry a
# three-character run, so the "has a word in it" test below lets them
# through and this list is the only thing that refuses them. `n/a` and
# `na` do NOT -- the word rule catches them first and their entries here
# are spare. They are listed anyway, because this is the vocabulary a
# reader audits and a half-list reads as a decision that `n/a` is
# acceptable.
readonly _CATALOG_DESC_NON_ANSWERS_RE='^(n/a|na|nil|none|tbd|todo|unknown)$'

# _catalog_desc_is_placeholder <text> -- true when the marker says nothing.
#
# Empty is the first spelling. The rest is one rule: text with no
# alphanumeric run three characters long has no WORD in it, which makes
# `.`, `-`, `--`, `...` and `?` the placeholder wearing a different hat --
# and a rule people must satisfy gives them a reason to reach for one.
#
# The line is drawn at "has a word in it" rather than at a length on
# purpose. The catalogues carry honest six-character descriptions ("GPU
# on", "vi mode", "--dry-run") that say something the test name does not,
# and this driver's header already argues why a guard whose false
# positives are the good rows is worse than no guard. Whether a sentence
# merely RESTATES the name stays a judgement a reviewer makes; this only
# refuses text that makes no claim at all.
_catalog_desc_is_placeholder() {
  local _text="${1}"
  _text="${_text#"${_text%%[![:space:]]*}"}"
  _text="${_text%"${_text##*[![:space:]]}"}"
  [[ -z "${_text}" ]] && return 0
  [[ "${_text}" =~ [[:alnum:]]{3,} ]] || return 0
  local _lower="${_text,,}"
  [[ "${_lower}" =~ ${_CATALOG_DESC_NON_ANSWERS_RE} ]] && return 0
  return 1
}

# _catalog_desc_spec_files <root> -- every spec file in scope, one per
# line, repo-root-relative.
# Sorted explicitly under LC_ALL=C: this lint runs both in the musl
# test-tools container and on a glibc host, whose collations order
# `log_spec.bats` and `logrotate_spec.bats` oppositely, and a findings list
# that reorders between the two is a diff nobody can read. The globstar
# dance happens in the subshell, so nothing leaks to the caller.
_catalog_desc_spec_files() {
  local _root="$1"
  (
    shopt -s globstar
    local _glob _f
    for _glob in "${_CATALOG_DESC_SCAN_GLOBS[@]}"; do
      for _f in "${_root}"/${_glob}; do
        # `|| continue` and not `&& printf`: under pipefail the loop's
        # status is the last iteration's, so a final non-file match would
        # fail the pipeline and be reported as a broken driver.
        [[ -f "${_f}" ]] || continue
        printf '%s\n' "${_f#"${_root}"/}"
      done
    done
  ) | LC_ALL=C sort
}

# _run_catalog_description -- the dispatcher entry point.
_run_catalog_description() {
  echo "--- Running catalog description lint ---"

  local _root="${REPO_ROOT}"
  if [[ ! -d "${_root}" ]]; then
    _die ci_catalog_description \
      "scan root '${_root}' does not exist or is not a directory -- nothing would be read, so the lint would pass over the whole suite."
    return 1
  fi

  local -a _files=()
  mapfile -t _files < <(_catalog_desc_spec_files "${_root}")
  if (( ${#_files[@]} == 0 )); then
    _die ci_catalog_description \
      "no spec files under '${_root}' (looked for ${_CATALOG_DESC_SCAN_GLOBS[*]}) -- every test would be described vacuously. Point the lint at the repo root, or update the scan globs if the spec tree moved."
    return 1
  fi

  local -a _tests=() _findings=()
  local _blurb='' _rel _rec _line _marked _name _desc _code _detail
  local _total=0 _described=0 _undescribed=0 _hard=0
  local -a _hard_lines=()

  for _rel in "${_files[@]}"; do
    _spec_markers_scan "${_root}/${_rel}" _tests _findings _blurb
    if (( ${#_findings[@]} > 0 )); then
      for _rec in "${_findings[@]}"; do
        _line="${_rec%%$'\t'*}"
        _detail="${_rec#*$'\t'}"
        _code="${_detail%%$'\t'*}"
        _detail="${_detail#*$'\t'}"
        _hard_lines+=( "${_rel}:${_line}: ${_code} -- ${_detail}" )
        _hard=$(( _hard + 1 ))
      done
    fi
    (( ${#_tests[@]} > 0 )) || continue
    for _rec in "${_tests[@]}"; do
      _total=$(( _total + 1 ))
      _line="${_rec%%$'\t'*}"
      _name="${_rec#*$'\t'}"
      _marked="${_name%%$'\t'*}"
      _name="${_name#*$'\t'}"
      _desc="${_name#*$'\t'}"
      _name="${_name%%$'\t'*}"
      if (( ! _marked )); then
        _undescribed=$(( _undescribed + 1 ))
        continue
      fi
      if _catalog_desc_is_placeholder "${_desc}"; then
        _hard_lines+=( "${_rel}:${_line}: empty-marker -- the '# why:' block above '${_name}' says nothing. A cell with no word in it ('.', '--', '...') and the written-out non-answers ('n/a', 'TBD', 'TODO') are the missing sentence wearing less ink." )
        _hard=$(( _hard + 1 ))
        continue
      fi
      _described=$(( _described + 1 ))
    done
  done

  printf 'catalog description lint: tests=%d described=%d undescribed=%d (%d spec file(s))\n' \
    "${_total}" "${_described}" "${_undescribed}" \
    "${#_files[@]}"

  if (( _hard > 0 )); then
    printf '%s\n' "${_hard_lines[@]}" | LC_ALL=C sort
    # _die exits in the dispatcher; the explicit return keeps the
    # not-reached "clean" echo unreachable even where a caller stubs _die
    # to return instead of exit (e.g. the unit harness).
    _die ci_catalog_description \
      "${_hard} marker finding(s). A description is a '# why:' comment block on the lines immediately above the '@test' -- see doc/test/unit.md, 'How this catalogue is maintained'. It answers WHY THIS CASE MATTERS: what it defends, whether it is the load-bearing one, what breaks without it. It does NOT restate what the test does, which the name already says at length. Continuation lines are joined with a single space; a bare '#' line inside the block detaches it, and a block with no '@test' beneath it describes nothing."
    return 1
  fi

  echo "catalog description lint: clean"
}
