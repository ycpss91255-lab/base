#!/usr/bin/env bats
#
# worker_preflight_yaml_spec.bats -- structural assertions that the
# reusable workers wire in the caller-contract preflight.
#
# The preflight LOGIC is unit-tested in ci_preflight_spec.bats and
# integration-tested in ci_preflight_contract_spec.bats. These tests lock
# the thin GHA wiring: a preflight job that (a) runs before the real work
# gates on it, (b) fetches the validator + manifest from base at the SAME
# ref as the worker (job.workflow_sha, so the validator can never
# drift from the worker it guards), and (c) calls preflight.sh with the
# per-worker manifest and the real inputs exported into the env vars the
# manifest names.
#
# why: Structural assertions that `build-worker.yaml` and
# `release-worker.yaml` wire in the caller-contract preflight: a `preflight`
# job that the real build / release job gates on (its `needs:` list includes
# it), fetching the validator + manifest from base at the worker's own ref
# (`job.workflow_sha`, so the validator can never drift from the
# worker it guards), then calling `preflight.sh` with the per-worker
# manifest and the real inputs exported into the env vars the manifest
# names. Plus the invariant that connects the two halves: a manifest may
# not demand a permission its own worker cannot hold. The build manifest
# did for two releases -- it told a `cache_backend: registry` caller to
# grant `packages: write`, and every job of the worker declares a block
# without it, so the probe could not come back 202 whatever the caller
# granted (#980). Derived on both sides, so the next such promise is named
# on the day it lands rather than by the caller who follows it.

bats_require_minimum_version 1.5.0

BUILD_WF="/source/.github/workflows/build-worker.yaml"
RELEASE_WF="/source/.github/workflows/release-worker.yaml"

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  assert_spec_subject "${BUILD_WF}" \
      "the reusable build worker this spec pins"
  assert_spec_subject "${RELEASE_WF}" \
      "the reusable release worker this spec pins"
}

# ── build-worker.yaml ─────────────────────────────────────────────────

_base_checkouts() {
  yq -o=json '.' "$1" | jq -ce '
    .jobs | to_entries[] | .key as $job | .value.steps // [] |
    . as $steps | to_entries[] | .key as $i | .value |
    select((.uses // "" | startswith("actions/checkout@")) and
      (.with.repository == "ycpss91255-lab/base" or
       (.with.path // "" | test("^\\.(worker|release|preflight)-base$")))) |
    {job: $job, checkout: .with, before: (if $i > 0 then $steps[$i-1] else null end),
     after: $steps[$i+1]}'
}

_check_worker_refs() {
  local wf rows row
  for wf in "$BUILD_WF" "$RELEASE_WF" "/source/.github/workflows/publish-worker.yaml"; do
    rows="$(_base_checkouts "$wf")"
    while IFS= read -r row; do
      echo "$wf $row"
      jq -e '.checkout.repository == "ycpss91255-lab/base" and
        (.checkout.ref | gsub("[[:space:]]"; "") == "${{job.workflow_sha}}")' <<< "$row"
    done <<< "$rows"
    run grep -F 'github.job_workflow_sha' "$wf"
    assert_failure 1
  done
}

_worker_guard() {
  local row="$1" side="$2" guard variable body
  guard="$(jq -ce --arg side "$side" '.[$side] | select(.run and
    (has("if") | not) and (."continue-on-error" // false | not))' <<< "$row")"
  variable="$(jq -er '.env | to_entries[] |
    select((.value | tostring | gsub("[[:space:]]"; "")) == "${{job.workflow_sha}}") |
    .key' <<< "$guard")"
  [[ "$variable" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]
  body="$(jq -er '.run' <<< "$guard")"
  run env "$variable=$expected" bash -eo pipefail -c "$body"
  assert_success
  local invalid
  for invalid in "${@:3}"; do
    run env "$variable=$invalid" bash -eo pipefail -c "$body"
    assert_failure
    [[ "$output" =~ [Ss][Hh][Aa]|[Cc]ommit|[Vv]ersion|[Hh][Ee][Aa][Dd] ]]
  done
}

_worker_guards() {
  local side="$1" wf rows row path expected
  cd "$BATS_TEST_TMPDIR"
  for wf in "$BUILD_WF" "$RELEASE_WF" "/source/.github/workflows/publish-worker.yaml"; do
    rows="$(_base_checkouts "$wf")"
    while IFS= read -r row; do
      echo "$wf $row"
      if [[ "$side" == before ]]; then
        expected=0123456789abcdef0123456789abcdef01234567
        _worker_guard "$row" before "" "${expected:1}" "${expected}0" "z${expected:1}"
      else
        path="$(jq -er '.checkout.path' <<< "$row")"
        [[ "$path" =~ ^[.a-zA-Z0-9_-]+$ && "$path" != .. ]]
        git init -q "$path"
        GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture \
          GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid \
          git -C "$path" commit -q --allow-empty -m fixture
        expected="$(git -C "$path" rev-parse HEAD)"
        _worker_guard "$row" after 0123456789abcdef0123456789abcdef01234567
      fi
    done <<< "$rows"
  done
}

@test "workers reject an empty or malformed workflow SHA before every base checkout (#3066)" {
  _worker_guards before
}

@test "workers reject a different HEAD after every base checkout (#3066)" {
  _worker_guards after
}

@test "workers compare annotated tags by commit after every base checkout (#3066)" {
  local wf rows row path expected previous current tree
  export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture
  export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
  for wf in "$BUILD_WF" "$RELEASE_WF" "/source/.github/workflows/publish-worker.yaml"; do
    rows="$(_base_checkouts "$wf")"
    while IFS= read -r row; do
      echo "$wf $row"
      cd "$(mktemp -d "$BATS_TEST_TMPDIR/checkout.XXXXXX")"
      path="$(jq -er '.checkout.path' <<< "$row")"
      [[ "$path" =~ ^[.a-zA-Z0-9_-]+$ && "$path" != .. ]]
      git init -q "$path"
      git -C "$path" commit -q --allow-empty -m previous
      git -C "$path" tag -a previous -m previous
      git -C "$path" commit -q --allow-empty -m current
      git -C "$path" tag -a current -m current
      previous="$(git -C "$path" rev-parse refs/tags/previous)"
      current="$(git -C "$path" rev-parse refs/tags/current)"
      tree="$(git -C "$path" rev-parse 'HEAD^{tree}')"
      expected="$(git -C "$path" rev-parse HEAD)"
      _worker_guard "$row" after "$previous" "$tree" 0123456789abcdef0123456789abcdef01234567
      expected="$current"
      _worker_guard "$row" after
    done <<< "$rows"
  done
}

@test "self-test.yaml: actionlint never suppresses the invalid GitHub workflow SHA property (#3066)" {
  local wf="/source/.github/workflows/self-test.yaml"
  run grep -F 'job_workflow_sha' "$wf"
  assert_failure 1
  run yq -r '.jobs[].steps[]? | select(.env.ACTIONLINT_IMAGE) | .run' "$wf"
  assert_success
  assert_output --partial 'ACTIONLINT_IMAGE'
  local line allowed
  allowed="-ignore 'property \"workflow_sha\" is not defined'"
  while IFS= read -r line; do
    [[ "$line" != *-ignore* || "${line#"${line%%[![:space:]]*}"}" == "$allowed" ]]
  done <<< "$output"
}

_pinned_checkout() {
  local row="$1" path expected=0123456789abcdef0123456789abcdef01234567
  jq -e '(.checkout.ref // "" | gsub("[[:space:]]"; "")) == "${{job.workflow_sha}}"' <<< "$row"
  _worker_guard "$row" before "" "${expected:1}" "${expected}0" "z${expected:1}"
  path="$(jq -er '.checkout.path' <<< "$row")"
  [[ "$path" =~ ^[.a-zA-Z0-9_-]+$ && "$path" != .. ]]
  git init -q "$path"
  GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture \
    GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid \
    git -C "$path" commit -q --allow-empty -m fixture
  expected="$(git -C "$path" rev-parse HEAD)"
  _worker_guard "$row" after 0123456789abcdef0123456789abcdef01234567
}

@test "workflows: no file names the invalid property and every base checkout is pinned and verified (#3066)" {
  local wf rows row seen=0
  cd "$BATS_TEST_TMPDIR"
  for wf in /source/.github/workflows/*.yaml /source/.github/workflows/*.yml; do
    [[ -e "$wf" ]] || continue
    yq -e '.jobs' "$wf" > /dev/null
    rows="$(_base_checkouts "$wf")" || [[ "$?" -eq 4 ]]
    [[ -n "$rows" ]] || continue
    while IFS= read -r row; do
      echo "$wf $row"
      _pinned_checkout "$row"
      seen=$((seen + 1))
    done <<< "$rows"
  done
  (( seen > 0 ))
  run grep -rnF 'job_workflow_sha' /source/.github/workflows
  assert_failure 1
}

@test "build-worker.yaml: declares a preflight job (#800)" {
  run code_grep -E '^  preflight:$' "${BUILD_WF}"
  assert_success
}

@test "build-worker.yaml: build job gates on preflight (#800)" {
  # The heavy build must not start unless preflight passed. Assert the
  # build job's needs: list includes preflight.
  run code_grep -E '^    needs: \[.*preflight.*\]$' "${BUILD_WF}"
  assert_success
}

@test "build-worker.yaml: preflight fetches the validator at the worker's own ref (job.workflow_sha, no drift) (#800)" {
  _check_worker_refs
  run yq -r '.jobs.preflight.steps[] | select(.with.repository == "ycpss91255-lab/base") | .with.ref' "${BUILD_WF}"
  assert_success
  assert_output '${{ job.workflow_sha }}'
  run code_grep -F 'repository: ycpss91255-lab/base' "${BUILD_WF}"
  assert_success
}

@test "build-worker.yaml: preflight runs preflight.sh with the build manifest (#800)" {
  run code_grep -F 'script/ci/preflight.sh' "${BUILD_WF}"
  assert_success
  run code_grep -F 'script/ci/preflight/build.manifest' "${BUILD_WF}"
  assert_success
}

@test "build-worker.yaml: preflight exports image_name into the manifest env var (#800)" {
  run code_grep -F 'PREFLIGHT_INPUT_IMAGE_NAME: ${{ inputs.image_name }}' "${BUILD_WF}"
  assert_success
}

# ── the manifest a worker guards itself with ──────────────────────────

# _worker_manifest_pairs
#   Every `<worker-file>|<manifest-file>` pair the TREE declares: each
#   reusable worker, and the preflight manifest its own `run:` lines name.
#   Both halves are derived -- the worker list from `on: workflow_call`, the
#   manifest from the path the worker actually passes to preflight.sh -- so a
#   worker added tomorrow, or a manifest renamed, is read here rather than
#   remembered.
_worker_manifest_pairs() {
    local _wf _m _one _status
    while IFS= read -r _wf; do
        [[ -n "${_wf}" ]] || continue
        case "${_wf}" in BUG:*) printf '%s\n' "${_wf}" ; continue ;; esac
        _status=0
        _m="$(yaml_run_blocks "${_wf}" \
            | grep -oE 'preflight/[A-Za-z0-9_.-]+\.manifest' \
            | sort -u)" || _status=$?
        case "${_status}" in
            0) ;;
            1) continue ;;
            *) printf 'BUG: grep exited %s reading %s\n' "${_status}" "${_wf}"
               continue ;;
        esac
        while IFS= read -r _one; do
            [[ -n "${_one}" ]] || continue
            printf '%s|/source/script/ci/%s\n' "${_wf}" "${_one}"
        done <<< "${_m}"
    done < <(reusable_workflow_files)
}

# _unsatisfiable_manifest_permissions
#   One line per permission requirement a manifest declares that NO job of
#   the worker consuming it can ever hold. A `permission|<scope>|...` line is
#   a promise to the caller that granting <scope> makes the worker work; a
#   called job gets exactly the block it declares and a caller's grant never
#   widens it, so the promise is only true when some job of that worker
#   declares the scope at `write`.
_unsatisfiable_manifest_permissions() {
    local _pair _wf _mf _scope _surface _status
    while IFS= read -r _pair; do
        [[ -n "${_pair}" ]] || continue
        case "${_pair}" in BUG:*) printf '%s\n' "${_pair}" ; continue ;; esac
        _wf="${_pair%%|*}"
        _mf="${_pair#*|}"
        [[ -f "${_mf}" ]] || {
            printf 'BUG: %s names %s, which is not a file\n' "${_wf}" "${_mf}"
            continue
        }
        _status=0
        _surface="$(yaml_permission_surface "${_wf}")" || _status=$?
        if [[ "${_status}" -ne 0 ]]; then
            printf '%s\n' "${_surface}"
            continue
        fi
        while IFS='|' read -r _kind _scope _rest; do
            [[ "${_kind}" == "permission" ]] || continue
            _status=0
            printf '%s\n' "${_surface}" \
                | grep -E ": ${_scope}:[[:space:]]*write\$" >/dev/null \
                || _status=$?
            case "${_status}" in
                0) ;;
                1) printf '%s requires %s: write, but no job of %s declares it\n' \
                       "${_mf}" "${_scope}" "${_wf}" ;;
                *) printf 'BUG: grep exited %s scanning the surface of %s\n' \
                       "${_status}" "${_wf}" ;;
            esac
        done < <(grep -v '^#' "${_mf}")
    done < <(_worker_manifest_pairs)
}

# why: A preflight requirement the worker itself makes unsatisfiable is
# worse than no preflight: it fails every caller that follows its
# instructions, and the instructions cannot be followed. `cache_backend:
# registry` shipped in exactly that state for two releases (#980) -- the
# manifest told the caller to grant `packages: write`, and every job of the
# worker declared a block without it, so the probe could not come back 202
# whatever the caller did. Derived on both sides: the worker roster from `on:
# workflow_call`, the manifest from the path the worker passes to
# preflight.sh, the grant from the parsed permission surface.
@test "reusable workers: no preflight manifest demands a permission its worker cannot hold (#980)" {
  local _pairs
  _pairs="$(_worker_manifest_pairs | awk 'END { print NR }')"
  [[ "${_pairs}" -ge 2 ]] || fail \
      "expected at least the build + release worker/manifest pairs, derived ${_pairs} -- the scan below would have read an empty pairing as a clean one"
  run _unsatisfiable_manifest_permissions
  assert_success
  assert_output ''
}

# ── release-worker.yaml ───────────────────────────────────────────────

@test "release-worker.yaml: declares a preflight job (#800)" {
  run code_grep -E '^  preflight:$' "${RELEASE_WF}"
  assert_success
}

@test "release-worker.yaml: release job gates on preflight (#800)" {
  run code_grep -E '^    needs: \[.*preflight.*\]$' "${RELEASE_WF}"
  assert_success
}

@test "release-worker.yaml: preflight runs preflight.sh with the release manifest (#800)" {
  run code_grep -F 'script/ci/preflight/release.manifest' "${RELEASE_WF}"
  assert_success
}

@test "release-worker.yaml: preflight exports archive_name_prefix into the manifest env var (#800)" {
  run code_grep -F 'PREFLIGHT_INPUT_ARCHIVE_NAME_PREFIX: ${{ inputs.archive_name_prefix }}' "${RELEASE_WF}"
  assert_success
}
