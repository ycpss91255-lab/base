#!/usr/bin/env bats
#
# dockerfile_migrate_spec.bats - unit tests for the declarative
# Dockerfile-migration list (folds facet B).
#
# lib/dockerfile_migrate.sh exposes a small interface --
# `apply_migrations <dockerfile_path>` -- backed by an ordered, data-driven
# list of {detect, transform} migrations. Each migration heals one
# v0.41.0-fanout Dockerfile/entrypoint breakage. These tests drive each
# {detect, transform} unit in isolation via before/after fixtures, plus the
# dispatcher's apply/skip/idempotency contract.
#
# Apply policy (inherited from upgrade.sh's Step-5 convention):
#   - detect matches a known shape  -> transform auto-applies, idempotent
#   - structure absent / ambiguous  -> _log_warn + SKIP (never force-rewrite)
#
# why: Unit tests for the declarative Dockerfile-migration list
# `lib/dockerfile_migrate.sh` (#567, folds #579 facet B). The lib exposes a
# small interface — `apply_migrations <dockerfile>` — over an ordered,
# data-driven `_MIGRATIONS` table of `{detect, transform}` units, each
# healing one v0.41.0-fanout Dockerfile/entrypoint breakage. upgrade.sh Step
# 5 sources the lib and calls the dispatcher (replacing the old one-off
# seds). Each migration is driven in isolation via before/after fixtures
# plus the dispatcher's apply / skip / idempotency contract: a detected
# shape auto-applies idempotently, a missing/ambiguous shape is skipped
# (warn, never force-rewrite).

bats_require_minimum_version 1.5.0

LIB="/source/dist/script/docker/lib"

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  TEMP_DIR="$(mktemp -d)"
  export TEMP_DIR
  DF="${TEMP_DIR}/Dockerfile"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# _run_migrate <fn> [args...]
#   Source the lib in a fresh shell and invoke one of its functions, so
#   each test exercises the real function body (not a copy). _lib.sh
#   brings in _log_* for the warn/skip messaging.
_src() {
  printf 'source %s/_lib.sh; source %s/dockerfile_migrate.sh' "${LIB}" "${LIB}"
}

# A detect that answers "no" returns 1, and the cases below assert that
# status rather than any failure: a missing function is 127 and a file grep
# could not read is 2, and a bare assert_failure accepts both (base#2174).
# apply_migrations counts every detect that fires in its report line, so a
# false match is visible in each upgrade even when nothing is rewritten.

# _src_from <libdir>
#   As _src, but sourcing a COPY of the lib tree rather than the shipped
#   one. The template conf layer is located from the lib's OWN directory
#   (init.sh / upgrade.sh source the migration list with no
#   _SETUP_SCRIPT_DIR to point at it), so the only way a test can put a
#   template layer under the migration's nose is to run a copy that sits
#   inside a template root the test owns.
_src_from() {
  printf 'source %s/_lib.sh; source %s/dockerfile_migrate.sh' "${1}" "${1}"
}

# _stage_template_tree
#   Lay out the production shape around ${TEMP_DIR} (the repo root): a
#   vendored subtree at <repo>/.base whose dist/ carries both the template
#   setup.toml and the lib the migration runs from. Echoes the copied lib
#   dir for _src_from.
_stage_template_tree() {
  local _tpl="${TEMP_DIR}/.base"
  mkdir -p "${_tpl}/dist/script/docker"
  cp -r "${LIB}" "${_tpl}/dist/script/docker/lib"
  printf '%s' "${_tpl}/dist/script/docker/lib"
}

# ── dispatcher contract: apply_migrations ───────────────────────────────────

# why: Small interface exists
@test "apply_migrations is the public dispatcher entry (#567)" {
  run bash -c "$(_src); declare -F apply_migrations"
  assert_success
}

# why: No-Dockerfile skip
@test "apply_migrations skips cleanly when path does not exist (#567)" {
  run bash -c "$(_src); apply_migrations '${TEMP_DIR}/nope'"
  assert_success
  assert_output --partial "no Dockerfile"
}

# why: Data-driven table is seeded
@test "_MIGRATIONS is a non-empty ordered list (#567)" {
  run bash -c "$(_src); printf '%s\n' \"\${_MIGRATIONS[@]}\""
  assert_success
  [ "${#lines[@]}" -ge 1 ]
}

# ── migration 0: shipped-tree dir rename .base/downstream/ -> .base/dist/ ────
# base's shipped tree was renamed downstream/ -> dist/. A consumer
# Dockerfile that hand-references the lint-stage lib/wrapper dir COPY under
# .base/downstream/ breaks with "COPY source not found" after the rename;
# every .base/downstream/ COPY source heals to .base/dist/.

@test "migration 0 (downstream-to-dist): rewrites lib/wrapper COPY sources to .base/dist/ (#714)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/downstream/script/docker/lib /lint/lib
COPY .base/downstream/script/docker/wrapper /lint/wrapper
RUN shellcheck -S warning /lint/*.sh
EOF
  run bash -c "$(_src); _migrate_downstream_to_dist_detect '${DF}' && _migrate_downstream_to_dist_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/script/docker/lib /lint/lib" "${DF}"
  grep -Fq "COPY .base/dist/script/docker/wrapper /lint/wrapper" "${DF}"
  refute grep -q '\.base/downstream/' "${DF}"
}

# why: dist/ is the settled spelling, so a Dockerfile on it has nothing to
# heal.
@test "migration 0 (downstream-to-dist): detect false when no .base/downstream/ reference (#714)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/lib /lint/lib
EOF
  run bash -c "$(_src); _migrate_downstream_to_dist_detect '${DF}'"
  assert_failure 1
}

@test "migration 0 (downstream-to-dist): idempotent — second run is a no-op (#714)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/downstream/script/docker/lib /lint/lib
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${DF}" "${DF}.orig"
}

# ── migration 1: wrapper COPY shape A/B -> wrapper/*.sh ──────────────────────
# v0.41.0 moved the user-facing wrappers into .base/script/docker/wrapper/.
# Two pre-v0.41.0 lint-stage shapes break:
#   A  COPY *.sh /lint/                       (root-anchored, era)
#   B  COPY .base/script/docker/*.sh /lint/   (flat top-level glob)
# Both heal to the wrapper-glob shape COPY .base/script/docker/wrapper/*.sh.

@test "migration 1 (wrapper-copy): rewrites shape A 'COPY *.sh /lint/' (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY *.sh /lint/
RUN shellcheck -S warning /lint/*.sh
EOF
  run bash -c "$(_src); _migrate_wrapper_copy_detect '${DF}' && _migrate_wrapper_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/script/docker/wrapper/*.sh /lint/" "${DF}"
  refute grep -Eq '^[[:space:]]*COPY[[:space:]]+\*\.sh[[:space:]]+/lint/' "${DF}"
}

@test "migration 1 (wrapper-copy): rewrites shape B 'COPY .base/script/docker/*.sh /lint/' (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/*.sh /lint/
RUN shellcheck -S warning /lint/*.sh
EOF
  run bash -c "$(_src); _migrate_wrapper_copy_detect '${DF}' && _migrate_wrapper_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/script/docker/wrapper/*.sh /lint/" "${DF}"
  refute grep -Eq '^[[:space:]]*COPY[[:space:]]+\.base/script/docker/\*\.sh[[:space:]]+/lint/' "${DF}"
}

# The settled shape is the DIST one: wrapper_copy writes the flat
# .base/script/docker/wrapper/*.sh and flat_to_dist (which runs later in
# the list, by design) carries it the rest of the way. A Dockerfile already
# on the flat path is therefore not a fixed point of the dispatcher -- that
# path no longer exists -- so the no-op fixture is the dist spelling.
@test "migration 1 (wrapper-copy): idempotent — second run is a no-op (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/wrapper/*.sh /lint/
RUN shellcheck -S warning /lint/*.sh
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${DF}" "${DF}.orig"
}

@test "migration 1 (wrapper-copy): the dispatcher lands shape A on the dist wrapper glob (#915)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY *.sh /lint/
RUN shellcheck -S warning /lint/*.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/script/docker/wrapper/*.sh /lint/" "${DF}"
}

# why: This shape is wrapper_copy's own output. A detect that matched it
# would never settle.
@test "migration 1 (wrapper-copy): detect is false when no legacy wrapper COPY present (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/wrapper/*.sh /lint/
EOF
  run bash -c "$(_src); _migrate_wrapper_copy_detect '${DF}'"
  assert_failure 1
}

# ── migration 2: retired .base/dockerfile/setup pip helper ──────────────────
# v0.41.0 retired the .base/dockerfile/setup pip flow. The downstream line
#   RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
# (+ a preceding "# Setup pip packages" comment) installed base's empty
# placeholder — a no-op once the helper is gone. Drop both lines; the user
# re-adds an explicit pip step if they have a real requirements file.

@test "migration 2 (pip-helper): drops the retired CONFIG_DIR pip install line (#567)" {
  # The exact v0.41.0 breakage this migration exists for: the repo ships a
  # config/ overlay (so the migration can resolve what ${CONFIG_DIR} is
  # populated from) but no pip/requirements.txt inside it, which is what
  # makes the build hard-fail on the `-r` argument. An absent file is the
  # strongest possible proof the install is inert, so the line goes.
  mkdir -p "${TEMP_DIR}/config"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  refute grep -q 'CONFIG_DIR.*pip/requirements.txt' "${DF}"
  refute grep -q '# Setup pip packages' "${DF}"
  grep -Fq "RUN echo done" "${DF}"
}

# why: The migration deletes lines, so it must not start on a file that
# carries none of them.
@test "migration 2 (pip-helper): idempotent — no pip line means detect false (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN echo done
EOF
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}'"
  assert_failure 1
}

# The delete's precondition is "this line installs nothing", and the line
# alone cannot say so: dist/dockerfile/Dockerfile's layer-2 overlay copies
# the repo's own `config/` (ARG CONFIG_SRC="config") onto ${CONFIG_DIR}, so
# the SAME byte-identical instruction installs base's placeholder in one
# repo and a real dependency list in the next. The precondition IS
# checkable -- the requirements file sits next to the Dockerfile -- so the
# migration reads it, and deletes only where it can prove the install is
# inert. Where it cannot, it warns and leaves the file alone; the apply
# policy at the top of this file already says a migration never
# force-rewrites a shape it does not recognise.

# _seed_requirements <content>
#   Write the repo-side config/pip/requirements.txt the Dockerfile's
#   ${CONFIG_DIR}/pip/requirements.txt resolves to at build time.
_seed_requirements() {
  mkdir -p "${TEMP_DIR}/config/pip"
  printf '%s\n' "$1" > "${TEMP_DIR}/config/pip/requirements.txt"
}

@test "migration 2 (pip-helper): keeps a pip line whose requirements file carries real requirements (#956)" {
  _seed_requirements "numpy==1.26.4"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): drops the line when the requirements file is comment/blank-only (#956)" {
  # The placeholder every repo on the remote actually ships today.
  _seed_requirements "# install python dep"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  refute grep -q 'CONFIG_DIR.*pip/requirements.txt' "${DF}"
  refute grep -q '# Setup pip packages' "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when the requirements file cannot be READ (#956)" {
  # grep exits 2 when it could not read what it was pointed at, and 1 only
  # when it read the file end to end and matched nothing. A caller that
  # folds the two together turns an unreadable requirements file into
  # permission to delete a working install -- the destructive direction,
  # and the one that reaches every consumer repo through `just upgrade`.
  # The two sibling guards in this lib (_dfm_conf_declares_redirect, the
  # ARG CONFIG_SRC scan) already refuse anything but 0/1; this is the third.
  #
  # The unreadable file is injected at the seam rather than with a
  # mode-000 fixture: this suite's container reads as root, where mode 000
  # is still readable, so a permission fixture would prove nothing here.
  # The sibling case below pins the status the real function returns when
  # its own grep cannot read the file.
  _seed_requirements "numpy==1.26.4"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); \
    _dfm_pip_requirements_populated() { return 2; }; \
    _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): an unreadable requirements file answers 2, not 1 (#956)" {
  # The function's own contract, with grep's read failure injected: 0 is
  # populated, 1 is PROVABLY empty, and anything else is unprovable. An
  # absent file stays 1 -- that is the state the migration is repairing.
  _seed_requirements "numpy==1.26.4"
  run bash -c "$(_src); grep() { return 2; }; \
    _dfm_pip_requirements_populated '${TEMP_DIR}/config'"
  assert_equal "${status}" 2
}

# The file's ABSENCE is the other half of the same question, and
# `[[ -f ]]` answers it with the same single `false` whether the file is
# genuinely not there or the path could not be traversed at all. Only the
# first is proof, and status 1 -- the one that authorises the delete --
# must mean only the first.

@test "migration 2 (pip-helper): keeps the line when the pip directory cannot be traversed (#956)" {
  # An unreadable config/pip/ used to reach the delete as "the file is
  # absent, so this line installs nothing", which is exactly the silent
  # package loss the migration's own contract forbids: a directory this
  # migration never read is not a directory with nothing in it.
  #
  # The fixture is a self-referential symlink rather than a mode-000
  # directory because this suite's container reads as root, where a mode
  # cannot make anything unreadable. ELOOP stops root too, so the test
  # asserts the real code path with no seam injection at all.
  mkdir -p "${TEMP_DIR}/config"
  ln -s pip "${TEMP_DIR}/config/pip"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): an untraversable pip dir answers 2, an absent one 1 (#956)" {
  # Both halves of the contract in one place, because the fix is only
  # correct if it keeps BOTH. A config/ that was read and holds no pip/ is
  # status 1 -- proof, and the v0.41.0 breakage the migration exists to
  # repair. A pip/ that could not be resolved is status 2.
  mkdir -p "${TEMP_DIR}/config"
  run bash -c "$(_src); _dfm_pip_requirements_populated '${TEMP_DIR}/config'"
  assert_equal "${status}" 1
  ln -s pip "${TEMP_DIR}/config/pip"
  run bash -c "$(_src); _dfm_pip_requirements_populated '${TEMP_DIR}/config'"
  assert_equal "${status}" 2
}

@test "migration 2 (pip-helper): keeps the line when a conf layer cannot be read (#956)" {
  # The same shape one function up. A conf layer that is not a readable
  # regular file was skipped outright, and the chain then reported "no
  # layer declares a redirect" for a chain it did not read end to end --
  # an unread layer counted as a layer that says nothing. It is an
  # unanswered question, and an unanswered question keeps the line.
  _seed_requirements "# install python dep"
  ln -s setup.toml "${TEMP_DIR}/setup.toml"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when a conf layer's DIRECTORY cannot be read (#956)" {
  # The last way a layer can read as absent without being absent: the
  # directory that would hold it could not be traversed, so the `-f` test
  # returns false having observed nothing. Today's derived chain cannot
  # reach this -- both its directories are ones this process has already
  # read (the template dist/ it was sourced from, and the Dockerfile's own
  # directory) -- so the chain, and only the chain, is injected; the
  # unreadable directory in it is real.
  _seed_requirements "# install python dep"
  ln -s loopdir "${TEMP_DIR}/loopdir"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); \
    _setup_conf_layers() { local -n _o=\"\${2}\"; \
      _o=(\"\${1}/setup.toml\" \"\${1}/loopdir/setup.toml\" \"\${1}/setup.local.toml\"); }; \
    _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}


@test "migration 2 (pip-helper): keeps a pip line that closes a continued RUN (#956)" {
  # Deleting this physical line leaves `RUN apt-get update && \` dangling,
  # which swallows the next instruction into the same shell command.
  # The placeholder requirements file is seeded so the CONTINUATION is the
  # only thing keeping the line -- otherwise the spec would pass on the
  # unresolvable-config-source branch instead.
  _seed_requirements "# install python dep"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN apt-get update && \
    pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps a pip line that opens a continued RUN (#956)" {
  # Deleting this physical line orphans `    apt-get clean` as a bare
  # non-instruction line, which is a Dockerfile parse error. Placeholder
  # requirements seeded for the same reason as the spec above.
  _seed_requirements "# install python dep"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt && \
    apt-get clean
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): the standalone check refuses a Dockerfile it cannot READ (#956)" {
  # The last leg of this lib's own safety argument (the header's status
  # block names it): _dfm_pip_line_is_standalone is supposed to answer
  # "keep the line" when it cannot read the file at all. It did not. The
  # body is a `while ... done < "${_file}"` loop; when the redirect fails
  # the loop never runs and the unconditional `return 0` at the end of the
  # function -- "every matched line stands alone, delete it" -- was the
  # answer, for a file nothing read. Same defect this issue is about, in
  # the one guard whose job is to prevent it.
  #
  # Status 1 exactly, not merely non-zero: 1 is the "not standalone" the
  # caller keys off, and an unreadable file must land on it rather than on
  # some other number the caller does not test for.
  #
  # Root reads a mode-000 file, so the fixtures are an ELOOP symlink, a
  # path that is not there at all, and a DIRECTORY -- the same technique
  # the sibling cases above use, and none injects a seam.
  ln -s loop "${TEMP_DIR}/loop"
  run bash -c "$(_src); _dfm_pip_line_is_standalone '${TEMP_DIR}/loop'"
  assert_equal "${status}" 1
  run bash -c "$(_src); _dfm_pip_line_is_standalone '${TEMP_DIR}/gone'"
  assert_equal "${status}" 1
  # The directory is the leg the redirect probe does NOT answer, and the
  # one the function's own safety sentence claims it does. On Linux
  # open(2) on a directory for reading SUCCEEDS: `read` then fails with
  # EISDIR, the loop exits, and the loop's status is 0 -- so the probe
  # reports "standalone, safe to delete" for a path nothing read, which
  # is the defect this whole block exists to refuse.
  mkdir -p "${TEMP_DIR}/adir"
  run bash -c "$(_src); _dfm_pip_line_is_standalone '${TEMP_DIR}/adir'"
  assert_equal "${status}" 1
}

# The requirements file the migration reads is <repo>/config/pip/... only
# while CONFIG_SRC still holds its default. It is a build ARG
# (dist/dockerfile/Dockerfile `ARG CONFIG_SRC="config"`, consumed by the
# layer-2 `COPY "${CONFIG_SRC}" "${CONFIG_DIR}"`), and a
# `[[build.args]]` entry whose `key` is CONFIG_SRC reaches the build as
# a compose build arg, so a repo can legitimately overlay ${CONFIG_DIR} from
# some other directory. Reading `config/` regardless would report "not
# populated" for a repo whose real dependency list lives elsewhere and delete
# a working install -- the same silent package loss, just narrowed. Where the
# source cannot be located, the install cannot be proven inert, so the line
# is kept.

@test "migration 2 (pip-helper): keeps the line when the Dockerfile redirects CONFIG_SRC (#956)" {
  mkdir -p "${TEMP_DIR}/myconfig/pip"
  printf 'numpy==1.26.4\n' > "${TEMP_DIR}/myconfig/pip/requirements.txt"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG CONFIG_SRC="myconfig"
COPY "${CONFIG_SRC}" "${CONFIG_DIR}"
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when setup.toml redirects CONFIG_SRC (#956)" {
  # The Dockerfile still says `config`; the build arg overrides it, and the
  # placeholder under config/ would otherwise read as "prove it is inert".
  _seed_requirements "# install python dep"
  mkdir -p "${TEMP_DIR}/myconfig/pip"
  printf 'numpy==1.26.4\n' > "${TEMP_DIR}/myconfig/pip/requirements.txt"
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "TZ"
value = "Asia/Taipei"

[[build.args]]
key = "CONFIG_SRC"
value = "myconfig"
EOF
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG CONFIG_SRC="config"
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

# why: THE SPELLINGS THE PROBE HAS TO READ, and the direction a miss
# costs. This guard authorises a DELETE of a working pip install, so a
# redirect it fails to see is the expensive answer -- and the probe
# required the quoted `key` value to END the line, so `key = "CONFIG_SRC"
# # use project dependencies` read as "no redirect". An operator who
# points CONFIG_SRC somewhere is exactly the one who writes down why, the
# bridge reads that entry normally, and the deletion went ahead against a
# requirements.txt the redirected directory does carry. A quoted key
# (`"key" = ...`) was invisible the same way, and so was the scalar
# `arg_N = "CONFIG_SRC=..."` a hand-edited or part-converted layer holds.
# All three are read now; widening a redirect probe can only REFUSE more
# deletes, which is the safe direction for this one.
@test "migration 2 (pip-helper): keeps the line when the redirect carries a comment or quotes (#956)" {
  _seed_requirements "# install python dep"
  mkdir -p "${TEMP_DIR}/myconfig/pip"
  printf 'numpy==1.26.4\n' > "${TEMP_DIR}/myconfig/pip/requirements.txt"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG CONFIG_SRC="config"
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"

  local _conf
  for _conf in \
    '[[build.args]]\nkey = "CONFIG_SRC" # use project dependencies\nvalue = "myconfig"\n' \
    '[[build.args]]\n"key" = "CONFIG_SRC"\nvalue = "myconfig"\n' \
    '[build]\narg_1 = "CONFIG_SRC=myconfig"\n' \
    '[build]\nargs = [{ key = "CONFIG_SRC", value = "myconfig" }]\n' \
    '[build]\nargs = [\n  { key = "TZ", value = "Asia/Taipei" },\n  { key = "CONFIG_SRC", value = "myconfig" },\n]\n'
  do
    printf '%b' "${_conf}" > "${TEMP_DIR}/setup.toml"
    cp "${DF}.orig" "${DF}"
    run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
    assert_success
    assert_output --partial "kept"
    diff "${DF}.orig" "${DF}"
  done
}

# The redirect can also arrive from the layer NOBODY in the repo wrote: the
# conf chain is three files, not two (lib/setup_conf.sh's
# _setup_conf_layers -- template, per-repo, per-worktree), and the build
# args are read through the whole chain (setup_cmd.sh -> _setup_conf_handle
# -> _setup_conf_layers). A guard that hand-listed the two per-repo files
# would report "no redirect" for a repo running on template defaults --
# `_gen_setup_conf` is opt-in, so those repos exist -- and delete a working
# install the moment base ships a CONFIG_SRC of its own. The chain is
# therefore DERIVED from the one function that owns it, never re-listed
# here, and the guard refuses to authorise a delete when it did not get the
# whole chain back or could not read a layer.

@test "migration 2 (pip-helper): keeps the line when the TEMPLATE conf layer redirects CONFIG_SRC (#956)" {
  local _lib
  _lib="$(_stage_template_tree)"
  cat > "${TEMP_DIR}/.base/dist/setup.toml" <<'EOF'
[[build.args]]
key = "TZ"
value = "Asia/Taipei"

[[build.args]]
key = "CONFIG_SRC"
value = "myconfig"
EOF
  # The repo writes no setup.toml at all -- template defaults for every
  # section, which is the state `setup.sh` warns about rather than forbids.
  _seed_requirements "# install python dep"
  mkdir -p "${TEMP_DIR}/myconfig/pip"
  printf 'numpy==1.26.4\n' > "${TEMP_DIR}/myconfig/pip/requirements.txt"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG CONFIG_SRC="config"
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src_from "${_lib}"); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when the conf chain comes back truncated (#956)" {
  # A chain shorter than the three layers _setup_conf_layers documents
  # means a layer dropped out of the resolution. Scanning what is left and
  # calling it "no redirect" is the failure this guard exists to refuse:
  # a scan that did not see the whole population is not a pass.
  _seed_requirements "# install python dep"
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); \
    _setup_conf_layers() { local -n _o=\"\${2}\"; _o=(\"\${1}/setup.toml\"); }; \
    _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when a conf layer cannot be scanned (#956)" {
  # grep exits 2 when it could not read what it was pointed at. Reading
  # that as "no match" turns an unreadable layer into permission to delete.
  _seed_requirements "# install python dep"
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[[build.args]]
key = "TZ"
value = "Asia/Taipei"
EOF
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); \
    grep() { if [[ \"\$*\" == *CONFIG_SRC=* ]]; then return 2; fi; command grep \"\$@\"; }; \
    _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

@test "migration 2 (pip-helper): keeps the line when no config source dir is next to the Dockerfile (#956)" {
  # No config/ at all: whatever ${CONFIG_DIR} is overlaid from, it is not
  # something this migration can read, so it cannot call the install inert.
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
# Setup pip packages
RUN PIP_BREAK_SYSTEM_PACKAGES=1 pip install --no-cache-dir -r "${CONFIG_DIR}"/pip/requirements.txt
RUN echo done
EOF
  cp "${DF}" "${DF}.orig"
  run bash -c "$(_src); _migrate_pip_helper_detect '${DF}' && _migrate_pip_helper_apply '${DF}'"
  assert_success
  assert_output --partial "kept"
  diff "${DF}.orig" "${DF}"
}

# ── migration 3: explicit hand-listed lib/wrapper COPYs ─────────────────────
# Multi-distro repos (ros_distro / ros2_distro / ros1_bridge) hand-listed the
# now-moved top-level files in their lint stage, e.g.
#   COPY .base/script/docker/_lib.sh .base/script/docker/i18n.sh /lint/
#   COPY .base/script/docker/build.sh .base/script/docker/run.sh ... /lint/
# These resolve to zero files post-v0.41.0. The stage already pulls
# 'COPY .base/script/docker/lib /lint/lib' + 'COPY script/*.sh /lint/', so
# the explicit COPYs are redundant and broken — drop them. Multi-line
# backslash-continued forms are handled too.

@test "migration 3 (explicit-copy): drops single-line explicit top-level .sh COPY (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/_lib.sh .base/script/docker/i18n.sh /lint/
COPY .base/script/docker/lib /lint/lib
RUN shellcheck -S warning /lint/*.sh /lint/lib/*.sh
EOF
  run bash -c "$(_src); _migrate_explicit_copy_detect '${DF}' && _migrate_explicit_copy_apply '${DF}'"
  assert_success
  refute grep -Eq 'COPY .*\.base/script/docker/[A-Za-z_]+\.sh' "${DF}"
  grep -Fq "COPY .base/script/docker/lib /lint/lib" "${DF}"
}

@test "migration 3 (explicit-copy): drops multi-line backslash-continued COPY block (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/_lib.sh \
     .base/script/docker/i18n.sh \
     .base/script/docker/_tui_conf.sh \
     /lint/
COPY .base/script/docker/lib /lint/lib
RUN shellcheck -S warning /lint/*.sh /lint/lib/*.sh
EOF
  run bash -c "$(_src); _migrate_explicit_copy_detect '${DF}' && _migrate_explicit_copy_apply '${DF}'"
  assert_success
  refute grep -Eq 'COPY .*\.base/script/docker/[A-Za-z_]+\.sh' "${DF}"
  refute grep -q '_tui_conf.sh' "${DF}"
  grep -Fq "COPY .base/script/docker/lib /lint/lib" "${DF}"
}

# why: the awk migrations land the Dockerfile through _dfm_install too;
# the Dockerfile must come back with exactly the mode it had, not 0600 and
# not a fixed default. Several modes under a restrictive umask (077) so a
# hardcoded mode or a umask-derived one cannot pass (base#1323).
@test "migration 3 (explicit-copy): the rewritten Dockerfile keeps its exact mode under umask 077 (base#1323)" {
  local _mode
  for _mode in 644 640 664 600; do
    cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/_lib.sh .base/script/docker/i18n.sh /lint/
COPY .base/script/docker/lib /lint/lib
EOF
    chmod "${_mode}" "${DF}"
    run bash -c "umask 077; $(_src); _migrate_explicit_copy_detect '${DF}' && _migrate_explicit_copy_apply '${DF}'"
    assert_success
    refute grep -q '_lib.sh' "${DF}"
    run stat -c '%a' "${DF}"
    assert_output "${_mode}"
  done
}

# why: These COPYs are the replacement shape. Apply removes whole COPY
# statements, so it must not start on them.
@test "migration 3 (explicit-copy): detect false when lint stage uses lib/wrapper dir COPYs only (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/lib /lint/lib
COPY .base/script/docker/wrapper/*.sh /lint/
EOF
  run bash -c "$(_src); _migrate_explicit_copy_detect '${DF}'"
  assert_failure 1
}

# ── migration 4: _entrypoint_logging.sh -> runtime/logging.sh rename ─────────
# The host-log helper was renamed _entrypoint_logging.sh -> logging.sh and
# relocated under runtime/. Two references break in a downstream:
#   - the Dockerfile COPY of the helper into /usr/local/lib/base/
#   - the entrypoint that sources /usr/local/lib/base/_entrypoint_logging.sh
# Migration heals the COPY in the Dockerfile AND (when a sibling
# script/entrypoint.sh exists) its source line.

@test "migration 4 (logging-rename): rewrites the Dockerfile COPY to runtime/logging.sh (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/script/docker/_entrypoint_logging.sh /usr/local/lib/base/_entrypoint_logging.sh
EOF
  run bash -c "$(_src); _migrate_logging_rename_detect '${DF}' && _migrate_logging_rename_apply '${DF}'"
  assert_success
  grep -Fq "COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh" "${DF}"
  refute grep -q '_entrypoint_logging.sh' "${DF}"
}

@test "migration 4 (logging-rename): rewrites a sibling entrypoint source line (#567)" {
  mkdir -p "${TEMP_DIR}/script"
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/script/docker/_entrypoint_logging.sh /usr/local/lib/base/_entrypoint_logging.sh
EOF
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
. /usr/local/lib/base/_entrypoint_logging.sh
exec "$@"
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq ". /usr/local/lib/base/logging.sh" "${TEMP_DIR}/script/entrypoint.sh"
  refute grep -q '_entrypoint_logging.sh' "${TEMP_DIR}/script/entrypoint.sh"
}

# why: logging.sh is the tail of the old name, so a looser pattern would
# match the migration's own output.
@test "migration 4 (logging-rename): detect false when already on new name (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  run bash -c "$(_src); _migrate_logging_rename_detect '${DF}'"
  assert_failure 1
}

@test "migration 4 (logging-rename): heals a stale entrypoint when the Dockerfile is already migrated (#692)" {
  # Partial-migration state: a downstream repo hand-fixed the Dockerfile COPY
  # to runtime/logging.sh, but its sibling entrypoint still sources the old
  # baked /usr/local/lib/base/_entrypoint_logging.sh path. detect must still
  # fire (so apply runs and heals the entrypoint), otherwise the container
  # cannot source the renamed helper.
  mkdir -p "${TEMP_DIR}/script"
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
. /usr/local/lib/base/_entrypoint_logging.sh
exec "$@"
EOF
  run bash -c "$(_src); _migrate_logging_rename_detect '${DF}'"
  assert_success
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq ". /usr/local/lib/base/logging.sh" "${TEMP_DIR}/script/entrypoint.sh"
  refute grep -q '_entrypoint_logging.sh' "${TEMP_DIR}/script/entrypoint.sh"
}

# ── migration (smoke-copy): flat .base/test/smoke/ -> per-stage dist tree ────
# v0.41.0 shipped one flat smoke tree and the consumer Dockerfile copied it
# whole. The shipped specs now live under dist/test/bats/smoke/ split into
# shared/ + one folder per Dockerfile stage, so the flat COPY source is
# gone. The migration rewrites the single COPY into the shared baseline
# plus the enclosing stage's own folder, keeping the specs that stage used
# to run instead of quietly dropping them.

@test "migration (smoke-copy): rewrites the flat COPY into shared + the stage's own folder (#915)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY .base/test/smoke/ /smoke_test/
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/ /smoke_test/" "${DF}"
  grep -Fq "COPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/" "${DF}"
  refute grep -q '\.base/test/smoke/' "${DF}"
  # The repo's OWN smoke COPY is not a base path and is left alone.
  grep -Fq "COPY test/smoke/ /smoke_test/" "${DF}"
}

@test "migration (smoke-copy): emits only the shared baseline when the stage ships no folder (#915)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'EOF'
FROM devel AS custom-test
COPY .base/test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/ /smoke_test/" "${DF}"
  refute grep -q 'smoke/custom-test/' "${DF}"
}

@test "migration (smoke-copy): an unresolvable per-stage path costs the stage its own COPY (#956)" {
  # A PINNED DEVIATION, not desired behaviour. The status block at the top
  # of lib/dockerfile_migrate.sh says that outside migration 2 an
  # unanswered question leaves the file alone. This apply asks one -- which
  # per-stage folders the freshly pulled subtree ships -- in its APPLY
  # rather than its detect, and answers it with a glob plus
  # `[[ -d ]] || continue`, which folds "this path could not be read" into
  # "this stage ships no folder". The Dockerfile is rewritten anyway and
  # the stage loses the specs it used to run.
  #
  # The case above proves the intended shape (a real devel-test folder
  # gives a per-stage COPY); this one differs from it in exactly one way,
  # the folder being unreachable rather than absent, so what it measures is
  # the fold and nothing else. A self-referential symlink, because this
  # suite reads as root and a mode cannot make anything unreadable there.
  #
  # It is a characterization test: when the follow-up teaches the apply to
  # refuse a path it could not read, this case is what has to change, and
  # the header claim it backs changes with it.
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  ln -s devel-test "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY .base/test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/ /smoke_test/" "${DF}"
  refute grep -q 'smoke/devel-test/' "${DF}"
}

# why: The new path still runs through test/ and smoke/, so a looser pattern
# would take the migration's own output for the retired tree.
@test "migration (smoke-copy): idempotent — detect false once already on the dist tree (#915)" {
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY .base/dist/test/bats/smoke/shared/ /smoke_test/
COPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}'"
  assert_failure 1
}

# The same tree was also reached FILE BY FILE. Six of the org's consumer
# repos hand-list the specs instead of copying the directory -- four write one
# COPY per spec, two put every spec on a single COPY -- and those sources died
# in the same relocation.
# The migration resolves each named spec against the freshly pulled subtree
# by basename, so what heals them is where the tree says the spec now is.

@test "migration (smoke-copy): rewrites a hand-listed spec to where the subtree ships it (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash /smoke_test/test_helper.bash
COPY .base/test/smoke/script_help.bats /smoke_test/script_help.bats
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  # Each spec lands where the subtree actually ships it -- the two are in
  # DIFFERENT folders, so a single blanket prefix could not have done this.
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/test_helper.bash /smoke_test/test_helper.bash" "${DF}"
  grep -Fq "COPY .base/dist/test/bats/smoke/devel-test/script_help.bats /smoke_test/script_help.bats" "${DF}"
  ! grep -q '\.base/test/smoke/' "${DF}"
}

@test "migration (smoke-copy): rewrites every source of a multi-source hand-listed COPY (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash .base/test/smoke/script_help.bats /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/test_helper.bash .base/dist/test/bats/smoke/devel-test/script_help.bats /smoke_test/" "${DF}"
  ! grep -q '\.base/test/smoke/' "${DF}"
}

@test "migration (smoke-copy): declines a hand-listed spec the subtree no longer ships (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/retired.bats /smoke_test/retired.bats
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  # Left as written, and SAID so: a guessed destination would resolve to a
  # path the subtree does not ship, which is the failure this heals.
  grep -Fq "COPY .base/test/smoke/retired.bats /smoke_test/retired.bats" "${DF}"
  assert_output --partial "resolve it by hand"
}

@test "migration (smoke-copy): declines a hand-listed spec the subtree ships at two paths (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/ambiguous.bats"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/ambiguous.bats"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/ambiguous.bats /smoke_test/ambiguous.bats
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/test/smoke/ambiguous.bats /smoke_test/ambiguous.bats" "${DF}"
  assert_output --partial "resolve it by hand"
}

# A COPY statement is not a line. Consumers wrap long hand-listed statements
# across backslash continuations, and Docker reads the whole thing as one
# statement -- so the migration has to as well. A line-oriented rewrite heals
# the sources on the first physical line, leaves the rest naming the deleted
# tree, and (because a continuation line does not start with COPY) does not
# even see them to warn about. The lib already ships
# _dfm_join_copy_statements for exactly this fold; these pin that the detect,
# the heal and the post-apply warning all reason about the folded statement.

@test "migration (smoke-copy): heals hand-listed sources on a continuation line (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash \
     .base/test/smoke/script_help.bats \
     /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/test_helper.bash \\" "${DF}"
  grep -Fq "     .base/dist/test/bats/smoke/devel-test/script_help.bats \\" "${DF}"
  # The continuation line is the half a line-oriented rewrite left behind.
  ! grep -q '\.base/test/smoke/' "${DF}"
}

@test "migration (smoke-copy): detects a statement whose smoke sources are only on continuation lines (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY \
     .base/test/smoke/test_helper.bash \
     /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "     .base/dist/test/bats/smoke/shared/test_helper.bash \\" "${DF}"
  ! grep -q '\.base/test/smoke/' "${DF}"
}

@test "migration (smoke-copy): warns about an unresolvable spec on a continuation line (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash \
     .base/test/smoke/retired.bats \
     /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "     .base/test/smoke/retired.bats \\" "${DF}"
  # Half-healing in silence is the outcome the contract rules out: what the
  # migration cannot resolve it declines OUT LOUD.
  assert_output --partial "resolve it by hand"
}

@test "migration (smoke-copy): duplicates a continued wholesale COPY into shared + the stage's own folder (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/ \
     /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}' && _migrate_smoke_copy_apply '${DF}'"
  assert_success
  # Both physical lines of the statement are reproduced, twice.
  [ "$(grep -cF 'smoke_test/' "${DF}")" -eq 2 ]
  grep -Fq "COPY .base/dist/test/bats/smoke/shared/ \\" "${DF}"
  grep -Fq "COPY .base/dist/test/bats/smoke/devel-test/ \\" "${DF}"
  ! grep -q '\.base/test/smoke/' "${DF}"
}

# why: The detect is a path prefix, so it has to stop at a path boundary. A
# tree that merely STARTS with the retired name is not the retired tree, and
# firing on it makes the migration log a patch it did not make and a warning
# nobody can act on -- which is how an operator learns to ignore the warning
# that matters.
@test "migration (smoke-copy): a .base/test/smoke-prefixed sibling path is not the retired tree (#928)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke_helpers/x.bash /smoke_test/x.bash
DOCKERFILE
  cp "${DF}" "${TEMP_DIR}/Dockerfile.before"
  run bash -c "$(_src); _migrate_smoke_copy_detect '${DF}'"
  assert_failure 1
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  refute_output --partial "per-stage dist smoke COPYs"
  refute_output --partial "resolve it by hand"
  diff "${TEMP_DIR}/Dockerfile.before" "${DF}"
}

# The retired prefix reaches the rewriter's awk as a REGEX, its dots escaped
# so that `.base` means the literal directory. An escape that is lost on the
# way in turns every dot back into "any character": a sibling tree such as
# `xbase/test/smoke` is then taken for the retired one and rewritten into a
# path the subtree never ships, and GNU awk says so on every upgrade.

# why: A dot in the retired prefix matches only a dot
@test "migration (smoke-copy): rewrites .base/test/smoke but leaves an xbase/test/smoke COPY alone (base#1324)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'EOF'
FROM devel AS custom-test
COPY xbase/test/smoke/ /smoke_test/
COPY .base/test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fxq "COPY xbase/test/smoke/ /smoke_test/" "${DF}"
  grep -Fxq "COPY .base/dist/test/bats/smoke/shared/ /smoke_test/" "${DF}"
  [ "$(grep -c 'smoke_test/' "${DF}")" -eq 2 ]
}

# why: An upgrade prints no awk escape-sequence warning
@test "migration (smoke-copy): the rewrite prints no awk escape-sequence warning (base#1324)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'EOF'
FROM devel AS custom-test
COPY .base/test/smoke/ /smoke_test/
EOF
  run --separate-stderr bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
  assert_success
  refute_output --partial "escape sequence"
  [[ "${stderr}" != *"escape sequence"* ]]
}

# ── every awk a consumer's host may run ─────────────────────────────────────
# The upgrade runs on the consumer's host, where `awk` is whatever the
# distribution installed: mawk on Debian and Ubuntu, gawk or busybox
# elsewhere. POSIX leaves the order in which an assignment evaluates its two
# sides open, and the three differ there.

# _awk_engines -- the awk programs to run the migrations under. The
#   test-tools image installs mawk and gawk beside busybox for this; a run
#   with no mawk would compare nothing, so its absence fails.
_awk_engines() {
  command -v mawk >/dev/null 2>&1 || fail "no mawk: the test-tools image carries one"
  echo mawk
  if command -v gawk >/dev/null 2>&1; then echo gawk; fi
  if command -v busybox >/dev/null 2>&1; then echo busybox; fi
}

# _use_awk <engine> -- puts an `awk` that is <engine> first on PATH.
_use_awk() {
  local _dir="${TEMP_DIR}/engine-$1" _cmd
  _cmd="$(command -v "$1")"
  [[ "$1" == busybox ]] && _cmd+=" awk"
  mkdir -p "${_dir}"
  printf '#!/bin/sh\nexec %s "$@"\n' "${_cmd}" > "${_dir}/awk"
  chmod +x "${_dir}/awk"
  PATH="${_dir}:${PATH}"
}

# why: base#2138 -- under mawk every shipped spec read as shipped at two
# paths, so a hand-listed COPY was left naming the deleted tree, the upgrade
# exited 0 and the consumer's next build failed. The input is the issue's.
# The two refusals are the control: they must stay refusals.
@test "migration (smoke-copy): a hand-listed COPY is rewritten the same under every awk (base#2138)" {
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/ambiguous.bats"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/ambiguous.bats"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/test_helper.bash .base/test/smoke/script_help.bats /smoke_test/
COPY .base/test/smoke/ambiguous.bats /smoke_test/
COPY .base/test/smoke/retired.bats /smoke_test/
DOCKERFILE
    run bash -c "$(_src); _migrate_smoke_copy_apply '${DF}'"
    assert_success
    run cat "${DF}"
    assert_output "FROM devel AS devel-test
COPY .base/dist/test/bats/smoke/shared/test_helper.bash .base/dist/test/bats/smoke/devel-test/script_help.bats /smoke_test/
COPY .base/test/smoke/ambiguous.bats /smoke_test/
COPY .base/test/smoke/retired.bats /smoke_test/" || fail "under ${_engine}"
  done <<< "${_engines}"
}

# _old_layout_repo -- a repo whose Dockerfile and entrypoint fire every
#   migration that runs an awk program.
_old_layout_repo() {
  mkdir -p "${TEMP_DIR}/script" "${TEMP_DIR}/test/bats/smoke/shared" \
    "${TEMP_DIR}/test/bats/smoke/devel-test" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  : > "${TEMP_DIR}/test/bats/smoke/devel-test/own.bats"
  cat > "${DF}" <<'DOCKERFILE'
FROM bats/bats:latest AS bats-src
FROM alpine:latest AS lint-tools
FROM ${BASE_IMAGE} AS sys
ARG USER="initial"
USER root
RUN useradd -m -s /bin/bash -u "${UID}" "${USER}" && usermod -l a b
# hadolint ignore=DL3002
USER root
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
COPY --chmod=0755 .base/script/docker/runtime/logrotate.sh /usr/local/lib/base/logrotate.sh
FROM sys AS lint
COPY .base/script/docker/build.sh \
     .base/script/docker/run.sh \
     /lint/
COPY .base/script/docker/lib /lint/lib
FROM sys AS devel-test
COPY .base/test/smoke/ /smoke_test/
COPY .base/test/smoke/test_helper.bash \
     .base/test/smoke/script_help.bats /smoke_test/
COPY test/smoke/ /smoke_test/
COPY test/smoke/own.bats /smoke_test/
DOCKERFILE
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'ENTRY'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck disable=SC1091
source /opt/ros/humble/setup.bash
exec "$@"
ENTRY
}

# why: base#2138's inventory, kept as a test. Each awk program in the
# migration list runs under every engine over one old-layout repo; the
# files and the messages must be the same whichever awk the host has.
@test "apply_migrations writes the same files and messages under every awk (base#2138)" {
  local _engine _engines _path="${PATH}" _first="" _got _want=""
  _engines="$(_awk_engines)" || fail "${_engines}"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    _old_layout_repo
    run bash -c "$(_src); apply_migrations '${DF}' 2>&1"
    assert_success
    _got="$(sed -E 's/^[0-9TZ:.+-]+ //' <<< "${output}")
$(cat "${DF}" "${TEMP_DIR}/script/entrypoint.sh")"
    if [[ -z "${_first}" ]]; then
      _first="${_engine}"
      _want="${_got}"
    else
      [[ "${_got}" == "${_want}" ]] \
        || fail "${_engine} differs from ${_first}:
$(diff <(printf '%s\n' "${_want}") <(printf '%s\n' "${_got}"))"
    fi
  done <<< "${_engines}"
  # Non-vacuity: the awk-driven migrations all fired and did their work.
  local _m
  for _m in explicit_copy hadolint nounset_source smoke_copy repo_smoke_copy runtime_dir_copy; do
    [[ "${_want}" =~ matched\ \(([^\)]*) && " ${BASH_REMATCH[1]} " == *" ${_m} "* ]] \
      || fail "${_m} did not fire: ${_want}"
  done
  # An awk-driven rewrite is reported, not only the sed-driven ones.
  for _m in '(#567 m3)' '(#928)' '(#1044)' '(#971)' '(#567 m8'; do
    grep -F ' patched: ' <<< "${_want}" | grep -qF -- "${_m}" || fail "no patched line ${_m}: ${_want}"
  done
  run cat "${DF}"
  refute_output --partial ' .base/test/smoke'
  assert_output --partial 'useradd -l -m'
  assert_output --partial '# hadolint ignore=DL3006'
  assert_output --partial 'DL3002,DL3066'
  run cat "${TEMP_DIR}/script/entrypoint.sh"
  assert_line 'set +u'
}

# why: base#2138 -- the line said a Dockerfile was patched when no byte had
# changed, so the one report of a failed rewrite read as a success. The
# warning that names the problem stays.
@test "apply_migrations: a migration that changes nothing reports no patch (base#2138)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/test/smoke/retired.bats /smoke_test/
DOCKERFILE
  cp "${DF}" "${DF}.before"
  run bash -c "$(_src); apply_migrations '${DF}' 2>&1"
  assert_success
  cmp "${DF}" "${DF}.before"
  refute_output --partial 'Dockerfile patched'
  assert_output --partial 'resolve it by hand'
  assert_output --partial '0 file(s) rewritten'

  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel
COPY .base/dist/script/docker/runtime/logging.sh \
     /usr/local/lib/base/logging.sh
DOCKERFILE
  cp "${DF}" "${DF}.before"
  run bash -c "$(_src); _migrate_runtime_dir_copy_apply '${DF}' 2>&1"
  assert_success
  cmp "${DF}" "${DF}.before"
  refute_output --partial 'Dockerfile patched'
  assert_output --partial 'collapse it by hand'
}

# why: base#2138 -- the notice of one migration's rewrite is used up by it.
# Left pending, it would stand for a later migration that changed nothing.
@test "apply_migrations: an earlier migration's rewrite is not a later one's patch (base#2138)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY .base/downstream/script/docker/lib /lint/lib
COPY .base/test/smoke/retired.bats /smoke_test/
DOCKERFILE
  run bash -c "$(_src); apply_migrations '${DF}' 2>&1"
  assert_success
  assert_output --partial 'Dockerfile patched: .base/downstream/'
  refute grep -F '(#928)' <<< "$(grep -F 'Dockerfile patched' <<< "${output}")"
  assert_output --partial 'resolve it by hand (#928)'
}

# why: a run starts with no notice pending, whatever an earlier write in the
# same shell left behind.
@test "apply_migrations: a run does not inherit a pending patch notice (base#2138)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared"
  printf '%s\n' 'FROM devel AS devel-test' 'COPY .base/test/smoke/retired.bats /smoke_test/' > "${DF}"
  run bash -c "$(_src); _DFM_CHANGED=('${DF}'); apply_migrations '${DF}' 2>&1"
  assert_success
  refute_output --partial 'Dockerfile patched'
}

# why: the other direction of the case above: a rewrite is still reported,
# once, and an entrypoint rewrite does not stand in for a Dockerfile one.
@test "apply_migrations: a file that changed is reported as patched, and only that file (base#2138)" {
  mkdir -p "${TEMP_DIR}/script"
  printf '%s\n' 'FROM busybox AS sys' \
    'COPY .base/script/docker/runtime/_entrypoint_logging.sh /usr/local/lib/base/_entrypoint_logging.sh' > "${DF}"
  printf '%s\n' '#!/bin/bash' 'source /usr/local/lib/base/_entrypoint_logging.sh' > "${TEMP_DIR}/script/entrypoint.sh"
  run bash -c "$(_src); _migrate_logging_rename_apply '${DF}' 2>&1"
  assert_success
  [ "$(grep -c 'Dockerfile patched' <<< "${output}")" -eq 1 ]
  [ "$(grep -c 'entrypoint patched' <<< "${output}")" -eq 1 ]

  printf '%s\n' 'FROM busybox AS sys' > "${DF}"
  printf '%s\n' '#!/bin/bash' 'source /usr/local/lib/base/_entrypoint_logging.sh' > "${TEMP_DIR}/script/entrypoint.sh"
  run bash -c "$(_src); _migrate_logging_rename_apply '${DF}' 2>&1"
  assert_success
  refute_output --partial 'Dockerfile patched'
  assert_output --partial 'entrypoint patched'
}

# ── migration (repo-smoke-copy): repo-owned test/smoke/ -> per-stage ────────
# The sibling of smoke-copy. That one heals the path into base's SHIPPED
# tree; this one heals the path into the repo's OWN. Both moved in the same
# v0.42.0 reorganisation, only the shipped half was migrated, so an upgraded
# repo kept a flat test/smoke/ that a fresh bootstrap never produces.
#
# A fresh repo emits the stage COPY even when that stage's folder holds only
# a .gitkeep, so matching it means emitting on folder existence, not on the
# folder having specs in it.

# why: Wholesale rewrite: shared baseline plus the enclosing stage folder
@test "migration (repo-smoke-copy): rewrites the flat COPY into shared + the stage's own folder (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared" \
    "${TEMP_DIR}/test/bats/smoke/devel-test"
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_repo_smoke_copy_detect '${DF}' && _migrate_repo_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY test/bats/smoke/shared/ /smoke_test/" "${DF}"
  grep -Fq "COPY test/bats/smoke/devel-test/ /smoke_test/" "${DF}"
  refute grep -qE '^[[:space:]]*COPY[[:space:]]+test/smoke/' "${DF}"
}

# why: A stage the repo has no folder for gets no COPY of its own
@test "migration (repo-smoke-copy): emits only the shared baseline when the repo ships no stage folder (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  cat > "${DF}" <<'EOF'
FROM devel AS custom-test
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); _migrate_repo_smoke_copy_apply '${DF}'"
  assert_success
  grep -Fq "COPY test/bats/smoke/shared/ /smoke_test/" "${DF}"
  refute grep -q 'smoke/custom-test/' "${DF}"
}

# why: The two smoke migrations stay disjoint over one Dockerfile
@test "migration (repo-smoke-copy): leaves base's own shipped path to smoke-copy (#1044)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/test/bats/smoke/shared"
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY .base/test/smoke/ /smoke_test/
EOF
  # Guard against a vacuous pass: a MISSING function also exits non-zero,
  # which would satisfy assert_failure for entirely the wrong reason.
  run bash -c "$(_src); declare -F _migrate_repo_smoke_copy_detect"
  assert_success
  run bash -c "$(_src); _migrate_repo_smoke_copy_detect '${DF}'"
  assert_failure
}

# why: Idempotent: a Dockerfile already per-stage is not detected
@test "migration (repo-smoke-copy): idempotent — detect false once already per-stage (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared" \
    "${TEMP_DIR}/test/bats/smoke/devel-test"
  cat > "${DF}" <<'EOF'
FROM devel AS devel-test
COPY test/bats/smoke/shared/ /smoke_test/
COPY test/bats/smoke/devel-test/ /smoke_test/
EOF
  cp "${DF}" "${TEMP_DIR}/Dockerfile.before"
  # Guard against a vacuous pass: a MISSING function also exits non-zero,
  # which would satisfy assert_failure for entirely the wrong reason.
  run bash -c "$(_src); declare -F _migrate_repo_smoke_copy_detect"
  assert_success
  run bash -c "$(_src); _migrate_repo_smoke_copy_detect '${DF}'"
  assert_failure
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${TEMP_DIR}/Dockerfile.before" "${DF}"
}

# why: A sibling merely prefixed by the retired name is not it
@test "migration (repo-smoke-copy): a test/smoke-prefixed sibling path is not the retired tree (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY test/smoke_helpers/x.bash /smoke_test/x.bash
DOCKERFILE
  cp "${DF}" "${TEMP_DIR}/Dockerfile.before"
  # Guard against a vacuous pass: a MISSING function also exits non-zero,
  # which would satisfy assert_failure for entirely the wrong reason.
  run bash -c "$(_src); declare -F _migrate_repo_smoke_copy_detect"
  assert_success
  run bash -c "$(_src); _migrate_repo_smoke_copy_detect '${DF}'"
  assert_failure
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${TEMP_DIR}/Dockerfile.before" "${DF}"
}

# why: A COPY is a statement, not a line: continuations count
@test "migration (repo-smoke-copy): detects a source only on a continuation line (#1044)" {
  mkdir -p "${TEMP_DIR}/test/bats/smoke/shared"
  cat > "${DF}" <<'DOCKERFILE'
FROM devel AS devel-test
COPY \
  test/smoke/ /smoke_test/
DOCKERFILE
  run bash -c "$(_src); _migrate_repo_smoke_copy_detect '${DF}'"
  assert_success
}

# why: Registered, and ordered after the migration whose path contains its own
@test "migration (repo-smoke-copy): is registered, and after smoke-copy (#1044)" {
  run bash -c "$(_src); printf '%s\n' \"\${_MIGRATIONS[@]}\""
  assert_success
  assert_line 'repo_smoke_copy'
  # Order is load-bearing. smoke-copy rewrites the SHIPPED path first, so
  # by the time this one runs no line still names the retired shipped
  # tree and the two cannot both claim the same statement.
  local _base_at _repo_at _i=0 _line
  while IFS= read -r _line; do
    [[ "${_line}" == 'smoke_copy' ]] && _base_at="${_i}"
    [[ "${_line}" == 'repo_smoke_copy' ]] && _repo_at="${_i}"
    _i=$((_i + 1))
  done <<< "${output}"
  assert [ -n "${_base_at}" ]
  assert [ -n "${_repo_at}" ]
  assert [ "${_base_at}" -lt "${_repo_at}" ]
}

_seed_smoke_crlf_trees() {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test" \
    "${TEMP_DIR}/test/bats/smoke/shared" \
    "${TEMP_DIR}/test/bats/smoke/devel-test"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/test_helper.bash"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/script_help.bats"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/shared/ambiguous.bats"
  : > "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test/ambiguous.bats"
  : > "${TEMP_DIR}/test/bats/smoke/shared/repo_helper.bash"
  : > "${TEMP_DIR}/test/bats/smoke/devel-test/own.bats"
  : > "${TEMP_DIR}/test/bats/smoke/shared/dup.bats"
  : > "${TEMP_DIR}/test/bats/smoke/devel-test/dup.bats"
}

_to_crlf() {
  local _line
  while IFS= read -r _line; do
    printf '%s\r\n' "${_line}"
  done < "$1" > "$2"
}

_assert_all_crlf() {
  local _line _n=0
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    _n=$((_n + 1))
    [[ "${_line}" == *$'\r' && "${_line%$'\r'}" != *$'\r'* ]] \
      || fail "line ${_n} does not end with a single CR in $1"
  done < "$1"
  [ "${_n}" -gt 0 ]
}

_assert_no_cr() {
  local _line _n=0
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    _n=$((_n + 1))
    [[ "${_line}" != *$'\r'* ]] || fail "line ${_n} has unexpected CR in $1"
  done < "$1"
  [ "${_n}" -gt 0 ]
}

_assert_smoke_crlf_parity() {
  local _mig="$1" _lf_in="$2" _want_lf="$3"
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf '%s' "${_lf_in}" > "${TEMP_DIR}/in.lf"
  printf '%s' "${_want_lf}" > "${TEMP_DIR}/want.lf"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    cp "${TEMP_DIR}/in.lf" "${DF}"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}' && _migrate_${_mig}_apply '${DF}'"
    assert_success
    _assert_no_cr "${DF}"
    cmp -s "${TEMP_DIR}/want.lf" "${DF}" \
      || fail "LF mismatch under ${_engine}:
$(diff -u "${TEMP_DIR}/want.lf" "${DF}")"
    cp "${DF}" "${TEMP_DIR}/lf.out"

    _to_crlf "${TEMP_DIR}/in.lf" "${DF}"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}' && _migrate_${_mig}_apply '${DF}'"
    assert_success
    _assert_all_crlf "${DF}"
    tr -d '\r' < "${DF}" > "${TEMP_DIR}/stripped"
    cmp -s "${TEMP_DIR}/lf.out" "${TEMP_DIR}/stripped" \
      || fail "CRLF stripped differs from LF under ${_engine}:
$(diff -u "${TEMP_DIR}/lf.out" "${TEMP_DIR}/stripped")"

    cp "${DF}" "${DF}.after"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}'"
    assert_failure 1
    run bash -c "$(_src); _migrate_${_mig}_apply '${DF}'"
    assert_success
    refute_output --partial "Dockerfile patched"
    cmp -s "${DF}.after" "${DF}" || fail "CRLF not idempotent under ${_engine}"
  done <<< "${_engines}"
  PATH="${_path}"
}

@test "migration (smoke-copy): CRLF single-line COPY matches LF, keeps CR, and is idempotent under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\nCOPY .base/test/smoke/ /smoke_test/\nCOPY .base/test/smoke/test_helper.bash .base/test/smoke/script_help.bats /smoke_test/\nCOPY test/smoke/ /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY .base/dist/test/bats/smoke/shared/ /smoke_test/\nCOPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/\nCOPY .base/dist/test/bats/smoke/shared/test_helper.bash .base/dist/test/bats/smoke/devel-test/script_help.bats /smoke_test/\nCOPY test/smoke/ /smoke_test/\n'
  _assert_smoke_crlf_parity smoke_copy "${_in}" "${_want}"
}

@test "migration (repo-smoke-copy): CRLF single-line COPY matches LF, keeps CR, and is idempotent under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\nCOPY test/smoke/ /smoke_test/\nCOPY test/smoke/repo_helper.bash test/smoke/own.bats /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY test/bats/smoke/shared/ /smoke_test/\nCOPY test/bats/smoke/devel-test/ /smoke_test/\nCOPY test/bats/smoke/shared/repo_helper.bash test/bats/smoke/devel-test/own.bats /smoke_test/\n'
  _assert_smoke_crlf_parity repo_smoke_copy "${_in}" "${_want}"
}

@test "migration (smoke-copy): CRLF continued COPY matches LF, keeps CR, and is idempotent under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\nCOPY \\\n     .base/test/smoke/ \\\n     /smoke_test/\nCOPY .base/test/smoke/ \\ \n     /smoke_test/\nCOPY \\\n     .base/test/smoke/test_helper.bash \\\n     .base/test/smoke/script_help.bats \\\n     /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY \\\n     .base/dist/test/bats/smoke/shared/ \\\n     /smoke_test/\nCOPY \\\n     .base/dist/test/bats/smoke/devel-test/ \\\n     /smoke_test/\nCOPY .base/dist/test/bats/smoke/shared/ \\ \n     /smoke_test/\nCOPY .base/dist/test/bats/smoke/devel-test/ \\ \n     /smoke_test/\nCOPY \\\n     .base/dist/test/bats/smoke/shared/test_helper.bash \\\n     .base/dist/test/bats/smoke/devel-test/script_help.bats \\\n     /smoke_test/\n'
  _assert_smoke_crlf_parity smoke_copy "${_in}" "${_want}"
}

@test "migration (repo-smoke-copy): CRLF continued COPY matches LF, keeps CR, and is idempotent under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\nCOPY \\\n     test/smoke/ \\\n     /smoke_test/\nCOPY test/smoke/ \\ \n     /smoke_test/\nCOPY \\\n     test/smoke/repo_helper.bash \\\n     test/smoke/own.bats \\\n     /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY \\\n     test/bats/smoke/shared/ \\\n     /smoke_test/\nCOPY \\\n     test/bats/smoke/devel-test/ \\\n     /smoke_test/\nCOPY test/bats/smoke/shared/ \\ \n     /smoke_test/\nCOPY test/bats/smoke/devel-test/ \\ \n     /smoke_test/\nCOPY \\\n     test/bats/smoke/shared/repo_helper.bash \\\n     test/bats/smoke/devel-test/own.bats \\\n     /smoke_test/\n'
  _assert_smoke_crlf_parity repo_smoke_copy "${_in}" "${_want}"
}

_show_cr() {
  local _line
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    printf '%s\n' "${_line//$'\r'/<CR>}"
  done < "$1"
}

_assert_smoke_mixed_eol() {
  local _mig="$1" _in="$2" _want="$3"
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf '%s' "${_in}" > "${TEMP_DIR}/in.mixed"
  printf '%s' "${_want}" > "${TEMP_DIR}/want.mixed"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    cp "${TEMP_DIR}/in.mixed" "${DF}"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}' && _migrate_${_mig}_apply '${DF}'"
    assert_success
    cmp -s "${TEMP_DIR}/want.mixed" "${DF}" \
      || fail "mixed EOL mismatch under ${_engine}:
$(diff -u <(_show_cr "${TEMP_DIR}/want.mixed") <(_show_cr "${DF}"))"
    cp "${DF}" "${DF}.after"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}'"
    assert_failure 1
    run bash -c "$(_src); _migrate_${_mig}_apply '${DF}'"
    assert_success
    refute_output --partial "Dockerfile patched"
    cmp -s "${DF}.after" "${DF}" || fail "mixed EOL not idempotent under ${_engine}"
  done <<< "${_engines}"
  PATH="${_path}"
}

@test "migration (smoke-copy): mixed LF and CRLF preserves each line ending under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\r\nCOPY .base/test/smoke/ /smoke_test/\nFROM devel AS devel-test\nCOPY .base/test/smoke/ /smoke_test/\r\nCOPY .base/test/smoke/ \\\r\n     /smoke_test/\nCOPY \\\r\n     .base/test/smoke/test_helper.bash \\\n     .base/test/smoke/script_help.bats \\\r\n     /smoke_test/\n'
  _want=$'FROM devel AS devel-test\r\nCOPY .base/dist/test/bats/smoke/shared/ /smoke_test/\nCOPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/\nFROM devel AS devel-test\nCOPY .base/dist/test/bats/smoke/shared/ /smoke_test/\r\nCOPY .base/dist/test/bats/smoke/devel-test/ /smoke_test/\r\nCOPY .base/dist/test/bats/smoke/shared/ \\\r\n     /smoke_test/\nCOPY .base/dist/test/bats/smoke/devel-test/ \\\r\n     /smoke_test/\nCOPY \\\r\n     .base/dist/test/bats/smoke/shared/test_helper.bash \\\n     .base/dist/test/bats/smoke/devel-test/script_help.bats \\\r\n     /smoke_test/\n'
  _assert_smoke_mixed_eol smoke_copy "${_in}" "${_want}"
}

@test "migration (repo-smoke-copy): mixed LF and CRLF preserves each line ending under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _in _want
  _in=$'FROM devel AS devel-test\r\nCOPY test/smoke/ /smoke_test/\nFROM devel AS devel-test\nCOPY test/smoke/ /smoke_test/\r\nCOPY \\\r\n     test/smoke/ \\\n     /smoke_test/\r\nCOPY \\\n     test/smoke/repo_helper.bash \\\r\n     test/smoke/own.bats \\\n     /smoke_test/\r\n'
  _want=$'FROM devel AS devel-test\r\nCOPY test/bats/smoke/shared/ /smoke_test/\nCOPY test/bats/smoke/devel-test/ /smoke_test/\nFROM devel AS devel-test\nCOPY test/bats/smoke/shared/ /smoke_test/\r\nCOPY test/bats/smoke/devel-test/ /smoke_test/\r\nCOPY \\\r\n     test/bats/smoke/shared/ \\\n     /smoke_test/\r\nCOPY \\\r\n     test/bats/smoke/devel-test/ \\\n     /smoke_test/\r\nCOPY \\\n     test/bats/smoke/shared/repo_helper.bash \\\r\n     test/bats/smoke/devel-test/own.bats \\\n     /smoke_test/\r\n'
  _assert_smoke_mixed_eol repo_smoke_copy "${_in}" "${_want}"
}

_assert_smoke_crlf_unresolvable() {
  local _mig="$1" _single_in="$2" _cont_in="$3" _cont_want_lf="$4"
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf '%s' "${_single_in}" > "${TEMP_DIR}/single.lf"
  printf '%s' "${_cont_in}" > "${TEMP_DIR}/cont.lf"
  printf '%s' "${_cont_want_lf}" > "${TEMP_DIR}/cont.want"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"

    _to_crlf "${TEMP_DIR}/single.lf" "${DF}"
    cp "${DF}" "${DF}.orig"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}' && _migrate_${_mig}_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial "resolve it by hand"
    refute_output --partial "Dockerfile patched"
    _assert_all_crlf "${DF}"
    cmp -s "${DF}.orig" "${DF}" || fail "single-line unresolvable modified under ${_engine}"

    _to_crlf "${TEMP_DIR}/cont.lf" "${DF}"
    run bash -c "$(_src); _migrate_${_mig}_detect '${DF}' && _migrate_${_mig}_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial "resolve it by hand"
    _assert_all_crlf "${DF}"
    tr -d '\r' < "${DF}" > "${TEMP_DIR}/stripped"
    cmp -s "${TEMP_DIR}/cont.want" "${TEMP_DIR}/stripped" \
      || fail "continued unresolvable mismatch under ${_engine}:
$(diff -u "${TEMP_DIR}/cont.want" "${TEMP_DIR}/stripped")"

    cp "${DF}" "${DF}.after"
    run bash -c "$(_src); _migrate_${_mig}_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial "resolve it by hand"
    refute_output --partial "Dockerfile patched"
    cmp -s "${DF}.after" "${DF}" || fail "second run changed file under ${_engine}"
  done <<< "${_engines}"
  PATH="${_path}"
}

@test "migration (smoke-copy): CRLF unresolvable specs stay unchanged, keep CR, and warn under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _single _cont _want
  _single=$'FROM devel AS devel-test\nCOPY .base/test/smoke/retired.bats /smoke_test/retired.bats\nCOPY .base/test/smoke/ambiguous.bats /smoke_test/ambiguous.bats\n'
  _cont=$'FROM devel AS devel-test\nCOPY \\\n     .base/test/smoke/test_helper.bash \\\n     .base/test/smoke/retired.bats \\\n     .base/test/smoke/ambiguous.bats \\\n     /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY \\\n     .base/dist/test/bats/smoke/shared/test_helper.bash \\\n     .base/test/smoke/retired.bats \\\n     .base/test/smoke/ambiguous.bats \\\n     /smoke_test/\n'
  _assert_smoke_crlf_unresolvable smoke_copy "${_single}" "${_cont}" "${_want}"
}

@test "migration (repo-smoke-copy): CRLF unresolvable specs stay unchanged, keep CR, and warn under every awk (#2756)" {
  _seed_smoke_crlf_trees
  local _single _cont _want
  _single=$'FROM devel AS devel-test\nCOPY test/smoke/missing.bats /smoke_test/missing.bats\nCOPY test/smoke/dup.bats /smoke_test/dup.bats\n'
  _cont=$'FROM devel AS devel-test\nCOPY \\\n     test/smoke/own.bats \\\n     test/smoke/missing.bats \\\n     test/smoke/dup.bats \\\n     /smoke_test/\n'
  _want=$'FROM devel AS devel-test\nCOPY \\\n     test/bats/smoke/devel-test/own.bats \\\n     test/smoke/missing.bats \\\n     test/smoke/dup.bats \\\n     /smoke_test/\n'
  _assert_smoke_crlf_unresolvable repo_smoke_copy "${_single}" "${_cont}" "${_want}"
}

# ── migration (flat-to-dist): v0.41.0 flat .base/ layout -> .base/dist/ ──────
# The stable layout deployed on every consumer is the FLAT one: .base/config,
# .base/script/... . The dist relocation deleted both. downstream_to_dist
# only ever matched .base/downstream/, a layout that shipped as a
# prerelease and that no stable consumer is on -- so nothing migrated the
# layout that is actually out there, and the upgrade completed cleanly onto
# a Dockerfile whose every base COPY source had just been deleted.

@test "migration (flat-to-dist): rewrites the flat lint-stage lib/wrapper COPYs (#915)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/lib /lint/lib
COPY .base/script/docker/wrapper /lint/wrapper
EOF
  run bash -c "$(_src); _migrate_flat_to_dist_detect '${DF}' && _migrate_flat_to_dist_apply '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/script/docker/lib /lint/lib" "${DF}"
  grep -Fq "COPY .base/dist/script/docker/wrapper /lint/wrapper" "${DF}"
  refute grep -q '\.base/script/' "${DF}"
}

@test "migration (flat-to-dist): rewrites the flat config COPY (#915)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chown="${USER}":"${GROUP}" --chmod=0755 .base/config "${CONFIG_DIR}"
EOF
  run bash -c "$(_src); _migrate_flat_to_dist_apply '${DF}'"
  assert_success
  grep -Fq '.base/dist/config "${CONFIG_DIR}"' "${DF}"
}

# why: The rewrite inserts dist/ after .base/, so a pattern loose enough to
# match its own output would insert it again on the next upgrade.
@test "migration (flat-to-dist): idempotent — detect false on an already-dist Dockerfile (#915)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/lib /lint/lib
COPY .base/dist/config /tmp/config
EOF
  run bash -c "$(_src); _migrate_flat_to_dist_detect '${DF}'"
  assert_failure 1
}

@test "migration (flat-to-dist): dispatcher run twice rewrites exactly once (#915)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/lib /lint/lib
EOF
  run bash -c "$(_src); apply_migrations '${DF}'; apply_migrations '${DF}'"
  assert_success
  grep -Fq "COPY .base/dist/script/docker/lib /lint/lib" "${DF}"
  refute grep -q '\.base/dist/dist/' "${DF}"
}

@test "migration (flat-to-dist): a COPY of .base/script/ci is left alone, the tree never moved to dist/" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel-test
COPY .base/script/docker/lib /lint/lib
COPY --chmod=0755 .base/script/ci/check_commit_attribution.sh /base-ci/check_commit_attribution.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  assert grep -Fxq 'COPY .base/dist/script/docker/lib /lint/lib' "${DF}"
  assert grep -Fxq 'COPY --chmod=0755 .base/script/ci/check_commit_attribution.sh /base-ci/check_commit_attribution.sh' "${DF}"
}

@test "migration (flat-to-dist): a Dockerfile naming only .base/config is migrated by the dispatcher (base#2681)" {
  cat > "${DF}" <<'DOCKERFILE'
FROM busybox AS devel
COPY .base/config /tmp/config
DOCKERFILE
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  assert grep -Fxq 'COPY .base/dist/config /tmp/config' "${DF}"
}

@test "migration (flat-to-dist): detect false when only a path that never moved is named" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel-test
COPY .base/script/ci/check_commit_attribution.sh /base-ci/
EOF
  run bash -c "$(_src); _migrate_flat_to_dist_detect '${DF}'"
  assert_failure 1
}

@test "migration (flat-to-dist): every file base ships under script/ still resolves after the migrations" {
  local _path _count=0 _missing=""
  printf 'FROM busybox AS devel-test\n' > "${DF}"
  while IFS= read -r _path; do
    printf 'COPY .base/%s /x/\n' "${_path#/source/}" >> "${DF}"
    _count=$((_count + 1))
  done < <(find /source/script -type f | LC_ALL=C sort)
  assert [ "${_count}" -gt 10 ]

  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  while IFS= read -r _path; do
    [[ -e "/source/${_path}" ]] || _missing+="${_path}"$'\n'
  done < <(sed -n 's#^COPY \.base/\([^ ]*\) /x/$#\1#p' "${DF}")
  assert_equal "${_missing}" ""
  assert_equal "$(grep -c '^COPY \.base/[^ ]* /x/$' "${DF}")" "${_count}"
}

# ── dispatcher over the whole v0.41.0 shape ─────────────────────────────────
# The unit tests above drive one {detect, transform} pair each. This one
# drives the dispatcher over the shape a real v0.41.0 consumer carries,
# because ORDER is what decides whether the helper COPY is collapsed from an
# already-dist-rooted source or from the flat one -- and emitting a directory
# COPY of a path that no longer exists is a strictly worse outcome than
# leaving the Dockerfile alone.

@test "apply_migrations leaves no .base COPY source behind on the v0.41.0 shape (#915)" {
  mkdir -p "${TEMP_DIR}/.base/dist/test/bats/smoke/shared" \
    "${TEMP_DIR}/.base/dist/test/bats/smoke/devel-test"
  cat > "${DF}" <<'EOF'
FROM ${BASE_IMAGE} AS devel
# hadolint ignore=DL3006
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
COPY --chown="${USER}":"${GROUP}" --chmod=0755 .base/config "${CONFIG_DIR}"

FROM devel AS devel-test
COPY .base/script/docker/lib /lint/lib
COPY .base/script/docker/wrapper /lint/wrapper
RUN shellcheck -S warning /lint/wrapper/*.sh /lint/lib/*.sh
COPY .base/test/smoke/ /smoke_test/
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  # Nothing may still name the deleted flat layout -- including the
  # logrotate / watchdog COPYs the dispatcher itself appends.
  # Status pinned to grep's own no-match: assert_failure also accepts an
  # exit 2 (unreadable file), which would pass this with nothing read.
  run grep -nE '\.base/(config|script|test)/' "${DF}"
  [ "${status}" -eq 1 ]
  grep -Fq "COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/" "${DF}"
}

# ── every COPY source the dispatcher leaves behind must RESOLVE ────────────
#
# The tests above each pin one rewrite by name. This one pins the property
# those rewrites exist to deliver, and it is deliberately written so that a
# path added or moved LATER is covered without anyone editing it:
#
#   * the subtree under test is the real shipped tree (`.base/dist` is a
#     symlink to /source/dist), not a set of empty mkdir'd stand-ins, so
#     "resolves" means the file base actually ships is there;
#   * the population of paths checked is DERIVED from the migrated
#     Dockerfile -- every `.base/...` token in a COPY source position,
#     the collapsed helper directory the dispatcher itself writes included
#     -- never a list written out here. A migration that starts
#     emitting a new path is checked the moment it emits it, and a shipped
#     directory that moves fails this test without being named in it;
#   * the derived population is asserted NON-EMPTY before it is walked, so
#     a regex that stops matching fails loudly instead of passing with
#     nothing to check.
#
# The fixture is the shape the six hand-listing consumers carry
# (ai_agent / claude_code / codex_cli / gemini_cli, one spec per line;
# ros1_bridge / urg_node_humble, two sources on one line) folded together
# with the flat lint/config/logging COPYs every v0.41.0 consumer has.

@test "apply_migrations leaves every .base COPY source resolvable in the shipped tree (#969)" {
  assert_spec_subject "/source/dist/script/docker/lib/dockerfile_migrate.sh" \
    "the migration list this spec drives"
  # The subtree the upgrade just pulled, exactly as shipped.
  mkdir -p "${TEMP_DIR}/.base"
  ln -s /source/dist "${TEMP_DIR}/.base/dist"

  cat > "${DF}" <<'EOF'
ARG BASE_IMAGE
FROM ${BASE_IMAGE} AS devel
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
COPY --chown="${USER}":"${GROUP}" --chmod=0755 .base/config "${CONFIG_DIR}"

FROM devel AS devel-test
COPY .base/script/docker/*.sh /lint/
COPY .base/script/docker/lib /lint/lib
COPY .base/test/smoke/test_helper.bash /smoke_test/test_helper.bash
COPY .base/test/smoke/script_help.bats /smoke_test/script_help.bats
COPY test/smoke/ /smoke_test/
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success

  local _tokens
  _tokens="$(grep -E '^[[:space:]]*COPY[[:space:]]' "${DF}" \
    | grep -oE '\.base/[A-Za-z0-9_.*/-]+')"
  local _n
  _n="$(printf '%s\n' "${_tokens}" | grep -c .)"
  # Population assertion: the COPY sources reachable from this fixture, a
  # figure that drops when the extraction stops matching rather than when
  # the Dockerfile gets cleaner. It fell by two when the per-file helper
  # COPYs collapsed into one directory COPY.
  [ "${_n}" -ge 6 ]

  local _tok
  while IFS= read -r _tok; do
    if [[ "${_tok}" == *'*'* ]]; then
      compgen -G "${TEMP_DIR}/${_tok}" > /dev/null \
        || fail "COPY source does not resolve in the shipped tree: ${_tok}"
    else
      [[ -e "${TEMP_DIR}/${_tok}" ]] \
        || fail "COPY source does not resolve in the shipped tree: ${_tok}"
    fi
  done <<< "${_tokens}"

  # And nothing may still name the pre-dist layout. Status pinned to grep's
  # own no-match: an exit 2 (unreadable file) is a broken assertion, not a
  # pass.
  run grep -nE '\.base/(config|script|test)/' "${DF}"
  [ "${status}" -eq 1 ]
}

# ── migration (runtime-moved-files): the two non-helpers leaving runtime/ ────
# entrypoint.sh (a seeded template) and smoke.sh (a runtime-test helper) left
# dist/script/docker/runtime/ so the directory could be COPY'd whole. A
# consumer Dockerfile that names either source -- the commented runtime-test
# scaffold names smoke.sh in every repo init.sh ever seeded -- resolves to
# nothing the moment it is uncommented.

@test "migration (runtime-moved-files): rewrites the smoke.sh source to the shipped test tree (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS runtime-test
# COPY .base/dist/script/docker/runtime/smoke.sh /usr/local/lib/base/smoke.sh
EOF
  run bash -c "$(_src); _migrate_runtime_moved_files_detect '${DF}' && _migrate_runtime_moved_files_apply '${DF}'"
  assert_success
  grep -Fq ".base/dist/test/bats/smoke/smoke.sh /usr/local/lib/base/smoke.sh" "${DF}"
  run grep -F 'script/docker/runtime/smoke.sh' "${DF}"
  assert_failure
}

@test "migration (runtime-moved-files): rewrites the entrypoint.sh source at the pre-dist path (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/script/docker/runtime/entrypoint.sh /entrypoint.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq "COPY --chmod=0755 .base/dist/dockerfile/entrypoint.sh /entrypoint.sh" "${DF}"
}

# why: The directory the two files left is still shipped and still COPY'd,
# so its name alone must not fire.
@test "migration (runtime-moved-files): detect false once nothing names the old paths (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/
EOF
  run bash -c "$(_src); _migrate_runtime_moved_files_detect '${DF}'"
  assert_failure 1
}

# ── migration (runtime-dir-copy): per-file helper COPYs -> one dir COPY ──────
# Every consumer Dockerfile listed base's runtime helpers one COPY per file,
# so base adding a helper was a change to every consumer repo -- and the two
# migrations that existed only to close that gap (logrotate_copy,
# watchdog_copy) are what this replaces. Collapse any subset of the helper
# COPYs, in any order, at either the pre-dist or the dist path, into the one
# directory COPY that cannot fall out of agreement with what base ships.

@test "migration (runtime-dir-copy): collapses the three per-file COPYs into one dir COPY (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
COPY --chmod=0755 .base/dist/script/docker/runtime/logrotate.sh /usr/local/lib/base/logrotate.sh
COPY --chmod=0755 .base/dist/script/docker/runtime/watchdog.sh /usr/local/lib/base/watchdog.sh
EOF
  run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}' && _migrate_runtime_dir_copy_apply '${DF}'"
  assert_success
  local _n
  _n="$(grep -cF 'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' "${DF}")"
  [ "${_n}" -eq 1 ]
  # No per-file helper COPY survives.
  run grep -E 'runtime/(logging|logrotate|watchdog)\.sh' "${DF}"
  assert_failure
}

@test "migration (runtime-dir-copy): collapses a subset in any order at the pre-dist path (#971)" {
  # The shape a consumer that took the watchdog fanout but not the logrotate
  # one carries, written in the order the two migrations appended it.
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/script/docker/runtime/watchdog.sh /usr/local/lib/base/watchdog.sh
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  local _n
  _n="$(grep -cF 'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' "${DF}")"
  [ "${_n}" -eq 1 ]
}

@test "migration (runtime-dir-copy): one dir COPY per stage, not one for the file (#971)" {
  # omniverse_web_viewer carries the helper COPY in three stages
  # (runtime / devel / example) and ros1_bridge in two: a stage that does not
  # COPY the helpers must not acquire them, and a stage that does must keep
  # exactly one.
  cat > "${DF}" <<'EOF'
FROM busybox AS runtime
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh

FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
COPY --chmod=0755 .base/dist/script/docker/runtime/watchdog.sh /usr/local/lib/base/watchdog.sh

FROM devel AS devel-test
RUN echo hi
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  local _n
  _n="$(grep -cF 'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' "${DF}")"
  [ "${_n}" -eq 2 ]
}

@test "migration (runtime-dir-copy): a statement hand-listing two helpers collapses to one source (#971)" {
  # ros1_bridge and urg_node_humble already hand-list two sources on one
  # COPY for their smoke specs, so the shape is one a consumer writes.
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh .base/dist/script/docker/runtime/watchdog.sh /usr/local/lib/base/
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fxq "COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/" "${DF}"
}

@test "migration (runtime-dir-copy): a hand-relocated destination is preserved (#971)" {
  # detect anchors on the SOURCE, so a consumer that bakes the helpers
  # somewhere other than /usr/local/lib/base/ still collapses -- into its own
  # destination, not into base's.
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /opt/base/logging.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq "COPY --chmod=0755 .base/dist/script/docker/runtime/ /opt/base/" "${DF}"
}

@test "migration (runtime-dir-copy): rewrites the commented runtime-stage example too (#971)" {
  # init.sh seeds the commented runtime-stage scaffold into every repo. Left
  # per-file it teaches the shape this change exists to remove, to a reader
  # who will uncomment it later.
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
RUN echo hi
# COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
# COPY --chmod=0755 .base/dist/script/docker/runtime/logrotate.sh /usr/local/lib/base/logrotate.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  local _n
  _n="$(grep -cE '^# COPY --chmod=0755 \.base/dist/script/docker/runtime/ /usr/local/lib/base/$' "${DF}")"
  [ "${_n}" -eq 1 ]
}

# why: The collapsed COPY names the same directory as the per-file ones;
# only a helper file name may fire.
@test "migration (runtime-dir-copy): an already-collapsed dir COPY is left alone (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/
EOF
  run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}'"
  assert_failure 1
}

@test "migration (runtime-dir-copy): dispatcher run twice collapses exactly once (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'; apply_migrations '${DF}'"
  assert_success
  local _n
  _n="$(grep -cF 'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' "${DF}")"
  [ "${_n}" -eq 1 ]
}

# why: Firing on a file that names no helper would put this migration in
# every repo's report line.
@test "migration (runtime-dir-copy): detect false when no helper COPY is present (#971)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
RUN echo hi
EOF
  run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}'"
  assert_failure 1
}

@test "migration (runtime-dir-copy): collapses CRLF unquoted helper COPYs across every awk (base#2145)" {
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf '%s\r\n' \
    'FROM busybox AS devel' \
    'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' \
    > "${DF}.want"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    printf '%s\r\n' \
      'FROM busybox AS devel' \
      'COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh' \
      'COPY --chmod=0755 .base/dist/script/docker/runtime/logrotate.sh /usr/local/lib/base/logrotate.sh  ' \
      'COPY --chmod=0755 .base/dist/script/docker/runtime/watchdog.sh /usr/local/lib/base/watchdog.sh' \
      > "${DF}"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}' && _migrate_runtime_dir_copy_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial 'Dockerfile patched'
    refute_output --partial 'collapse it by hand'
    cmp -s "${DF}.want" "${DF}" || fail "under ${_engine}:
$(od -An -tx1 -tc "${DF}")"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}'"
    assert_failure 1
  done <<< "${_engines}"
}

@test "migration (runtime-dir-copy): preserves quotes for CRLF quoted destinations across every awk (base#2145)" {
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf '%s\r\n' \
    'FROM busybox AS devel' \
    'COPY --chmod=0755 .base/dist/script/docker/runtime/ "/usr/local/lib/base/"' \
    > "${DF}.want"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    printf '%s\r\n' \
      'FROM busybox AS devel' \
      'COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh "/usr/local/lib/base/logging.sh"' \
      'COPY --chmod=0755 .base/dist/script/docker/runtime/watchdog.sh "/usr/local/lib/base/watchdog.sh"' \
      > "${DF}"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}' && _migrate_runtime_dir_copy_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial 'Dockerfile patched'
    refute_output --partial 'collapse it by hand'
    cmp -s "${DF}.want" "${DF}" || fail "under ${_engine}:
$(od -An -tx1 -tc "${DF}")"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}'"
    assert_failure 1
  done <<< "${_engines}"
}

@test "migration (runtime-dir-copy): skips CRLF backslash-continued COPY and warns across every awk (base#2145)" {
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    printf '%s\r\n' \
      'FROM busybox AS devel' \
      'COPY .base/dist/script/docker/runtime/logging.sh \' \
      '     /usr/local/lib/base/logging.sh' \
      > "${DF}"
    cp "${DF}" "${DF}.before"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}' && _migrate_runtime_dir_copy_apply '${DF}' 2>&1"
    assert_success
    refute_output --partial 'Dockerfile patched'
    assert_output --partial 'collapse it by hand'
    cmp -s "${DF}.before" "${DF}" || fail "under ${_engine}:
$(od -An -tx1 -tc "${DF}")"
  done <<< "${_engines}"
}

@test "migration (runtime-dir-copy): preserves per-line endings in mixed CRLF and LF files across every awk (base#2145)" {
  local _engine _engines _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  printf 'FROM busybox AS devel\r\nCOPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/\r\nRUN echo lf-line\nFROM busybox AS runtime\nCOPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/\n' \
    > "${DF}.want"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    printf 'FROM busybox AS devel\r\nCOPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh\r\nCOPY --chmod=0755 .base/dist/script/docker/runtime/watchdog.sh /usr/local/lib/base/watchdog.sh\r\nRUN echo lf-line\nFROM busybox AS runtime\nCOPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh\n' \
      > "${DF}"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}' && _migrate_runtime_dir_copy_apply '${DF}' 2>&1"
    assert_success
    assert_output --partial 'Dockerfile patched'
    refute_output --partial 'collapse it by hand'
    cmp -s "${DF}.want" "${DF}" || fail "under ${_engine}:
$(od -An -tx1 -tc "${DF}")"
    run bash -c "$(_src); _migrate_runtime_dir_copy_detect '${DF}'"
    assert_failure 1
  done <<< "${_engines}"
}

# ── the shape the REAL consumers carry ──────────────────────────────────────
#
# Not a synthesised fixture: base's own new-repo fixture is written by
# _create_new_repo, a shape base#928 showed no real consumer has. Every repo
# under the org whose Dockerfile names a runtime helper was read, and this
# is what they carry -- the FLAT pre-dist path, `logging.sh` alone (no repo
# took the logrotate / watchdog fanout), repeated once per stage that wants
# it, plus the commented runtime-test smoke.sh scaffold init.sh seeded:
#
#   jetson_sdk_manager   1 COPY  (devel)
#   omniverse_web_viewer 3 COPYs (runtime, devel, example)
#   ros1_bridge          2 COPYs (devel, runtime)
#
# The property asserted is the one an upgrade owes them: after the
# dispatcher, no COPY source names a path base no longer ships.

@test "apply_migrations heals the runtime COPYs every real consumer actually carries (#971)" {
  assert_spec_subject "/source/dist/script/docker/lib/dockerfile_migrate.sh" \
    "the migration list this spec drives"
  mkdir -p "${TEMP_DIR}/.base"
  ln -s /source/dist "${TEMP_DIR}/.base/dist"

  cat > "${DF}" <<'EOF'
ARG BASE_IMAGE
FROM ${BASE_IMAGE} AS runtime
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh

FROM ${BASE_IMAGE} AS devel
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh

FROM runtime AS runtime-test
# COPY .base/script/docker/runtime/smoke.sh /usr/local/lib/base/smoke.sh
# ARG RUNTIME_SMOKE_CMD='whoami && bash --version && bash /usr/local/lib/base/smoke.sh'

FROM devel-base AS example
COPY --chmod=0755 .base/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success

  # One dir COPY per stage that had a helper COPY -- three, not four.
  local _n
  _n="$(grep -cF 'COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/' "${DF}")"
  [ "${_n}" -eq 3 ]

  # Every `.base/...` COPY source left behind resolves in the shipped tree,
  # the commented smoke.sh scaffold included: it is inert today and a
  # "COPY source not found" the day a consumer uncomments it.
  local _tokens
  _tokens="$(grep -E '^[[:space:]]*#?[[:space:]]*COPY[[:space:]]' "${DF}" \
    | grep -oE '\.base/[A-Za-z0-9_.*/-]+')"
  local _count
  _count="$(printf '%s\n' "${_tokens}" | grep -c .)"
  [ "${_count}" -ge 4 ]
  local _tok
  while IFS= read -r _tok; do
    [[ -e "${TEMP_DIR}/${_tok}" ]] \
      || fail "COPY source does not resolve in the shipped tree: ${_tok}"
  done <<< "${_tokens}"
}

# ── migration 5: hadolint rules surfaced by the slimmed .hadolint.yaml ───────
# v0.41.0 slimmed .hadolint.yaml, no longer ignoring a batch of rules.
# Heal the mechanical violations the fanout fixed by hand:
#   DL3007  FROM bats/bats:latest / alpine:latest -> pinned tags
#   DL3046  useradd -u -> useradd -l -u
#   DL3003  RUN cd /lint && hadolint gains an inline ignore
#   DL3042  pip install -r -> pip install --no-cache-dir -r
#   DL4006  alpine lint-tools stage gains SHELL ash -o pipefail
#   DL3006  parameterized FROM ${BASE_IMAGE} gains an inline ignore

@test "migration 5 (hadolint): DL3007 pins bats/alpine :latest tags (#567)" {
  cat > "${DF}" <<'EOF'
FROM bats/bats:latest AS bats-helper
FROM alpine:latest AS lint-tools
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}' && _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Eq '^FROM bats/bats:[0-9]' "${DF}"
  grep -Eq '^FROM alpine:[0-9]' "${DF}"
  refute grep -Eq '^FROM (bats/bats|alpine):latest' "${DF}"
}

@test "migration 5 (hadolint): DL3046 adds useradd -l (#567)" {
  cat > "${DF}" <<'EOF'
RUN useradd -u "${UID}" -g "${GID}" "${USER}"
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fq 'useradd -l -u "${UID}"' "${DF}"
}

# why: base#2150 -- the rewrite to `WORKDIR /lint` moved every later
# instruction of the stage, and the image's own working directory, into
# /lint: `RUN cd` ends with its line and WORKDIR does not. The line has to
# keep running what it ran, so it is kept and the rule is answered beside
# it. hadolint also looks for .hadolint.yaml in its working directory, so
# the `cd` cannot be dropped for a path either.
@test "migration 5 (hadolint): DL3003 answers RUN cd /lint without moving the stage (base#2150)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel-test
WORKDIR /root/demo
COPY Dockerfile /lint/Dockerfile
RUN cd /lint && hadolint Dockerfile
RUN echo "hadolint ignore=DL3059"
  RUN  cd  /lint  &&  hadolint Dockerfile && cd / && ls
RUN pwd
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}' && _migrate_hadolint_apply '${DF}'"
  assert_success
  run cat "${DF}"
  assert_output 'FROM busybox AS devel-test
WORKDIR /root/demo
COPY Dockerfile /lint/Dockerfile
# hadolint ignore=DL3003
RUN cd /lint && hadolint Dockerfile
RUN echo "hadolint ignore=DL3059"
  # hadolint ignore=DL3003
  RUN  cd  /lint  &&  hadolint Dockerfile && cd / && ls
RUN pwd'
}

# why: the migration pass runs on every upgrade, and a pragma binds to the
# next line only, so one that is already there is extended, not displaced.
@test "migration 5 (hadolint): DL3003 extends an existing pragma and settles (base#2150)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel-test
# hadolint ignore=DL3059
RUN cd /lint && hadolint Dockerfile
# hadolint ignore=DL3003,DL3059
RUN cd /lint && hadolint Dockerfile.b
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  run cat "${DF}"
  assert_output 'FROM busybox AS devel-test
# hadolint ignore=DL3059,DL3003
RUN cd /lint && hadolint Dockerfile
# hadolint ignore=DL3003,DL3059
RUN cd /lint && hadolint Dockerfile.b'
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_failure 1
  cp "${DF}" "${DF}.before"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${DF}.before" "${DF}"
}

# why: hadolint allows spaces around every part of a pragma, and one it
# cannot parse ignores nothing. Prose that mentions a pragma is not one.
@test "migration 5 (hadolint): DL3003 reads a pragma the way hadolint does (base#2150)" {
  local _before _after _n=0
  while IFS='|' read -r _before _after; do
    printf '%s\n' 'FROM busybox AS devel-test' "${_before}" 'RUN cd /lint && hadolint Dockerfile' > "${DF}"
    run bash -c "$(_src); apply_migrations '${DF}'"
    assert_success
    run cat "${DF}"
    assert_output "FROM busybox AS devel-test
$(printf '%b' "${_after}")
RUN cd /lint && hadolint Dockerfile" || fail "from: ${_before}"
    run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
    assert_failure || fail "not settled: ${_before}"
    (( ++_n ))
  done <<'EOF'
# hadolint ignore=DL3059, DL3003|# hadolint ignore=DL3059, DL3003
# hadolint ignore=DL3003 , DL3059|# hadolint ignore=DL3003 , DL3059
# hadolint ignore=DL3059, DL3025|# hadolint ignore=DL3059,DL3003, DL3025
# hadolint ignore = DL3059|# hadolint ignore = DL3059,DL3003
#  hadolint  ignore= DL3059|#  hadolint  ignore= DL3059,DL3003
# hadolint ignore=DL3059 # not DL3003|# hadolint ignore=DL3059,DL3003 # not DL3003
# hadolint ignore=DL3003 because|# hadolint ignore=DL3003 because\n# hadolint ignore=DL3003
# hadolint ignore=DL3059 DL3003|# hadolint ignore=DL3059 DL3003\n# hadolint ignore=DL3003
# hadolint ignore=DL3059,|# hadolint ignore=DL3059,\n# hadolint ignore=DL3003
# hadolint ignore=DL30031|# hadolint ignore=DL30031,DL3003
# see hadolint ignore=DL3003|# see hadolint ignore=DL3003\n# hadolint ignore=DL3003
# hadolint global ignore=DL3059|# hadolint global ignore=DL3059\n# hadolint ignore=DL3003
RUN echo "hadolint ignore=DL3003"|RUN echo "hadolint ignore=DL3003"\n# hadolint ignore=DL3003
EOF
  [ "${_n}" -eq 13 ]
}

# why: a Dockerfile already in the template's shape is the consumer's own
# and stays as it is.
@test "migration 5 (hadolint): WORKDIR /lint + RUN hadolint is left alone (base#2150)" {
  printf '%s\n' 'FROM busybox AS devel-test' 'WORKDIR /lint' 'RUN hadolint Dockerfile' > "${DF}"
  cp "${DF}" "${DF}.before"
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_failure 1
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${DF}.before" "${DF}"
}

@test "migration 5 (hadolint): DL3042 adds pip --no-cache-dir (#567)" {
  cat > "${DF}" <<'EOF'
RUN pip install -r requirements.txt
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fq 'pip install --no-cache-dir -r requirements.txt' "${DF}"
}

@test "migration 5 (hadolint): DL4006 adds SHELL pipefail to alpine lint-tools (#567)" {
  cat > "${DF}" <<'EOF'
FROM alpine:3.21 AS lint-tools
RUN curl x | tar y
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fq 'SHELL ["/bin/ash", "-o", "pipefail", "-c"]' "${DF}"
}

@test "migration 5 (hadolint): DL3006 inline ignore before parameterized FROM (#567)" {
  cat > "${DF}" <<'EOF'
FROM ${BASE_IMAGE} AS sys
FROM ${TEST_TOOLS_IMAGE} AS devel-test
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  [ "$(grep -c '# hadolint ignore=DL3006' "${DF}")" = "2" ]
}

@test "migration 5 (hadolint): DL3006 idempotent — does not double-insert (#567)" {
  cat > "${DF}" <<'EOF'
# hadolint ignore=DL3006
FROM ${BASE_IMAGE} AS sys
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  [ "$(grep -c '# hadolint ignore=DL3006' "${DF}")" = "1" ]
}

# why: Several rules feed this one detect; any of them matching a file with
# no finding would fire it on every repo.
@test "migration 5 (hadolint): detect false on a clean Dockerfile (#567)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN echo hi
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_failure 1
}

# ── migration 6: noetic entrypoint SC1090 directive ─────────────────────────
# The noetic sensor entrypoints `source "/opt/ros/${ROS_DISTRO}/setup.bash"`
# with a stale `# shellcheck disable=SC1091` directive; the non-constant path
# triggers SC1090 (not SC1091), failing the v0.41.0 lint stage. Broaden the
# directive to SC1090,SC1091 on the sibling script/entrypoint.sh.

@test "migration 6 (sc1090): broadens the entrypoint directive to SC1090,SC1091 (#567)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"  # presence-only; the dispatcher needs a Dockerfile to run
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  grep -Fq '# shellcheck disable=SC1090,SC1091' "${TEMP_DIR}/script/entrypoint.sh"
}

@test "migration 6 (sc1090): idempotent when already SC1090,SC1091 (#567)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
EOF
  cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
}

# why: The migration edits a file beside the Dockerfile, and a repo need
# not have one.
@test "migration 6 (sc1090): detect false when no sibling entrypoint (#567)" {
  : > "${DF}"
  run bash -c "$(_src); _migrate_sc1090_detect '${DF}'"
  assert_failure 1
}

# ── migration 7 (facet B): ARG USER is reported, never rewritten ────────
# base#1322: the old rewrite (bare `ARG USER` -> `ARG USER="${USER_NAME}"`)
# rewrote every bare `ARG USER` line, in any stage. In a layout where `sys`
# creates the account from its own defaulted `ARG USER` and only later
# stages declare a bare one, `sys` kept its default; where `sys` never
# declares USER_NAME a rewritten stage may switch to `USER ""` and the
# image may run as root. A correct port changes `sys` and the later stages together,
# which base cannot do without knowing how each repo creates its user. So
# the migration is warn-only: the bytes never change, and the warning names
# the file and line and states the manual port the template uses.

# _m7_dispatch
#   Run the real dispatcher over ${DF} with the list narrowed to arg_user,
#   so the `rewritten` count it reports belongs to this migration alone.
_m7_dispatch() {
  run bash -c "$(_src); _MIGRATIONS=( arg_user ); apply_migrations '${DF}'"
}

# _M7_PORT
#   The manual port every warning must state, piece by piece: sys declares
#   the four identity args and creates the user from them, and each later
#   stage aliases ARG USER="${USER_NAME}" -- with the template lines.
# shellcheck disable=SC2016
_M7_PORT=(
  'in sys declare ARG USER_NAME'
  'USER_GROUP'
  'USER_UID'
  'USER_GID'
  'create the user from them'
  'in each later stage alias ARG USER="${USER_NAME}"'
  'dist/dockerfile/Dockerfile:214'
  ':298'
  ':329'
)

# _m7_assert_warn_only <line>:<root|bare|literal=VALUE>...
#   Dispatch twice. Each pass must leave ${DF} byte-identical to what the
#   test wrote and report `0 file(s) rewritten` with arg_user matched. For
#   every <line>, a warning must name ${DF}:<line> and state each piece of
#   the manual port (_M7_PORT). With `root`, that warning must also say the
#   image may run as root (the form an earlier upgrade already wrote). With
#   `bare`, it must name the parent-stage case and must not claim the image
#   builds its default user (base#1340). With `literal=VALUE`, it must say
#   ARG USER defaults to "VALUE" and the image builds that user, and must
#   not say the ARG has no default (base#1348).
_m7_assert_warn_only() {
  cp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  local _pass _spec _line _form _hits _piece
  for _pass in 1 2; do
    _m7_dispatch
    assert_success
    cmp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
    assert_output --partial \
      "Dockerfile migrations: 1 of 1 matched (arg_user), 0 file(s) rewritten"
    for _spec in "$@"; do
      _line="${_spec%%:*}"
      _form="${_spec#*:}"
      _hits="$(printf '%s\n' "${output}" | grep -E "${DF}:${_line}([^0-9]|$)" || true)"
      [[ -n "${_hits}" ]] || {
        printf 'pass %s: no warning names %s:%s\n%s\n' \
          "${_pass}" "${DF}" "${_line}" "${output}" >&2
        return 1
      }
      for _piece in "${_M7_PORT[@]}"; do
        printf '%s\n' "${_hits}" | grep -qF -- "${_piece}" || {
          printf 'pass %s: warning for %s:%s lacks %s\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${_piece}" "${output}" >&2
          return 1
        }
      done
      if [[ "${_form}" == literal=* ]]; then
        printf '%s\n' "${_hits}" | grep -qF "ARG USER defaults to \"${_form#literal=}\"" || {
          printf 'pass %s: literal warning for %s:%s does not name the default "%s"\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${_form#literal=}" "${output}" >&2
          return 1
        }
        printf '%s\n' "${_hits}" | grep -qF 'the image builds that user, not the one compose passes' || {
          printf 'pass %s: literal warning for %s:%s does not say the image builds that user\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${output}" >&2
          return 1
        }
        if printf '%s\n' "${_hits}" | grep -qF 'has no default'; then
          printf 'pass %s: literal warning for %s:%s says ARG USER has no default\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${output}" >&2
          return 1
        fi
      elif [[ "${_form}" == root ]]; then
        printf '%s\n' "${_hits}" | grep -qF 'may run as root' || {
          printf 'pass %s: warning for %s:%s does not say the image may run as root\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${output}" >&2
          return 1
        }
      else
        printf '%s\n' "${_hits}" | grep -qF 'unless a parent stage declares ARG USER' || {
          printf 'pass %s: bare warning for %s:%s does not name the parent-stage case\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${output}" >&2
          return 1
        }
        if printf '%s\n' "${_hits}" | grep -qF 'builds its default user'; then
          printf 'pass %s: bare warning for %s:%s claims the image builds its default user\n%s\n' \
            "${_pass}" "${DF}" "${_line}" "${output}" >&2
          return 1
        fi
      fi
    done
  done
}

# why: base#1322 criterion 1/2 -- the old rewrite is retired; a bare
#      ARG USER is reported with its file and line and left alone
@test "migration 7 (arg-user): a bare 'ARG USER' is warned about, never rewritten (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER="initial"
RUN useradd "${USER}"
FROM sys AS devel
ARG USER
USER "${USER}"
EOF
  _m7_assert_warn_only 5:bare
}

# why: base#1322 criterion 2 -- a consumer that already took the v0.42
#      rewrite has to learn the image may run as root
@test "migration 7 (arg-user): an earlier upgrade's ARG USER=\"\${USER_NAME}\" is warned about as may-run-as-root (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER="initial"
RUN useradd "${USER}"
FROM sys AS devel
ARG USER="${USER_NAME}"
USER "${USER}"
FROM sys AS runtime
ARG USER="${USER_NAME}"
USER "${USER}"
EOF
  _m7_assert_warn_only 5:root 8:root
}

# why: base#1322 criterion 1 -- through the full shipped list, arg_user
#      matches and the dispatcher reports nothing rewritten
@test "migration 7 (arg-user): the full dispatcher reports 0 files rewritten for an ARG USER Dockerfile (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER
EOF
  cp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  cmp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  assert_output --partial "matched (arg_user), 0 file(s) rewritten"
}

# why: USER_NAME is the build arg compose does pass. Warning on it would
# tell every current repo to port what it already ported.
@test "migration 7 (arg-user): does not touch an unrelated ARG (#579)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USERLAND
ARG USER_NAME
EOF
  run bash -c "$(_src); _migrate_arg_user_detect '${DF}'"
  assert_failure 1
}

# ── migration 7 regression inputs (base#1322 criterion 4) ───────────────
# Every input the three review rounds of the retired scope scanner raised.
# Each one now asserts unchanged bytes and the warning, twice (criterion 5).

# why: base#1322 -- a lower-case FROM/AS still opens a stage
@test "migration 7 (arg-user) regression: case-insensitive FROM (base#1322)" {
  cat > "${DF}" <<'EOF'
from busybox as sys
arg USER_NAME="user"
From sys As devel
ARG USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 4:root
}

# why: base#1322 -- a global USER_NAME before the first FROM does not make
#      the later alias safe to leave unreported
@test "migration 7 (arg-user) regression: global-scope ARG USER_NAME (base#1322)" {
  cat > "${DF}" <<'EOF'
ARG USER_NAME="user"
FROM busybox AS sys
ARG USER
FROM sys AS devel
ARG USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 3:bare 5:root
}

# why: base#1322 -- USER_NAME declared in a sibling stage is not in scope
@test "migration 7 (arg-user) regression: sibling stage declares USER_NAME (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER="initial"
FROM busybox AS other
ARG USER_NAME="user"
FROM sys AS devel
ARG USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 6:root
}

# why: base#1322 -- USER_NAME inherited from the parent stage (the template
#      shape) still gets the verify-this notice; a false positive is allowed
@test "migration 7 (arg-user) regression: inherited stage declares USER_NAME (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER_NAME="user"
RUN useradd "${USER_NAME}"
FROM sys AS devel-base
FROM devel-base AS devel
ARG USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 6:root
}

# why: base#1322 -- a USER_NAME declared AFTER the alias in the same stage
@test "migration 7 (arg-user) regression: declaration order (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER="${USER_NAME}"
ARG USER_NAME="user"
EOF
  _m7_assert_warn_only 2:root
}

# why: base#1322 -- the alias with other quoting is the same shape
@test "migration 7 (arg-user) regression: quoted and unquoted defaults (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER_NAME='user'
FROM sys AS a
ARG USER=${USER_NAME}
FROM sys AS b
ARG USER='${USER_NAME}'
FROM sys AS c
ARG USER="$USER_NAME"
EOF
  _m7_assert_warn_only 4:root 6:root 8:root
}

# why: base#1322 -- a backslash continuation around ARG USER
@test "migration 7 (arg-user) regression: line continuations (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN echo one \
    two
ARG USER \
    GROUP
FROM sys AS devel
ARG USER="${USER_NAME}" \
    GROUP="${USER_GROUP}"
EOF
  _m7_assert_warn_only 4:bare 7:root
}

# why: base#1322 review round 1 -- the declaration itself is continued:
#      `ARG \` + `USER` is a bare ARG USER, `ARG USER=\` + its USER_NAME
#      default is the earlier rewrite, a comment line inside a continuation
#      is dropped by the parser, and USER can be a later name in a
#      multi-name ARG. Each warns at the line its ARG instruction starts on.
@test "migration 7 (arg-user) regression: continued and multi-name declarations (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG \
    USER
FROM sys AS devel
ARG USER=\
    "${USER_NAME}"
FROM sys AS runtime
ARG USER_GROUP \
# a comment the parser drops
    USER="${USER_NAME}"
FROM sys AS test
ARG USER_GROUP USER
FROM sys AS lint
ARG USER_GROUP="g" USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 2:bare 5:root 8:root 12:bare 14:root
}

# why: base#1322 review round 1 -- a `# escape=` directive moves the
#      continuation character, and a default whose quote never closes is a
#      shape the scan cannot read, so it gets the may-run-as-root notice
@test "migration 7 (arg-user) regression: escape directive and unreadable quoting (base#1322)" {
  cat > "${DF}" <<'EOF'
# escape=`
FROM busybox AS sys
ARG `
    USER
FROM sys AS devel
ARG USER="${HOME
EOF
  _m7_assert_warn_only 3:bare 6:root
}

# why: base#1322 -- a RUN heredoc before the ARG must not swallow it, and an
#      ARG USER_NAME inside a heredoc body is not a declaration
@test "migration 7 (arg-user) regression: heredocs (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN <<SCRIPT
ARG USER_NAME="user"
SCRIPT
ARG USER
FROM sys AS devel
RUN <<-EOT cat
	echo hi
	EOT
ARG USER="${USER_NAME}"
EOF
  _m7_assert_warn_only 5:bare 10:root
}

# why: base#1322 -- a numeric heredoc delimiter
@test "migration 7 (arg-user) regression: numeric heredoc delimiter (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN <<1
echo body
1
ARG USER
EOF
  _m7_assert_warn_only 5:bare
}

# why: base#1322 -- a quoted `<<` literal or a JSON-form `<<` opens no
#      heredoc, so the ARG after it is a real instruction
@test "migration 7 (arg-user) regression: quoted and JSON '<<' literals (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
RUN echo "<<EOF"
ARG USER
FROM sys AS devel
RUN ["sh", "-c", "cat <<EOF"]
ARG USER="${USER_NAME}"
FROM sys AS runtime
RUN echo '<<"EOT"'
ARG USER
EOF
  _m7_assert_warn_only 3:bare 6:root 9:bare
}

# why: base#1322 review round 2 -- a CRLF Dockerfile keeps its carriage
#      returns; the scan must still see `ARG USER` (bare and continued) and
#      the file must keep its CRLF bytes
@test "migration 7 (arg-user) regression: CRLF line endings (base#1322)" {
  printf 'FROM busybox AS sys\r\nARG USER\r\nFROM sys AS devel\r\nARG \\\r\n    USER\r\nFROM sys AS runtime\r\nARG USER="${USER_NAME}"\r\n' > "${DF}"
  _m7_assert_warn_only 2:bare 4:bare 7:root
  grep -q $'\r$' "${DF}"
}

# why: base#1322 review round 2 -- an escaped quote inside an earlier
#      name's default must not swallow the USER declaration after it
@test "migration 7 (arg-user) regression: escaped quote before USER (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG OTHER="a\" b" USER="${USER_NAME}"
FROM sys AS devel
ARG OTHER='a\' USER
EOF
  _m7_assert_warn_only 2:root 4:bare
}

# why: base#1322 review round 3 -- Docker's parser drops the continuation
#      character and the newline and inserts nothing, so `ARG US\` + `ER`
#      is `ARG USER` (moby/buildkit frontend/dockerfile/parser/parser.go).
#      A comment line inside the split word is dropped too, trailing
#      blanks after the escape still continue, and an escaped escape
#      (`\\`) at the end of a line ends the instruction, so the ARG after
#      it warns at its own line.
@test "migration 7 (arg-user) regression: a continuation joins without a space (base#1322)" {
  printf '%s\n' \
    'FROM busybox AS sys' \
    'ARG US\' \
    'ER' \
    'FROM sys AS devel' \
    'AR\' \
    'G USER="${USER_NAME}"' \
    'FROM sys AS runtime' \
    'ARG US\  ' \
    '# a comment the parser drops' \
    'ER' \
    'FROM sys AS test' \
    'ARG A=x\\' \
    'ARG US\' \
    'ER' > "${DF}"
  _m7_assert_warn_only 2:bare 5:root 8:bare 13:bare
}

# why: base#1322 review round 3 -- the parser strips a UTF-8 byte-order
#      mark from the first line, so an ARG USER or an escape directive on
#      that line still counts
@test "migration 7 (arg-user) regression: byte-order mark on the first line (base#1322)" {
  printf '\xef\xbb\xbfARG USER\nFROM busybox AS sys\n' > "${DF}"
  _m7_assert_warn_only 1:bare
  printf '\xef\xbb\xbf# escape=`\nFROM busybox AS sys\nARG `\n    USER\n' > "${DF}"
  _m7_assert_warn_only 3:bare
}

# why: base#1322 review round 3 -- buildkit stops reading directives at
#      the first comment that is not a known one, so an escape directive
#      after `# foo=bar` is ignored and `\` still continues; parser
#      versions differ here, and doubt must never hide the warning
@test "migration 7 (arg-user) regression: escape directive after an unknown directive (base#1322)" {
  printf '# foo=bar\n# escape=`\nFROM busybox AS sys\nARG \\\n    USER\n' > "${DF}"
  _m7_assert_warn_only 4:bare
}

# why: base#1322 review round 3 -- the parser trims every trailing CR/LF
#      and treats an ASCII form feed as whitespace, both between ARG and
#      its names and before a comment inside a continuation
@test "migration 7 (arg-user) regression: repeated carriage returns and form feeds (base#1322)" {
  printf 'FROM busybox AS sys\nARG USER\r\r\nARG\fUSER\nARG \\\n\f# a comment\nUSER\n' > "${DF}"
  _m7_assert_warn_only 2:bare 3:bare 4:bare
}

# why: base#1322 review round 4 -- the parser counts every Unicode space
#      (unicode.IsSpace) as whitespace: a no-break space before ARG or
#      between ARG and USER, and an ideographic space indenting a comment
#      line inside a continuation
@test "migration 7 (arg-user) regression: Unicode whitespace (base#1322)" {
  printf 'FROM busybox AS sys\n\xc2\xa0ARG USER\nARG\xc2\xa0USER\nARG \\\n\xe3\x80\x80# a comment\nUSER\n' > "${DF}"
  _m7_assert_warn_only 2:bare 3:bare 4:bare
}

# why: base#1322 review round 4 -- the parser reads a heredoc body and its
#      terminator raw, so a terminator ending in `\` continues nothing and
#      the split `ARG US\` + `ER` after it is `ARG USER` at its own line
@test "migration 7 (arg-user) regression: heredoc terminator ending in the escape character (base#1322)" {
  printf '%s\n' \
    'FROM busybox AS sys' \
    "RUN <<'END\\'" \
    'echo hello' \
    'END\' \
    'ARG US\' \
    'ER' > "${DF}"
  _m7_assert_warn_only 5:bare
}

# why: base#1322 review round 4 -- an ONBUILD trigger declares the ARG in
#      every build FROM this image, so it warns like a plain one
@test "migration 7 (arg-user) regression: ONBUILD ARG USER (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ONBUILD ARG USER="${USER_NAME}"
onbuild arg USER
ONBUILD \
    ARG USER
EOF
  _m7_assert_warn_only 2:root 3:bare 4:bare
}

# why: base#1322 review round 5 -- a quote that never closes after USER
#      makes the whole declaration unreadable, so it gets the
#      may-run-as-root notice even though USER itself parsed as bare
@test "migration 7 (arg-user) regression: unclosed quote after USER (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER OTHER="unterminated
EOF
  _m7_assert_warn_only 2:root
}

# _m7_scan_count <dockerfile>
#   Run the arg_user scan on <dockerfile> with the scan counter on, and echo
#   how many physical lines the scan read while joining continuations.
#   _DFM_ARG_USER_SCAN_COUNT_FILE names the file the scan writes that number
#   to (base#2431); it changes nothing else about the run.
_m7_scan_count() {
  local _cf="${TEMP_DIR}/scan_count"
  rm -f "${_cf}"
  _DFM_ARG_USER_SCAN_COUNT_FILE="${_cf}" \
    bash -c "$(_src); _MIGRATIONS=( arg_user ); apply_migrations '${1}'" >/dev/null 2>&1
  [[ -s "${_cf}" ]] || { printf 'no scan count written\n' >&2; return 1; }
  cat "${_cf}"
}

# _m7_assert_linear <half> <full>
#   The scan work at 2N lines may be at most 2.5x the work at N lines. Linear
#   work is 2x; a scan that re-reads the text for every line is 4x.
_m7_assert_linear() {
  [[ "${1}" -gt 0 && "${2}" -gt 0 ]] || { printf 'scan count %s / %s\n' "${1}" "${2}" >&2; return 1; }
  [[ $(( ${2} * 2 )) -le $(( ${1} * 5 )) ]] || {
    printf 'scan work grew superlinearly: %s lines read at N, %s at 2N\n' "${1}" "${2}" >&2
    return 1
  }
}

# _m7_long_continuation <lines>
#   A RUN whose <lines> continuation lines each start with `a`, then ARG USER.
_m7_long_continuation() {
  printf 'FROM busybox AS sys\nRUN echo start \\\n'
  printf '    a \\\n%.0s' $(seq "${1}")
  printf '    end\nARG USER\n'
}

# _m7_long_arg <lines>
#   An ARG whose quoted value runs over <lines> continued lines.
_m7_long_arg() {
  printf 'FROM busybox AS sys\nARG OTHER="\\\n'
  printf '    0123456789012345678901234567890123456789 \\\n%.0s' $(seq "${1}")
  printf '    " USER\n'
}

# why: base#1322 review round 5 -- the scan joins forward from lines that
#      might open an ARG; a long continuation whose lines start with `a`
#      must not make that quadratic (20000 lines took minutes before).
#      base#2431: gated on how many lines the scan reads (N vs 2N), not on
#      the wall clock
@test "migration 7 (arg-user) regression: a long continuation scans in linear time (base#1322)" {
  _m7_long_continuation 2000 > "${DF}"
  local _half _full
  _half="$(_m7_scan_count "${DF}")"
  _m7_long_continuation 4000 > "${DF}"
  _full="$(_m7_scan_count "${DF}")"
  _m7_assert_linear "${_half}" "${_full}"
  _m7_long_continuation 20000 > "${DF}"
  run bash -c "$(_src); _MIGRATIONS=( arg_user ); apply_migrations '${DF}'"
  assert_success
  assert_output --partial "${DF}:20004: ARG USER has no default and compose passes no USER build arg"
}

# why: base#1322 review round 6 -- a `${` that never closes in the USER
#      default is as unreadable as an unclosed quote, so it gets the
#      may-run-as-root notice
@test "migration 7 (arg-user) regression: unclosed parameter expansion in the USER default (base#1322)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER=${HOME
FROM sys AS devel
ARG USER=${HOME OTHER=x
EOF
  _m7_assert_warn_only 2:root 4:root
}

# why: base#1322 review round 6 -- an ARG whose quoted value runs over
#      20000 continued lines must still scan in linear time (it took
#      seconds to minutes when every appended line re-read the whole text);
#      an instruction that long is not read token by token, so it warns as
#      could-not-be-read. base#2431: gated on how many lines the scan reads
#      (N vs 2N), not on the wall clock
@test "migration 7 (arg-user) regression: a long continued ARG scans in linear time (base#1322)" {
  _m7_long_arg 2000 > "${DF}"
  local _half _full
  _half="$(_m7_scan_count "${DF}")"
  _m7_long_arg 4000 > "${DF}"
  _full="$(_m7_scan_count "${DF}")"
  _m7_assert_linear "${_half}" "${_full}"
  _m7_long_arg 20000 > "${DF}"
  run bash -c "$(_src); _MIGRATIONS=( arg_user ); apply_migrations '${DF}'"
  assert_success
  assert_output --partial "${DF}:2: ARG USER defaults to USER_NAME (an earlier upgrade's rewrite) or could not be read"
}

# why: base#1336 -- past 4096 bytes the scan stops building the text and
#      looks for USER in the lines as it joins them; a USER split over
#      three or more continued lines (`U\`, `S\`, `ER`), with or without a
#      comment line inside the split, must still warn as could-not-be-read
@test "migration 7 (arg-user) regression: USER split over three lines of a long ARG (base#1336)" {
  local _long
  _long="$(printf 'x%.0s' $(seq 4100))"
  {
    printf 'FROM busybox AS sys\nARG OTHER=%s \\\nU\\\nS\\\nER\n' "${_long}"
    printf 'FROM sys AS devel\nARG OTHER=%s \\\nU\\\n# a comment\nS\\\nER\n' "${_long}"
  } > "${DF}"
  _m7_assert_warn_only 2:root 7:root
}

# why: base#1336 review round 1 -- the carried tail must not drop a
#      warning the line-pair check gave before: `U\` + `SER` after a long
#      value with no blank before the split, `USER\` + ` end`, and
#      `USER=x\` after a value ending in `foo\` all warned on a5bcbf8a
@test "migration 7 (arg-user) regression: a long ARG keeps the line-pair USER warnings (base#1336)" {
  local _long
  _long="$(printf 'x%.0s' $(seq 4100))"
  {
    printf 'FROM busybox AS sys\nARG OTHER=%s\\\nU\\\nSER\n' "${_long}"
    printf 'FROM sys AS devel\nARG OTHER=%s\\\nUSER\\\n end\n' "${_long}"
    printf 'FROM devel AS rt\nARG OTHER=%sfoo\\\nUSER=x\\\nz\n' "${_long}"
  } > "${DF}"
  _m7_assert_warn_only 2:root 6:root 10:root
}

# why: base#1336 review round 1 -- the tail must hold the boundary in
#      front of USER however finely the word is split: a four-line split
#      (`U\`, `S\`, `E\`, `R`) and a five-line one whose blank sits on its
#      own continued line, with blank and comment lines skipped inside it
@test "migration 7 (arg-user) regression: USER split over four and five lines of a long ARG (base#1336)" {
  local _long
  _long="$(printf 'x%.0s' $(seq 4100))"
  {
    printf 'FROM busybox AS sys\nARG OTHER=%s \\\nU\\\nS\\\nE\\\nR\n' "${_long}"
    printf 'FROM sys AS devel\nARG OTHER=%s\\\n \\\nU\\\n\nS\\\n# c\nE\\\n\nR\n' "${_long}"
  } > "${DF}"
  _m7_assert_warn_only 2:root 8:root
}

# why: base#1340 -- a bare ARG USER in a stage built FROM a parent that
#      declares ARG USER inherits the parent's value, so the notice must
#      not claim the image builds its default user; it names that case
@test "migration 7 (arg-user): the bare notice names parent-stage inheritance, not a default user (base#1340)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER_NAME="user"
FROM sys AS devel
ARG USER="${USER_NAME}"
FROM devel AS t
ARG USER
USER "${USER}"
EOF
  run bash -c "$(_src); _MIGRATIONS=( arg_user ); apply_migrations '${DF}'"
  assert_success
  assert_output --partial "${DF}:6: ARG USER has no default and compose passes no USER build arg -- unless a parent stage declares ARG USER (which this stage then inherits), the image does not get the user compose passes;"
  refute_output --partial "builds its default user"
}

# why: base#1348 -- an ARG USER with a literal default (double-quoted,
#      unquoted, single-quoted, or a later name in a multi-name ARG) has a
#      default, so its notice names that default instead of saying it has
#      none; a bare ARG USER beside it keeps the base#1340 wording
@test "migration 7 (arg-user): a literal ARG USER default is named, not told it has none (base#1348)" {
  cat > "${DF}" <<'EOF'
FROM ubuntu:22.04 AS sys
ARG USER="dq-name"
ARG USER
FROM sys AS a
ARG USER=plain-name
FROM sys AS b
ARG USER='sq-name'
FROM sys AS c
ARG USER_GROUP="g" USER="multi-name"
EOF
  _m7_assert_warn_only 2:literal=dq-name 3:bare 5:literal=plain-name 7:literal=sq-name 9:literal=multi-name
}

# why: base#1348 review round 1 -- an explicitly empty default (quoted,
#      blank-only, or `USER=` at the end) is still a default, so it is
#      named, not told it has none; the value reaches the notice exactly,
#      boundary whitespace included; of two USER defaults the last is
#      named; an expression other than USER_NAME is named as written; and
#      a USER_NAME default or an unclosed quote still warns as root
@test "migration 7 (arg-user) regression: empty, blank-padded and expression ARG USER defaults are named exactly (base#1348)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS sys
ARG USER=""
ARG USER=''
ARG USER="   "
ARG USER="  spaced  "
ARG USER=first USER=second
ARG USER="${OTHER:-fallback}"
ARG USER=
ARG USER="" USER="${USER_NAME}"
ARG USER="${USER_NAME}"
ARG USER="" OTHER="unterminated
EOF
  _m7_assert_warn_only 2:literal= 3:literal= "4:literal=   " "5:literal=  spaced  " \
    6:literal=second '7:literal=${OTHER:-fallback}' 8:literal= 9:root 10:root 11:root
}

# why: base#1348 review round 2 -- the scan reads every Unicode space as
#      whitespace, but the default it names keeps the bytes the Dockerfile
#      wrote: a U+00A0, U+3000 or U+2028 inside a quoted default (also one
#      on a continued line, or after a U+00A0 that separates ARG from
#      USER) is named as written, not as an ASCII space
@test "migration 7 (arg-user) regression: a Unicode space inside an ARG USER default is named byte for byte (base#1348)" {
  local nbsp=$'\xc2\xa0' ideo=$'\xe3\x80\x80' lsep=$'\xe2\x80\xa8'
  {
    printf 'FROM busybox AS sys\n'
    printf 'ARG USER="a%sb"\n' "${nbsp}"
    printf "ARG USER='%sx%s'\n" "${ideo}" "${lsep}"
    printf 'ARG%sUSER="c%sd"\n' "${nbsp}" "${nbsp}"
    printf 'ARG OTHER=1 \\\n'
    printf '  USER="e%sf"\n' "${ideo}"
  } > "${DF}"
  _m7_assert_warn_only "2:literal=a${nbsp}b" "3:literal=${ideo}x${lsep}" \
    "4:literal=c${nbsp}d" "5:literal=e${ideo}f"
}

# why: base#1348 review round 3 -- the default named is the one Docker
#      reads under the active escape directive: under `# escape=` + "`"
#      a value continued with a backtick is named whole, not cut at the
#      backtick
@test "migration 7 (arg-user) regression: under a backtick escape directive a continued default is named whole (base#1348)" {
  printf '# escape=`\nFROM busybox AS sys\nARG USER=ini`\ntial\nARG USER="x"\n' > "${DF}"
  _m7_assert_warn_only 3:literal=initial 5:literal=x
}

# why: base#1348 review round 3 -- an escape followed by a Unicode space
#      outside quotes takes the whole character, so the default is named
#      byte for byte (escape included) and every ARG USER still warns
#      exactly once
@test "migration 7 (arg-user) regression: an escaped Unicode space outside quotes is named byte for byte (base#1348)" {
  local nbsp=$'\xc2\xa0' ideo=$'\xe3\x80\x80'
  {
    printf 'FROM busybox AS sys\n'
    printf 'ARG USER=a\\%sb\n' "${nbsp}"
    printf 'ARG OTHER=1 USER=c\\%sd\n' "${ideo}"
  } > "${DF}"
  _m7_assert_warn_only "2:literal=a\\${nbsp}b" "3:literal=c\\${ideo}d"
  assert_equal "$(printf '%s\n' "${output}" | grep -c "Dockerfile unchanged: ${DF}:")" 2
}

# ── migration 8 (facet B): entrypoint nounset-guard the ROS source ─────
# Under `set -u`, sourcing /opt/ros/$ROS_DISTRO/setup.bash dies on the
# unbound AMENT_TRACE_SETUP_FILES, so the container exits at start and
# `just run` fails (CI never catches it — smoke runs at build time, never
# starts the container). Bracket the source with `set +u` / `set -u` so the
# unbound vars inside setup.bash do not abort the entrypoint.

@test "migration 8 (nounset-source): brackets the ROS source with set +u/-u (#579)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
exec "$@"
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  # The source line is now wrapped: set +u immediately before, set -u after.
  run grep -n -E 'set \+u|setup\.bash|set -u' "${TEMP_DIR}/script/entrypoint.sh"
  assert_output --partial "set +u"
  # Ordering: +u line precedes the source, -u line follows it.
  local plus src minus
  plus="$(grep -n '^set +u' "${TEMP_DIR}/script/entrypoint.sh" | head -1 | cut -d: -f1)"
  src="$(grep -n 'setup.bash' "${TEMP_DIR}/script/entrypoint.sh" | head -1 | cut -d: -f1)"
  minus="$(grep -n '^set -u' "${TEMP_DIR}/script/entrypoint.sh" | tail -1 | cut -d: -f1)"
  [ "${plus}" -lt "${src}" ]
  [ "${minus}" -gt "${src}" ]
}

# why: _dfm_install lands the awk output with mv, so the rewritten file
# would carry the mktemp's 0600 instead of the original's mode -- a
# committed entrypoint must keep exactly its mode, executable or not.
# Several modes under a restrictive umask (077) so a hardcoded 0755 or a
# umask-derived mode cannot pass (base#1323).
@test "migration 8 (nounset-source): the rewritten entrypoint keeps its exact mode under umask 077 (base#1323)" {
  mkdir -p "${TEMP_DIR}/script"
  local _mode
  for _mode in 755 750 700 644; do
    : > "${DF}"
    cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
exec "$@"
EOF
    chmod "${_mode}" "${TEMP_DIR}/script/entrypoint.sh"
    run bash -c "umask 077; $(_src); apply_migrations '${DF}'"
    assert_success
    grep -Fxq "set +u" "${TEMP_DIR}/script/entrypoint.sh"
    run stat -c '%a' "${TEMP_DIR}/script/entrypoint.sh"
    assert_output "${_mode}"
  done
}

@test "migration 8 (nounset-source): idempotent — already-guarded source untouched (#579)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
set +u
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
set -u
exec "$@"
EOF
  cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  diff "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
}

# The two halves have to agree on what is guarded. Detect answers for the
# file, apply rewrites every source in it: a source detect reads as guarded
# and apply does not is rewritten the moment another source in the same file
# is bare.

# _m8_run -- run the entrypoint under test with every /opt/ros/<x>/setup.bash
#   replaced by a file that, as the real one does, reads an unset variable.
_m8_run() {
  printf '%s\n' ': "${M8_UNSET}"' 'echo "sourced"' > "${TEMP_DIR}/third_party.bash"
  sed -E "s|\"?/opt/ros/[^ \"]*setup\.bash\"?|\"${TEMP_DIR}/third_party.bash\"|" \
    "${TEMP_DIR}/script/entrypoint.sh" > "${TEMP_DIR}/run.sh"
  run env -u M8_UNSET bash "${TEMP_DIR}/run.sh"
}

# why: base#2149 -- ros1_bridge's shape. The `set -u` written between the
# sources turned nounset back on inside the repo's own bracket, and the
# container died in the file sourced after it.
@test "migration 8 (nounset-source): one bracket around several sources is left alone (base#2149)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
set +u
# shellcheck source=/dev/null
source "/opt/ros/\${ROS1_DISTRO}/setup.bash" --
# shellcheck source=/dev/null
source "/opt/ros/\${ROS2_DISTRO}/setup.bash" --
# an overlay built elsewhere
if [[ -f "${TEMP_DIR}/third_party.bash" ]]; then
    # shellcheck source=/dev/null
    source "${TEMP_DIR}/third_party.bash" --
fi
set -u
[[ "\$-" == *u* ]] && echo "nounset restored"
EOF
  cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  _m8_run
  assert_success
  assert_line --index 2 'sourced'
  assert_line --index 3 'nounset restored'
  diff "${TEMP_DIR}/ep.orig" "${TEMP_DIR}/script/entrypoint.sh"
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure 1
}

# why: base#2149 -- apply skipped a guard whose source carries a shellcheck
# directive, so it bracketed the guarded source a second time.
@test "migration 8 (nounset-source): only the bare source of a mixed file is bracketed (base#2149)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
set +u
# shellcheck source=/dev/null
source "/opt/ros/a/setup.bash"
set -u
# shellcheck source=/dev/null
source "/opt/ros/b/setup.bash"
# source "/opt/ros/c/setup.bash"
echo end
# shellcheck disable=SC2034
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  run cat "${TEMP_DIR}/script/entrypoint.sh"
  assert_output '#!/usr/bin/env bash
set -euo pipefail
set +u
# shellcheck source=/dev/null
source "/opt/ros/a/setup.bash"
set -u
set +u
# shellcheck source=/dev/null
source "/opt/ros/b/setup.bash"
set -u
# source "/opt/ros/c/setup.bash"
echo end
# shellcheck disable=SC2034'
  _m8_run
  assert_success
  assert_output 'sourced
sourced
end'
}

# why: base#2149 -- a bracket is whatever turns nounset off, not the one
# spelling on the line above. Each body is guarded as written.
@test "migration 8 (nounset-source): every spelling of a bracket is read as one (base#2149)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  local _body _n=0
  while IFS= read -r _body; do
    printf '#!/usr/bin/env bash\nset -euo pipefail\n%b\necho end\n' "${_body}" \
      > "${TEMP_DIR}/script/entrypoint.sh"
    _m8_run
    assert_success || fail "the case itself is not guarded: ${_body}"
    cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
    run bash -c "$(_src); apply_migrations '${DF}'"
    assert_success
    diff "${TEMP_DIR}/ep.orig" "${TEMP_DIR}/script/entrypoint.sh" || fail "rewritten: ${_body}"
    # Detect aside: apply on its own leaves a guarded source alone too.
    run bash -c "$(_src); _migrate_nounset_source_apply '${DF}'"
    assert_success
    diff "${TEMP_DIR}/ep.orig" "${TEMP_DIR}/script/entrypoint.sh" || fail "apply rewrote: ${_body}"
    (( ++_n ))
  done <<'EOF'
set +u\n# a note\n\nexport A=1\nsource /opt/ros/a/setup.bash\nset -u
set +u  # ROS reads unset variables\nsource /opt/ros/a/setup.bash\nset -u
set +eu\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash\nset -eu
set +o nounset\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash\nset -o nounset
set +e +u\nsource /opt/ros/a/setup.bash\nset -e -u
set +u; source /opt/ros/a/setup.bash; set -u
set +u && . /opt/ros/a/setup.bash\n. /opt/ros/b/setup.bash\nset -u
set +u\nset -e\nset -o pipefail\nsource /opt/ros/a/setup.bash\nset -u
if true; then\n  set +u\n  # shellcheck source=/dev/null\n  source /opt/ros/a/setup.bash\n  source /opt/ros/b/setup.bash\n  set -u\nfi
set +u\nif false; then\n  set -u\nfi\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash\nset -u
set +u\n  # set -u\nsource /opt/ros/a/setup.bash\nset -u
set +u\n(set -u; echo quiet >/dev/null)\nsource /opt/ros/a/setup.bash\nset -u
set +u\n(\n  set -u\n  :\n)\nsource /opt/ros/a/setup.bash\nset -u
set +u\nif false; then set -u; fi\nsource /opt/ros/a/setup.bash\nset -u
if true; then set +u; fi\nsource /opt/ros/a/setup.bash\nset -u
set +o posix +u\nsource /opt/ros/a/setup.bash\nset -u
set +u\nsort -u /dev/null\nsource /opt/ros/a/setup.bash\nset -u
set +u\n(\nset -u\n  set +u\n)\nif false; then\n  set -u\nfi\nsource /opt/ros/a/setup.bash\nset -u
if true; then\n  set +u\nfi\nset +u\nif false; then\n  set -u\nfi\nsource /opt/ros/a/setup.bash\nset -u
setup_ros() { set +u; source /opt/ros/a/setup.bash; set -u; }\nsetup_ros
(set +u; source /opt/ros/a/setup.bash)
EOF
  [ "${_n}" -eq 21 ]
}

# why: the direction that must not be lost. A bracket ends at its `set -u`,
# and a source after it is bare whatever was guarded above.
@test "migration 8 (nounset-source): a source after the bracket ends is still bracketed (base#2149)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  local _body _n=0
  while IFS= read -r _body; do
    printf '#!/usr/bin/env bash\nset -euo pipefail\n%b\necho end\n' "${_body}" \
      > "${TEMP_DIR}/script/entrypoint.sh"
    _m8_run
    assert_failure || fail "the case itself is guarded: ${_body}"
    run bash -c "$(_src); apply_migrations '${DF}'"
    assert_success
    _m8_run
    assert_success || fail "still bare: ${_body}"
    assert_output --partial $'sourced\nsourced\nend'
    run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
    assert_failure || fail "not settled: ${_body}"
    (( ++_n ))
  done <<'EOF'
source /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash
set +u\nsource /opt/ros/a/setup.bash\nset -u\nsource /opt/ros/b/setup.bash
set +u\nsource /opt/ros/a/setup.bash\nset -eu -o pipefail\nsource /opt/ros/b/setup.bash
set +o nounset\nsource /opt/ros/a/setup.bash\nset -o nounset\nsource /opt/ros/b/setup.bash
set +u; source /opt/ros/a/setup.bash; set -u\nsource /opt/ros/b/setup.bash
set +e\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash
# set +u\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash
echo "set +u"\nsource /opt/ros/a/setup.bash\nsource /opt/ros/b/setup.bash
if true; then\n  set +u\n  source /opt/ros/a/setup.bash\n  set -u\nfi\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash)\nsource /opt/ros/b/setup.bash
(\n  set +u\n  source /opt/ros/a/setup.bash\n)\nsource /opt/ros/b/setup.bash
source /opt/ros/a/setup.bash; set +u\nsource /opt/ros/b/setup.bash\nset -u
if true; then\n  set +u\n  (set -u; :)\n  source /opt/ros/a/setup.bash\n  set -u\nfi\nsource /opt/ros/b/setup.bash
set +u; if true; then . /opt/ros/a/setup.bash; fi; set -u\nsource /opt/ros/b/setup.bash
set +u; { . /opt/ros/a/setup.bash; }; set -u\nsource /opt/ros/b/setup.bash
set +u; for _x in 1; do . /opt/ros/a/setup.bash; done; set -u\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) || true\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) # quiet\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) </dev/null\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) >&1\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash); :\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) & wait\nsource /opt/ros/b/setup.bash
set +u; case x in x) . /opt/ros/a/setup.bash; esac; set -u\nsource /opt/ros/b/setup.bash
(set +u; source /opt/ros/a/setup.bash) 2>/dev/null\nsource /opt/ros/b/setup.bash
EOF
  [ "${_n}" -eq 24 ]

  # A path put together by a pipeline is a source too.
  printf '%s\n' 'set -eu' '. "$(ls -d /opt/ros/* | tail -n 1)/setup.bash"' > "${TEMP_DIR}/script/entrypoint.sh"
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_success
}

# why: where a function body stands in the file says nothing about when it
# runs. One written above the `set -u` is called below it.
@test "migration 8 (nounset-source): a function written before nounset is turned on is still bracketed (base#2149)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
setup_ros() {
  source /opt/ros/a/setup.bash
}
set -euo pipefail
setup_ros
echo end
EOF
  _m8_run
  assert_failure
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  _m8_run
  assert_success
  assert_output $'sourced\nend'
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure
}

# why: Without nounset the source cannot die on an unbound variable, and a
# bracket's closing `set -u` would turn it on.
@test "migration 8 (nounset-source): detect false when no set -u in entrypoint (#579)" {
  mkdir -p "${TEMP_DIR}/script"
  : > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
source "/opt/ros/${ROS_DISTRO}/setup.bash"
EOF
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure 1
}

# The nounset the ROS source runs under is not always written in the file
# that runs it. base's orchestrator (ADR-00000032) SOURCES the bringup under
# its own `set -euo pipefail`, so a repo that flipped its ENTRYPOINT while
# carrying the bringup init.sh seeded BEFORE that release -- which has no
# `set` line at all -- runs its ROS source under nounset for the first time
# and the container dies on the unbound AMENT_TRACE_SETUP_FILES before the
# workload ever starts. Keying the guard on an in-file `set -u` alone leaves
# exactly the migration path README documents uncovered, and silently: the
# orchestrator notice does not fire on an already-flipped Dockerfile, and
# the bringup-residue notice does not fire on a correctly cleaned bringup.

# why: The gap the branch's own README migration opens. Keying the guard
# on an in-file `set -u` covers nothing here -- the bringup seeded before
# this release has no `set` line at all, and the orchestrator imposes
# nounset from outside it. This is the FAILS-at-HEAD case; without it the
# migration stays silent on exactly the path base tells people to take
@test "migration 8 (nounset-source): fires under the orchestrator when the bringup sets nothing (#945)" {
  mkdir -p "${TEMP_DIR}/script"
  printf 'ENTRYPOINT ["/usr/local/lib/base/entrypoint.sh"]\n' > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
export ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-0}"
EOF
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_success
}

# why: Detecting is half of it; the write has to be correct for a file
# that never set nounset itself. The trailing `set -u` must RESTORE the
# mode the orchestrator was already in, which is checked by re-running
# detect on the rewritten file rather than by eyeballing the diff
@test "migration 8 (nounset-source): brackets that bringup's source, directive and all (#945)" {
  mkdir -p "${TEMP_DIR}/script"
  printf 'ENTRYPOINT ["/usr/local/lib/base/entrypoint.sh"]\n' > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091
source "/opt/ros/${ROS_DISTRO}/setup.bash"
export ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-0}"
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  local plus src minus
  plus="$(grep -n '^set +u' "${TEMP_DIR}/script/entrypoint.sh" | head -1 | cut -d: -f1)"
  src="$(grep -n 'setup.bash' "${TEMP_DIR}/script/entrypoint.sh" | head -1 | cut -d: -f1)"
  minus="$(grep -n '^set -u' "${TEMP_DIR}/script/entrypoint.sh" | tail -1 | cut -d: -f1)"
  [ "${plus}" -lt "${src}" ]
  [ "${minus}" -gt "${src}" ]
  # The trailing `set -u` RESTORES the orchestrator's nounset rather than
  # introducing one: everything after the bracket runs exactly as the
  # orchestrator would have run it.
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure
}

# why: Bounds the widened trigger. Now that an ENTRYPOINT can turn the
# migration on, the obvious over-reach is firing on the ENTRYPOINT alone --
# which would bracket nothing and warn on every orchestrator repo for ever
@test "migration 8 (nounset-source): silent under the orchestrator with no ROS source (#945)" {
  # The trigger is the unguarded source, never the ENTRYPOINT on its own:
  # a bringup that sources nothing has nothing to bracket.
  mkdir -p "${TEMP_DIR}/script"
  printf 'ENTRYPOINT ["/usr/local/lib/base/entrypoint.sh"]\n' > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
export ROS_DOMAIN_ID="${ROS_DOMAIN_ID:-0}"
EOF
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure 1
}

# why: The direction that would do harm rather than nothing. Pre-flip the
# repo's own file is the ENTRYPOINT and no nounset is in force, so writing
# a trailing `set -u` would TURN IT ON for the rest of a file that never
# asked -- a migration breaking the repo it was meant to protect
@test "migration 8 (nounset-source): still silent pre-flip, where nothing imposes nounset (#945)" {
  # An un-migrated repo runs its own file as the ENTRYPOINT, under whatever
  # options that file sets -- none here. Inserting a trailing `set -u` would
  # turn nounset ON for the rest of a file that never asked for it.
  mkdir -p "${TEMP_DIR}/script"
  printf 'ENTRYPOINT ["/entrypoint.sh"]\n' > "${DF}"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
source "/opt/ros/${ROS_DISTRO}/setup.bash"
exec "${@}"
EOF
  run bash -c "$(_src); _migrate_nounset_source_detect '${DF}'"
  assert_failure 1
}

# ── migration (entrypoint-orchestrator / bringup-residue): notice, no rewrite ─
#
# base's plumbing moved into an orchestrator that ships from .base/. The two
# per-repo edits that adopt it -- flip ENTRYPOINT, clean the bringup -- are
# the repo owner's, because only the owner can tell a bringup line from base
# plumbing in a file that has been hand-edited for a year. So base NOTICES.
#
# The hard half of "warn-only" is not the warning, it is the two claims
# either side of it: that nothing on disk moves, and that the notice is
# silent on every shape it does not name. An alarm that fires on a migrated
# repo, or on a repo whose ENTRYPOINT is some third file, is one a reader
# learns to ignore -- and it would fire on every upgrade of every repo.

# _write_old_model_repo -- a repo on the pre-orchestrator model: its own
# /entrypoint.sh as the ENTRYPOINT, and a bringup carrying base's plumbing
# and the exec. This is the shape every consumer repo is in today.
_write_old_model_repo() {
  cat > "${DF}" <<'EOF'
FROM ubuntu:24.04 AS devel
ARG ENTRYPOINT_FILE="script/entrypoint.sh"
COPY --chmod=0755 "./${ENTRYPOINT_FILE}" "/entrypoint.sh"
COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/
ENTRYPOINT ["/entrypoint.sh"]
CMD ["bash"]
EOF
  mkdir -p "${TEMP_DIR}/script"
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
# shellcheck disable=SC1091
. /usr/local/lib/base/logging.sh
export MY_APP_HOME=/opt/app
exec "${@}"
EOF
}

# _write_migrated_repo <bringup-body> -- a repo that has flipped its
# ENTRYPOINT to the orchestrator, with the given bringup.
_write_migrated_repo() {
  cat > "${DF}" <<'EOF'
FROM ubuntu:24.04 AS devel
ARG ENTRYPOINT_FILE="script/entrypoint.sh"
COPY --chmod=0755 "./${ENTRYPOINT_FILE}" "/entrypoint.sh"
COPY --chmod=0755 .base/dist/script/docker/runtime/ /usr/local/lib/base/
ENTRYPOINT ["/usr/local/lib/base/entrypoint.sh"]
CMD ["bash"]
EOF
  mkdir -p "${TEMP_DIR}/script"
  printf '#!/usr/bin/env bash\n%s\n' "$1" > "${TEMP_DIR}/script/entrypoint.sh"
}

# why: The positive case, on the shape every consumer repo is in today. A
# detect that never fires is a migration nobody is told about, and the
# adoption edits are the owner's to make
@test "migration (entrypoint-orchestrator): notices a repo still running its own entrypoint (#945)" {
  _write_old_model_repo
  run bash -c "$(_src); _migrate_entrypoint_orchestrator_detect '${DF}'"
  assert_success
}

# why: The load-bearing claim of the whole release -- an existing repo
# comes out of `just upgrade` byte-identical and goes on working. Only the
# owner can tell a bringup line from base plumbing in a file hand-edited
# for a year, so an apply that rewrote anything here would break repos base
# cannot see. Both files are diffed, not just the Dockerfile
@test "migration (entrypoint-orchestrator): the notice changes nothing on disk (#945)" {
  # The whole contract. A repo that has not migrated must come out of an
  # upgrade byte-identical -- Dockerfile AND bringup -- and go on working.
  _write_old_model_repo
  cp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
  run bash -c "$(_src); _migrate_entrypoint_orchestrator_apply '${DF}'"
  assert_success
  assert_output --partial "orchestrator"
  diff "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  diff "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
}

# why: The notice has to stop. It runs on every `just upgrade` of every
# repo, so one that kept firing after the migration is one readers learn to
# ignore -- which costs the next migration its only channel
@test "migration (entrypoint-orchestrator): silent once the ENTRYPOINT is the orchestrator (#945)" {
  _write_migrated_repo 'export MY_APP_HOME=/opt/app'
  run bash -c "$(_src); _migrate_entrypoint_orchestrator_detect '${DF}'"
  assert_failure 1
}

# why: Every repo generated from the shipped template carries a commented
# runtime-stage ENTRYPOINT, so a detect that read comments would fire on
# fully migrated repos for ever. The most likely wrong implementation is a
# plain grep, and this is the case that separates it from a correct one
@test "migration (entrypoint-orchestrator): a commented ENTRYPOINT is not the live model (#945)" {
  # The shipped Dockerfile carries a commented runtime-stage scaffold, and
  # so does every repo generated from it. A notice that read those would
  # fire on a fully migrated repo for ever.
  _write_migrated_repo 'export MY_APP_HOME=/opt/app'
  printf '# ENTRYPOINT ["/entrypoint.sh"]\n' >> "${DF}"
  run bash -c "$(_src); _migrate_entrypoint_orchestrator_detect '${DF}'"
  assert_failure 1
}

# why: A real repo in the org does this -- ros1_bridge's runtime stage runs
# the upstream image's /ros_entrypoint.sh. Detecting "an ENTRYPOINT that is
# not the orchestrator" instead of "the repo's own bringup" would nag that
# repo on every upgrade about a migration it has already made
@test "migration (entrypoint-orchestrator): an unrelated ENTRYPOINT is not this model (#945)" {
  # ros1_bridge's runtime stage runs the upstream image's
  # /ros_entrypoint.sh. Naming a different file is not being un-migrated.
  _write_migrated_repo 'export MY_APP_HOME=/opt/app'
  printf 'ENTRYPOINT ["/ros_entrypoint.sh"]\n' >> "${DF}"
  run bash -c "$(_src); _migrate_entrypoint_orchestrator_detect '${DF}'"
  assert_failure 1
}

# why: The coupling between the two adoption edits, and the failure that
# hides. The orchestrator SOURCES the bringup, so a surviving exec fires
# mid-source: the watchdog never arms and the container looks healthy until
# the day it needed restarting
@test "migration (bringup-residue): notices an exec left in a migrated repo's bringup (#945)" {
  # The coupling the two edits have: the orchestrator SOURCES the bringup,
  # so a surviving exec fires mid-source, the watchdog never arms, and the
  # container looks fine until the day it needed restarting.
  _write_migrated_repo 'exec "${@}"'
  run bash -c "$(_src); _migrate_bringup_residue_detect '${DF}'"
  assert_success
  run bash -c "$(_src); _migrate_bringup_residue_apply '${DF}'"
  assert_success
  assert_output --partial "exec"
}

# why: The quieter half of the same residue. Sourced twice, logging.sh
# opens a SECOND per-start file and re-tees and watchdog.sh arms a second
# supervisor -- neither of which fails a build or a start, so nothing but
# this notice would ever surface it
@test "migration (bringup-residue): notices a helper the orchestrator already sources (#945)" {
  # Sourced twice, logging.sh opens a SECOND per-start file and re-tees;
  # watchdog.sh arms a second supervisor.
  _write_migrated_repo '. /usr/local/lib/base/logging.sh'
  run bash -c "$(_src); _migrate_bringup_residue_detect '${DF}'"
  assert_success
  run bash -c "$(_src); _migrate_bringup_residue_apply '${DF}'"
  assert_success
  assert_output --partial "twice"
}

# why: The warn-only claim for the residue pair specifically. This one is
# the more tempting to auto-fix -- deleting an exec line looks safe -- and
# it is not: the line may be the repo's own workload launch
@test "migration (bringup-residue): changes nothing on disk (#945)" {
  _write_migrated_repo 'exec "${@}"'
  cp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  cp "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
  run bash -c "$(_src); _migrate_bringup_residue_apply '${DF}'"
  assert_success
  diff "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  diff "${TEMP_DIR}/script/entrypoint.sh" "${TEMP_DIR}/ep.orig"
}

# why: Pre-flip the exec is CORRECT and the helper sources are the
# documented wiring, so this notice must be gated on the OTHER migration
# having happened. Ungated it would add a second warning to every upgrade
# of every un-migrated repo, about a file doing exactly what it should
@test "migration (bringup-residue): silent while the repo still owns the ENTRYPOINT (#945)" {
  # Before the flip the exec is CORRECT and the helper sources are the
  # documented pre-migration wiring. Warning there would put a second
  # notice on every upgrade of every un-migrated repo, about a file that
  # is doing exactly what its Dockerfile asks of it.
  _write_old_model_repo
  run bash -c "$(_src); _migrate_bringup_residue_detect '${DF}'"
  assert_failure 1
}

# why: The steady state after both edits. This is the shape every migrated
# repo upgrades in from then on, so a false positive here is a permanent
# notice on the correct outcome
@test "migration (bringup-residue): silent for a clean bringup (#945)" {
  _write_migrated_repo 'export MY_APP_HOME=/opt/app'
  run bash -c "$(_src); _migrate_bringup_residue_detect '${DF}'"
  assert_failure 1
}

# why: A bringup is optional under the orchestrator, so the absent file is
# a supported shape and not an error. It is also the case a naive
# implementation turns into a stray grep diagnostic on stderr during an
# otherwise clean upgrade
@test "migration (bringup-residue): silent when the repo has no bringup at all (#945)" {
  _write_migrated_repo 'export MY_APP_HOME=/opt/app'
  rm -f "${TEMP_DIR}/script/entrypoint.sh"
  run bash -c "$(_src); _migrate_bringup_residue_detect '${DF}'"
  assert_failure 1
}

# why: The claim a consumer actually cares about, asserted through the real
# dispatcher rather than the detect/apply pair: `just upgrade` as a whole
# leaves a repo running the model it was running. The pair-level tests
# cannot see a SIBLING migration rewriting the same files -- the sc1090 one
# does, which is why the entrypoint is compared over its code lines and the
# three surviving lines are named individually so an emptied file cannot pass
@test "apply_migrations: an un-migrated repo keeps the entrypoint model it runs (#945)" {
  # Through the real dispatcher rather than the pair directly, because the
  # claim a consumer cares about is about `just upgrade` as a whole: the
  # repo it has been running for a year still runs the same way afterwards.
  #
  # Stated as "what the two files DO", not "the bytes", and the difference
  # is measured rather than assumed: the sc1090 migration normalises the
  # shellcheck DIRECTIVE on this same sibling file (SC1091 ->
  # SC1090,SC1091), so a byte comparison of the entrypoint is false today
  # for a reason that has nothing to do with the entrypoint model. The
  # Dockerfile is still compared byte-for-byte -- nothing in the list may
  # touch it here -- and the entrypoint is compared over its code lines,
  # which is where the model lives.
  _write_old_model_repo
  cp "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  grep -vE '^[[:space:]]*#' "${TEMP_DIR}/script/entrypoint.sh" \
    > "${TEMP_DIR}/ep.code.orig"
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  assert_output --partial "orchestrator"
  diff "${DF}" "${TEMP_DIR}/Dockerfile.orig"
  grep -vE '^[[:space:]]*#' "${TEMP_DIR}/script/entrypoint.sh" \
    > "${TEMP_DIR}/ep.code.new"
  diff "${TEMP_DIR}/ep.code.new" "${TEMP_DIR}/ep.code.orig"
  # Named individually so a future rewrite that empties the file cannot
  # pass by making both sides equally empty.
  grep -Fq 'exec "${@}"' "${TEMP_DIR}/script/entrypoint.sh"
  grep -Fq '. /usr/local/lib/base/logging.sh' "${TEMP_DIR}/script/entrypoint.sh"
  grep -Fq 'export MY_APP_HOME=/opt/app' "${TEMP_DIR}/script/entrypoint.sh"
}
# ── DL3007: the series this migration WRITES is a series we still support ───
#
# The DL3007 migration replaces a consumer's floating `FROM alpine:latest`
# with a pinned series. Pinning is the point, but a literal in a sed is a
# pin nobody ever re-reads: it wrote 3.21 -- a series reaching end-of-life
# on 2026-11-01 -- into every Dockerfile it healed, which is the same silent
# expiry the test-tools image had, with a longer blast radius because the
# result lands in a downstream repo.
#
# So the migration's literal is tied to the one series this repo builds,
# tests and dates: the ALPINE_VERSION pinned in
# dockerfile/Dockerfile.test-tools, which alpine_eol_spec.bats already
# fails the suite over 180 days before its recorded expiry. One series, one
# place to bump, one expiry that is already being counted down. The
# alternative -- a second literal with its own date -- is a second thing to
# forget.
#
# Derived on both sides: neither test below names a version.

# why: The series written into a consumer's Dockerfile is the one this repo
# builds, tests and dates
@test "migration 5 (hadolint): DL3007 pins alpine to the series this repo pins (#567)" {
  local _pinned _written
  _pinned="$(sed -n 's|^ARG ALPINE_VERSION=\(.*\)$|\1|p' \
    /source/dockerfile/Dockerfile.test-tools)"
  [[ -n "${_pinned}" ]] || fail \
    "could not read ARG ALPINE_VERSION from dockerfile/Dockerfile.test-tools -- the migration's target series is derived from it, and an unreadable source must not be compared against as an empty string."

  printf 'FROM alpine:latest AS lint-tools\n' > "${DF}"
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  _written="$(sed -n 's|^FROM alpine:\([^[:space:]]*\).*|\1|p' "${DF}")"
  [[ "${_written}" == "${_pinned}" ]] || fail \
    "the DL3007 migration writes alpine:${_written} into a consumer's Dockerfile while this repo pins alpine:${_pinned}. A literal in a sed is a pin nobody re-reads: it would keep installing an end-of-life base into downstream repos long after this repo moved off it. Bump the sed in _migrate_hadolint_apply to match, and the dated expiry beside ARG ALPINE_VERSION covers both."
}

# why: Healing `:latest` is a lint fix; retagging a deliberate pin is not
@test "migration 5 (hadolint): DL3007 leaves an already-pinned alpine alone (#567)" {
  printf 'FROM alpine:3.19 AS lint-tools\n' > "${DF}"
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  # The migration heals `:latest`, it does not overwrite a deliberate pin --
  # a consumer on an older series has a reason, and silently retagging their
  # base image is not a lint fix.
  grep -Fq 'FROM alpine:3.19' "${DF}"
}

# ── DL3066: the rule the 2022 hadolint could not report ─────────────────────
#
# hadolint 2.15.1, this repo's current pin, reports DL3066 "non-numeric
# user-id may not be resolvable by host system" on a literal `USER root`.
# The rule postdates the 2.12.0 that stood here for three and a half years,
# so no consumer Dockerfile carries a pragma for it -- and every consumer
# Dockerfile has the line: it is the build-time hop the template's
# devel-test stage takes so its COPYs can write into /usr/local/bin and
# /lint.
#
# That matters because a consumer lints ITSELF -- `WORKDIR /lint` + `RUN
# hadolint Dockerfile` -- inside the very image `just base upgrade`
# re-pins. Without this migration the first `just build test` after an
# upgrade fails on a rule the consumer never chose, while base's own gate
# stays green: the "CI green, just build broken" shape v0.41.0 already
# produced once. base's own template silences DL3066 inline with its
# reason; upgrade.sh HEALS a consumer's Dockerfile and never overwrites it,
# so the silencing has to be carried there by a migration, exactly as
# DL3006's is.
#
# Only the literal `root` is silenced. DL3066's actual case -- a name the
# host may not resolve -- is real for any other literal user, and
# `USER "${USER}"`, the identity these images ship with, is left alone.

# why: hadolint binds an ignore to the next LINE, so the pragma must sit
# directly above the instruction
@test "migration 5 (hadolint): DL3066 inline ignore before a literal USER root (#946)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS devel-test
USER root
COPY x /y
USER "${USER}"
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}' && _migrate_hadolint_apply '${DF}'"
  assert_success
  # hadolint binds an ignore to the NEXT LINE, so "present in the file" is
  # not the assertion -- "immediately above the instruction" is.
  run grep -A1 -Fx '# hadolint ignore=DL3066' "${DF}"
  assert_success
  assert_line --index 1 'USER root'
}

# why: The real downstream shape already has `# hadolint ignore=DL3002`
# there; inserting between would re-arm it
@test "migration 5 (hadolint): DL3066 extends an existing pragma rather than displacing it (#946)" {
  cat > "${DF}" <<'EOF'
# hadolint ignore=DL3002
USER root
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  # Inserting a second pragma line BETWEEN the two would push DL3002 off its
  # instruction and silently re-arm a rule the consumer had already
  # answered. The real downstream shape (isaac's Dockerfile:38-39) is
  # exactly this one, so the merge path is the common case, not the corner.
  grep -Fxq '# hadolint ignore=DL3002,DL3066' "${DF}"
  [ "$(grep -c 'hadolint ignore=' "${DF}")" = "1" ]
}

# why: The migration pass runs on every upgrade, not once
@test "migration 5 (hadolint): DL3066 idempotent — does not double-insert (#946)" {
  cat > "${DF}" <<'EOF'
# hadolint ignore=DL3066
USER root
EOF
  run bash -c "$(_src); apply_migrations '${DF}'; apply_migrations '${DF}'"
  assert_success
  [ "$(grep -c 'hadolint ignore=DL3066' "${DF}")" = "1" ]
}

# why: The merge path needs its own proof; the insert path's says nothing
# about it
@test "migration 5 (hadolint): DL3066 idempotent when merged into a sibling pragma (#946)" {
  cat > "${DF}" <<'EOF'
# hadolint ignore=DL3002
USER root
EOF
  run bash -c "$(_src); apply_migrations '${DF}'; apply_migrations '${DF}'"
  assert_success
  grep -Fxq '# hadolint ignore=DL3002,DL3066' "${DF}"
}

# why: `root` resolves in every image by definition; any other literal name
# is the case the rule is worth having
@test "migration 5 (hadolint): DL3066 leaves every non-root USER alone (#946)" {
  cat > "${DF}" <<'EOF'
USER "${USER}"
USER someoperator
USER 1000
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  # Silencing DL3066 on a name that is NOT root would switch off the case
  # the rule is worth having, in the file the consumer actually ships.
  ! grep -q 'hadolint ignore=DL3066' "${DF}"
}

# why: Detect and apply must agree about which file is a candidate
@test "migration 5 (hadolint): DL3066 detect fires on an unguarded USER root (#946)" {
  printf 'FROM busybox\nUSER root\n' > "${DF}"
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_success
}

# why: A healed file must stop reporting as needing the migration
@test "migration 5 (hadolint): DL3066 detect is quiet once the pragma is there (#946)" {
  cat > "${DF}" <<'EOF'
FROM busybox
# hadolint ignore=DL3002,DL3066
USER root
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_failure 1
}

# ── DL3046: -u is not always the first flag ─────────────────────────────────
#
# The DL3046 heal matched `useradd` followed IMMEDIATELY by `-u`, which is
# how base's own template writes it. No downstream repo has to: the shape
# actually shipped in the org is
#   useradd -m -s /bin/bash -u "${USER_UID}" -g "${USER_GID}" "${USER_NAME}"
# and the anchored match walks straight past it. The migration then reports
# a patched Dockerfile while DL3046 is still live in it, so the consumer's
# self-lint fails on the first `just build test` after the upgrade -- the
# same end state the missing DL3066 heal produced, reached a different way.
#
# `-l` is inserted directly after the `useradd` token rather than before
# `-u`, so the position of the flag being answered stops mattering.

# why: The shape downstream repos actually ship; the anchored match walked
# straight past it
@test "migration 5 (hadolint): DL3046 adds -l when -u is not the first flag (#946)" {
  cat > "${DF}" <<'EOF'
RUN useradd -m -s /bin/bash -u "${USER_UID}" -g "${USER_GID}" "${USER_NAME}"
EOF
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}' && _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fq 'useradd -l -m -s /bin/bash -u "${USER_UID}"' "${DF}"
}

# why: The flag can already be anywhere in the invocation, not only where
# the migration would put it
@test "migration 5 (hadolint): DL3046 idempotent when -l already sits among the flags (#946)" {
  cat > "${DF}" <<'EOF'
RUN useradd -m -l -s /bin/bash -u "${USER_UID}" "${USER_NAME}"
EOF
  run bash -c "$(_src); apply_migrations '${DF}'; apply_migrations '${DF}'"
  assert_success
  [ "$(grep -co -- '-l' "${DF}")" = "1" ]
}

# why: The conflict-handling branch beside it is a different command;
# rewriting it would corrupt it
@test "migration 5 (hadolint): DL3046 leaves usermod -l alone (#946)" {
  # The conflict-handling branch every downstream Dockerfile carries renames
  # an existing account with `usermod -l`. It is not a useradd, it already
  # has the flag, and rewriting it would corrupt the command.
  cat > "${DF}" <<'EOF'
RUN usermod -l "${USER_NAME}" -d "/home/${USER_NAME}" -m "$(id -nu 1000)"
EOF
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fxq 'RUN usermod -l "${USER_NAME}" -d "/home/${USER_NAME}" -m "$(id -nu 1000)"' "${DF}"
}

# why: A detect blind to the shipped shape logs a patched Dockerfile with
# the finding still live
@test "migration 5 (hadolint): DL3046 detect sees the flags-before--u shape (#946)" {
  printf 'RUN useradd -m -u "${USER_UID}" "${USER_NAME}"\n' > "${DF}"
  run bash -c "$(_src); _migrate_hadolint_detect '${DF}'"
  assert_success
}

# why: A sibling flag after `&&` is not this command's flag; scanning to end
# of line left the finding live
@test "migration 5 (hadolint): DL3046 heals a useradd whose own line also runs usermod -l (#946)" {
  # A sibling `usermod -l` after `&&` sits in the text that follows the
  # `useradd` token, so scanning to end of line reads the useradd as
  # already carrying the flag and the heal never fires -- DL3046 left live
  # in a Dockerfile the migration reports as patched, which is the exact
  # failure the flags-before--u case above was opened for. The scan window
  # is the useradd's OWN command segment, up to the first `&&`, `||`, `;`
  # or `|`.
  cat > "${DF}" <<'EOF'
RUN useradd -m -s /bin/bash -u "${USER_UID}" "${USER_NAME}" && usermod -l "${USER_NAME}" "$(id -nu 1000)"
EOF
  run bash -c "$(_src); _dfm_needs_dl3046 '${DF}'"
  assert_success
  run bash -c "$(_src); _migrate_hadolint_apply '${DF}'; _migrate_hadolint_apply '${DF}'"
  assert_success
  grep -Fq 'useradd -l -m -s /bin/bash -u "${USER_UID}"' "${DF}"
  grep -Fq 'usermod -l "${USER_NAME}"' "${DF}"
}

# ── what the run rewrote: the record its caller stages from ─────────────────
#
# A cross-version upgrade is driven by the CONSUMER'S OWN vendored
# upgrade.sh, and the copy a consumer is sitting on stages a pair of
# filenames hardcoded when it shipped -- v0.41.0's stages the Dockerfile
# only down a branch these migrations never reach, so the file this
# dispatcher had just rewritten was left uncommitted while the same run
# told the user to push. The dispatcher is the only party that knows what
# its migrations actually rewrote, so it keeps the record and the caller
# stages what the record names. A list of filenames in the caller is what
# that replaces: it decays the first time a migration touches one more
# file, which is how the entrypoint arrived and how the next one will.

# why: The caller cannot name the files itself -- it stages what the
# record names, so the record has to name every file the run rewrote
@test "migrated_files names the Dockerfile the run rewrote (#1036)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/lib /lint/lib
COPY .base/config /tmp/config
EOF
  run bash -c "$(_src); apply_migrations '${DF}' >/dev/null 2>&1; migrated_files"
  assert_success
  assert_output "${DF}"
}

# why: The sibling entrypoint is rewritten by migrations of its own, so a
# record that knows only about the Dockerfile leaves it behind
@test "migrated_files names the entrypoint the run rewrote (#1036)" {
  mkdir -p "${TEMP_DIR}/script"
  cat > "${DF}" <<'EOF'
FROM busybox AS devel
COPY --chmod=0755 .base/dist/script/docker/runtime/logging.sh /usr/local/lib/base/logging.sh
EOF
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC1091
source /usr/local/lib/base/_entrypoint_logging.sh
EOF
  run bash -c "$(_src); apply_migrations '${DF}' >/dev/null 2>&1; migrated_files"
  assert_success
  assert_line "${TEMP_DIR}/script/entrypoint.sh"
}

# why: A run that rewrote nothing must hand its caller nothing to stage,
# and the record may not survive into the next run
@test "migrated_files is empty on a second, idempotent run (#1036)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/script/docker/lib /lint/lib
COPY .base/config /tmp/config
EOF
  run bash -c "$(_src); apply_migrations '${DF}' >/dev/null 2>&1; apply_migrations '${DF}' >/dev/null 2>&1; migrated_files"
  assert_success
  assert_output ""
}

# ── the record is closed by the dispatcher, not by house style ──────────────
#
# The first attempt at this guarantee was a grep over the lib: every write
# had to be `sed -i` or `mv` as the first token of its line, carrying a
# marker comment, and a spec failed the suite on anything else. That
# recognises the shapes whoever wrote the grep had in mind and passes on
# every other one -- `sed -E -i`, `sed --in-place`, a write after a `&&`,
# a `cp`, a `>` redirect -- so a migration could rewrite a file the record
# never named while the suite stayed green. Modelling shell syntax in a
# grep is the wrong instrument: the question is not how a migration wrote,
# it is whether the file changed. So the dispatcher answers it directly --
# it compares each file the migration list may write before and after the
# run -- and the tests below drive migrations that write in shapes no grep
# was written for.

# why: A migration is free to write however it likes, so the record has to
# be closed by the dispatcher rather than by every author remembering a
# house-style helper
@test "a raw in-place write no helper made is still reported (#1036)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/lib /lint/lib
EOF
  run bash -c "$(_src)
_migrate_zz_raw_detect() { return 0; }
_migrate_zz_raw_apply() { sed -E -i 's#busybox#alpine#' \"\$1\"; }
_MIGRATIONS+=(zz_raw)
apply_migrations '${DF}' >/dev/null 2>&1
migrated_files"
  assert_success
  assert_output "${DF}"
}

# why: The sibling entrypoint is written by migrations too, so a raw write
# there is the same unstaged rewrite one file over
@test "a raw write to the entrypoint is still reported (#1036)" {
  mkdir -p "${TEMP_DIR}/script"
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/lib /lint/lib
EOF
  cat > "${TEMP_DIR}/script/entrypoint.sh" <<'EOF'
#!/usr/bin/env bash
echo hi
EOF
  run bash -c "$(_src)
_migrate_zz_entry_detect() { return 0; }
_migrate_zz_entry_apply() {
  printf 'rewritten\n' > \"\$(_dfm_entrypoint_path \"\$1\")\"
}
_MIGRATIONS+=(zz_entry)
apply_migrations '${DF}' >/dev/null 2>&1
migrated_files"
  assert_success
  assert_output "${TEMP_DIR}/script/entrypoint.sh"
}

# why: "The dispatcher checks the files itself" must mean their CONTENT --
# a check on mtime would report every file a migration merely opened and
# hand the caller a commit of files nothing changed
@test "a migration that opens a file without changing it reports nothing (#1036)" {
  cat > "${DF}" <<'EOF'
FROM busybox AS lint
COPY .base/dist/script/docker/lib /lint/lib
EOF
  run bash -c "$(_src)
_migrate_zz_touch_detect() { return 0; }
_migrate_zz_touch_apply() { touch \"\$1\"; }
_MIGRATIONS+=(zz_touch)
apply_migrations '${DF}' >/dev/null 2>&1
migrated_files"
  assert_success
  assert_output ""
}

# why: base#1189 -- a run that recognised nothing looked exactly like a
#      run with nothing to do, in both cases by printing nothing at all
@test "apply_migrations reports the exact count, names and rewrite tally (base#1189)" {
  # Asserted as the WHOLE message, not as fragments of it. The match is
  # still `--partial`, because the line arrives inside a log stream the
  # run also writes to; what is pinned is every number and name in one
  # string rather than three independent substrings.
  #
  # The first version checked only that `downstream_to_dist` appeared
  # somewhere and that the count was not zero, and review showed a
  # reporter emitting `99 of 16 matched (downstream_to_dist invented),
  # 99 file(s) rewritten` -- twice -- passed it. Fragments cannot tell a
  # derived number from an invented one.
  #
  # Both COPY lines are the SAME migration: `downstream_to_dist` rewrites
  # every `.base/downstream/` source in one pass. Two lines, one match.
  cat > "${DF}" <<'EOF'
FROM alpine
COPY .base/downstream/script/docker/lib /lint/lib
COPY .base/downstream/script/docker/wrapper /lint/wrapper
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  assert_output --partial \
    "Dockerfile migrations: 1 of 16 matched (downstream_to_dist), 1 file(s) rewritten"
  # Exactly one report per run, on the positive case too.
  assert_equal "$(printf '%s\n' "${output}" | grep -c 'Dockerfile migrations:')" "1"
  # And the rewrite actually happened, so `1 file(s) rewritten` is not a
  # number this arm would accept from a reporter that never looked.
  run grep -c '\.base/dist/' "${DF}"
  assert_output "2"
}

# why: base#1189 -- the zero case is the one that was indistinguishable,
#      and it must still be ONE line rather than sixteen
@test "apply_migrations says zero when nothing matched, in one line (base#1189)" {
  # A Dockerfile in the current shape. Every detector returns false,
  # which is ALSO what an unrecognised tree looks like -- the loop
  # cannot tell them apart, and this line does not pretend to. What it
  # gives the operator is a number to compare against what they
  # expected of this file.
  #
  # One line, not one per migration: a per-detector report would be
  # sixteen lines on every healthy upgrade, which is the noise failure
  # base#1189's own proposal warns about.
  cat > "${DF}" <<'EOF'
FROM alpine
RUN echo hello
EOF
  run bash -c "$(_src); apply_migrations '${DF}'"
  assert_success
  assert_output --partial \
    "Dockerfile migrations: 0 of 16 matched (none), 0 file(s) rewritten"
  assert_equal "$(printf '%s\n' "${output}" | grep -c 'Dockerfile migrations:')" "1"
}

# why: base#1189 -- the numbers have to come from _MIGRATIONS as it ran,
#      or the report is a second list that rots on the seventeenth
@test "apply_migrations derives the total and the names from _MIGRATIONS (base#1189)" {
  # `16` and `downstream_to_dist` are hard-codeable; the two arms above
  # pass a reporter that writes them literally. This one replaces
  # _MIGRATIONS with a list the test owns, so a literal total or a
  # literal name is wrong by construction.
  #
  # Two entries, one of which matches, and NEITHER is a real migration
  # name -- so a reporter echoing anything it knows about the shipped
  # list cannot produce this line.
  cat > "${DF}" <<'EOF'
FROM alpine
RUN echo marker_alpha
EOF
  run bash -c "$(_src)
    _migrate_alpha_detect() { grep -q marker_alpha \"\$1\"; }
    _migrate_alpha_apply()  { :; }
    _migrate_beta_detect()  { return 1; }
    _migrate_beta_apply()   { :; }
    _MIGRATIONS=( alpha beta )
    apply_migrations '${DF}'"
  assert_success
  # Detected and deliberately changed NOTHING: `matched` is 1 and
  # `rewritten` is 0. That pair is the real shape of the warn-only
  # migrations in the shipped list (entrypoint_orchestrator,
  # bringup_residue, both ending "Nothing was changed here"), and it is
  # why the word is `matched` rather than `applied`.
  assert_output --partial \
    "Dockerfile migrations: 1 of 2 matched (alpha), 0 file(s) rewritten"
  assert_equal "$(printf '%s\n' "${output}" | grep -c 'Dockerfile migrations:')" "1"
}

# why: base#1189 -- the gate asked for a QUIET=1 arm; there is no QUIET
#      on this path, and saying so beats writing a vacuous one
@test "no QUIET reader exists on the migration path, so the report has no quiet mode (base#1189)" {
  # This arm does NOT exercise apply_migrations, and is green on the
  # tree before this change as well. It is here because base#1189's
  # gate asked that `QUIET=1` gain no new line, and the premise is
  # false: QUIET is read in exactly two places under dist/script --
  # `wrapper/build.sh:493` and `wrapper/run.sh:501` -- and both guard
  # `_print_config_summary`. Neither `upgrade.sh` (which calls the
  # dispatcher at :644), nor `init.sh` (:1311), nor
  # dockerfile_migrate.sh mentions it.
  #
  # An arm that set QUIET=1 and asserted the line survives would pass
  # for that reason rather than for any behaviour. So this asserts the
  # premise: when a QUIET reader appears in either directory, this
  # fails and whoever added it has to decide what the report does under
  # it. The gate's real concern -- noise on the normal path -- is arm 2.
  #
  # `grep -rl` with the status checked, not just the output: an
  # unreadable path or a bad pattern exits 2 with no stdout, which an
  # output-only assertion would read as "clean".
  run grep -rl 'QUIET' /source/dist/script/base/ /source/dist/script/docker/lib/
  assert_equal "${status}" "1"
  assert_output ""
}

# ── log event bodies name what happened (base#1364) ─────────────────────────
# Every migration notice used to carry the body `upgrade_started`, so a
# JSON log reader filtering on the event could not tell a patch from a skip
# from an advisory warning. `upgrade_started` belongs to the one line that
# announces the upgrade (upgrade.sh); a migration line names its own event.

# _json_bodies <output>
#   Print the body of every JSON log record in <output>, one per line.
_json_bodies() {
  printf '%s\n' "$1" | grep -o '"body":"[^"]*"' | sed 's/^"body":"//; s/"$//'
}

# _json_record <output> <fixed-text>
#   Print the one JSON log record in <output> whose display carries
#   <fixed-text>; fails when there is none.
_json_record() {
  printf '%s\n' "$1" | grep -F -- "$2"
}

# why: The skip line is the first one every consumer without a Dockerfile
# sees; under JSON it has to say "skipped" at INFO, not "started" -- and not
# any other registered body either, which a mere absence check would allow
@test "apply_migrations: the no-Dockerfile skip logs INFO dockerfile_migration_skipped (base#1364)" {
  run bash -c "export LOG_FORMAT=json; $(_src); apply_migrations '${TEMP_DIR}/nope'"
  assert_success
  local _out="${output}" _line
  _line="$(_json_record "${_out}" 'skip migrations')"
  [ -n "${_line}" ]
  [[ "${_line}" == *'"severity_text":"INFO"'* ]]
  [[ "${_line}" == *'"body":"dockerfile_migration_skipped"'* ]]
  run grep -Fx 'upgrade_started' <<< "$(_json_bodies "${_out}")"
  assert_failure
}

# why: A patch line records a rewrite on disk; a log query for what an
# upgrade changed needs an event that says so, at INFO
@test "apply_migrations: a 'Dockerfile patched' line logs INFO dockerfile_patched (base#1364)" {
  cat > "${DF}" <<'EOT'
FROM busybox AS lint
COPY .base/downstream/script/docker/lib /lint/lib
EOT
  run bash -c "export LOG_FORMAT=json; $(_src); apply_migrations '${DF}'"
  assert_success
  assert_output --partial 'Dockerfile patched'
  local _line
  _line="$(_json_record "${output}" 'Dockerfile patched')"
  [ -n "${_line}" ]
  [[ "${_line}" == *'"severity_text":"INFO"'* ]]
  [[ "${_line}" == *'"body":"dockerfile_patched"'* ]]
}

# why: A WARN-severity advisory carrying an INFO-style "started" body is the
# mismatch the issue reports. The body has to name the advisory: a WARN
# that changed nothing logged as, say, upgrade_completed would be the same
# mismatch with a different word
@test "migration (entrypoint-orchestrator): the WARN notice logs dockerfile_entrypoint_advisory (base#1364)" {
  _write_old_model_repo
  run bash -c "export LOG_FORMAT=json; $(_src); _migrate_entrypoint_orchestrator_apply '${DF}' 2>&1"
  assert_success
  local _line
  _line="$(_json_record "${output}" 'Nothing was changed here')"
  [ -n "${_line}" ]
  [[ "${_line}" == *'"severity_text":"WARN"'* ]]
  [[ "${_line}" == *'"body":"dockerfile_entrypoint_advisory"'* ]]
}

# why: The three runtime arms above sample the lib; this pins the rest of
# its log calls, none of which announces the upgrade
@test "dockerfile_migrate.sh: no log call uses the upgrade_started body (base#1364)" {
  run grep -n 'upgrade_started' "${LIB}/dockerfile_migrate.sh"
  assert_failure
  assert_output ""
}

_smoke_bytes() {
  local _text="$1"
  _text="${_text//@cut/${_old%ke}\\$'\n'ke}"
  _text="${_text//@old/${_old}}"
  _text="${_text//@new/${_new}}"
  printf '%s' "${_text//$'\n'/${_eol}}"
}

_check_smoke_copy() {
  local _input="$1" _expected="${2:-$1}" _mode="${3:-rewrite}"
  local _engines _engine _mig _old _new _eol _pass _path="${PATH}"
  _engines="$(_awk_engines)" || fail "${_engines}"
  while IFS= read -r _engine; do
    PATH="${_path}"
    _use_awk "${_engine}"
    for _mig in repo_smoke_copy smoke_copy; do
      _old=test/smoke _new=test/bats/smoke
      if [[ "${_mig}" == smoke_copy ]]; then
        _old=.base/test/smoke _new=.base/dist/test/bats/smoke
      fi
      mkdir -p "${TEMP_DIR}/${_new}"/{shared,build}
      touch "${TEMP_DIR}/${_new}/shared/"{a,b}.bats
      if [[ "${3:-}" == gap ]]; then
        _expected="$2" _mode=warn
        if [[ "${_mig}" == repo_smoke_copy ]]; then
          _expected="$1"
        fi
      fi
      if [[ "${3:-}" == protect ]]; then
        _expected="$2" _mode=rewrite
        if [[ "${_mig}" == repo_smoke_copy ]]; then
          _expected="$1" _mode=warn
        fi
      fi
      for _eol in $'\n' $'\r\n' $'\r\r\n'; do
        _smoke_bytes "${_input}" > "${DF}"
        _smoke_bytes "${_expected}" > "${DF}.want"
        for _pass in 1 2; do
          run bash -c "$(_src); _migrate_${_mig}_detect '${DF}'"
          if [[ "${_mode}" == warn || ( "${_pass}" == 1 && "${_input}" != "${_expected}" ) ]]; then
            assert_success
          else
            assert_failure 1
          fi
          run bash -c "export LOG_FORMAT=json; $(_src); _migrate_${_mig}_apply '${DF}'"
          assert_success
          if [[ "${_mode}" == code ]]; then
            grep -q '^# end' "${DF}"
            sed '/^#/d' "${DF}" | diff -u "${DF}.want" -
          else
            diff -u "${DF}.want" "${DF}"
          fi
          if [[ "${_mode}" == warn ]]; then
            assert_output --partial '"severity_text":"WARN"'
          elif [[ "${_pass}" == 2 || "${_input}" == "${_expected}" ]]; then
            assert_output ""
          else
            refute_output --partial '"severity_text":"WARN"'
          fi
        done
      done
    done
  done <<< "${_engines}"
  PATH="${_path}"
}

@test "smoke COPY ignores directory and file destinations (#3129)" {
  _check_smoke_copy $'COPY payload @old/\n'
  _check_smoke_copy $'COPY payload @old/a.bats\n'
  _check_smoke_copy $'COPY payload \\\n  @old/\n'
  _check_smoke_copy $'COPY payload \\\n  @old/a.bats\n'
}

@test "smoke COPY reroots only the source directory (#3129)" {
  _check_smoke_copy $'COPY @old/ @old/\n' $'COPY @new/shared/ @old/\n'
}

@test "smoke COPY preserves a matching file destination (#3129)" {
  _check_smoke_copy $'COPY @old/a.bats @old/a.bats\n' $'COPY @new/shared/a.bats @old/a.bats\n'
}

@test "smoke COPY never invents a stage file for a shared source (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/a.bats @old/\n' $'FROM alpine AS build\nCOPY @new/shared/a.bats @old/\n'
  _check_smoke_copy $'COPY @old/a.bats @old/\n' $'COPY @new/shared/a.bats @old/\n'
}

@test "smoke COPY controls retain ordinary options comments and missing files (#3129)" {
  _check_smoke_copy $'COPY @old/ /out/\n' $'COPY @new/shared/ /out/\n'
  _check_smoke_copy $'COPY --chown=1 @old/ /out/\n' $'COPY --chown=1 @new/shared/ /out/\n'
  _check_smoke_copy $'COPY @old/a.bats \\\n# note \\\n  /a\n' $'COPY @new/shared/a.bats \\\n# note \\\n  /a\n'
  _check_smoke_copy $'COPY @old/missing /a\n' '' warn
}

@test "smoke COPY skips from with other options and continuations (#3129)" {
  _check_smoke_copy $'COPY --from=other @old/ /out/\n'
  _check_smoke_copy $'COPY --from=other @old/a.bats /out/\n'
  _check_smoke_copy $'COPY --from=other \\\n  @old/ /out/\n'
  _check_smoke_copy $'COPY --from=other \\\n  @old/a.bats /out/\n'
  _check_smoke_copy $'COPY --chown=1 --from=other @old/ /out/\n'
  _check_smoke_copy $'COPY --chown=1 --from=other @old/a.bats /out/\n'
  _check_smoke_copy $'COPY --chown=1 --from=other \\\n  @old/ /out/\n'
  _check_smoke_copy $'COPY --chown=1 --from=other \\\n  @old/a.bats /out/\n'
}

@test "smoke COPY after a comment ending in backslash is rewritten (#3129)" {
  _check_smoke_copy $'# note \\\nCOPY @old/a.bats /a\nCOPY @old/b.bats /b\n' $'# note \\\nCOPY @new/shared/a.bats /a\nCOPY @new/shared/b.bats /b\n'
}

@test "smoke COPY uses the stage after a trailing comment backslash (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\n# note \\\nFROM scratch AS final\nCOPY @old/ /out/\n' $'FROM alpine AS build\n# note \\\nFROM scratch AS final\nCOPY @new/shared/ /out/\n'
}

@test "smoke COPY continues past a comment before its source (#3129)" {
  _check_smoke_copy $'COPY \\\n# note\n  @old/a.bats /a\n' $'COPY \\\n# note\n  @new/shared/a.bats /a\n'
}

@test "smoke COPY keeps both stage destinations after an inline comment line (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\n# note\n  /out/\n' $'FROM alpine AS build\nCOPY @new/shared/ \\\n# note\n  /out/\nCOPY @new/build/ \\\n# note\n  /out/\n'
}

@test "smoke COPY preserves comments between files (#3129)" {
  _check_smoke_copy $'COPY @old/a.bats \\\n# @old/a.bats\n  @old/b.bats /out/\n' $'COPY @new/shared/a.bats \\\n# @old/a.bats\n  @new/shared/b.bats /out/\n'
}

@test "smoke COPY sees a source after a comment ending in backslash (#3129)" {
  _check_smoke_copy $'COPY \\\n# note \\\n  @old/a.bats /a\n' $'COPY \\\n# note \\\n  @new/shared/a.bats /a\n'
}

@test "smoke COPY warns and preserves blank lines before the source (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY \\\n\n  @old/ /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY \\\n\n  @old/ /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY \\\n  \n  @old/ /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY \\\n  \n  @old/ /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY \\\n\t\n  @old/ /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY \\\n\t\n  @old/ /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY \\\n\r\n  @old/ /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY \\\n\r\n  @old/ /out/\nCOPY @new/shared/a.bats /a\n' gap
}

@test "smoke COPY warns and preserves blank lines after the source (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\n\n  /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY @old/ \\\n\n  /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\n  \n  /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY @old/ \\\n  \n  /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\n\t\n  /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY @old/ \\\n\t\n  /out/\nCOPY @new/shared/a.bats /a\n' gap
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\n\r\n  /out/\nCOPY @old/a.bats /a\n' $'FROM alpine AS build\nCOPY @old/ \\\n\r\n  /out/\nCOPY @new/shared/a.bats /a\n' gap
}

@test "smoke COPY preserves repeated CR and expands the build stage (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ /out/\n' $'FROM alpine AS build\nCOPY @new/shared/ /out/\nCOPY @new/build/ /out/\n'
}

@test "smoke COPY changes only listed sources when the destination matches (#3129)" {
  _check_smoke_copy $'COPY @old/a.bats @old/b.bats @old/\n' $'COPY @new/shared/a.bats @new/shared/b.bats @old/\n'
  _check_smoke_copy $'COPY @old/a.bats \\\n  @old/b.bats \\\n  @old/\n' $'COPY @new/shared/a.bats \\\n  @new/shared/b.bats \\\n  @old/\n'
  _check_smoke_copy $'COPY @old/ \\\n  @old/\n' $'COPY @new/shared/ \\\n  @old/\n'
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ @old/\n' $'FROM alpine AS build\nCOPY @new/shared/ @old/\nCOPY @new/build/ @old/\n'
  _check_smoke_copy $'COPY payload @old\n'
}

@test "smoke COPY ignores gaps when only from or the destination matches (#3129)" {
  _check_smoke_copy $'COPY --from=other @old/ \\\n\n  /out/\n'
  _check_smoke_copy $'COPY --from=other @old/ \\\n# note\n  /out/\n'
  _check_smoke_copy $'COPY --chown=1 \\\n  --from=other \\\n  @old/ /out/\n'
  _check_smoke_copy $'COPY --from=other \\\n\n  @old/ /out/\n'
  _check_smoke_copy $'COPY --from=other \\\n# note\n  @old/ /out/\n'
  _check_smoke_copy $'COPY payload \\\n\n  @old/\n'
  _check_smoke_copy $'COPY payload \\\n# note\n  @old/\n'
}

@test "smoke COPY never reads paths or options from comments (#3129)" {
  _check_smoke_copy $'COPY \\\n# @old/ stays\n  @old/ /out/\n' $'COPY \\\n# @old/ stays\n  @new/shared/ /out/\n'
  _check_smoke_copy $'COPY \\\n  # @old/ stays \\\n  @old/ /out/\n' $'COPY \\\n  # @old/ stays \\\n  @new/shared/ /out/\n'
  _check_smoke_copy $'COPY \\\n# --from=other\n  @old/a.bats /a\n' $'COPY \\\n# --from=other\n  @new/shared/a.bats /a\n'
  _check_smoke_copy $' \t# note \\\nCOPY @old/a.bats /a\n' $' \t# note \\\nCOPY @new/shared/a.bats /a\n'
}

@test "smoke COPY detects and warns when its only old source has a blank continuation (#3129)" {
  _check_smoke_copy $'COPY \\\n\n  @old/ /out/\n' '' warn
  _check_smoke_copy $'COPY @old/ \\\n\n  /out/\n' '' warn
  _check_smoke_copy $'COPY @old/a.bats \\\n\n  @old/b.bats /out/\n' '' warn
  _check_smoke_copy $'COPY @old/a.bats \\\n# note\n\n  /a\n' '' warn
}

@test "smoke COPY preserves each ending when CR counts differ (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\r\r\nCOPY @old/ \\\n  /out/\r\n' $'FROM alpine AS build\r\r\nCOPY @new/shared/ \\\n  /out/\r\nCOPY @new/build/ \\\n  /out/\r\n'
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ \\\r\r\n  /out/\n' $'FROM alpine AS build\nCOPY @new/shared/ \\\r\r\n  /out/\nCOPY @new/build/ \\\r\r\n  /out/\n'
}

@test "explicit COPY detection still stops at comments and blank continuations (#3129)" {
  local _gap
  for _gap in '# note' ''; do
    printf 'COPY .base/script/docker/_lib.sh \\\n%s\n  /lint/\n' "${_gap}" > "${DF}"
    run bash -c "$(_src); _migrate_explicit_copy_detect '${DF}'"
    assert_failure 1
  done
  printf '# note \\\nCOPY .base/script/docker/_lib.sh /lint/\n' > "${DF}"
  run bash -c "$(_src); _migrate_explicit_copy_detect '${DF}'"
  assert_success
}

@test "smoke COPY handles a final backslash (#3129)" {
  _check_smoke_copy $'COPY @old/a.bats /a\\\n' $'COPY @new/shared/a.bats /a\\\n'
  _check_smoke_copy $'COPY @old/a.bats /a\\\n# end\n' $'COPY @new/shared/a.bats /a\\\n# end\n'
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ /out/\\\n' $'FROM alpine AS build\nCOPY @new/shared/ /out/\nCOPY @new/build/ /out/\\\n'
  _check_smoke_copy $'COPY @old/a.bats /a\\\n\n' '' warn
}

@test "smoke COPY recognizes a leading bracket glob (#3129)" {
  _check_smoke_copy $'COPY [x-z]*.txt @old/a.bats /out/\n' $'COPY [x-z]*.txt @new/shared/a.bats /out/\n'
  _check_smoke_copy $'COPY [x-z]*.txt @old/\n'
}

@test "smoke COPY preserves form feed and vertical tab (#3129)" {
  _check_smoke_copy $'COPY\f@old/a.bats\f/a\n' $'COPY\f@new/shared/a.bats\f/a\n'
  _check_smoke_copy $'COPY\v@old/a.bats\v/a\n' $'COPY\v@new/shared/a.bats\v/a\n'
}

@test "smoke COPY joins split arguments before matching (#3129)" {
  _check_smoke_copy $'COPY @old/a.bats\\\n.old /out/\n' '' warn
  _check_smoke_copy $'COPY payload @old/a.bats\\\n.old\n'
  _check_smoke_copy $'COPY --fr\\\nom=other @old/a.bats /out/\n'
}

@test "smoke COPY requires uppercase COPY to trigger migration (#3129)" {
  _check_smoke_copy $'copy @old/a.bats /a\n'
  _check_smoke_copy $'COPY @old/b.bats /b\ncopy @old/a.bats /a\n' $'COPY @new/shared/b.bats /b\ncopy @new/shared/a.bats /a\n'
}

@test "smoke COPY protects mixed repo references but migrates base sources (#3129)" {
  local _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _other
  for _other in 'COPY ["@old/a.bats", "/b"]' 'ADD @old/ /b/' 'ONBUILD COPY @old/ /b/' 'RUN --mount=type=bind,source=@old,target=/b true'; do
    _check_smoke_copy "${_copy}${_other}" "${_copy/@old/@new/shared}${_other}" protect
  done
}

@test "smoke COPY retains missing newline and rewrites directory plus file (#3129)" {
  _check_smoke_copy 'COPY @old/a.bats /a' 'COPY @new/shared/a.bats /a'
  _check_smoke_copy $'COPY @old/ @old/a.bats /out/\n' $'COPY @new/shared/ @new/shared/a.bats /out/\n'
  _check_smoke_copy $'RUN echo \\\n\nCOPY @old/a.bats /a\n'
}

@test "smoke COPY completes both stage copies at a final backslash (#3129)" {
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ /out/\\\n# end\n' $'FROM alpine AS build\nCOPY @new/shared/ /out/\nCOPY @new/build/ /out/\\\n' code
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/ /out/\\' $'FROM alpine AS build\nCOPY @new/shared/ /out/\nCOPY @new/build/ /out/\\'
}

@test "smoke COPY requires both JSON delimiters to treat a bracket as JSON (#3129)" {
  _check_smoke_copy $'COPY ["x-z"]*.txt @old/a.bats /out/\n' $'COPY ["x-z"]*.txt @new/shared/a.bats /out/\n'
  _check_smoke_copy $'COPY [x-z]*.txt @old/a.bats /out/[x]\n' $'COPY [x-z]*.txt @new/shared/a.bats /out/[x]\n'
}

@test "smoke COPY treats form feed and vertical tab as whitespace around stages and gaps (#3129)" {
  _check_smoke_copy $'FROM alpine\fAS\vbuild\nCOPY\f@old/\v/out/\n' $'FROM alpine\fAS\vbuild\nCOPY\f@new/shared/\v/out/\nCOPY\f@new/build/\v/out/\n'
  _check_smoke_copy $'COPY \\\n\f# note\n  @old/a.bats /a\n' $'COPY \\\n\f# note\n  @new/shared/a.bats /a\n'
  _check_smoke_copy $'COPY @old/a.bats \\\n\v\n  /a\n' '' warn
}

@test "smoke COPY warns when its retired path itself is split (#3129)" {
  _check_smoke_copy $'COPY @cut/a.bats /out/\n' '' warn
  _check_smoke_copy $'COPY @old/a.bats\\\n# note\n.old /out/\n' '' warn
}

@test "smoke COPY protects other references from both comment placements (#3129)" {
  local _copy=$'# note \\\nCOPY @old/a.bats /a\n' _inner=$'COPY \\\n# note\n  @old/a.bats /a\n'
  local _json='COPY ["@old/a.bats", "/b"]' _quoted='COPY "@old/a.bats" /b'
  _check_smoke_copy "${_copy}${_json}" "${_copy/@old/@new/shared}${_json}" protect
  _check_smoke_copy "${_inner}${_quoted}" "${_inner/@old/@new/shared}${_quoted}" protect
}

@test "smoke COPY keeps rewriting sources that already triggered migration (#3129)" {
  local _copy _json=$'COPY ["@old/a.bats", "/b"]\n' _other
  _check_smoke_copy $'COPY @old/a.bats\\\n  /a\n' $'COPY @new/shared/a.bats\\\n  /a\n'
  _check_smoke_copy $'COPY @old/a.bats /out/\\\nx\n' $'COPY @new/shared/a.bats /out/\\\nx\n'
  for _other in $'COPY payload @old/\n' $'COPY --from=other @old/ /b/\n'; do
    _check_smoke_copy "${_other}"$'copy @old/a.bats /a\n' "${_other}"$'copy @new/shared/a.bats /a\n'
  done
  for _other in $'COPY payload @old/\n' $'COPY --from=other @old/ /b/\n' ''; do
    _copy=$'COPY @old/a.bats \\\n# note\n  /a\n'
    [[ -z "${_other}" ]] || _copy=$'COPY \\\n# note\n  @old/a.bats /a\n'
    _check_smoke_copy "${_other}${_json}${_copy}" "${_other}${_json}${_copy/@old/@new/shared}"
  done
}

@test "smoke COPY stops parsing flags at the option terminator (#3129)" {
  _check_smoke_copy $'COPY -- --from=other @old/ /out/\n' $'COPY -- --from=other @new/shared/ /out/\n'
}

@test "smoke COPY respects from after a quoted option (#3129)" {
  _check_smoke_copy $'COPY --exclude="a b" --from=other @old/ /out/\n'
}

_check_local_aliases() {
  local _prefix _ref _line _copy=$'COPY \\\n# note\n  @old/a.bats @old/b.bats /out/\n'
  local -a _refs=(
    'COPY "@path/a.bats" /b'
    'COPY ["@path/a.bats", "/b"]'
    'ADD @path/a.bats /b'
    'ONBUILD COPY @path/a.bats /b'
    'RUN --mount=type=bind,source=@path,target=/mnt true'
  )
  for _prefix in "$@"; do
    for _ref in "${_refs[@]}"; do
      _line="${_ref/@path/$_prefix}"
      case "$_prefix" in
        ./test/smoke|/test/smoke|test/smoke)
          _check_smoke_copy "$_copy$_line" "${_copy//@old/@new/shared}$_line" protect
          ;;
        *)
          _check_smoke_copy "$_copy$_line" "${_copy//@old/@new/shared}$_line"
          ;;
      esac
    done
  done
}

@test "smoke COPY guards local aliases beside newly recognized sources (#3129)" {
  _check_local_aliases ./test/smoke
}

@test "smoke COPY guards local aliases beside newly recognized sources under /test/smoke (#3129)" {
  _check_local_aliases /test/smoke
}

@test "smoke COPY guards local aliases beside newly recognized sources under test/smoke (#3129)" {
  _check_local_aliases test/smoke
}

@test "smoke COPY guards local aliases beside newly recognized sources under .base/test/smoke (#3129)" {
  _check_local_aliases .base/test/smoke
}

@test "smoke COPY guards local aliases beside newly recognized sources under xbase/test/smoke (#3129)" {
  _check_local_aliases xbase/test/smoke
}

@test "smoke COPY guards local aliases beside newly recognized sources under test/smoke_helpers (#3129)" {
  _check_local_aliases test/smoke_helpers
}

@test "smoke COPY checks blank continuations after a valid source (#3129)" {
  local _copy=$'COPY @old/a.bats /a\n' _tail
  local _new=$'COPY @new/shared/a.bats /a\n'
  for _tail in $'COPY payload \\\n\n  @old/\n' $'COPY --from=other \\\n\n  @old/ /b/\n'; do
    _check_smoke_copy "$_copy$_tail" "$_new$_tail"
  done
  _tail=$'COPY @old/b.bats \\\n\n  /b\n'
  _check_smoke_copy "$_copy$_tail" "$_new$_tail" gap
}

@test "smoke COPY reads each quoted option value as one word (#3129)" {
  _check_smoke_copy $'COPY --exclude="a --from=other" @old/ /out/\n' $'COPY --exclude="a --from=other" @new/shared/ /out/\n'
  _check_smoke_copy $'COPY --exclude=\'a b\' --from=other @old/ /out/\n'
}

@test "smoke COPY guards unquoted and alternate alias instructions (#3129)" {
  local _ref _copy=$'# note \\\nCOPY @old/a.bats /a\n'
  for _ref in 'COPY ./test/smoke/ /b/' 'COPY /test/smoke/a.bats /b' 'copy ./test/smoke/ /b/' \
    'ADD ["./test/smoke/a.bats", "/b"]' 'ONBUILD ADD /test/smoke/ /b/' \
    $'RUN --mount=type=bind,target=/mnt,src=./test/smoke \\\n  true'; do
    _check_smoke_copy "${_copy}${_ref}" "${_copy/@old/@new/shared}${_ref}" protect
  done
}

@test "smoke COPY ignores container paths and other stages beside new sources (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /test/smoke/\n'
  for _ref in 'RUN bats /test/smoke' 'COPY payload /test/smoke/' 'ADD payload /test/smoke/' \
    'RUN --mount=type=bind,source=payload,target=/test/smoke true' 'COPY --from=other ./test/smoke/ /b/'; do
    _check_smoke_copy "${_copy}${_ref}" "${_copy/@old/@new/shared}${_ref}"
  done
  _check_smoke_copy $'COPY --exclude="a b" @old/a.bats /a\n' $'COPY --exclude="a b" @new/shared/a.bats /a\n'
  _check_smoke_copy $'COPY it\'s.txt @old/a.bats /out/\n' $'COPY it\'s.txt @new/shared/a.bats /out/\n'
}

@test "smoke COPY normalizes ././test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY "././test/smoke/a.bats" /b\n'
    $'COPY ["././test/smoke/a.bats", "/b"]\n'
    $'ADD ././test/smoke/ /b/\n'
    $'ONBUILD COPY ././test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=././test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY normalizes //test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY "//test/smoke/a.bats" /b\n'
    $'COPY ["//test/smoke/a.bats", "/b"]\n'
    $'ADD //test/smoke/ /b/\n'
    $'ONBUILD COPY //test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=//test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY normalizes test/./smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY "test/./smoke/a.bats" /b\n'
    $'COPY ["test/./smoke/a.bats", "/b"]\n'
    $'ADD test/./smoke/ /b/\n'
    $'ONBUILD COPY test/./smoke/ /b/\n'
    $'RUN --mount=type=bind,source=test/./smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY normalizes ./test/../test/smoke (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY "./test/../test/smoke/a.bats" /b\n'
    $'COPY ["./test/../test/smoke/a.bats", "/b"]\n'
    $'ADD ./test/../test/smoke/ /b/\n'
    $'ONBUILD COPY ./test/../test/smoke/ /b/\n'
    $'RUN --mount=type=bind,source=./test/../test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY unescapes local paths (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'ADD test//smoke/ /b/\n'
    $'COPY test/smo\\ke/a.bats /b\n'
    $'ADD \'test/./smoke\' /b/\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY keeps distinct normalized paths (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'ADD ././xbase/test/smoke /b/\n'
    $'COPY test/./smoke_helpers /b/\n'
    $'RUN --mount=source=.base//test/smoke,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke COPY resolves parent segments before comparing (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  _check_smoke_copy "$_copy"$'ADD ../test/smoke/ /b/\n' "$_new"$'ADD ../test/smoke/ /b/\n' protect
  local -a _refs=(
    $'ADD test/smoke/../fixtures /b/\n'
    $'COPY ["test/smoke/../fixtures/x", "/b"]\n'
    $'RUN --mount=type=bind,source=test/smoke/../fixtures,target=/m true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke COPY reads quoted and mixed case mount fields (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount=type=bind,"source=test/smoke",target=/t true\n'
    $'RUN --mount=type=bind,target="/with space",source=test/smoke true\n'
    $'RUN --mount=type=bind,Source=test/smoke,target=/t true\n'
    $'RUN --mount=type=bind,SRC=test/smoke,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY excludes mounts from other stages (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount=type=bind,source=test/smoke,from=other,target=/t true\n'
    $'RUN --mount=From=other,"source=test/smoke",target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke COPY reads whole quoted mounts and options after spaces (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'RUN --mount="source=test/smoke,type=bind,target=/t" true\n'
    $'RUN --mount=type=cache,target="/a b" --mount=type=bind,source=test/smoke,target=/t true\n'
    $'ONBUILD RUN --mount=type=bind,target="/a b",source=test/smoke true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
  _ref=$'RUN --mount=type=bind,target="/a b",source=test/smoke,from=other true\n'
  _check_smoke_copy "$_copy$_ref" "$_new$_ref"
}

@test "smoke COPY guards variable sources (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY $DIR/a.bats /b\n'
    $'ADD ${DIR} /b\n'
    $'ONBUILD COPY test/$SUB /b\n'
    $'RUN --mount=source=$DIR,target=/t true\n'
    $'COPY ["$DIR/a.bats", "/b"]\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY guards early glob components (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY test/smo*/a.bats /b\n'
    $'ADD */smoke /b/\n'
    $'ONBUILD COPY te?t/smoke /b/\n'
    $'RUN --mount=source=test/[st]moke,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY guards backtick escape (#3129)" {
  _check_smoke_copy $'# escape=`\nCOPY \\\n# note\n  @old/a.bats /a\n' $'# escape=`\nCOPY \\\n# note\n  @new/shared/a.bats /a\n' protect
}

@test "smoke COPY guards unknown sources within new and JSON copies (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  for _ref in $'$DIR/x' 'te*/x'; do
    _check_smoke_copy $'COPY \\\n# note\n  '"$_ref"$' @old/a.bats /out/\n' $'COPY \\\n# note\n  '"$_ref"$' @new/shared/a.bats /out/\n' protect
  done
  for _ref in $'ADD ["test/smo*/a.bats", "/b"]\n' $'ADD ././test/smo*/a.bats /b/\n'; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
  done
}

@test "smoke COPY guards each spelling of the backtick directive (#3129)" {
  local _head _copy=$'# note \\\nCOPY @old/a.bats /a\n' _new=$'# note \\\nCOPY @new/shared/a.bats /a\n'
  for _head in $'# escape=`\n' $'#ESCAPE = `\n' $'# syntax=docker/dockerfile:1\n# escape=`\n'; do
    _check_smoke_copy "$_head$_copy" "$_head$_new" protect
  done
}

@test "smoke COPY ignores variables and globs outside local sources (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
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
    _check_smoke_copy "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke COPY ignores escape comments after the directives (#3129)" {
  local _head
  for _head in $'# note\n# escape=`\n' $'FROM alpine\n# escape=`\n'; do
    _check_smoke_copy "$_head"$'COPY \\\n# note\n  @old/a.bats /a\n' "$_head"$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  done
}

@test "smoke COPY still rewrites known sources beside unknown ones (#3129)" {
  local _ref
  for _ref in $'COPY $DIR/x /b\n' $'ADD test/smo*/a.bats /b\n' $'ADD ././test/smoke/ /b/\n'; do
    _check_smoke_copy $'COPY @old/a.bats /a\n'"$_ref" $'COPY @new/shared/a.bats /a\n'"$_ref"
  done
  _check_smoke_copy $'# escape=`\nCOPY @old/a.bats /a\n' $'# escape=`\nCOPY @new/shared/a.bats /a\n'
  _ref=$'COPY \\\n# note\n  @old/*.bats /g/\n'
  _check_smoke_copy $'COPY @old/a.bats /a\n'"$_ref" $'COPY @new/shared/a.bats /a\n'"$_ref" warn
}

@test "smoke COPY allows unrelated patterns and remote variables (#3129)" {
  local _ref _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local -a _refs=(
    $'COPY *.txt /b/\n'
    $'ADD conf/app/*.conf /b/\n'
    $'COPY --from=other $DIR /b\n'
    $'RUN --mount=from=other,source=$DIR,target=/t true\n'
  )
  for _ref in "${_refs[@]}"; do
    _check_smoke_copy "$_copy$_ref" "$_new$_ref"
  done
}

@test "smoke COPY allows default escape (#3129)" {
  _check_smoke_copy $'# escape=\\\nCOPY \\\n# note\n  @old/a.bats /a\n' $'# escape=\\\nCOPY \\\n# note\n  @new/shared/a.bats /a\n'
}

@test "smoke COPY guards unrewritable continued sources (#3129)" {
  local _src _input
  for _src in $'@old/*.bats' $'@old/a.ba\\\nts' $'@old/b.bats @old/a.ba\\\nts'; do
    _input=$'COPY \\\n# note\n  '"$_src"$' /out/\n'
    _check_smoke_copy "$_input" "$_input" warn
  done
  _input=$'COPY \\\n# note\n  @old/b.bats @old/*.bats /out/\n'
  _check_smoke_copy "$_input" "${_input/@old/@new/shared}" gap
}

@test "smoke COPY guards missing and nested sources beside rewritable ones (#3129)" {
  local _src _copy=$'# note \\\nCOPY @old/a.bats /a\n' _new=$'# note \\\nCOPY @new/shared/a.bats /a\n' _tail
  for _src in @old/missing.bats @old/sub/; do
    _check_smoke_copy $'COPY \\\n# note\n  @old/a.bats '"$_src"$' /out/\n' $'COPY \\\n# note\n  @new/shared/a.bats '"$_src"$' /out/\n' gap
  done
  _tail=$'COPY \\\n# note\n  @old/*.bats /g/\n'
  _check_smoke_copy "$_copy$_tail" "$_new$_tail" gap
}

@test "smoke COPY rewrites continued explicit file lists (#3129)" {
  _check_smoke_copy $'COPY \\\n# note\n  @old/a.bats @old/b.bats /out/\n' $'COPY \\\n# note\n  @new/shared/a.bats @new/shared/b.bats /out/\n'
}

@test "smoke COPY ignores heredoc only sources (#3129)" {
  _check_smoke_copy $'RUN <<EOF\nCOPY @old/a.bats /a\nEOF\n'
}

@test "smoke COPY preserves RUN heredoc bodies (#3129)" {
  local _head _block
  for _head in $'RUN <<EOF' $'RUN <<-EOF' $'RUN <<\'EOF\''; do
    _block="$_head"$'\nCOPY @old/a.bats /a\n'
    if [[ "$_head" == *'<<-'* ]]; then
      _block+=$'\t'
    fi
    _block+=$'EOF\n'
    _check_smoke_copy "$_block"$'COPY @old/b.bats /b\n' "$_block"$'COPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY preserves file heredoc bodies (#3129)" {
  local _head _block
  for _head in $'COPY <<"EOF" /a' $'ADD <<EOF /b' $'ONBUILD COPY <<EOF /a' $'ONBUILD RUN <<EOF'; do
    _block="$_head"$'\nCOPY @old/a.bats /a\n'
    if [[ "$_head" == *'<<-'* ]]; then
      _block+=$'\t'
    fi
    _block+=$'EOF\n'
    _check_smoke_copy "$_block"$'COPY @old/b.bats /b\n' "$_block"$'COPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY preserves multiple heredocs (#3129)" {
  _check_smoke_copy $'COPY <<ONE <<\'TWO\' /out/\nCOPY @old/a.bats /a\nONE\nCOPY @old/a.bats /a\nTWO\nCOPY @old/b.bats /b\n' $'COPY <<ONE <<\'TWO\' /out/\nCOPY @old/a.bats /a\nONE\nCOPY @old/a.bats /a\nTWO\nCOPY @new/shared/b.bats /b\n'
}

@test "smoke COPY finds where each heredoc ends (#3129)" {
  local _block
  local -a _blocks=(
    $'RUN <<EOF\n\tEOF\nCOPY @old/a.bats /a\nEOF\n'
    $'RUN <<-EOF\nEOF x\nCOPY @old/a.bats /a\n\t\tEOF\n'
    $'RUN true \\\n  && cat <<EOF > /x\nCOPY @old/a.bats /a\nEOF\n'
    $'RUN <<EOF\necho \\\nEOF\n'
    $'RUN <<EOF\n# note \\\nCOPY @old/a.bats /a\nEOF\n'
  )
  for _block in "${_blocks[@]}"; do
    _check_smoke_copy "$_block"$'COPY @old/b.bats /b\n' "$_block"$'COPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY takes no stage gap or source from a heredoc body (#3129)" {
  local _block _copy=$'COPY \\\n# note\n  @old/b.bats /b\n' _new=$'COPY \\\n# note\n  @new/shared/b.bats /b\n'
  _block=$'RUN <<EOF\nFROM alpine AS build\nEOF\n'
  _check_smoke_copy "$_block"$'COPY @old/ /out/\n' "$_block"$'COPY @new/shared/ /out/\n'
  for _block in $'RUN <<EOF\nADD test/smoke/ /b/\nEOF\n' $'COPY <<EOF /x\nCOPY $DIR/x /b\nEOF\n' $'RUN <<EOF\nCOPY \\\n\n  @old/a.bats /a\nEOF\n'; do
    _check_smoke_copy "$_block$_copy" "$_block$_new"
  done
}

@test "smoke COPY keeps the heredoc with both stage copies (#3129)" {
  local _body=$' <<EOF /out/\nCOPY @old/a.bats /a\nEOF\n'
  _check_smoke_copy $'FROM alpine AS build\nCOPY @old/'"$_body" $'FROM alpine AS build\nCOPY @new/shared/'"$_body"'COPY @new/build/'"$_body"
}

@test "smoke COPY reads local sources on a heredoc instruction (#3129)" {
  local _ref=$'RUN --mount=type=bind,source=test/smoke,target=/t <<EOF\ntrue\nEOF\n'
  _check_smoke_copy $'COPY @old/a.bats <<EOF /out/\nbody\nEOF\n' $'COPY @new/shared/a.bats <<EOF /out/\nbody\nEOF\n'
  _check_smoke_copy $'COPY \\\n# note\n  @old/a.bats /a\n'"$_ref" $'COPY \\\n# note\n  @new/shared/a.bats /a\n'"$_ref" protect
}

@test "smoke COPY ignores heredoc markers in comments and other instructions (#3129)" {
  local _line
  for _line in '# see <<EOF' 'ENV A <<EOF' "RUN echo '<<EOF'" 'RUN cat <<<"EOF"'; do
    _check_smoke_copy "$_line"$'\nCOPY @old/b.bats /b\n' "$_line"$'\nCOPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY ignores literal shift operators (#3129)" {
  local _line
  for _line in $'RUN cat <<<word' $'RUN echo $((1<<2))' $'RUN echo "<<EOF"'; do
    _check_smoke_copy "$_line"$'\nCOPY @old/b.bats /b\n' "$_line"$'\nCOPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY resumes after unmatched heredoc markers and real bodies (#3129)" {
  local _block
  for _block in $'RUN <<EOF\nCOPY @old/a.bats /a\nEOF\n' $'RUN cat <<MISSING\n' $'RUN echo $(( 1 <<2 ))\n'; do
    _check_smoke_copy "$_block"$'COPY @old/b.bats /b\n' "$_block"$'COPY @new/shared/b.bats /b\n'
  done
}

@test "smoke COPY resumes after quoted heredoc markers inside words (#3129)" {
  local _line
  for _line in 'RUN echo msg="prefix <<EOF suffix"' "RUN echo msg='prefix <<EOF suffix'" \
    $'RUN echo msg="prefix \\\n  <<EOF suffix"' 'RUN echo msg="prefix <<EOF"'; do
    _check_smoke_copy "$_line"$'\nCOPY @old/b.bats /b\nEOF\n' "$_line"$'\nCOPY @new/shared/b.bats /b\nEOF\n'
  done
}

@test "smoke COPY guards escaped JSON sources only for new repo copies (#3129)" {
  local _copy=$'COPY \\\n# note\n  @old/a.bats /a\n' _new=$'COPY \\\n# note\n  @new/shared/a.bats /a\n'
  local _ref='COPY ["test/\u0073moke/a.bats","/a"]'$'\n'
  local _dest='COPY ["payload","/t\u0065st"]'$'\n'
  _check_smoke_copy "$_copy$_dest" "$_new$_dest"
  _check_smoke_copy $'COPY @old/a.bats /a\n'"$_ref" $'COPY @new/shared/a.bats /a\n'"$_ref"
  _check_smoke_copy "$_copy$_ref" "$_new$_ref" protect
}

@test "smoke COPY guards remaining old trees only for new repo copies (#3129)" {
  mkdir -p "$TEMP_DIR/test/smoke/sub"
  printf 'old\n' > "$TEMP_DIR/test/smoke/a.bats"
  _check_smoke_copy $'COPY @old/a.bats /a\n' $'COPY @new/shared/a.bats /a\n'
  _check_smoke_copy $'COPY \\\n# note\n  @old/a.bats /a\n' $'COPY \\\n# note\n  @new/shared/a.bats /a\n' protect
}
