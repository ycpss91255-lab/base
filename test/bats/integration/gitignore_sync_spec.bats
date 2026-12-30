#!/usr/bin/env bats
#
# Integration: .gitignore sync via init.sh (new + existing) and upgrade.sh.
#
# The lib functions are unit-tested in test/unit/gitignore_spec.bats;
# this spec wires them through the user-facing entry points and proves
# the v0.12.x → v0.12.4 batch upgrade will heal the 15-repo
# tracked-compose.yaml drift in one shot, no separate sweep required.
#
# why: End-to-end coverage that wires `lib/gitignore.sh` through `init.sh`'s
# new-repo + existing-repo paths and `upgrade.sh`'s commit step. Standalone
# fixture (independent of `upgrade_spec.bats`'s stub-init fixture) because
# gitignore sync requires the **real** `init.sh` to run during Step 3 of
# `upgrade.sh`. Issue #172.

bats_require_minimum_version 1.5.0

@test "build reset prompt lists only destinations that end up holding the originals (#2732)" {
  bash .base/dist/script/base/init.sh
  local f line src dst listed
  echo '# mine' > setup.toml
  echo '# mine' > .env
  echo '# mine' >> .env.generated
  for f in setup.toml .env .env.generated; do
    cp "$f" "$f.original"
  done
  echo '# first' > setup.toml.bak
  cp setup.toml setup.toml.bak.3
  echo '# first' > .env.bak
  run bash script/build.sh --reset-conf </dev/null
  assert_failure 1
  assert_output --partial "(backup → $REPO_DIR/.env.bak.1)"
  assert_output --partial "(backup → $REPO_DIR/.env.generated.bak)"
  listed="$(grep -F '(backup → ' <<< "$output")"
  create_mock_dir
  export CONFIG_GEN_IMAGE=config-gen:setup-spec
  mock_cmd docker 'if [[ "$1" == run ]]; then exec /usr/local/bin/toml-bridge --tables; fi'
  run bash script/build.sh --reset-conf -y
  cleanup_mock_dir
  assert_success
  while IFS= read -r line; do
    src="${line%%" (backup → "*}"
    dst="${line##*"(backup → "}"
    cmp "${src#"${src%%[![:space:]]*}"}.original" "${dst%)}"
  done <<< "$listed"
  refute [ -e setup.toml.bak.1 ]
}

@test "init prints working numbered restore commands for all three files in each locale (#2732)" {
  local lang f cmd
  for lang in en zh-TW zh-CN ja; do
    for f in setup.toml .env .env.generated; do
      rm -f "$f.bak.1"
      echo '# first' > "$f.bak"
      echo "# mine $f" > "$f"
    done
    run bash .base/dist/script/base/init.sh --gen-conf --force --lang "$lang"
    assert_success
    for f in setup.toml .env .env.generated; do
      cmd="cp -- $REPO_DIR/$f.bak.1 $REPO_DIR/$f"
      assert_output --partial "$cmd"
      rm -f "$f"
      bash -c "$cmd"
      assert_equal "$(cat "$f")" "# mine $f"
    done
  done
}

@test "init.sh new-repo: both ignore files limit numbered backups to one through three digits (#2732)" {
  bash .base/dist/script/base/init.sh
  local file name digits
  for file in .gitignore .dockerignore; do
    for name in "${_backup_names[@]}"; do
      grep -qxF -- "$name.bak" "$file"
      run grep -xF -- "$name.bak.[0-9]*" "$file"
      assert_failure 1
      for digits in '[0-9]' '[0-9][0-9]' '[0-9][0-9][0-9]'; do
        grep -qxF -- "$name.bak.$digits" "$file"
        run grep -xF -- "*.bak.$digits" "$file"
        assert_failure 1
      done
    done
    run grep -xF -- '*.bak.[0-9]*' "$file"
    assert_failure 1
  done
}

@test "build reset prompt names the actual numbered backup (#2732)" {
  bash .base/dist/script/base/init.sh
  echo '# first' > setup.toml.bak
  echo '# mine' > setup.toml
  run bash script/build.sh --reset-conf </dev/null
  assert_failure 1
  local prompt="$output"
  create_mock_dir
  export CONFIG_GEN_IMAGE=config-gen:setup-spec
  mock_cmd docker 'if [[ "$1" == run ]]; then exec /usr/local/bin/toml-bridge --tables; fi'
  run bash script/build.sh --reset-conf -y
  cleanup_mock_dir
  assert_success
  [[ "$prompt" == *"(backup → $REPO_DIR/setup.toml.bak.1)"* ]] || fail "$prompt"
  assert_equal "$(cat setup.toml.bak)" '# first'
  assert_equal "$(cat setup.toml.bak.1)" '# mine'
}

@test "init refuses an unusable backup destination without changing the source (#2732)" {
  echo '# MINE' > setup.toml
  mkdir setup.toml.bak
  run bash .base/dist/script/base/init.sh --gen-conf --force
  assert_failure
  assert_equal "$(cat setup.toml)" '# MINE'
  refute [ -e setup.toml.bak/setup.toml ]
}

@test "init --gen-conf --force preserves the first backup across repeated resets (#2732)" {
  cp .base/dist/setup.toml setup.toml
  echo '# MINE' >> setup.toml
  cp setup.toml original
  run bash .base/dist/script/base/init.sh --gen-conf --force
  assert_success
  cmp original setup.toml.bak
  run bash .base/dist/script/base/init.sh --gen-conf --force
  assert_success
  cmp original setup.toml.bak
  cmp .base/dist/setup.toml setup.toml.bak.1
  assert_output --partial 'setup.toml.bak.1'
  run bash .base/dist/script/base/init.sh --gen-conf --force
  assert_success
  refute [ -e setup.toml.bak.2 ]
}

@test "upgrade delegated force reset preserves the first backup (#2732)" {
  git init -q
  echo '# MINE' > setup.toml
  run bash .base/dist/script/base/upgrade.sh --gen-conf --force
  assert_success
  run bash .base/dist/script/base/upgrade.sh --gen-conf --force
  assert_success
  assert_equal "$(cat setup.toml.bak)" '# MINE'
  cmp .base/dist/setup.toml setup.toml.bak.1
}

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"

  TMP_ROOT="$(mktemp -d)"
  REPO_DIR="${TMP_ROOT}/myrepo"
  mkdir -p "${REPO_DIR}/.base"
  cp -a /source/. "${REPO_DIR}/.base/"
  # A real vendored subtree never carries `.git`; `cp -a /source/.` copies
  # the source checkout's `.git`, which the self-run guard (ADR-00000011
  # sec.8) reads as "this is the base source". Strip it so the fixture
  # matches a genuine `.base/` subtree.
  rm -rf "${REPO_DIR}/.base/.git"
  cd "${REPO_DIR}"
}

teardown() {
  rm -rf "${TMP_ROOT}"
}

# ════════════════════════════════════════════════════════════════════
# init.sh new-repo path: .gitignore is created via lib (single source)
# ════════════════════════════════════════════════════════════════════

@test "init.sh new-repo: .gitignore contains all canonical entries (#507: runtime.env retired)" {
  bash .base/dist/script/base/init.sh
  local _entry
  for _entry in .env .env.local .env.generated .env.bak compose.yaml setup.toml.bak coverage/ .Dockerfile.generated; do
    run grep -xF "${_entry}" "${REPO_DIR}/.gitignore"
    assert_success
  done
}

# why: Marker comment present
@test "init.sh new-repo: .gitignore has the 'managed by template' marker" {
  bash .base/dist/script/base/init.sh
  run grep -F 'managed by template' "${REPO_DIR}/.gitignore"
  assert_success
}

@test "init.sh new-repo: .dockerignore contains all canonical derived entries (#604)" {
  bash .base/dist/script/base/init.sh
  assert [ -f "${REPO_DIR}/.dockerignore" ]
  local _entry
  for _entry in .env .env.local .env.generated .env.bak compose.yaml setup.toml.bak coverage/ .Dockerfile.generated; do
    run grep -xF "${_entry}" "${REPO_DIR}/.dockerignore"
    assert_success
  done
}

@test "init.sh new-repo: .dockerignore has the 'managed by template' marker (#604)" {
  bash .base/dist/script/base/init.sh
  run grep -F 'managed by template' "${REPO_DIR}/.dockerignore"
  assert_success
}

@test "init.sh new-repo: log/ lands in BOTH the .gitignore and .dockerignore canonical sets (#606)" {
  bash .base/dist/script/base/init.sh
  run grep -xF 'log/' "${REPO_DIR}/.gitignore"
  assert_success
  run grep -xF 'log/' "${REPO_DIR}/.dockerignore"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# init.sh existing-repo path: sync + untrack the 15-repo drift case
# ════════════════════════════════════════════════════════════════════

_backup_names=(.env .env.generated .env.local .setup.conf setup.toml .setup.conf.local setup.local.toml)

_seed_old_backup_rules() {
  _seed_existing_repo
  local file
  for file in .gitignore .dockerignore; do
    {
      printf '%s\n' '# managed by template (do not remove)'
      printf '%s.bak.[0-9]*\n' "${_backup_names[@]}"
    } >> "$file"
  done
  git add .gitignore .dockerignore
}

@test "init.sh keeps committed numbered backup examples intact (#3218)" {
  _seed_old_backup_rules
  local name file
  for name in "${_backup_names[@]}"; do
    file="$name.bak.1.example"
    printf '%s\n' "$name" > "$file"
    git add -f -- "$file"
  done
  git commit -qm examples
  bash .base/dist/script/base/init.sh
  for name in "${_backup_names[@]}"; do
    file="$name.bak.1.example"
    run git ls-files --error-unmatch -- "$file"
    assert_success
    git diff --exit-code HEAD -- "$file"
  done
}

@test "init.sh untracks and ignores only plain and one to three digit backups (#3218)" {
  _seed_old_backup_rules
  local name suffix file
  for name in "${_backup_names[@]}"; do
    for suffix in '' .1 .12 .123; do
      file="$name.bak$suffix"
      printf '%s\n' "$file" > "$file"
      git add -f -- "$file"
    done
  done
  git commit -qm backups
  bash .base/dist/script/base/init.sh
  for name in "${_backup_names[@]}"; do
    for suffix in '' .1 .12 .123; do
      file="$name.bak$suffix"
      run git ls-files -- "$file"
      assert_success
      assert_output ""
      assert_equal "$(cat "$file")" "$file"
      run git check-ignore -q -- "$file"
      assert_success
    done
  done
  for name in "${_backup_names[@]}"; do
    for suffix in 1.example 12.example 12a 1000; do
      run git check-ignore -q -- "$name.bak.$suffix"
      assert_failure 1
    done
  done
}

@test "init.sh retires only managed backup globs and leaves both ignore files stable (#3218)" {
  _seed_old_backup_rules
  local file name
  printf '%s.bak.[0-9]*\n' "${_backup_names[@]}" > "$TMP_ROOT/user"
  for file in .gitignore .dockerignore; do
    cat "$TMP_ROOT/user" "$file" > "$TMP_ROOT/combined"
    cp "$TMP_ROOT/combined" "$file"
  done
  bash .base/dist/script/base/init.sh
  for file in .gitignore .dockerignore; do
    head -n 7 "$file" > "$TMP_ROOT/prefix"
    cmp "$TMP_ROOT/user" "$TMP_ROOT/prefix"
    grep -q '^# managed by template' "$file"
    for name in "${_backup_names[@]}"; do
      run grep -cxF -- "$name.bak.[0-9]*" "$file"
      assert_success
      assert_output 1
    done
    cp "$file" "$TMP_ROOT/$file"
  done
  bash .base/dist/script/base/init.sh
  for file in .gitignore .dockerignore; do
    cmp "$TMP_ROOT/$file" "$file"
  done
}

_seed_existing_repo() {
  # Mirror the v0.12.1-era 15-repo state: Dockerfile present (so init.sh
  # takes the existing-repo path), partial canonical .gitignore (`.env`
  # only) plus a user-defined entry, compose.yaml committed.
  echo "FROM alpine" > "${REPO_DIR}/Dockerfile"
  git -C "${REPO_DIR}" init -q -b main
  git -C "${REPO_DIR}" config user.email t@t
  git -C "${REPO_DIR}" config user.name t
  cat > "${REPO_DIR}/.gitignore" <<'EOF'
.env
.claude/
EOF
  echo "services: {}" > "${REPO_DIR}/compose.yaml"
  git -C "${REPO_DIR}" add -A
  git -C "${REPO_DIR}" commit -q -m "init"
}

# why: Drift fill-in
@test "init.sh existing-repo: appends missing canonical entries to user .gitignore" {
  _seed_existing_repo
  bash .base/dist/script/base/init.sh

  # User entry preserved verbatim
  run grep -xF '.claude/' "${REPO_DIR}/.gitignore"
  assert_success
  # Pre-existing canonical entry preserved (no duplicate)
  run grep -c '^\.env$' "${REPO_DIR}/.gitignore"
  assert_output "1"
  # All previously-missing canonical entries now present
  run grep -xF 'compose.yaml' "${REPO_DIR}/.gitignore"
  assert_success
  run grep -xF '.env.bak' "${REPO_DIR}/.gitignore"
  assert_success
  run grep -xF 'setup.toml.bak' "${REPO_DIR}/.gitignore"
  assert_success
  run grep -xF 'coverage/' "${REPO_DIR}/.gitignore"
  assert_success
  run grep -xF '.Dockerfile.generated' "${REPO_DIR}/.gitignore"
  assert_success
}

# why: 15-repo drift heal
@test "init.sh existing-repo: untracks compose.yaml that was committed" {
  _seed_existing_repo
  # Sanity: compose.yaml is tracked before init.sh runs
  run git -C "${REPO_DIR}" ls-files compose.yaml
  assert_output "compose.yaml"

  bash .base/dist/script/base/init.sh

  # No longer in index
  run git -C "${REPO_DIR}" ls-files compose.yaml
  assert_output ""
  # Still on disk — user's working copy untouched
  [[ -f "${REPO_DIR}/compose.yaml" ]]
}

# why: 2-file model: setup.conf is user override
@test "init.sh existing-repo: setup.conf stays committed across init runs (#201)" {
  # <repo>/setup.toml is the user's committed override.
  # init.sh must NOT untrack it on existing-repo init; .gitignore sync
  # must NOT add it.
  _seed_existing_repo
  mkdir -p "${REPO_DIR}"
  cat > "${REPO_DIR}/setup.toml" <<'EOF'
[network]
mode = "bridge"

[[volumes]]
source = "${WS_PATH}"
target = "/home/${USER_NAME}/work"
EOF
  git -C "${REPO_DIR}" add setup.toml
  git -C "${REPO_DIR}" commit -q -m "track setup.conf"

  bash .base/dist/script/base/init.sh

  # setup.conf still tracked by git
  run git -C "${REPO_DIR}" ls-files setup.toml
  assert_output "setup.toml"
  # Content unchanged
  run grep -F 'mode = "bridge"' "${REPO_DIR}/setup.toml"
  assert_success
  # Not in .gitignore
  run grep -E '^setup\.conf$' "${REPO_DIR}/.gitignore"
  assert_failure
}

# why: Re-run no-op
@test "init.sh existing-repo: idempotent — second run produces no .gitignore changes" {
  _seed_existing_repo
  bash .base/dist/script/base/init.sh
  local _first
  _first="$(cat "${REPO_DIR}/.gitignore")"

  bash .base/dist/script/base/init.sh
  local _second
  _second="$(cat "${REPO_DIR}/.gitignore")"

  assert_equal "${_second}" "${_first}"
}

@test "init.sh existing-repo: appends missing canonical entries to a user .dockerignore, preserving build-context lines (#604)" {
  _seed_existing_repo
  # User-authored .dockerignore with a hand-maintained build-context line
  # plus one already-present canonical entry.
  printf '%s\n' 'script/' '.env' > "${REPO_DIR}/.dockerignore"
  bash .base/dist/script/base/init.sh

  # Hand-maintained build-context line preserved
  run grep -xF 'script/' "${REPO_DIR}/.dockerignore"
  assert_success
  # Pre-existing canonical entry not duplicated
  run grep -c '^\.env$' "${REPO_DIR}/.dockerignore"
  assert_output "1"
  # Previously-missing canonical entries appended
  run grep -xF 'compose.yaml' "${REPO_DIR}/.dockerignore"
  assert_success
  run grep -xF 'coverage/' "${REPO_DIR}/.dockerignore"
  assert_success
}

@test "init.sh existing-repo: idempotent — second run produces no .dockerignore changes (#604)" {
  _seed_existing_repo
  printf '%s\n' 'script/' > "${REPO_DIR}/.dockerignore"
  bash .base/dist/script/base/init.sh
  local _first
  _first="$(cat "${REPO_DIR}/.dockerignore")"

  bash .base/dist/script/base/init.sh
  local _second
  _second="$(cat "${REPO_DIR}/.dockerignore")"

  assert_equal "${_second}" "${_first}"
}

# ════════════════════════════════════════════════════════════════════
# upgrade.sh end-to-end: subtree pull → init.sh sync → single commit
# ════════════════════════════════════════════════════════════════════
#
# Standalone fixture (independent of upgrade_spec.bats's stub-init fixture)
# because gitignore sync requires the REAL init.sh to run during Step 3.

_seed_upgrade_fixture() {
  TMPL_WORK="${BATS_TEST_TMPDIR}/template_work"
  TMPL_BARE="${BATS_TEST_TMPDIR}/template.git"
  DOWN_DIR="${BATS_TEST_TMPDIR}/downstream"

  # Build a "template" snapshot containing the real init.sh + lib + a
  # passthrough setup.sh stub. init.sh / upgrade.sh live deep at
  # dist/script/base/ and self-locate the subtree root via the
  # `.version` + `dist/` walk-up markers seeded here.
  mkdir -p "${TMPL_WORK}/dist/script/docker/lib" \
           "${TMPL_WORK}/dist/script/base"
  echo "v9.0.0" > "${TMPL_WORK}/.version"
  cp /source/dist/script/base/init.sh "${TMPL_WORK}/dist/script/base/init.sh"
  cp /source/dist/script/base/upgrade.sh "${TMPL_WORK}/dist/script/base/upgrade.sh"
  # Both source their sibling upstream.sh at load (the one definition of
  # the upstream slug / clone URL), so the snapshot ships it too.
  cp /source/dist/script/base/upstream.sh "${TMPL_WORK}/dist/script/base/upstream.sh"
  # init.sh also sources its sibling just-version.sh, the one declaration
  # of the pinned `just` runner version; it reads ARG JUST_VERSION out of
  # the snapshot's own dockerfile/Dockerfile.test-tools, so ship both.
  cp /source/dist/script/base/just-version.sh "${TMPL_WORK}/dist/script/base/just-version.sh"
  mkdir -p "${TMPL_WORK}/dockerfile"
  cp /source/dockerfile/Dockerfile.test-tools "${TMPL_WORK}/dockerfile/Dockerfile.test-tools"
  cp /source/dist/script/docker/lib/gitignore.sh "${TMPL_WORK}/dist/script/docker/lib/gitignore.sh"
  # init.sh / upgrade.sh source _lib.sh on load (route _log / _error
  # through _log_info / _log_err). _lib.sh sources i18n.sh + lib/*.sh
  # sub-libs, so copy all three surfaces.
  cp /source/dist/script/docker/lib/_lib.sh "${TMPL_WORK}/dist/script/docker/lib/_lib.sh"
  cp /source/dist/script/docker/lib/i18n.sh "${TMPL_WORK}/dist/script/docker/lib/i18n.sh"
  cp /source/dist/script/docker/lib/* "${TMPL_WORK}/dist/script/docker/lib/"
  mkdir -p "${TMPL_WORK}/dist/script/docker/wrapper"
  printf '#!/usr/bin/env bash\nexit 0\n' > "${TMPL_WORK}/dist/script/docker/wrapper/setup.sh"
  # _create_symlinks references these paths; empty stubs keep ln -sf happy.
  for _f in build.sh run.sh exec.sh stop.sh setup_tui.sh; do
    : > "${TMPL_WORK}/dist/script/docker/wrapper/${_f}"
  done
  : > "${TMPL_WORK}/dist/script/justfile"
  : > "${TMPL_WORK}/dist/script/docker/justfile.docker"
  : > "${TMPL_WORK}/.hadolint.yaml"
  chmod +x "${TMPL_WORK}/dist/script/base/init.sh" \
           "${TMPL_WORK}/dist/script/base/upgrade.sh" \
           "${TMPL_WORK}/dist/script/docker/wrapper/setup.sh"

  git -C "${TMPL_WORK}" init -q -b main
  git -C "${TMPL_WORK}" config user.email t@t
  git -C "${TMPL_WORK}" config user.name t
  git -C "${TMPL_WORK}" add -A
  git -C "${TMPL_WORK}" commit -q -m "v9.0.0"
  git -C "${TMPL_WORK}" tag v9.0.0

  # Bump to v9.0.1 (no real change beyond the version file — sufficient
  # to drive an upgrade run).
  echo "v9.0.1" > "${TMPL_WORK}/.version"
  git -C "${TMPL_WORK}" add -A
  git -C "${TMPL_WORK}" commit -q -m "v9.0.1"
  git -C "${TMPL_WORK}" tag v9.0.1

  git init --bare -q "${TMPL_BARE}"
  git -C "${TMPL_WORK}" push -q "${TMPL_BARE}" v9.0.0 v9.0.1 main

  # Downstream consumer: Dockerfile (so init.sh existing-repo path
  # fires), partial .gitignore, tracked compose.yaml, main.yaml with
  # @v9.0.0 references for the @tag rewrite step.
  mkdir -p "${DOWN_DIR}/.github/workflows"
  git -C "${DOWN_DIR}" init -q -b main
  git -C "${DOWN_DIR}" config user.email t@t
  git -C "${DOWN_DIR}" config user.name t
  echo "FROM alpine" > "${DOWN_DIR}/Dockerfile"
  echo "services: {}" > "${DOWN_DIR}/compose.yaml"
  cat > "${DOWN_DIR}/.gitignore" <<'EOF'
.env
.claude/
EOF
  cat > "${DOWN_DIR}/.github/workflows/main.yaml" <<'YAML'
jobs:
  build:
    uses: ycpss91255-lab/base/.github/workflows/build-worker.yaml@v9.0.0
  release:
    uses: ycpss91255-lab/base/.github/workflows/release-worker.yaml@v9.0.0
YAML
  git -C "${DOWN_DIR}" add -A
  git -C "${DOWN_DIR}" commit -q -m "initial"

  git -C "${DOWN_DIR}" subtree add -q --prefix=.base \
    "file://${TMPL_BARE}" v9.0.0 --squash
}

# why: One-shot upgrade
@test "upgrade.sh end-to-end: synced .gitignore + untracked compose.yaml in single commit" {
  _seed_upgrade_fixture
  cd "${DOWN_DIR}"

  run env TEMPLATE_REMOTE="file://${TMPL_BARE}" \
      ./.base/dist/script/base/upgrade.sh v9.0.1
  assert_success
  assert_output --partial "Done! Upgraded to v9.0.1"

  # .gitignore now contains all canonical entries
  run grep -xF 'compose.yaml' "${DOWN_DIR}/.gitignore"
  assert_success
  run grep -xF '.env.bak' "${DOWN_DIR}/.gitignore"
  assert_success
  run grep -xF 'coverage/' "${DOWN_DIR}/.gitignore"
  assert_success
  # User .claude/ line preserved
  run grep -xF '.claude/' "${DOWN_DIR}/.gitignore"
  assert_success
  # compose.yaml untracked from index, file still on disk
  run git -C "${DOWN_DIR}" ls-files compose.yaml
  assert_output ""
  [[ -f "${DOWN_DIR}/compose.yaml" ]]

  # The .gitignore + index removal landed in the workflow @tag commit,
  # not as a stray uncommitted change. We only assert tracked-side
  # cleanliness — the first init.sh on this fixture also creates new
  # symlinks (build.sh, run.sh, ...) that show up as untracked, which
  # is expected and orthogonal to
  run git -C "${DOWN_DIR}" diff --quiet HEAD
  assert_success
}

# why: Re-upgrade clean
@test "upgrade.sh end-to-end: idempotent on a second run — no extra commits" {
  _seed_upgrade_fixture
  cd "${DOWN_DIR}"

  env TEMPLATE_REMOTE="file://${TMPL_BARE}" \
      ./.base/dist/script/base/upgrade.sh v9.0.1 >/dev/null
  local _post_first
  _post_first="$(git -C "${DOWN_DIR}" rev-parse HEAD)"

  run env TEMPLATE_REMOTE="file://${TMPL_BARE}" \
      ./.base/dist/script/base/upgrade.sh v9.0.1
  assert_success
  assert_output --partial "Already at v9.0.1"

  local _post_second
  _post_second="$(git -C "${DOWN_DIR}" rev-parse HEAD)"
  assert_equal "${_post_second}" "${_post_first}"
}
