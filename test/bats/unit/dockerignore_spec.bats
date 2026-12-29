#!/usr/bin/env bats
#
# Unit tests for the .dockerignore canonical-sync helpers in
# .base/dist/script/docker/lib/gitignore.sh.
#
# Mirrors the .gitignore canonical-sync pattern: downstream repos
# accumulate derived artifacts (.env / compose.yaml / coverage/ ...) that
# should not be shipped in the Docker build context any more than they
# should be committed. base had no .dockerignore sync at all (the file
# existed only at base's own root, hand-maintained). These helpers give a
# single source of truth + an append-missing sync wired into init.sh.
#
# The derived-artifact set is shared with _canonical_gitignore_entries
# (anything not worth committing is not worth shipping in the build
# context), so the two never drift; per-repo build-context specifics
# (script/ test/ config/, .git, docs) stay hand-maintained above the
# managed block and are never touched by the sync.
#
# why: Unit tests for the `.dockerignore` canonical-sync helpers in
# `script/docker/lib/gitignore.sh` (#604). `_canonical_dockerignore_entries`
# delegates to `_canonical_gitignore_entries` (a derived artifact not worth
# committing is not worth shipping in the build context, so the two share a
# single source and never drift); `_sync_dockerignore` + `_sync_gitignore`
# are thin wrappers over the shared `_sync_managed_entries` mechanism.

bats_require_minimum_version 1.5.0

@test "_canonical_dockerignore_entries: ignores the numbered backups of each backed-up file and no other .bak.N (#2732)" {
  run _canonical_dockerignore_entries
  assert_success
  assert_line '.env.bak.[0-9]*'
  assert_line '.env.generated.bak.[0-9]*'
  assert_line '.env.local.bak.[0-9]*'
  assert_line '.setup.conf.bak.[0-9]*'
  assert_line 'setup.toml.bak.[0-9]*'
  assert_line '.setup.conf.local.bak.[0-9]*'
  refute_line '*.bak.[0-9]*'
}

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/conf.sh
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/conf_logging.sh
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/gitignore.sh
  TMP_DIR="$(mktemp -d)"
}

teardown() {
  rm -rf "${TMP_DIR}"
}

# ════════════════════════════════════════════════════════════════════
# _canonical_dockerignore_entries
# ════════════════════════════════════════════════════════════════════

# why: Membership
@test "_canonical_dockerignore_entries: emits the derived-artifact set (#604)" {
  run _canonical_dockerignore_entries
  assert_success
  assert_line ".env"
  assert_line ".env.local"
  assert_line ".env.generated"
  assert_line ".env.bak"
  assert_line "compose.yaml"
  assert_line "setup.toml.bak"
  # setup.local.toml rides the shared list on purpose: the per-worktree
  # override is untracked machine-local config, and letting it into a build
  # context is exactly how an unversioned value would end up baked into an
  # image (PRD invariant 8's dev/field split).
  assert_line "setup.local.toml"
  assert_line "coverage/"
  assert_line ".Dockerfile.generated"
  assert_line ".docker.xauth"
}

# why: Anti-drift invariant
@test "_canonical_dockerignore_entries: shares the single canonical source with gitignore (no drift) (#604)" {
  # Derived artifacts excluded from the build context are exactly those
  # excluded from git; locking equality keeps the two from diverging.
  assert_equal "$(_canonical_dockerignore_entries)" "$(_canonical_gitignore_entries)"
}

# why: Deterministic output
@test "_canonical_dockerignore_entries: list is stable order (#604)" {
  assert_equal "$(_canonical_dockerignore_entries)" "$(_canonical_dockerignore_entries)"
}

@test "_canonical_dockerignore_entries: includes log/ via the shared canonical source (#606) (#604)" {
  # reserved log/ for; added it to _canonical_gitignore_entries
  # and it propagates here through the shared source (proving the delegation).
  run _canonical_dockerignore_entries
  assert_line "log/"
}

# ════════════════════════════════════════════════════════════════════
# _sync_dockerignore
# ════════════════════════════════════════════════════════════════════

# why: Greenfield
@test "_sync_dockerignore: creates the file when missing, with marker + all entries (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  run _sync_dockerignore "${_f}"
  assert_success
  [[ -f "${_f}" ]]
  run cat "${_f}"
  assert_line --partial "managed by template"
  assert_line ".env"
  assert_line "compose.yaml"
  assert_line "coverage/"
}

# why: Already-synced
@test "_sync_dockerignore: file with all entries already present is a no-op (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  _canonical_dockerignore_entries > "${_f}"
  local _before
  _before="$(cat "${_f}")"
  run _sync_dockerignore "${_f}"
  assert_success
  assert_equal "$(cat "${_f}")" "${_before}"
}

# why: Drift fill-in
@test "_sync_dockerignore: appends only missing entries when subset present (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  printf '%s\n' '.env' 'script/' > "${_f}"
  run _sync_dockerignore "${_f}"
  assert_success
  run grep -c '^\.env$' "${_f}"
  assert_output "1"
  run grep -c '^script/$' "${_f}"
  assert_output "1"
  run grep -c '^compose\.yaml$' "${_f}"
  assert_output "1"
}

# why: User-line preservation
@test "_sync_dockerignore: preserves hand-maintained build-context lines (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  printf '%s\n' 'script/' 'test/' 'config/' '.git' > "${_f}"
  run _sync_dockerignore "${_f}"
  assert_success
  run cat "${_f}"
  assert_line "script/"
  assert_line "test/"
  assert_line "config/"
  assert_line ".git"
}

# why: Idempotency
@test "_sync_dockerignore: idempotent — second run leaves the file unchanged (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  printf '%s\n' '.env' > "${_f}"
  _sync_dockerignore "${_f}"
  local _a
  _a="$(cat "${_f}")"
  _sync_dockerignore "${_f}"
  assert_equal "$(cat "${_f}")" "${_a}"
}

# why: Single-marker invariant
@test "_sync_dockerignore: marker added only once across re-syncs (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  _sync_dockerignore "${_f}"
  _sync_dockerignore "${_f}"
  run grep -c 'managed by template' "${_f}"
  assert_output "1"
}

# why: Trailing-newline guard
@test "_sync_dockerignore: file without trailing newline gets one before append (#604)" {
  local _f="${TMP_DIR}/.dockerignore"
  printf 'script/' > "${_f}"
  _sync_dockerignore "${_f}"
  run grep -xF 'script/' "${_f}"
  assert_success
  run grep -xF '.env' "${_f}"
  assert_success
}

_docker_canonical_without() {
  local _entry _skip _found
  while IFS= read -r _entry; do
    [[ -n "${_entry}" ]] || continue
    _found=0
    for _skip in "$@"; do
      if [[ "${_entry}" == "${_skip}" ]]; then
        _found=1
        break
      fi
    done
    (( _found )) || printf '%s\n' "${_entry}"
  done < <(_canonical_dockerignore_entries)
}

_docker_to_crlf() {
  local _line
  while IFS= read -r _line; do
    printf '%s\r\n' "${_line}"
  done
}

@test "_sync_dockerignore: matches CRLF entries without duplicating and preserves CRLF (#2994)" {
  local _f="${TMP_DIR}/.dockerignore" _want="${TMP_DIR}/want"
  printf 'script/\r\n.env\r\ncompose.yaml\r\n' > "${_f}"
  {
    printf 'script/\r\n.env\r\ncompose.yaml\r\n'
    printf '# managed by template (do not remove)\r\n'
    _docker_canonical_without .env compose.yaml | _docker_to_crlf
  } > "${_want}"
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
}

@test "_sync_dockerignore: CRLF file without trailing newline terminates last line and appends in CRLF (#2994)" {
  local _f="${TMP_DIR}/.dockerignore" _want="${TMP_DIR}/want"
  printf 'script/\r\n.env\r\ncompose.yaml' > "${_f}"
  {
    printf 'script/\r\n.env\r\ncompose.yaml\r\n'
    printf '# managed by template (do not remove)\r\n'
    _docker_canonical_without .env compose.yaml | _docker_to_crlf
  } > "${_want}"
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
}

@test "_sync_dockerignore: complete CRLF file is left byte-identical without appending (#2994)" {
  local _f="${TMP_DIR}/.dockerignore" _want="${TMP_DIR}/want"
  {
    printf 'script/\r\n# managed by template (do not remove)\r\n'
    _canonical_dockerignore_entries | _docker_to_crlf
  } > "${_f}"
  cp -- "${_f}" "${_want}"
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
}

@test "_sync_dockerignore: mixed CRLF and LF file matches both without converting existing lines and appends in LF (#2994)" {
  local _f="${TMP_DIR}/.dockerignore" _want="${TMP_DIR}/want"
  printf 'script/\r\n.env\r\ntest/\ncompose.yaml\n# managed by template (do not remove)\r\n' > "${_f}"
  {
    cat -- "${_f}"
    _docker_canonical_without .env compose.yaml
  } > "${_want}"
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
  run _sync_dockerignore "${_f}"
  assert_success
  run cmp -- "${_want}" "${_f}"
  assert_success
}
