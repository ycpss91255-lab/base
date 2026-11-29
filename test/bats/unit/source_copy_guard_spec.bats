#!/usr/bin/env bats
#
# source_copy_guard_spec.bats -- guard against new /source tree copies (base#2451, part of base#1416)
#
# why: a byte-identical copy of the source tree makes kcov credit the lines the
# copy ran to /source, and which lines depends on run order (base#1416).
# copy_source_distinct (base#2450) copies the tree and marks every *.sh so the
# copy no longer collides. This guard finds specs that still copy /source
# with a plain cp and do not use copy_source_distinct; each such spec must be
# in the allowlist below, and the allowlist must not keep a spec that no longer
# needs it.
#
# Allowlist shrinks as the remaining specs migrate (follow-up child issues of
# base#1416). The last three entries were added after the issue text was
# written (base#2451 listed 18); they match the same pattern today.

bats_require_minimum_version 1.5.0

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  BATS_ROOT="$(cd "${BATS_TEST_DIRNAME}/.." && pwd)"

  ALLOWLIST=(
    init_existing_repo_signals_spec.bats
    init_rollback_spec.bats
    init_protected_paths_spec.bats
    wrapper_compose_dispatch_spec.bats
    gitattributes_init_spec.bats
    base_docker_namespace_spec.bats
    smoke_layout_convergence_spec.bats
    setup_cmd_spec.bats
    gitignore_sync_spec.bats
    moving_tag_lint_spec.bats
    config_gen_gates_spec.bats
    init_installed_paths_spec.bats
    fresh_clone_portability_spec.bats
    suite_prereq_spec.bats
    conf_refusal_event_spec.bats
    gomod_oracle_spec.bats
    classify_testtools_spec.bats
    smoke_harness_spec.bats
    config_gen_paths_spec.bats
    config_gen_readers_spec.bats
    upgrade_spec.bats
  )
}

# _offenders -- basenames of specs that copy /source with cp -a/-r/-R (quoted or
# not) and never mention copy_source_distinct, one per line, sorted.
_offenders() {
  local _f
  while IFS= read -r _f; do
    if ! grep -q 'copy_source_distinct' "${_f}"; then
      basename "${_f}"
    fi
  done < <(grep -rlE --include='*.bats' 'cp -[arR]+ +"?/source' "${BATS_ROOT}") \
    | sort
}

# why: stops a new spec from adding a plain /source tree copy; without it the
# kcov run-order dependence of base#1416 comes back one spec at a time.
@test "every spec that copies /source without copy_source_distinct is in the allowlist" {
  local _name _missing=()
  while IFS= read -r _name; do
    [[ -n "${_name}" ]] || continue
    local _hit=0 _a
    for _a in "${ALLOWLIST[@]}"; do
      [[ "${_a}" == "${_name}" ]] && _hit=1
    done
    (( _hit )) || _missing+=("${_name}")
  done < <(_offenders)

  if (( ${#_missing[@]} > 0 )); then
    printf 'not in allowlist (use copy_source_distinct): %s\n' "${_missing[@]}" >&2
    return 1
  fi
}

# why: base#2452 migrates the last specs to copy_source_distinct; the allowlist
# must then be empty so no spec keeps a byte-identical /source copy.
@test "allowlist is empty: no spec still copies /source with a plain cp" {
  if (( ${#ALLOWLIST[@]} > 0 )); then
    printf 'not yet migrated to copy_source_distinct: %s\n' "${ALLOWLIST[@]}" >&2
    return 1
  fi
}

# why: keeps the allowlist honest; a migrated spec left in it would hide a
# later regression of that same spec (base#2451).
@test "every allowlist entry still copies /source without copy_source_distinct" {
  local _offs _a _stale=()
  _offs="$(_offenders)"
  for _a in "${ALLOWLIST[@]}"; do
    if ! grep -qxF "${_a}" <<<"${_offs}"; then
      _stale+=("${_a}")
    fi
  done

  if (( ${#_stale[@]} > 0 )); then
    printf 'stale allowlist entry (remove it): %s\n' "${_stale[@]}" >&2
    return 1
  fi
}
