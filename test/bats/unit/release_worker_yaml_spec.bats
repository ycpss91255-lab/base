#!/usr/bin/env bats
#
# release_worker_yaml_spec.bats — structural assertions for the
# `.github/workflows/release-worker.yaml` reusable workflow's archive
# step.
#
# The archive step used to hardcode the payload as operands of one
# `cp -r`. `cp` aborts non-zero on a missing operand and the `run:` step is
# `bash -e`, so any consumer lacking one standard path lost its release at
# tag push -- twice, on a different path each time (first the root wrappers
# `build.sh` / `run.sh` / `exec.sh` / `stop.sh` / `setup_tui.sh` after they
# moved into `script/`, then `test/smoke/` after the smoke tree moved to
# `test/bats/smoke/`). Both times the fix was to re-edit the list to match
# base's own layout, which is what makes a base layout change a breaking
# change for every consumer shaped differently.
#
# The payload now lives in a declared manifest and is assembled by
# script/ci/release-archive.sh, host-testable under `just test` (the same
# split preflight.sh already uses in this file). These tests lock the
# workflow's half of that: the base checkout is version-matched to the
# worker, the archive step calls the script rather than reconstructing a
# path list, and caller input reaches the shell through `env:` instead of
# being interpolated into the run block. The payload's own behaviour is
# covered by release_archive_spec.bats (engine) and
# release_archive_contract_spec.bats (the real manifest).
#
# why: Structural assertions for `.github/workflows/release-worker.yaml`'s
# archive step. The step used to hardcode the payload as operands of one `cp
# -r`; `cp` aborts non-zero on a missing operand and the `run:` step is
# `bash -e`, so any consumer lacking one standard path lost its release at
# tag push -- twice, on a different path each time (#558, then #914), each
# fixed by re-editing the list to match base's own layout. The payload now
# lives in a declared manifest assembled by `script/ci/release-archive.sh`;
# these tests lock the workflow's half of that split (the payload's own
# behaviour is covered by `release_archive_spec.bats` and
# `release_archive_contract_spec.bats`).
#
# Grouped by concern:
#
# - No hardcoded payload path list survives in the workflow (#914)
#
# - Archive step delegates to the assembler + its declared manifest
#
# - Assembler is version-matched to the worker (`job.workflow_sha`, checkout
# path)
#
# - Caller input reaches the step via `env:`, never run-block interpolation
#
# - Every job's grant pinned as an exact per-job entry set, over the job
# list derived from the file (`preflight: contents: read`, `release:
# contents: write`)
#
# - The released version is RESOLVED (`script/ci/release-version.sh`) rather
# than read off `github.ref_name`, so the worker can be called directly by a
# downstream repo auto-releasing a merged dependency bump -- a run that has no
# tag ref to read (#829)

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  WF="/source/.github/workflows/release-worker.yaml"
  assert_spec_subject "${WF}" \
      "the reusable release worker this spec pins"
}

# ── the payload is not reconstructed in the workflow ─────────────────────────

@test "release-worker.yaml: archive step names no hardcoded payload path list (#914)" {
  # A multi-operand `cp -r <path> <path> ... "${ARCHIVE_NAME}/"` is the
  # defect itself: `bash -e` plus one absent operand equals no release.
  run grep -nE '^[[:space:]]*cp -r ' "${WF}"
  if [ "${status}" -eq 0 ]; then
    echo "archive step still copies a hardcoded path list:"
    echo "${output}"
    return 1
  fi
}

@test "release-worker.yaml: archive step delegates to script/ci/release-archive.sh (#914)" {
  run code_grep -F 'script/ci/release-archive.sh' "${WF}"
  assert_success
}

@test "release-worker.yaml: archive step passes the declared payload manifest (#914)" {
  run code_grep -F 'script/ci/release/archive.manifest' "${WF}"
  assert_success
}

# ── the assembler is version-matched to the worker ───────────────────────────

@test "release-worker.yaml: release job checks out base at job.workflow_sha (#914)" {
  # Same rule the preflight job follows: the script the worker runs must
  # come from the SAME ref as the worker, or a consumer pinned to an old
  # tag would run today's assembler against yesterday's contract.
  run yq -r '.jobs.release.steps[] | select(.uses // "" | test("^actions/checkout@")) | select(.with.repository == "ycpss91255-lab/base") | .with.ref' "${WF}"
  assert_success
  assert_output '${{ job.workflow_sha }}'
}

@test "release-worker.yaml: the base checkout the archive step runs is the one it reads (#914)" {
  # The checkout path and the script path must agree; a rename of one
  # without the other fails only at tag time.
  run code_grep -F 'path: .release-base' "${WF}"
  assert_success
  run code_grep -F '.release-base/script/ci/release-archive.sh' "${WF}"
  assert_success
}

# ── caller input reaches the shell through env, not interpolation ────────────

@test "release-worker.yaml: extra_files reaches the archive step via env (#914)" {
  run code_grep -F 'RELEASE_EXTRA_FILES: ${{ inputs.extra_files }}' "${WF}"
  assert_success
}

@test "release-worker.yaml: no caller input is interpolated into the archive run block (#914)" {
  # `${{ inputs.* }}` expanded inside `run:` splices caller-controlled text
  # into the shell before bash sees it. Every input the step needs is bound
  # in `env:` instead.
  #
  # The block is taken from the PARSED document, not from a line window.
  # The window ran from one step's name to a neighbour's, so inserting any
  # step between the two dragged the neighbour's `env:` block --
  # legitimately `${{ ... }}` -- into the range, and a comment paragraph
  # belonging to the next step sat inside it either way. And it read
  # nothing when the step was renamed: an empty read reported a clean
  # block. Reading `.run` gives exactly the shell, and a step that is not
  # there fails here.
  local _body
  _body="$(RW_STEP='Create release archive' yq -r \
      '.jobs.release.steps[] | select(.name == strenv(RW_STEP)) | .run' \
      "${WF}")"
  [[ -n "${_body}" && "${_body}" != 'null' ]] || fail \
    "${WF} has no 'Create release archive' step in its release job -- it was renamed, and this assertion had nothing to read."
  run grep -nF '${{' <<< "${_body}"
  if [ "${status}" -eq 0 ]; then
    echo "caller input interpolated into the archive run block:"
    echo "${output}"
    return 1
  fi
}

# ── Per-job least privilege ──────────────────────────────────────────────────

@test "release-worker.yaml: every job's grant is pinned as an exact set (#957)" {
  # `contents: write` on `release` is the legitimate case here:
  # softprops/action-gh-release creates a GitHub Release, which is a write
  # to the repository's contents. `preflight` only validates the caller's
  # inputs, so it reads.
  #
  # Pinned as an exact SET rather than a presence check, because this is a
  # reusable workflow and both directions are failures: a scope the caller
  # did not grant fails their whole run before it starts, and a scope
  # nobody noticed being added is exactly the elevation this guard is
  # about. The job list is DERIVED from the file, so a third job is named
  # here on the day it lands, and a `BUG:` line from an unreadable file
  # fails this rather than passing it.
  run yaml_permission_surface "${WF}"
  assert_success
  assert_output 'preflight: contents: read
release: contents: write'
}

# ── the released version is resolved, not read off the ref ───────────────────

# why: The input that makes a direct call possible at all. A downstream repo
# cannot auto-release by pushing a tag -- an event created with the default
# GITHUB_TOKEN starts no workflow run -- so it calls this worker with the
# version it computed. Declared optional with an empty default, so every
# existing tag-triggered caller keeps working unchanged (#829).
@test "release-worker.yaml: version is an optional input with an empty default (#829)" {
  run bash -c "grep -A4 '^      version:' '${WF}' | grep -F 'required: false'"
  assert_success
  run bash -c "grep -A4 '^      version:' '${WF}' | grep -F 'default: \"\"'"
  assert_success
}

# why: The resolution is a tested script, not an expression in the YAML. Same
# split as the preflight validator and the archive assembler: the logic runs
# under `just test`, the workflow keeps the GITHUB_OUTPUT plumbing (#829).
@test "release-worker.yaml: the version is resolved by script/ci/release-version.sh (#829)" {
  run code_grep -F '.release-base/script/ci/release-version.sh' "${WF}"
  assert_success
}

# why: The caller's input reaches the resolver through `env:`, the same rule
# the archive step follows -- an input interpolated into a `run:` block is
# caller-controlled text spliced into the shell before bash sees it (#829).
@test "release-worker.yaml: the version input reaches the resolver via env (#829)" {
  run code_grep -F 'RELEASE_VERSION_INPUT: ${{ inputs.version }}' "${WF}"
  assert_success
}

# why: Without an explicit tag_name the release action falls back to the ref
# that started the run, so a direct call would try to publish a release for a
# BRANCH. The tag is the resolved version, whichever source it came from
# (#829).
@test "release-worker.yaml: the release is cut for the resolved version (#829)" {
  run code_grep -F 'tag_name: ${{ steps.version.outputs.version }}' "${WF}"
  assert_success
}

# why: The archive name and the release tag must be the one value. The step
# used to build the name from GITHUB_REF_NAME, which on a direct call is a
# branch name -- an archive called `<repo>-main` attached to a release tagged
# vX.Y.Z (#829).
@test "release-worker.yaml: the archive is named from the resolved version (#829)" {
  run code_grep -F 'VERSION: ${{ steps.version.outputs.version }}' "${WF}"
  assert_success
  run code_grep -F 'GITHUB_REF_NAME' "${WF}"
  assert_failure
}

# why: The #1012 shape: a decision about a version read off a ref that does
# not carry one. `contains(github.ref_name, "-")` is false for every branch,
# so a direct call cutting an RC would publish it as a full release -- and
# `publish-worker` defaults consumers to whatever the newest full release
# left. The flag comes from the resolver, which derived it from the version
# actually being released (#829, refs #1012).
@test "release-worker.yaml: prerelease is derived from the resolved version, not the ref (#829)" {
  run code_grep -F 'steps.version.outputs.prerelease' "${WF}"
  assert_success
  run code_grep -F 'contains(github.ref_name' "${WF}"
  assert_failure
}

# ── the released commit must be on main (base#1143) ──────────────────────────

# why: The tag ruleset (base#1124) admits any commit that passed CI, including
# one that went green in a PR that was never merged; a Release cut from such a
# commit ships code that never reached main. The guard that refuses it is a
# tested script, not an expression -- the same split as the version resolver
# and the archive assembler -- and the release job delegates to it here.
@test "release-worker.yaml: a release step verifies the commit is on main (base#1143)" {
  run code_grep -F '.release-base/script/ci/verify-tag-on-main.sh' "${WF}"
  assert_success
}

# why: The guard runs a git query and does not fetch; the release job's
# checkout is shallow and carries no remote main, so the workflow must bring
# origin/main before the guard runs or the query fails closed on every
# release. Lock the fetch into the same step so neither can be removed alone.
@test "release-worker.yaml: the on-main guard fetches origin main before checking (base#1143)" {
  local _body
  _body="$(RW_STEP='Verify the tagged commit is on main' yq -r \
      '.jobs.release.steps[] | select(.name == strenv(RW_STEP)) | .run' \
      "${WF}")"
  [[ -n "${_body}" && "${_body}" != 'null' ]] || fail \
    "${WF} has no 'Verify the tagged commit is on main' step in its release job -- it was renamed, and this assertion had nothing to read."
  run grep -F 'refs/heads/main:refs/remotes/origin/main' <<< "${_body}"
  assert_success
}

_write_zip_shim() {
  cat > "${1}" << 'EOF'
#!/usr/bin/env python3
import argparse
import os
from pathlib import Path
import zipfile

parser = argparse.ArgumentParser(add_help=False, allow_abbrev=False)
parser.add_argument("-r", "--recurse-paths", action="store_true")
parser.add_argument("-y", "--symlinks", action="store_true")
parser.add_argument("-q", "--quiet", action="store_true")
parser.add_argument("archive")
parser.add_argument("paths", nargs="+", type=Path)
args = parser.parse_args()

def add_entry(archive, path):
    if args.symlinks and path.is_symlink():
        entry = zipfile.ZipInfo(str(path))
        entry.create_system = 3
        entry.external_attr = path.lstat().st_mode << 16
        archive.writestr(entry, os.fsencode(os.readlink(path)))
        return

    archive.write(path)
    if args.recurse_paths and path.is_dir():
        for child in path.iterdir():
            add_entry(archive, child)

with zipfile.ZipFile(args.archive, "w") as archive:
    for path in args.paths:
        add_entry(archive, path)
EOF
  chmod +x "${1}"
}

_setup_symlink_consumer() {
  local _consumer="${1}"
  mkdir -p "${_consumer}/.base/dist/script" \
    "${_consumer}/.base/dist/lib" \
    "${_consumer}/script"
  ln -s /source "${_consumer}/.release-base"
  printf 'FROM scratch\n' > "${_consumer}/Dockerfile"
  printf '#!/usr/bin/env bash\necho ok\n' > "${_consumer}/.base/dist/script/run.sh"
  printf 'helper_ok() { return 0; }\n' > "${_consumer}/.base/dist/lib/helper.sh"
  ln -s '../.base/dist/script/run.sh' "${_consumer}/script/run.sh"
  ln -s '../.base/dist/lib' "${_consumer}/script/lib"
}

_run_archive_step() {
  local _consumer="${1}" _bin="${2}" _script="${3}"
  cd "${_consumer}"
  env \
    PATH="${_bin}:${PATH}" \
    ARCHIVE_NAME_PREFIX='consumer' \
    VERSION='v1.0.0' \
    RELEASE_EXTRA_FILES='' \
    bash -eo pipefail "${_script}"
}

_list_symlinks() {
  local _root="${1}" _path _rel _target
  while IFS= read -r _path; do
    [[ -n "${_path}" ]] || continue
    _rel="${_path#"${_root}"/}"
    _target="$(readlink "${_path}")"
    printf '%s -> %s\n' "${_rel}" "${_target}"
  done < <(find "${_root}" -type l | LC_ALL=C sort)
}

@test "release-worker.yaml: Create release archive preserves file and directory symlinks in zip (#3018)" {
  local _body
  _body="$(RW_STEP='Create release archive' yq -r \
    '.jobs.release.steps[] | select(.name == strenv(RW_STEP)) | .run' \
    "${WF}")"
  [[ -n "${_body}" && "${_body}" != 'null' ]] || fail \
    "${WF} has no 'Create release archive' step in its release job"

  local _RW_TMP="${BATS_TEST_TMPDIR}"
  local _consumer="${_RW_TMP}/consumer"
  local _bin="${_RW_TMP}/bin"
  local _run_script="${_RW_TMP}/create-archive.sh"
  local _tar_out="${_RW_TMP}/tar-out"
  local _zip_out="${_RW_TMP}/zip-out"
  mkdir -p "${_bin}" "${_tar_out}" "${_zip_out}"

  _setup_symlink_consumer "${_consumer}"
  _write_zip_shim "${_bin}/zip"
  printf '%s\n' "${_body}" > "${_run_script}"

  run _run_archive_step "${_consumer}" "${_bin}" "${_run_script}"
  assert_success

  run tar xzf "${_consumer}/consumer-v1.0.0.tar.gz" -C "${_tar_out}"
  assert_success
  run unzip -q "${_consumer}/consumer-v1.0.0.zip" -d "${_zip_out}"
  assert_success

  local _want_links _tar_links _zip_links
  _want_links="$(printf '%s\n%s\n' \
    'consumer-v1.0.0/script/lib -> ../.base/dist/lib' \
    'consumer-v1.0.0/script/run.sh -> ../.base/dist/script/run.sh')"
  _tar_links="$(_list_symlinks "${_tar_out}")"
  _zip_links="$(_list_symlinks "${_zip_out}")"

  if [[ "${_tar_links}" != "${_want_links}" ]]; then
    fail "$(printf 'tar.gz symlinks mismatch\nexpected:\n%s\nactual:\n%s' \
      "${_want_links}" "${_tar_links:-<none>}")"
  fi
  if [[ "${_zip_links}" != "${_tar_links}" ]]; then
    fail "$(printf 'zip symlinks differ from tar.gz\ntar.gz symlinks:\n%s\nzip symlinks:\n%s' \
      "${_tar_links}" "${_zip_links:-<none>}")"
  fi
}
