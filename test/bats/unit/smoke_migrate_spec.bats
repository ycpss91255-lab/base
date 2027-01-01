#!/usr/bin/env bats
#
# why: Mirrors `lib/smoke_migrate.sh`. v0.42.0 moved the repo-owned smoke
# tree from a flat `test/smoke/` to the per-stage `test/bats/smoke/` layout
# and shipped no migration for it, so a repo upgraded from v0.41.0 keeps a
# shape a fresh bootstrap of the same tag never produces.
#
# The move is behaviour-preserving by construction: the pre-v0.42.0
# Dockerfile copies the whole flat tree into EVERY `-test` stage, and
# `shared/` is defined as "runs on every stage". So every spec lands in
# `shared/` -- deciding which ones belong to one stage is a per-repo
# judgement this migration deliberately does not make.
#
# Apply policy: a shape it recognises is
# healed idempotently; anything ambiguous is warned about and left alone,
# never force-rewritten.

bats_require_minimum_version 1.5.0

LIB="/source/dist/script/docker/lib"

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# _src
#   Source the lib in a fresh shell so each test drives the real function
#   body. _lib.sh brings in _log_* for the warn/skip messaging.
_src() {
  printf 'source %s/_lib.sh; source %s/smoke_migrate.sh' "${LIB}" "${LIB}"
}

# _seed_flat <spec-name>...
#   Lay down the pre-v0.42.0 shape: a flat test/smoke/ holding the named
#   specs.
_seed_flat() {
  mkdir -p "${TEMP_DIR}/test/smoke"
  local _n
  for _n in "$@"; do
    printf '@test "%s" { :; }\n' "${_n}" > "${TEMP_DIR}/test/smoke/${_n}.bats"
  done
}

# ── the move itself ─────────────────────────────────────────────────────────

# why: The move itself: every spec lands in the shared baseline
@test "_migrate_smoke_tree moves flat specs into the shared baseline (#1044)" {
  _seed_flat ros_env camera_config
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/camera_config.bats" ]
  assert [ ! -e "${TEMP_DIR}/test/smoke" ]
}

# why: A moved spec is the same file, not a regenerated one
@test "_migrate_smoke_tree preserves spec contents verbatim (#1044)" {
  _seed_flat ros_env
  printf '@test "mine" { [ 1 = 1 ]; }\n' > "${TEMP_DIR}/test/smoke/ros_env.bats"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats"
  assert_output --partial '@test "mine"'
}

# why: Helpers move with the specs that load them
@test "_migrate_smoke_tree carries a non-.bats helper across too (#1044)" {
  _seed_flat ros_env
  printf 'helper() { :; }\n' > "${TEMP_DIR}/test/smoke/test_helper.bash"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/test_helper.bash" ]
}

# why: The migrated repo gains the folders a fresh one has
@test "_migrate_smoke_tree creates the per-stage folders a fresh repo has (#1044)" {
  _seed_flat ros_env
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/devel-test/.gitkeep" ]
  assert [ -f "${TEMP_DIR}/test/bats/smoke/runtime-test/.gitkeep" ]
}

# ── inertness ───────────────────────────────────────────────────────────────

# why: Nothing to migrate creates nothing
@test "_migrate_smoke_tree is inert when there is no flat tree (#1044)" {
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ ! -e "${TEMP_DIR}/test/bats" ]
}

# why: Idempotent: a second run neither moves nor clobbers
@test "_migrate_smoke_tree is inert on a second run (#1044)" {
  _seed_flat ros_env
  bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats"
  assert_output --partial '@test "ros_env"'
}

# why: A repo past this migration is not disturbed by it
@test "_migrate_smoke_tree leaves a repo already on the new layout alone (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  printf 'mine\n' > "${TEMP_DIR}/test/bats/smoke/shared/keep.bats"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  run cat "${TEMP_DIR}/test/bats/smoke/shared/keep.bats"
  assert_output --partial 'mine'
}

# why: test/smoke_helpers merely starts with the retired name
@test "_migrate_smoke_tree does not claim a prefix-sharing sibling (#1044)" {
  mkdir -p "${TEMP_DIR}/test/smoke_helpers"
  printf 'sibling\n' > "${TEMP_DIR}/test/smoke_helpers/x.bash"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/smoke_helpers/x.bash" ]
  assert [ ! -e "${TEMP_DIR}/test/bats" ]
}

# ── conflict: never destroy ─────────────────────────────────────────────────

# why: A name collision destroys neither file
@test "_migrate_smoke_tree keeps both sides when a name already exists at the destination (#1044)" {
  _seed_flat ros_env
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  printf 'destination\n' > "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  # The destination file is authoritative and is not overwritten.
  run cat "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats"
  assert_output --partial 'destination'
  # The source is left in place for the user to reconcile, not deleted.
  assert [ -f "${TEMP_DIR}/test/smoke/ros_env.bats" ]
}

# why: The declined file is named, so the user can act on it
@test "_migrate_smoke_tree names the conflict it declined (#1044)" {
  _seed_flat ros_env
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  printf 'destination\n' > "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats"
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert_output --partial 'ros_env.bats'
}

# ── coupling: never move files the Dockerfile rewrite cannot follow ─────────
# The move and the COPY rewrite are two halves of one change. If the
# Dockerfile names the retired tree in a shape the rewriter does not
# recognise, moving the files anyway would leave a COPY pointing at a
# directory that no longer exists -- turning a cosmetic layout drift into a
# build that fails with "COPY source not found". Declining keeps the repo
# consistent and says why.
_src_both() {
  printf 'source %s/_lib.sh; source %s/dockerfile_migrate.sh; source %s/smoke_migrate.sh' \
    "${LIB}" "${LIB}" "${LIB}"
}

# why: Move and COPY rewrite stay coupled: neither happens alone
@test "_migrate_smoke_tree declines when the Dockerfile names the tree unrewritably (#1044)" {
  _seed_flat ros_env
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS devel-test
COPY ["test/smoke/", "/smoke_test/"]
EOF
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/smoke/ros_env.bats" ]
  assert [ ! -e "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
  assert_output --partial 'test/smoke'
}

# why: The stock COPY shape is recognised, so the move runs
@test "_migrate_smoke_tree proceeds on the shape the rewriter handles (#1044)" {
  _seed_flat ros_env
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS devel-test
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
}

# why: No reference to the tree means nothing to keep in step
@test "_migrate_smoke_tree proceeds when the Dockerfile never names the tree (#1044)" {
  _seed_flat ros_env
  printf 'FROM scratch AS devel-test\n' > "${TEMP_DIR}/Dockerfile"
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
}

# why: The decline keys off the repo path, not smoke_copy s
@test "_migrate_smoke_tree does not decline over base's own shipped path (#1044)" {
  # The decline must key off the REPO's reference. A Dockerfile naming only
  # .base/test/smoke -- smoke_copy's business, not this one -- would
  # otherwise stop a move it has nothing to say about.
  _seed_flat ros_env
  cat > "${TEMP_DIR}/Dockerfile" <<'EOF'
FROM scratch AS devel-test
COPY .base/test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
}

# why: No Dockerfile means no COPY that could be left dangling
@test "_migrate_smoke_tree proceeds when there is no Dockerfile at all (#1044)" {
  _seed_flat ros_env
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
}

# ── the move rides the caller's commit, through the record ──────

# why: The rename rides the caller commit instead of surfacing later --
#      recorded for the resync's stager, not staged here (base#1160)
@test "_migrate_smoke_tree records both ends of the move (#1044, base#1160)" {
  # This arm used to assert the migration had STAGED the move itself, with
  # an inline `git add` that ran inside the resync's rollback bracket. A
  # rolled-back resync therefore restored every file byte for byte and
  # left the rename in the index (base#1160). `git status` does report
  # that, as `RD` plus a `??`; nothing in the run treats it as a failure,
  # and the rollback arms that existed assert the FILES.
  #
  # The guarantee is unchanged -- the rename still rides the caller's
  # commit -- but it is now delivered by `_init_record_write`, which
  # `_stage_resync_output` reads AFTER the bracket closes. So this arm
  # asks the record, and `init_rollback_spec.bats` asserts the end of the
  # chain against a real resync.
  git -C "${TEMP_DIR}" init --quiet -b main
  git -C "${TEMP_DIR}" config user.name t
  git -C "${TEMP_DIR}" config user.email t@e
  _seed_flat ros_env
  git -C "${TEMP_DIR}" add -A
  git -C "${TEMP_DIR}" commit --quiet -m seed

  # `REC ` prefix: the migration writes its own MIGRATION warning to the
  # same stream `run` captures, so the record has to be told apart from
  # the narration before it can be compared as a set.
  run bash -c "$(_src)
    declare -gA _INIT_WROTE=()
    _init_record_write() { _INIT_WROTE[\"\${1}\"]=1; }
    _migrate_smoke_tree '${TEMP_DIR}'
    printf 'REC %s\n' \"\${!_INIT_WROTE[@]}\" | sort"
  assert_success

  local _rec
  _rec="$(printf '%s\n' "${output}" | sed -n 's/^REC //p' | sort)"
  # The EXACT set, not four `assert_line`s. Inclusion alone would accept a
  # record that also named `test/` or `test/smoke`, and a broad entry here
  # becomes a broad `git add` at the stager -- the sweep that commits the
  # consumer's half-finished work under a release message, which
  # `_stage_resync_output`'s own header forbids in as many words.
  #
  # Both ends of the move: the old path exists nowhere but the index once
  # the file has moved, so a record naming only the new one leaves the
  # delete behind. Plus the placeholders the same call seeds.
  assert_equal "${_rec}" "test/bats/smoke/devel-test/.gitkeep
test/bats/smoke/runtime-test/.gitkeep
test/bats/smoke/shared/ros_env.bats
test/smoke/ros_env.bats"

  # And it stages nothing on its own account -- that is the whole point.
  run git -C "${TEMP_DIR}" diff --cached --name-only
  assert_output ""
}

# why: An absent record degrades to a plain move, not an error
@test "_migrate_smoke_tree moves the tree with no recorder loaded (#1044, base#1160)" {
  # `_init_record_write` lives in init.sh, and this lib is reachable
  # without it -- a spec, or a conversion run outside a resync. The
  # recorder is a no-op there, the same shape and the same reason as
  # ini_to_toml_migrate.sh's `_ini_to_toml_record`. The move still
  # happens; there is simply no commit to stage into.
  #
  # This replaces the old "works outside a git tree" arm, which asserted
  # the same resilience against a dependency the function no longer has.
  _seed_flat ros_env
  run bash -c "$(_src); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert [ -f "${TEMP_DIR}/test/bats/smoke/shared/ros_env.bats" ]
  assert [ ! -e "${TEMP_DIR}/test/smoke/ros_env.bats" ]
}

_check_smoke_move() {
  local _df="${TEMP_DIR}/Dockerfile" _eol _input _want _mode="${3:-move}"
  for _eol in $'\n' $'\r\n' $'\r\r\n'; do
    _seed_flat a b
    cp -R "${TEMP_DIR}/test/smoke" "${TEMP_DIR}/original"
    _input="${1//$'\n'/${_eol}}"
    _want="${2//$'\n'/${_eol}}"
    printf '%s' "${_input}" > "${_df}"
    printf '%s' "${_want}" > "${_df}.want"
    run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
    assert_success
    if [[ "${_mode}" == decline ]]; then
      diff -r "${TEMP_DIR}/original" "${TEMP_DIR}/test/smoke"
      assert [ ! -e "${TEMP_DIR}/test/bats/smoke/shared" ]
      assert_output --partial 'MIGRATION DECLINED'
    elif [[ "${_mode}" == keep ]]; then
      diff -r "${TEMP_DIR}/original" "${TEMP_DIR}/test/smoke"
      assert [ ! -e "${TEMP_DIR}/test/bats/smoke/shared" ]
      assert_output --regexp '[Rr]emove|[Dd]elete|[Dd]rop'
      assert_output --regexp '(blank|empty)[ -]+(continuation[ -]+)?lines?'
      assert_output --regexp 're-?run|run .*again|retry'
    else
      refute_output --partial 'MIGRATION DECLINED'
      diff -r "${TEMP_DIR}/original" "${TEMP_DIR}/test/bats/smoke/shared"
      assert [ ! -e "${TEMP_DIR}/test/smoke/a.bats" ]
      run bash -c "$(_src_both); _migrate_repo_smoke_copy_apply '${_df}'"
      assert_success
      if [[ "${_mode}" == mixed ]]; then
        assert_output --regexp 'WARN|[Mm]anual|by hand|[Rr]emove|[Dd]elete'
      elif [[ "${_input}" == "${_want}" ]]; then
        assert_output ""
      fi
    fi
    diff -u "${_df}.want" "${_df}"
    local _source
    while IFS= read -r _source; do
      assert [ -e "${TEMP_DIR}/${_source}" ]
    done < <(grep -oE 'test/bats/smoke/shared/([ab]\.bats)?' "${_df}")
    rm -rf "${TEMP_DIR}/test" "${TEMP_DIR}/original"
  done
}

@test "smoke tree moves without changing a COPY destination (#3129)" {
  _check_smoke_move $'COPY payload test/smoke/\n' $'COPY payload test/smoke/\n'
}

@test "smoke tree moves without rewriting from another stage (#3129)" {
  _check_smoke_move $'COPY --from=other test/smoke/ /out/\n' $'COPY --from=other test/smoke/ /out/\n'
}

@test "smoke tree moves before rewriting COPY after a comment (#3129)" {
  _check_smoke_move $'# note \\\nCOPY test/smoke/a.bats /a\n' $'# note \\\nCOPY test/bats/smoke/shared/a.bats /a\n'
}

@test "smoke tree moves for COPY with a comment before its source (#3129)" {
  _check_smoke_move $'COPY \\\n# note\n  test/smoke/a.bats /a\n' $'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
}

@test "smoke tree stays for a blank line before the source (#3129)" {
  _check_smoke_move $'COPY \\\n\n  test/smoke/ /out/\n' $'COPY \\\n\n  test/smoke/ /out/\n' $'keep'
}

@test "smoke tree stays despite another valid COPY alongside a blank continuation (#3129)" {
  local _input=$'FROM alpine AS build\nCOPY \\\n\n  test/smoke/ /out/\nCOPY test/smoke/a.bats /a\n'
  _check_smoke_move "${_input}" "${_input}" keep
}

@test "smoke tree stays for a blank line after the source (#3129)" {
  _check_smoke_move $'COPY test/smoke/ \\\n\n  /out/\n' $'COPY test/smoke/ \\\n\n  /out/\n' $'keep'
}

@test "smoke tree moves when only from precedes a blank continuation (#3129)" {
  _check_smoke_move $'COPY --from=other test/smoke/ \\\n\n  /out/\n' $'COPY --from=other test/smoke/ \\\n\n  /out/\n'
}

@test "smoke tree handles a final backslash (#3129)" {
  _check_smoke_move $'COPY test/smoke/a.bats /a\\\n' $'COPY test/bats/smoke/shared/a.bats /a\\\n'
  _check_smoke_move $'COPY test/smoke/a.bats /a\\\n# end\n' $'COPY test/bats/smoke/shared/a.bats /a\\\n# end\n'
  _check_smoke_move $'COPY test/smoke/a.bats /a\\\n\n' $'COPY test/smoke/a.bats /a\\\n\n' keep
}

@test "smoke tree recognizes a leading bracket glob (#3129)" {
  _check_smoke_move $'COPY [x-z]*.txt test/smoke/a.bats /out/\n' $'COPY [x-z]*.txt test/bats/smoke/shared/a.bats /out/\n'
  _check_smoke_move $'COPY [x-z]*.txt test/smoke/\n' $'COPY [x-z]*.txt test/smoke/\n'
  _check_smoke_move $'COPY [ "test/smoke/a.bats", "/out/" ]\n' $'COPY [ "test/smoke/a.bats", "/out/" ]\n' decline
}

@test "smoke tree preserves form feed and vertical tab (#3129)" {
  _check_smoke_move $'COPY\ftest/smoke/a.bats\f/a\n' $'COPY\ftest/bats/smoke/shared/a.bats\f/a\n'
  _check_smoke_move $'COPY\vtest/smoke/a.bats\v/a\n' $'COPY\vtest/bats/smoke/shared/a.bats\v/a\n'
}

@test "smoke tree joins split arguments before matching (#3129)" {
  _check_smoke_move $'COPY test/smoke/a.bats\\\n.old /out/\n' $'COPY test/smoke/a.bats\\\n.old /out/\n' mixed
}

@test "smoke tree requires uppercase COPY to trigger migration (#3129)" {
  _check_smoke_move $'copy test/smoke/a.bats /a\n' $'copy test/smoke/a.bats /a\n' decline
  _check_smoke_move $'copy test/smoke/a.bats /a\nCOPY ["test/smoke/a.bats", "/b"]\n' $'copy test/smoke/a.bats /a\nCOPY ["test/smoke/a.bats", "/b"]\n' decline
  _check_smoke_move $'COPY test/smoke/b.bats /b\ncopy test/smoke/a.bats /a\n' $'COPY test/bats/smoke/shared/b.bats /b\ncopy test/bats/smoke/shared/a.bats /a\n'
}

@test "smoke tree protects mixed local references (#3129)" {
  local _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _other _input
  for _other in 'COPY ["test/smoke/a.bats", "/b"]' 'ADD test/smoke/ /b/' 'ONBUILD COPY test/smoke/ /b/' 'RUN --mount=type=bind,source=test/smoke,target=/b true'; do
    _input="${_copy}${_other}"
    _check_smoke_move "${_input}" "${_input}" decline
  done
  for _other in 'COPY payload test/smoke/' 'COPY --from=other test/smoke/ /b/'; do
    _input=$'COPY \\\n\n  test/smoke/a.bats /a\n'"${_other}"
    _check_smoke_move "${_input}" "${_input}" keep
  done
  _input="${_copy}# ADD test/smoke/ /b/"
  _check_smoke_move "${_input}" "${_input/test\/smoke/test/bats/smoke/shared}"
  _input=$'COPY test/smoke/a.bats /a\nADD test/smoke/ /b/\n'
  _check_smoke_move "${_input}" "${_input/test\/smoke/test/bats/smoke/shared}"
}

@test "smoke tree declines a RUN continuation and preserves both conflicting files (#3129)" {
  local _input=$'RUN echo \\\n\nCOPY test/smoke/a.bats /a\n'
  _check_smoke_move "${_input}" "${_input}" decline
  _seed_flat a
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  printf 'COPY test/smoke/a.bats /a\n' > "${TEMP_DIR}/Dockerfile"
  printf 'existing\n' > "${TEMP_DIR}/test/bats/smoke/shared/a.bats"
  cp -R "${TEMP_DIR}/test" "${TEMP_DIR}/before"
  run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
  assert_success
  assert_output --partial 'MIGRATION DECLINED for a.bats'
  diff -u "${TEMP_DIR}"/{before,test}/smoke/a.bats
  diff -u "${TEMP_DIR}"/{before,test}/bats/smoke/shared/a.bats
}

@test "smoke tree moves and warns when the retired path itself is split (#3129)" {
  _check_smoke_move $'COPY test/smo\\\nke/a.bats /out/\n' $'COPY test/smo\\\nke/a.bats /out/\n' mixed
}

@test "smoke tree stays for a lowercase destination beside JSON (#3129)" {
  _check_smoke_move $'COPY ["test/smoke/a.bats", "/a"]\ncopy payload test/smoke/\n' $'COPY ["test/smoke/a.bats", "/a"]\ncopy payload test/smoke/\n' decline
}

@test "smoke tree protects other references from both comment placements (#3129)" {
  local _input
  for _input in $'# note \\\nCOPY test/smoke/a.bats /a\nCOPY ["test/smoke/a.bats", "/b"]\n' $'COPY \\\n# note\n  test/smoke/a.bats /a\nCOPY "test/smoke/a.bats" /b\n'; do
    _check_smoke_move "${_input}" "${_input}" decline
  done
}

@test "smoke tree keeps moving for sources that already triggered migration (#3129)" {
  local _json=$'COPY ["test/smoke/a.bats", "/b"]\n' _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _other
  for _other in $'COPY payload test/smoke/\n' $'COPY --from=other test/smoke/ /b/\n'; do
    _check_smoke_move "${_other}"$'copy test/smoke/a.bats /a\n' "${_other}"$'copy test/bats/smoke/shared/a.bats /a\n'
    _check_smoke_move "${_other}${_json}${_copy}" "${_other}${_json}${_copy/test\/smoke/test/bats/smoke/shared}"
  done
  _check_smoke_move "${_json}"$'COPY test/smoke/a.bats \\\n# note\n  /a\n' "${_json}"$'COPY test/bats/smoke/shared/a.bats \\\n# note\n  /a\n'
}

@test "smoke tree stops parsing flags at the option terminator (#3129)" {
  touch "$TEMP_DIR/--from=other"
  _check_smoke_move $'COPY -- --from=other test/smoke/ /out/\n' $'COPY -- --from=other test/bats/smoke/shared/ /out/\n'
}

@test "smoke tree respects from after a quoted option (#3129)" {
  local _input=$'COPY --exclude="a b" --from=other test/smoke/ /out/\n'
  _check_smoke_move "$_input" "$_input"
}

@test "smoke tree guards local aliases beside newly recognized sources (#3129)" {
  local _prefix _ref _line _copy=$'COPY \\\n# note\n  test/smoke/a.bats test/smoke/b.bats /out/\n'
  local -a _refs=(
    'COPY "@path/a.bats" /b'
    'COPY ["@path/a.bats", "/b"]'
    'ADD @path/a.bats /b'
    'ONBUILD COPY @path/a.bats /b'
    'RUN --mount=type=bind,source=@path,target=/mnt true'
  )
  for _prefix in ./test/smoke /test/smoke test/smoke .base/test/smoke xbase/test/smoke test/smoke_helpers; do
    for _ref in "${_refs[@]}"; do
      _line="${_ref/@path/$_prefix}"
      case "$_prefix" in
        ./test/smoke|/test/smoke|test/smoke)
          _check_smoke_move "$_copy$_line" "$_copy$_line" decline
          ;;
        *)
          _check_smoke_move "$_copy$_line" "${_copy//test\/smoke/test/bats/smoke/shared}$_line"
          ;;
      esac
    done
  done
}

@test "smoke tree checks blank continuations after a valid source (#3129)" {
  local _copy=$'COPY test/smoke/a.bats /a\n' _tail
  local _new=$'COPY test/bats/smoke/shared/a.bats /a\n'
  for _tail in $'COPY payload \\\n\n  test/smoke/\n' $'COPY --from=other \\\n\n  test/smoke/ /b/\n'; do
    _check_smoke_move "$_copy$_tail" "$_new$_tail"
  done
  _tail=$'COPY test/smoke/b.bats \\\n\n  /b\n'
  _check_smoke_move "$_copy$_tail" "$_copy$_tail" keep
}

@test "smoke tree reads each quoted option value as one word (#3129)" {
  _check_smoke_move $'COPY --exclude="a --from=other" test/smoke/ /out/\n' $'COPY --exclude="a --from=other" test/bats/smoke/shared/ /out/\n'
  _check_smoke_move $'COPY --exclude=\'a b\' --from=other test/smoke/ /out/\n' $'COPY --exclude=\'a b\' --from=other test/smoke/ /out/\n'
}

@test "smoke tree guards unquoted and alternate alias instructions (#3129)" {
  local _ref _input
  for _ref in 'COPY ./test/smoke/ /b/' 'COPY /test/smoke/a.bats /b' 'copy ./test/smoke/ /b/' \
    'ADD ["./test/smoke/a.bats", "/b"]' 'ONBUILD ADD /test/smoke/ /b/' \
    $'RUN --mount=type=bind,target=/mnt,src=./test/smoke \\\n  true'; do
    _input=$'# note \\\nCOPY test/smoke/a.bats /a\n'"${_ref}"
    _check_smoke_move "${_input}" "${_input}" decline
  done
}

@test "smoke tree ignores container paths and other stages beside new sources (#3129)" {
  local _ref _input
  for _ref in 'RUN bats /test/smoke' 'COPY payload /test/smoke/' 'ADD payload /test/smoke/' \
    'RUN --mount=type=bind,source=payload,target=/test/smoke true' 'COPY --from=other ./test/smoke/ /b/'; do
    _input=$'COPY \\\n# note\n  test/smoke/a.bats /test/smoke/\n'"${_ref}"
    _check_smoke_move "${_input}" "${_input/test\/smoke/test/bats/smoke/shared}"
  done
}

@test "smoke tree normalizes ././test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY "././test/smoke/a.bats" /b\n'
    $'COPY ["././test/smoke/a.bats", "/b"]\n'
    $'ADD ././test/smoke/ /b/\n'
    $'ONBUILD COPY ././test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=././test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree normalizes //test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY "//test/smoke/a.bats" /b\n'
    $'COPY ["//test/smoke/a.bats", "/b"]\n'
    $'ADD //test/smoke/ /b/\n'
    $'ONBUILD COPY //test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=//test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree normalizes test/./smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY "test/./smoke/a.bats" /b\n'
    $'COPY ["test/./smoke/a.bats", "/b"]\n'
    $'ADD test/./smoke/ /b/\n'
    $'ONBUILD COPY test/./smoke/ /b/\n'
    $'RUN --mount=type=bind,source=test/./smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree normalizes ./test/../test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY "./test/../test/smoke/a.bats" /b\n'
    $'COPY ["./test/../test/smoke/a.bats", "/b"]\n'
    $'ADD ./test/../test/smoke/ /b/\n'
    $'ONBUILD COPY ./test/../test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=./test/../test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree unescapes local paths (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'ADD test//smoke/ /b/\n'
    $'COPY test/smo\\ke/a.bats /b\n'
    $'ADD \'test/./smoke\' /b/\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree keeps distinct normalized paths (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local -a _refs=(
    $'ADD ././xbase/test/smoke /b/\n'
    $'COPY test/./smoke_helpers /b/\n'
    $'RUN --mount=source=.base//test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke tree resolves parent segments before comparing (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  _check_smoke_move "$_copy"$'ADD ../test/smoke/ /b/\n' "$_copy"$'ADD ../test/smoke/ /b/\n' decline
  local -a _refs=(
    $'ADD test/smoke/../fixtures /b/\n'
    $'COPY ["test/smoke/../fixtures/x", "/b"]\n'
    $'RUN --mount=type=bind,source=test/smoke/../fixtures,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke tree reads quoted and mixed case mount fields (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount=type=bind,"source=test/smoke",target=/t true\n'
    $'RUN --mount=type=bind,target="/with space",source=test/smoke true\n'
    $'RUN --mount=type=bind,Source=test/smoke,target=/t true\n'
    $'RUN --mount=type=bind,SRC=test/smoke,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree excludes mounts from other stages (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount=type=bind,source=test/smoke,from=other,target=/t true\n'
    $'RUN --mount=From=other,"source=test/smoke",target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke tree reads whole quoted mounts and options after spaces (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount="source=test/smoke,type=bind,target=/t" true\n'
    $'RUN --mount=type=cache,target="/a b" --mount=type=bind,source=test/smoke,target=/t true\n'
    $'ONBUILD RUN --mount=type=bind,target="/a b",source=test/smoke true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
  _ref=$'RUN --mount=type=bind,target="/a b",source=test/smoke,from=other true\n'
  _check_smoke_move "$_copy$_ref" "$_new$_ref"
}

@test "smoke tree guards variable sources (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY $DIR/a.bats /b\n'
    $'ADD ${DIR} /b\n'
    $'ONBUILD COPY test/$SUB /b\n'
    $'RUN --mount=source=$DIR,target=/t true\n'
    $'COPY ["$DIR/a.bats", "/b"]\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree guards early glob components (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  local -a _refs=(
    $'COPY test/smo*/a.bats /b\n'
    $'ADD */smoke /b/\n'
    $'ONBUILD COPY te?t/smoke /b/\n'
    $'RUN --mount=source=test/[st]moke,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree guards backtick escape (#3129)" {
  _check_smoke_move $'# escape=`\nCOPY \\\n# note\n  test/smoke/a.bats /a\n' $'# escape=`\nCOPY \\\n# note\n  test/smoke/a.bats /a\n' decline
}

@test "smoke tree guards unknown sources within new and JSON copies (#3129)" {
  local _ref _input _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n'
  for _ref in $'$DIR/x' 'te*/x'; do
    _input=$'COPY \\\n# note\n  '"$_ref"$' test/smoke/a.bats /out/\n'
    _check_smoke_move "$_input" "$_input" decline
  done
  for _ref in $'ADD ["test/smo*/a.bats", "/b"]\n' $'ADD ././test/smo*/a.bats /b/\n'; do
    _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
  done
}

@test "smoke tree guards each spelling of the backtick directive (#3129)" {
  local _head _copy=$'# note \\\nCOPY test/smoke/a.bats /a\n'
  for _head in $'# escape=`\n' $'#ESCAPE = `\n' $'# syntax=docker/dockerfile:1\n# escape=`\n'; do
    _check_smoke_move "$_head$_copy" "$_head$_copy" decline
  done
}

@test "smoke tree ignores variables and globs outside local sources (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY payload "${DIR}/"\n'
    $'COPY --chown="${USER}" payload /b\n'
    $'RUN --mount=type=bind,source=payload,target=$DIR true\n'
    $'RUN echo $DIR test/smo*/a.bats\n'
    $'COPY ["payload", "$DIR/"]\n'
    $'ADD ./*.txt /b/\n'
    $'ADD ./conf/app/*.conf /b/\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke tree ignores escape comments after the directives (#3129)" {
  local _head
  for _head in $'# note\n# escape=`\n' $'FROM alpine\n# escape=`\n'; do
    _check_smoke_move "$_head"$'COPY \\\n# note\n  test/smoke/a.bats /a\n' "$_head"$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  done
}

@test "smoke tree still moves for known sources beside unknown ones (#3129)" {
  local _ref
  for _ref in $'COPY $DIR/x /b\n' $'ADD test/smo*/a.bats /b\n' $'ADD ././test/smoke/ /b/\n'; do
    _check_smoke_move $'COPY test/smoke/a.bats /a\n'"$_ref" $'COPY test/bats/smoke/shared/a.bats /a\n'"$_ref"
  done
  _check_smoke_move $'# escape=`\nCOPY test/smoke/a.bats /a\n' $'# escape=`\nCOPY test/bats/smoke/shared/a.bats /a\n'
  _ref=$'COPY \\\n# note\n  test/smoke/*.bats /g/\n'
  _check_smoke_move $'COPY test/smoke/a.bats /a\n'"$_ref" $'COPY test/bats/smoke/shared/a.bats /a\n'"$_ref" mixed
}

@test "smoke tree allows unrelated patterns and remote variables (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY *.txt /b/\n'
    $'ADD conf/app/*.conf /b/\n'
    $'COPY --from=other $DIR /b\n'
    $'RUN --mount=from=other,source=$DIR,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_move "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke tree allows default escape (#3129)" {
  _check_smoke_move $'# escape=\\\nCOPY \\\n# note\n  test/smoke/a.bats /a\n' $'# escape=\\\nCOPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
}

@test "smoke tree guards unrewritable continued sources (#3129)" {
  local _src _input
  for _src in $'test/smoke/*.bats' $'test/smoke/a.ba\\\nts' $'test/smoke/b.bats test/smoke/*.bats' $'test/smoke/b.bats test/smoke/a.ba\\\nts'; do
    _input=$'COPY \\\n# note\n  '"$_src"$' /out/\n'
    _check_smoke_move "$_input" "$_input" decline
  done
}

@test "smoke tree guards missing and nested sources beside rewritable ones (#3129)" {
  local _src _input
  for _src in test/smoke/missing.bats 'test/smoke/a.bats test/smoke/missing.bats' test/smoke/sub/; do
    _input=$'COPY \\\n# note\n  '"$_src"$' /out/\n'
    _check_smoke_move "$_input" "$_input" decline
  done
  _input=$'# note \\\nCOPY test/smoke/a.bats /a\nCOPY \\\n# note\n  test/smoke/*.bats /g/\n'
  _check_smoke_move "$_input" "$_input" decline
}

@test "smoke tree stays when the rewrite cannot place a new source (#3129)" {
  local _df="${TEMP_DIR}/Dockerfile" _src
  _seed_flat a b
  mkdir -p "${TEMP_DIR}/test/smoke/sub" "${TEMP_DIR}/test/bats/smoke/devel-test"
  printf 'nested\n' > "${TEMP_DIR}/test/smoke/sub/c.bats"
  printf 'stage\n' > "${TEMP_DIR}/test/bats/smoke/devel-test/a.bats"
  cp -R "${TEMP_DIR}/test" "${TEMP_DIR}/before"
  for _src in test/smoke/sub/ test/smoke/a.bats; do
    printf 'COPY \\\n# note\n  %s /out/\n' "${_src}" > "${_df}"
    cp "${_df}" "${_df}.want"
    run bash -c "$(_src_both); _migrate_smoke_tree '${TEMP_DIR}'"
    assert_success
    assert_output --partial 'MIGRATION DECLINED'
    diff -r "${TEMP_DIR}/before" "${TEMP_DIR}/test"
    run bash -c "$(_src_both); _migrate_repo_smoke_copy_apply '${_df}'"
    assert_success
    diff -u "${_df}.want" "${_df}"
  done
}

@test "smoke tree rewrites continued explicit file lists (#3129)" {
  _check_smoke_move $'COPY \\\n# note\n  test/smoke/a.bats test/smoke/b.bats /out/\n' $'COPY \\\n# note\n  test/bats/smoke/shared/a.bats test/bats/smoke/shared/b.bats /out/\n'
}

@test "smoke tree ignores heredoc only sources (#3129)" {
  _check_smoke_move $'RUN <<EOF\nCOPY test/smoke/a.bats /a\nEOF\n' $'RUN <<EOF\nCOPY test/smoke/a.bats /a\nEOF\n' decline
}

@test "smoke tree preserves RUN heredoc bodies (#3129)" {
  local _head _block
  for _head in $'RUN <<EOF' $'RUN <<-EOF' $'RUN <<\'EOF\''; do
    _block="$_head"$'\nCOPY test/smoke/a.bats /a\n'
    if [[ "$_head" == *'<<-'* ]]; then
      _block+=$'\t'
    fi
    _block+=$'EOF\n'
    _check_smoke_move "$_block"$'COPY test/smoke/b.bats /b\n' "$_block"$'COPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree preserves file heredoc bodies (#3129)" {
  local _head _block
  for _head in $'COPY <<"EOF" /a' $'ADD <<EOF /b' $'ONBUILD COPY <<EOF /a' $'ONBUILD RUN <<EOF'; do
    _block="$_head"$'\nCOPY test/smoke/a.bats /a\n'
    if [[ "$_head" == *'<<-'* ]]; then
      _block+=$'\t'
    fi
    _block+=$'EOF\n'
    _check_smoke_move "$_block"$'COPY test/smoke/b.bats /b\n' "$_block"$'COPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree preserves multiple heredocs (#3129)" {
  _check_smoke_move $'COPY <<ONE <<\'TWO\' /out/\nCOPY test/smoke/a.bats /a\nONE\nCOPY test/smoke/a.bats /a\nTWO\nCOPY test/smoke/b.bats /b\n' $'COPY <<ONE <<\'TWO\' /out/\nCOPY test/smoke/a.bats /a\nONE\nCOPY test/smoke/a.bats /a\nTWO\nCOPY test/bats/smoke/shared/b.bats /b\n'
}

@test "smoke tree finds where each heredoc ends (#3129)" {
  local _block
  local -a _blocks=(
    $'RUN <<EOF\n\tEOF\nCOPY test/smoke/a.bats /a\nEOF\n'
    $'RUN <<-EOF\nEOF x\nCOPY test/smoke/a.bats /a\n\t\tEOF\n'
    $'RUN true \\\n  && cat <<EOF > /x\nCOPY test/smoke/a.bats /a\nEOF\n'
    $'RUN <<EOF\necho \\\nEOF\n'
    $'RUN <<EOF\n# note \\\nCOPY test/smoke/a.bats /a\nEOF\n'
  )
  for _block in "${_blocks[@]}"; do
    _check_smoke_move "$_block"$'COPY test/smoke/b.bats /b\n' "$_block"$'COPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree takes no gap or source from a heredoc body (#3129)" {
  local _block _copy=$'COPY \\\n# note\n  test/smoke/b.bats /b\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/b.bats /b\n'
  for _block in $'RUN <<EOF\nADD test/smoke/ /b/\nEOF\n' $'COPY <<EOF /x\nCOPY $DIR/x /b\nEOF\n' $'RUN <<EOF\nCOPY \\\n\n  test/smoke/a.bats /a\nEOF\n'; do
    _check_smoke_move "$_block$_copy" "$_block$_new"
  done
}

@test "smoke tree reads local sources on a heredoc instruction (#3129)" {
  local _input=$'COPY \\\n# note\n  test/smoke/a.bats /a\nRUN --mount=type=bind,source=test/smoke,target=/t <<EOF\ntrue\nEOF\n'
  _check_smoke_move "$_input" "$_input" decline
  _check_smoke_move $'COPY test/smoke/a.bats <<EOF /out/\nbody\nEOF\n' $'COPY test/bats/smoke/shared/a.bats <<EOF /out/\nbody\nEOF\n'
}

@test "smoke tree ignores heredoc markers in comments and other instructions (#3129)" {
  local _line
  for _line in '# see <<EOF' 'ENV A <<EOF' "RUN echo '<<EOF'" 'RUN cat <<<"EOF"'; do
    _check_smoke_move "$_line"$'\nCOPY test/smoke/b.bats /b\n' "$_line"$'\nCOPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree ignores literal shift operators (#3129)" {
  local _line
  for _line in $'RUN cat <<<word' $'RUN echo $((1<<2))' $'RUN echo "<<EOF"'; do
    _check_smoke_move "$_line"$'\nCOPY test/smoke/b.bats /b\n' "$_line"$'\nCOPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree resumes after unmatched heredoc markers and real bodies (#3129)" {
  local _block
  for _block in $'RUN <<EOF\nCOPY test/smoke/a.bats /a\nEOF\n' $'RUN cat <<MISSING\n' $'RUN echo $(( 1 <<2 ))\n'; do
    _check_smoke_move "$_block"$'COPY test/smoke/b.bats /b\n' "$_block"$'COPY test/bats/smoke/shared/b.bats /b\n'
  done
}

@test "smoke tree resumes after quoted heredoc markers inside words (#3129)" {
  local _line
  for _line in 'RUN echo msg="prefix <<EOF suffix"' "RUN echo msg='prefix <<EOF suffix'" \
    $'RUN echo msg="prefix \\\n  <<EOF suffix"' 'RUN echo msg="prefix <<EOF"'; do
    _check_smoke_move "$_line"$'\nCOPY test/smoke/b.bats /b\nEOF\n' "$_line"$'\nCOPY test/bats/smoke/shared/b.bats /b\nEOF\n'
  done
}

@test "smoke tree guards escaped JSON sources only for new repo copies (#3129)" {
  local _copy=$'COPY \\\n# note\n  test/smoke/a.bats /a\n' _new=$'COPY \\\n# note\n  test/bats/smoke/shared/a.bats /a\n'
  local _ref='COPY ["test/\u0073moke/a.bats","/a"]'$'\n'
  local _dest='COPY ["payload","/t\u0065st"]'$'\n'
  _check_smoke_move "$_copy$_dest" "$_new$_dest"
  _check_smoke_move $'COPY test/smoke/a.bats /a\n'"$_ref" $'COPY test/bats/smoke/shared/a.bats /a\n'"$_ref"
  _check_smoke_move "$_copy$_ref" "$_copy$_ref" decline
}

@test "smoke tree keeps COPY after a shared name collision or remaining subdirectory (#3129)" {
  local _df="$TEMP_DIR/Dockerfile" _old="$TEMP_DIR/test/smoke" _shared="$TEMP_DIR/test/bats/smoke/shared"
  local _case _eol _copy=$'COPY \\\n# note\n  test/smoke/ /out/\n'
  for _case in collision subdir; do
    for _eol in $'\n' $'\r\n' $'\r\r\n'; do
      _seed_flat a
      mkdir -p "$_shared"
      if [[ "$_case" == collision ]]; then
        printf 'existing\n' > "$_shared/a.bats"
      else
        mkdir -p "$_old/sub" "$_shared/sub"
        printf 'nested\n' > "$_old/sub/b.bats"
        printf 'existing\n' > "$_shared/sub/b.bats"
      fi
      printf '%s' "${_copy//$'\n'/$_eol}" > "$_df"
      cp "$_df" "$_df.want"
      run bash -c "$(_src_both); _migrate_smoke_tree '$TEMP_DIR'"
      assert_success
      assert_output --partial 'MIGRATION DECLINED'
      if [[ "$_case" == collision ]]; then
        grep -Fx '@test "a" { :; }' "$_old/a.bats"
        grep -Fx existing "$_shared/a.bats"
      else
        grep -Fx nested "$_old/sub/b.bats"
        grep -Fx existing "$_shared/sub/b.bats"
      fi
      run bash -c "export LOG_FORMAT=json; $(_src_both); _migrate_repo_smoke_copy_apply '$_df'"
      assert_success
      diff -u "$_df.want" "$_df"
      assert_output --partial '"severity_text":"WARN"'
      rm -rf "$TEMP_DIR/test"
    done
  done
}

_check_linked_tree() {
  local _kind="$1" _df="$TEMP_DIR/Dockerfile" _old="$TEMP_DIR/test/smoke" _eol
  local _copy=$'COPY \\\n# note\n  test/smoke/ /out/\n'
  for _eol in $'\n' $'\r\n' $'\r\r\n'; do
    _seed_flat a
    case "$_kind" in
      root) mv "$_old" "$TEMP_DIR/target"; ln -s ../target "$_old" ;;
      file) ln -s a.bats "$_old/b.bats" ;;
      nested) mkdir "$_old/sub"; ln -s ../a.bats "$_old/sub/link" ;;
    esac
    cp -R "$_old/." "$TEMP_DIR/before"
    printf '%s' "${_copy//$'\n'/$_eol}" > "$_df"
    cp "$_df" "$_df.want"
    run bash -c "$(_src_both); _migrate_smoke_tree '$TEMP_DIR'"
    assert_success
    assert_output --partial 'MIGRATION DECLINED'
    assert [ ! -e "$TEMP_DIR/test/bats/smoke/shared" ]
    case "$_kind" in
      root) assert_equal "$(readlink "$_old")" ../target ;;
      file) assert_equal "$(readlink "$_old/b.bats")" a.bats ;;
      nested) assert_equal "$(readlink "$_old/sub/link")" ../a.bats ;;
    esac
    diff -r "$TEMP_DIR/before" "$_old"
    run bash -c "export LOG_FORMAT=json; $(_src_both); _migrate_repo_smoke_copy_apply '$_df'"
    assert_success
    diff -u "$_df.want" "$_df"
    assert_output --partial '"severity_text":"WARN"'
    rm -rf "$TEMP_DIR/test" "$TEMP_DIR/target" "$TEMP_DIR/before"
  done
}

@test "smoke tree guards symlinks at the root for new copies (#3129)" {
  _check_linked_tree root
}

@test "smoke tree guards symlinks inside the tree for new copies (#3129)" {
  _check_linked_tree file
  _check_linked_tree nested
}

@test "smoke tree moves symlinks for legacy copies (#3129)" {
  _seed_flat a
  printf 'external\n' > "$TEMP_DIR/target"
  ln -s "$TEMP_DIR/target" "$TEMP_DIR/test/smoke/b.bats"
  printf 'COPY test/smoke/ /out/\n' > "$TEMP_DIR/Dockerfile"
  run bash -c "$(_src_both); _migrate_smoke_tree '$TEMP_DIR'"
  assert_success
  refute_output --partial 'MIGRATION DECLINED'
  assert [ -L "$TEMP_DIR/test/bats/smoke/shared/b.bats" ]
  grep -Fx external "$TEMP_DIR/test/bats/smoke/shared/b.bats"
}
