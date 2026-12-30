#!/usr/bin/env bats
#
# config_gen_spec.bats -- config_gen_resolve, the host-side provisioning of
# the config generator image (base#1466, ADR-00000039).
#
# why: the config generator ships as a Go module under dockerfile/config-gen
# with dockerfile/Dockerfile.config-gen, and nothing on a consumer host
# builds it. config_gen_resolve names the image by a content digest of the
# Dockerfile and the module (the build context is dockerfile/config-gen, not
# the Dockerfile's own directory), provisions it once per shell, and refuses
# by name when it cannot. It shares the resolve/ensure/build path with the
# TOML bridge through lib/tool_image.sh (tool_image_spec.bats).
#
# docker is a mock that records its argv; the subtree is a scratch copy so
# the whole derivation runs inside the fixture. Unit level (ADR-00000018).

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_resolve_helper"

_count_inspects() {
  grep -c '^image inspect' "${DOCKER_LOG}" || true
}

# why: the identity rule shared with the bridge and the tooling tag
#      (base#1169): one digest function, twelve hex, over the Dockerfile
#      AND its build context dockerfile/config-gen.
@test "config-gen: the tag is config-gen:<12 hex> of the Dockerfile and its context" {
  _seed_cg_subtree
  run _derive
  assert_success
  assert_output --regexp '^config-gen:[0-9a-f]{12}$'
  assert_output "$(_expected_tag)"
}

# why: a tag keyed only on the Dockerfile, or only on the module's top
#      level, would keep the old name after a Go edit: the build is skipped
#      as already present and the run uses a stale generator. Both files
#      exist before the baseline and only their BYTES change, so a tag keyed
#      on file names alone keeps its old value and fails here.
@test "config-gen: the tag follows a content edit of a nested internal/**.go and of go.sum" {
  _seed_cg_subtree
  mkdir -p "${CG_CTX}/internal/a/b"
  printf 'package b\n' > "${CG_CTX}/internal/a/b/x.go"
  printf 'example.com/m v1.0.0 h1:abc=\n' > "${CG_CTX}/go.sum"
  run _derive
  assert_success
  assert_output "$(_expected_tag)"
  local _t0="${output}"

  printf 'package b\n\nconst X = 1\n' > "${CG_CTX}/internal/a/b/x.go"
  run _derive
  assert_success
  assert_output --regexp '^config-gen:[0-9a-f]{12}$'
  assert_output "$(_expected_tag)"
  refute_output "${_t0}"
  local _t1="${output}"

  printf 'example.com/m v1.0.0 h1:xyz=\n' > "${CG_CTX}/go.sum"
  run _derive
  assert_success
  assert_output --regexp '^config-gen:[0-9a-f]{12}$'
  assert_output "$(_expected_tag)"
  refute_output "${_t0}"
  refute_output "${_t1}"
}

# why: the default context of _reclaim_tool_dockerfile_hash is the
#      Dockerfile's directory, dockerfile/, which would key the tag on every
#      sibling tool's inputs (measured: an edit of Dockerfile.toml-bridge
#      moved it). The context is dockerfile/config-gen only.
@test "config-gen: the tag does not follow an edit outside dockerfile/config-gen" {
  _seed_cg_subtree
  run _derive
  assert_success
  local _t0="${output}"

  printf '\n# unrelated revision\n' >> "${SUB}/dockerfile/Dockerfile.toml-bridge"
  run _derive
  assert_success
  assert_output "${_t0}"
}

# why: the memo has to live in the caller's shell. A resolve that prints
#      its answer is read through $(...), where no memo survives and each
#      read inspects (and maybe builds) again.
@test "config-gen: resolve memoises in the caller's shell: one inspect for three resolves" {
  _seed_cg_subtree
  _mock_docker absent

  run --separate-stderr bash -c "source '${CG}'
config_gen_resolve || exit 7
p=\"\${_CONFIG_GEN_RESOLVED}\"
config_gen_resolve || exit 8
s=\"\$(config_gen_resolve; echo \"\${_CONFIG_GEN_RESOLVED}\")\"
printf 'parent=%s\n' \"\${p}\"
printf 'sub=%s\n' \"\${s}\""
  assert_success
  local _tag
  _tag="$(_expected_tag)"
  assert_line "parent=${_tag}"
  assert_line "sub=${_tag}"
  assert_equal "$(_count_inspects)" 1
}

# why: config_gen_resolve answers through the global, never on stdout, and
#      sourcing the file again keeps the memo.
@test "config-gen: resolve publishes _CONFIG_GEN_RESOLVED, prints nothing, survives a re-source" {
  _seed_cg_subtree
  _mock_docker present

  run --separate-stderr bash -c "source '${CG}'
out=\"\$(config_gen_resolve)\"
printf 'printed=[%s]\n' \"\${out}\"
config_gen_resolve
source '${CG}'
printf 'memo=%s\n' \"\${_CONFIG_GEN_RESOLVED}\""
  assert_success
  assert_line "printed=[]"
  assert_line "memo=$(_expected_tag)"
}

# why: CONFIG_GEN_IMAGE pins an image (CI, a published tag). Building or
#      even inspecting over what the caller asked for is the mistake
#      _ensure_test_tools_image declines to make.
@test "config-gen: CONFIG_GEN_IMAGE is used verbatim with no inspect and no build" {
  _seed_cg_subtree
  _mock_docker absent

  run --separate-stderr bash -c "export CONFIG_GEN_IMAGE=pinned/cg:v1
source '${CG}'
config_gen_resolve || exit 7
printf '%s\n' \"\${_CONFIG_GEN_RESOLVED}\""
  assert_success
  assert_output "pinned/cg:v1"
  run cat "${DOCKER_LOG}"
  assert_output ""
}

# why: set-but-empty follows TOML_BRIDGE_IMAGE: it counts as unset, so the
#      tag is derived and inspected.
@test "config-gen: CONFIG_GEN_IMAGE set but empty derives and inspects" {
  _seed_cg_subtree
  _mock_docker present

  run --separate-stderr bash -c "export CONFIG_GEN_IMAGE=
source '${CG}'
config_gen_resolve || exit 7
printf '%s\n' \"\${_CONFIG_GEN_RESOLVED}\""
  assert_success
  assert_output "$(_expected_tag)"
  run cat "${DOCKER_LOG}"
  assert_line "image inspect $(_expected_tag)"
}

# why: the build context is dockerfile/config-gen (the Dockerfile's
#      `COPY . .`), the shipped stage is `final`, and the build record goes
#      to stderr: stdout is a caller's to read.
@test "config-gen: an absent image is built from dockerfile/config-gen at --target final" {
  _seed_cg_subtree
  _mock_docker absent

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'; config_gen_resolve"
  assert_success
  assert_output ""
  assert_log_event config_gen_building "${stderr}"
  local _tag
  _tag="$(_expected_tag)"
  run cat "${DOCKER_LOG}"
  assert_line "image inspect ${_tag}"
  assert_line "build -t ${_tag} -f ${CG_DF} --target final ${CG_CTX}"
}

# why: a failed build is a named refusal carrying the builder's output on
#      one line, rc 1 -- and a return, not an exit, so the caller decides.
@test "config-gen: a failed build refuses with config_gen_build_failed" {
  _seed_cg_subtree
  _mock_docker fail

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'; config_gen_resolve"
  assert_refusal 1 config_gen_build_failed "path=${CG_DF}" "status=125" \
    "first-line of builder second-line of builder"
}

# why: an exit would end the caller's shell along with the resolve; the
#      line after the failed resolve still runs and owns stdout.
@test "config-gen: a failed build does not exit the caller" {
  _seed_cg_subtree
  _mock_docker fail

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'
config_gen_resolve
echo alive"
  assert_success
  assert_output "alive"
  assert_log_event config_gen_build_failed "${stderr}"
}

# why: with no subtree root above the lib there is nothing to build from;
#      that is a refusal, never a fallback to a literal tag.
@test "config-gen: no subtree root refuses with config_gen_unprovisionable" {
  local _loose="${BATS_TEST_TMPDIR}/loose"
  mkdir -p "${_loose}"
  cp -a "${ROOT}/dist/script/docker/lib" "${_loose}/lib"
  local _lib
  _lib="$(cd "${_loose}/lib" && pwd -P)"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  : > "${DOCKER_LOG}"
  _mock_docker present

  LOG_FORMAT=json run --separate-stderr bash -c "source '${_lib}/config_gen.sh'; config_gen_resolve"
  assert_refusal 1 config_gen_unprovisionable "lib=${_lib}"
}

# why: with no Dockerfile there is no digest to name the image by, and a
#      build would fail later with a less useful message.
@test "config-gen: a missing Dockerfile refuses with config_gen_unprovisionable" {
  _seed_cg_subtree
  _mock_docker present
  rm -f "${CG_DF}"

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'; config_gen_resolve"
  assert_refusal 1 config_gen_unprovisionable "path=${CG_DF}"
}

# why: the context is half of the digest and the whole of the build
#      input; a missing one is refused before either is attempted.
@test "config-gen: a missing build context refuses with config_gen_unprovisionable" {
  _seed_cg_subtree
  _mock_docker present
  rm -rf "${CG_CTX}"

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'; config_gen_resolve"
  assert_refusal 1 config_gen_unprovisionable "${CG_CTX}"
}

# why: a digest that fails, or that answers nothing, names no image; a
#      tag built from it would be `config-gen:` with no identity. Both are
#      refusals, never a literal or empty tag. The digest function is
#      replaced in the resolving shell, so the guard is judged alone. The
#      failing stub still prints a well-formed digest: a pipeline under
#      pipefail can emit one and answer non-zero, so the refusal must come
#      from the status, not from the output being empty.
@test "config-gen: a failed digest refuses with config_gen_unprovisionable" {
  _seed_cg_subtree
  _mock_docker present

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'
_reclaim_tool_dockerfile_hash() { printf '%s\\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef; return 1; }
config_gen_resolve"
  assert_refusal 1 config_gen_unprovisionable "path=${CG_DF}"
  assert_equal "$(_count_inspects)" "0"
}

# why: a digest that exits 0 with no output is the second way to have no
#      identity; it must refuse the same as a failed one.
@test "config-gen: an empty digest refuses with config_gen_unprovisionable" {
  _seed_cg_subtree
  _mock_docker present

  LOG_FORMAT=json run --separate-stderr bash -c "source '${CG}'
_reclaim_tool_dockerfile_hash() { return 0; }
config_gen_resolve"
  assert_refusal 1 config_gen_unprovisionable "path=${CG_DF}"
  assert_equal "$(_count_inspects)" "0"
}

# why: without docker the bridge path logs a build and then a build failure
#      whose output is "command not found" -- nothing names the cause.
#      config_gen_resolve names it.
@test "config-gen: docker missing from PATH refuses with config_gen_docker_missing" {
  _seed_cg_subtree
  local _bin="${BATS_TEST_TMPDIR}/nodocker" _d _f
  mkdir -p "${_bin}"
  local -a _dirs
  IFS=: read -r -a _dirs <<< "${PATH}"
  for _d in "${_dirs[@]}"; do
    [[ -d "${_d}" ]] || continue
    for _f in "${_d}"/*; do
      [[ -x "${_f}" && ! -d "${_f}" ]] || continue
      [[ "${_f##*/}" == docker ]] && continue
      [[ -e "${_bin}/${_f##*/}" ]] || ln -s "${_f}" "${_bin}/${_f##*/}"
    done
  done

  run --separate-stderr env LOG_FORMAT=json PATH="${_bin}" \
    "${_bin}/bash" -c "source '${CG}'; config_gen_resolve"
  assert_refusal 1 config_gen_docker_missing
  refute_stderr_contains config_gen_build_failed config_gen_building
}

# why: the two shims share one helper; their profiles and memos must not.
@test "config-gen: toml_bridge.sh and config_gen.sh in one shell keep separate tags and memos" {
  _seed_cg_subtree
  _mock_docker present

  run --separate-stderr bash -c "source '${TB}'; source '${CG}'"
  assert_success
  assert_equal "${stderr}" ""

  run --separate-stderr bash -c "source '${TB}'; source '${CG}'
_toml_bridge_resolve_image || exit 7
config_gen_resolve || exit 8
printf 'tb=%s\n' \"\${_TOML_BRIDGE_RESOLVED}\"
printf 'cg=%s\n' \"\${_CONFIG_GEN_RESOLVED}\""
  assert_success
  assert_line --regexp '^tb=toml-bridge:[0-9a-f]{12}$'
  assert_line "cg=$(_expected_tag)"
  assert_equal "$(_count_inspects)" 2
}

_cgr_seed_subtree() {
  SUB="${BATS_TEST_TMPDIR}/consumer/vendored"
  mkdir -p "${SUB}/dist/script/docker" "${SUB}/dockerfile/config-gen"
  cp -a "${ROOT}/dist/script/docker/lib" "${SUB}/dist/script/docker/lib"
  cp -a "${ROOT}/dockerfile/Dockerfile.config-gen" "${SUB}/dockerfile/"
  cp -a "${ROOT}/dockerfile/config-gen/go.mod" "${ROOT}/dockerfile/config-gen/go.sum" "${SUB}/dockerfile/config-gen/"
  printf 'v0.0.0-test\n' > "${SUB}/.version"
  LIB="${SUB}/dist/script/docker/lib"
  CG="${LIB}/config_gen.sh"
  CG_DF="${SUB}/dockerfile/Dockerfile.config-gen"
  CG_CTX="${SUB}/dockerfile/config-gen"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  : > "${DOCKER_LOG}"
  _CGR_OWN_DIGEST=""
  _CGR_READY_MODE=""
}

_cgr_write_tokens() {
  local _dest="$1"
  shift
  : > "${_dest}"
  if (($# > 0)); then
    printf '%s\0' "$@" > "${_dest}"
  fi
}

_cgr_init_steps() {
  export CGR_STEPS="${BATS_TEST_TMPDIR}/cgr-steps"
  export CGR_INNER_CALLS="${BATS_TEST_TMPDIR}/cgr-inner-calls"
  export CGR_STEP_COUNT="${BATS_TEST_TMPDIR}/cgr-step.count"
  rm -rf -- "${CGR_STEPS}" "${CGR_INNER_CALLS}" "${CGR_STEP_COUNT}" "${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${CGR_STEPS}" "${CGR_INNER_CALLS}" "${BATS_TEST_TMPDIR}/calls"
  printf '0\n' > "${CGR_STEP_COUNT}"
}

_cgr_set_step() {
  local _idx="$1" _rc="$2"
  : > "${CGR_STEPS}/out.${_idx}"
  : > "${CGR_STEPS}/err.${_idx}"
  printf '%s\n' "${_rc}" > "${CGR_STEPS}/rc.${_idx}"
}

_cgr_mock_docker_run() {
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
       run)
         shift
         while (($#)); do
           case "$1" in
             --mount|-v|--volume|--mount=*|--volume=*)
               printf "unexpected mount option: %s\n" "$1" >&2
               exit 99 ;;
             --rm|-i|--user=*) shift ;;
             --user) shift 2 ;;
             *) shift; break ;;
           esac
         done
         [[ "${CGR_DRAIN_STDIN:-0}" == 1 ]] && cat > /dev/null
         _cgr_n="$(cat "${CGR_STEP_COUNT}")"
         _cgr_n=$((_cgr_n + 1))
         printf "%s\n" "${_cgr_n}" > "${CGR_STEP_COUNT}"
         printf "%s\0" "$@" > "${CGR_INNER_CALLS}/call.${_cgr_n}"
         [[ -f "${CGR_STEPS}/out.${_cgr_n}" ]] && cat -- "${CGR_STEPS}/out.${_cgr_n}"
         [[ -f "${CGR_STEPS}/err.${_cgr_n}" ]] && cat -- "${CGR_STEPS}/err.${_cgr_n}" >&2
         exit "$(cat "${CGR_STEPS}/rc.${_cgr_n}")" ;;
       *) exit 1 ;;
     esac'
}

_cgr_stub_native_run() {
  local _d="${1-}"
  if [[ -z "${_d}" ]]; then
    if [[ -z "${_CGR_OWN_DIGEST:-}" ]]; then
      _CGR_OWN_DIGEST="$(_cg_own_digest)"
    fi
    _d="${_CGR_OWN_DIGEST}"
  fi
  local _bin="${BATS_TEST_TMPDIR}/native-bin"
  rm -rf -- "${_bin}"
  mkdir -p "${_bin}"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf 'if [[ "${1:-}" == version ]]; then printf "toolchain 1.27.2\\ndigest %s\\n"; exit 0; fi\n' "${_d}"
    printf '%s\n' \
      '[[ "${CGR_DRAIN_STDIN:-0}" == 1 ]] && cat > /dev/null' \
      '_cgr_n="$(cat "${CGR_STEP_COUNT}")"' \
      '_cgr_n=$((_cgr_n + 1))' \
      'printf "%s\n" "${_cgr_n}" > "${CGR_STEP_COUNT}"' \
      'printf "%s\0" "$@" > "${CGR_INNER_CALLS}/call.${_cgr_n}"' \
      '[[ -f "${CGR_STEPS}/out.${_cgr_n}" ]] && cat -- "${CGR_STEPS}/out.${_cgr_n}"' \
      '[[ -f "${CGR_STEPS}/err.${_cgr_n}" ]] && cat -- "${CGR_STEPS}/err.${_cgr_n}" >&2' \
      'exit "$(cat "${CGR_STEPS}/rc.${_cgr_n}")"'
  } > "${_bin}/config-gen"
  chmod +x "${_bin}/config-gen"
  NATIVE_PATH="${_bin}:${PATH}"
}

_cgr_assert_inner_argv() {
  local _idx="$1"
  shift
  local _f="${CGR_INNER_CALLS}/call.${_idx}"
  [[ -f "${_f}" ]] || fail "missing inner call ${_idx}"
  cmp -s -- "${_f}" <(printf '%s\0' "$@") \
    || fail "inner argv: [$(tr '\0' '|' < "${_f}")], expected [$(printf '%s|' "$@")]"
}

_cgr_assert_docker_run_contract() {
  local _want_image="$1"
  shift
  _cg_assert_recording
  local -a _files _runs=() _words=()
  local _f _v _saw_rm=0 _saw_user="" _got_image=""
  mapfile -t _files < <(_cg_call_files)
  for _f in "${_files[@]}"; do
    IFS= read -r -d '' _v < "${_f}" || true
    [[ "${_v}" != run ]] || _runs+=("${_f}")
  done
  ((${#_runs[@]} == 1)) || fail "${#_runs[@]} docker run calls, not 1"
  while IFS= read -r -d '' _v; do
    _words+=("${_v}")
  done < "${_runs[0]}"
  local _i=1
  while ((_i < ${#_words[@]})); do
    case "${_words[_i]}" in
      --mount|-v|--volume|--mount=*|--volume=*)
        fail "docker run carried mount option: ${_words[_i]}" ;;
      --rm) _saw_rm=1; _i=$((_i + 1)) ;;
      -i) _i=$((_i + 1)) ;;
      --user) _saw_user="${_words[_i + 1]:-}"; _i=$((_i + 2)) ;;
      --user=*) _saw_user="${_words[_i]#--user=}"; _i=$((_i + 1)) ;;
      *) _got_image="${_words[_i]}"; _i=$((_i + 1)); break ;;
    esac
  done
  assert_equal "${_saw_rm}" "1"
  assert_equal "${_saw_user}" "$(id -u):$(id -g)"
  assert_equal "${_got_image}" "${_want_image}"
  local -a _tail=("${_words[@]:_i}")
  cmp -s -- <(printf '%s\0' "${_tail[@]}") <(printf '%s\0' "$@") \
    || fail "docker run container argv: [${_tail[*]}], expected [$*]"
}

_cgr_run_script() {
  local _body="$1"
  local _script="${BATS_TEST_TMPDIR}/cgr-driver.sh"
  printf '%s\n' "${_body}" > "${_script}"
  run --separate-stderr bash "${_script}"
}

_cgr_exec_mode() {
  local _mode="$1" _body="$2"
  if [[ "${_CGR_READY_MODE:-}" != "${_mode}" ]]; then
    if [[ -z "${_CGR_BASE_PATH:-}" ]]; then
      _CGR_BASE_PATH="${PATH}"
    fi
    cleanup_mock_dir || true
    export PATH="${_CGR_BASE_PATH}"
    if [[ "${_mode}" == image ]]; then
      TMPDIR="${BATS_TEST_TMPDIR}" _cgr_mock_docker_run
      _cg_poison_native
    else
      TMPDIR="${BATS_TEST_TMPDIR}" _cg_mock_docker 'exit 99'
      _cgr_stub_native_run
    fi
    _CGR_READY_MODE="${_mode}"
  fi
  if [[ "${_mode}" == image ]]; then
    CONFIG_GEN_FORCE_DOCKER=1 LOG_FORMAT="${CGR_LOG_FORMAT:-json}" _cgr_run_script "${_body}"
  else
    PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=0 LOG_FORMAT="${CGR_LOG_FORMAT:-json}" _cgr_run_script "${_body}"
  fi
}

@test "config-gen: run decodes multi-query stream with present empty, present zero-record, absent and multi-record flattening" {
  _cgr_seed_subtree
  local _mode _out_file="${BATS_TEST_TMPDIR}/decoded.txt"
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" \
      CG1 \
      A 0 present 1 1 value "" \
      A 1 present 0 \
      A 2 absent 0 \
      A 3 present 3 2 k0 v0 k1 v1 0 1 k2 v2 \
      END 4
    _cgr_exec_mode "${_mode}" "
source '${CG}'
config_gen_run ans 4 --layer 'a b.toml' --query 'q=1'
rc=\$?
{
  printf 'status=%s:%s\n' \"\${#ans_status[@]}\" \"\${ans_status[*]}\"
  printf 'nrec=%s:%s\n' \"\${#ans_nrec[@]}\" \"\${ans_nrec[*]}\"
  printf '0_nf=%s:%s\n' \"\${#ans_0_nfield[@]}\" \"\${ans_0_nfield[*]}\"
  printf '0_nm=%s:%s\n' \"\${#ans_0_name[@]}\" \"\${ans_0_name[*]}\"
  printf '0_vl=%s:[%s]\n' \"\${#ans_0_value[@]}\" \"\${ans_0_value[0]-UNSET}\"
  printf '1_cnt=%s,%s,%s\n' \"\${#ans_1_nfield[@]}\" \"\${#ans_1_name[@]}\" \"\${#ans_1_value[@]}\"
  printf '2_cnt=%s,%s,%s\n' \"\${#ans_2_nfield[@]}\" \"\${#ans_2_name[@]}\" \"\${#ans_2_value[@]}\"
  printf '3_nf=%s:%s\n' \"\${#ans_3_nfield[@]}\" \"\${ans_3_nfield[*]}\"
  printf '3_nm=%s:%s\n' \"\${#ans_3_name[@]}\" \"\${ans_3_name[*]}\"
  printf '3_vl=%s:%s\n' \"\${#ans_3_value[@]}\" \"\${ans_3_value[*]}\"
} > '${_out_file}'
exit \"\${rc}\"
"
    assert_success
    assert_output ""
    assert_equal "${stderr}" ""
    run cat -- "${_out_file}"
    assert_line "status=4:present present absent present"
    assert_line "nrec=4:1 0 0 3"
    assert_line "0_nf=1:1"
    assert_line "0_nm=1:value"
    assert_line "0_vl=1:[]"
    assert_line "1_cnt=0,0,0"
    assert_line "2_cnt=0,0,0"
    assert_line "3_nf=3:2 0 1"
    assert_line "3_nm=3:k0 k1 k2"
    assert_line "3_vl=3:v0 v1 v2"
    if [[ "${_mode}" == image ]]; then
      _cgr_assert_docker_run_contract "$(_expected_tag)" run --format nul --layer "a b.toml" --query "q=1"
      assert_cg_calls image run
    else
      _cgr_assert_inner_argv 1 run --format nul --layer "a b.toml" --query "q=1"
      assert_cg_calls
    fi
  done
}

@test "config-gen: run preserves tab, CR, LF, dollar, backtick, quotes, backslash, glob, hyphen and unicode byte-for-byte" {
  _cgr_seed_subtree
  local -a _names=(f_tab f_cr f_lf f_dollar f_tick f_quotes f_bs f_glob f_hyphen f_uni)
  local -a _vals=(
    $'a\tb\t'
    $'a\rb\r\nc'
    $'line1\nline2\n\n'
    '$HOME $(touch pwn) ${PATH}'
    '`echo pwn` a`b`c'
    "'single' \"double\""
    '\n \\ \0 trail\'
    ' * ? [a-z] '
    '-n -e --'
    '中文測試 café 🚀'
  )
  local _k _mode _got_dir="${BATS_TEST_TMPDIR}/bytes"
  mkdir -p "${_got_dir}"
  for ((_k = 0; _k < ${#_vals[@]}; _k++)); do
    printf '%s' "${_vals[_k]}" > "${_got_dir}/exp.${_k}"
  done
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" \
      CG1 A 0 present 1 10 \
      "${_names[0]}" "${_vals[0]}" "${_names[1]}" "${_vals[1]}" \
      "${_names[2]}" "${_vals[2]}" "${_names[3]}" "${_vals[3]}" \
      "${_names[4]}" "${_vals[4]}" "${_names[5]}" "${_vals[5]}" \
      "${_names[6]}" "${_vals[6]}" "${_names[7]}" "${_vals[7]}" \
      "${_names[8]}" "${_vals[8]}" "${_names[9]}" "${_vals[9]}" \
      END 1
    rm -f -- "${_got_dir}"/got.* "${_got_dir}/names.txt"
    _cgr_exec_mode "${_mode}" "
source '${CG}'
config_gen_run ans 1
rc=\$?
printf '%s\n' \"\${ans_0_name[@]}\" > '${_got_dir}/names.txt'
for ((i = 0; i < \${#ans_0_value[@]}; i++)); do
  printf '%s' \"\${ans_0_value[i]}\" > '${_got_dir}/got.'\"\${i}\"
done
exit \"\${rc}\"
"
    assert_success
    assert_output ""
    assert_equal "${stderr}" ""
    cmp -s -- "${_got_dir}/names.txt" <(printf '%s\n' "${_names[@]}") \
      || fail "field names differed in ${_mode} mode"
    for ((_k = 0; _k < ${#_vals[@]}; _k++)); do
      cmp -s -- "${_got_dir}/got.${_k}" "${_got_dir}/exp.${_k}" \
        || fail "field ${_names[_k]} differed in ${_mode} mode"
    done
  done
}

@test "config-gen: run accepts zero queries and clears prior answer arrays" {
  _cgr_seed_subtree
  local _mode _state="${BATS_TEST_TMPDIR}/zero.state"
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 END 0
    _cgr_exec_mode "${_mode}" "
source '${CG}'
ans_status=(present)
ans_nrec=(1)
ans_0_nfield=(1)
ans_0_name=(k)
ans_0_value=(v)
ans_dir=/keep
config_gen_run ans 0
rc=\$?
{
  printf 'status_len=%s\n' \"\${#ans_status[@]}\"
  printf 'nrec_len=%s\n' \"\${#ans_nrec[@]}\"
  printf 'dir=%s\n' \"\${ans_dir}\"
  printf 'old0=%s\n' \"\$(compgen -v | grep -E '^ans_[0-9]+_(nfield|name|value)$' | LC_ALL=C sort | tr '\n' ',')\"
} > '${_state}'
exit \"\${rc}\"
"
    assert_success
    assert_output ""
    assert_equal "${stderr}" ""
    run cat -- "${_state}"
    assert_line "status_len=0"
    assert_line "nrec_len=0"
    assert_line "dir=/keep"
    assert_line "old0="
    if [[ "${_mode}" == image ]]; then
      _cgr_assert_docker_run_contract "$(_expected_tag)" run --format nul
      assert_cg_calls image run
    else
      _cgr_assert_inner_argv 1 run --format nul
      assert_cg_calls
    fi
  done
}

@test "config-gen: run honours CONFIG_GEN_IMAGE, CONFIG_GEN_FORCE_DOCKER=1 and falls back on stale native digest" {
  _cgr_seed_subtree
  local _seen="${BATS_TEST_TMPDIR}/seen.txt"

  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value pinned END 1
  _cgr_mock_docker_run
  _cg_poison_native
  CONFIG_GEN_IMAGE=config-gen:pinned-1866 CONFIG_GEN_FORCE_DOCKER=1 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
config_gen_run ans 1
rc=\$?
printf '%s:%s\n' \"\${ans_status[0]-}\" \"\${ans_0_value[0]-}\" > '${_seen}'
exit \"\${rc}\"
"
  assert_success
  assert_equal "$(cat -- "${_seen}")" "present:pinned"
  _cgr_assert_docker_run_contract config-gen:pinned-1866 run --format nul
  assert_cg_calls run

  cleanup_mock_dir || true
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value forced END 1
  _cgr_mock_docker_run
  _cgr_stub_native_run
  PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=1 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
config_gen_run ans 1
rc=\$?
printf '%s:%s\n' \"\${ans_status[0]-}\" \"\${ans_0_value[0]-}\" > '${_seen}'
exit \"\${rc}\"
"
  assert_success
  assert_equal "$(cat -- "${_seen}")" "present:forced"
  assert_cg_calls image run

  cleanup_mock_dir || true
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value fallback END 1
  _cgr_mock_docker_run
  _cgr_stub_native_run ffffffffffff
  PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=0 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
config_gen_run ans 1
rc=\$?
printf '%s:%s\n' \"\${ans_status[0]-}\" \"\${ans_0_value[0]-}\" > '${_seen}'
exit \"\${rc}\"
"
  assert_success
  assert_equal "$(cat -- "${_seen}")" "present:fallback"
  assert_equal "$(log_event_ids "${stderr}" | grep -cx config_gen_native_stale)" 1
  assert_cg_calls image run
}

@test "config-gen: run publishes into caller prefixes named like common locals and removes its temp directory on success" {
  _cgr_seed_subtree
  local _p _seen="${BATS_TEST_TMPDIR}/prefix.seen" _tmpd="${BATS_TEST_TMPDIR}/cgr-tmpd"
  mkdir -p "${_tmpd}"
  _cgr_stub_native_run
  _cg_mock_docker 'exit 99'
  for _p in _out _tmp _rc _i _n _dir _status _nrec _name _value; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value ok END 1
    TMPDIR="${_tmpd}" PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=0 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
config_gen_run ${_p} 1
rc=\$?
printf '%s:%s\n' \"\${${_p}_status[0]-}\" \"\${${_p}_0_value[0]-}\" > '${_seen}'
exit \"\${rc}\"
"
    assert_success
    assert_output ""
    assert_equal "${stderr}" ""
    assert_equal "$(cat -- "${_seen}")" "present:ok"
    run find "${_tmpd}" -mindepth 1
    assert_output ""
  done
  cleanup_mock_dir || true
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value ok END 1
  _cgr_mock_docker_run
  _cg_poison_native
  TMPDIR="${_tmpd}" CONFIG_GEN_FORCE_DOCKER=1 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
config_gen_run ans 1
"
  assert_success
  run find "${_tmpd}" -mindepth 1
  assert_output ""
}

_cgr_run_refusal_case() {
  local _mode="$1" _nq="$2" _vars="$3" _keep="$4"
  _cgr_exec_mode "${_mode}" "
source '${CG}'
ans_status=(stale)
ans_nrec=(9)
ans_0_nfield=(1)
ans_0_name=(oldk)
ans_0_value=(oldv)
ans_dir=/keep
config_gen_run ans '${_nq}'
rc=\$?
compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' | LC_ALL=C sort > '${_vars}' || true
printf '%s\n' \"\${ans_dir}\" > '${_keep}'
exit \"\${rc}\"
"
}

@test "config-gen: run refuses missing header, bad frame tag, bad status and absent with records as config_gen_stream_malformed" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _mode _shape _nq
  for _mode in image native; do
    for _shape in no_header bad_header bad_tag bad_status empty_status absent_recs; do
      _cgr_init_steps
      _cgr_set_step 1 0
      _nq=1
      case "${_shape}" in
        no_header) _cgr_write_tokens "${CGR_STEPS}/out.1" A 0 present 0 END 1 ;;
        bad_header) _nq=0; _cgr_write_tokens "${CGR_STEPS}/out.1" CG2 END 0 ;;
        bad_tag) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 X 0 present 0 END 1 ;;
        bad_status) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 yes 0 END 1 ;;
        empty_status) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 "" 0 END 1 ;;
        absent_recs) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 absent 1 0 END 1 ;;
      esac
      _cgr_run_refusal_case "${_mode}" "${_nq}" "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
    done
  done
}

@test "config-gen: run refuses wrong index order and count mismatches as config_gen_stream_malformed" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _mode _shape _nq
  for _mode in image native; do
    for _shape in start_one skip_idx dup_idx end_high end_low fewer_than_req more_than_req; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_shape}" in
        start_one) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 1 present 0 END 1 ;;
        skip_idx) _nq=2; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 A 2 present 0 END 2 ;;
        dup_idx) _nq=2; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 A 0 present 0 END 2 ;;
        end_high) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 2 ;;
        end_low) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 0 ;;
        fewer_than_req) _nq=2; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1 ;;
        more_than_req) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 A 1 present 0 END 2 ;;
      esac
      _cgr_run_refusal_case "${_mode}" "${_nq}" "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
    done
  done
}

@test "config-gen: run refuses non-canonical numbers, overflow and arithmetic injection without evaluating them" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _pwn="${BATS_TEST_TMPDIR}/arith.pwned"
  local _inj="a[\$(touch '${_pwn}')]"
  local _pos _bad
  for _pos in idx nrec nfield end; do
    for _bad in 00 01 08 +0 +1 -1 "" 999999999999999999999999999999 "${_inj}"; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_pos}" in
        idx) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A "${_bad}" present 0 END 1 ;;
        nrec) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present "${_bad}" 0 END 1 ;;
        nfield) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 "${_bad}" k v END 1 ;;
        end) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END "${_bad}" ;;
      esac
      _cgr_run_refusal_case native 1 "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
      [[ ! -e "${_pwn}" ]] || fail "arithmetic injection executed for ${_pos}=${_bad}"
    done
  done
}

@test "config-gen: run refuses truncated streams and missing END trailer as config_gen_stream_truncated" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _tmpd="${BATS_TEST_TMPDIR}/trunc-tmpd" _mode _shape
  mkdir -p "${_tmpd}"
  for _mode in image native; do
    for _shape in empty hdr_nonul no_end end_nocnt end_nonul no_val val_nonul no_nfield; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_shape}" in
        empty) : > "${CGR_STEPS}/out.1" ;;
        hdr_nonul) printf 'CG1' > "${CGR_STEPS}/out.1" ;;
        no_end) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 ;;
        end_nocnt) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END ;;
        end_nonul) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END; printf '1' >> "${CGR_STEPS}/out.1" ;;
        no_val) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value ;;
        val_nonul) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 value; printf 'x' >> "${CGR_STEPS}/out.1" ;;
        no_nfield) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 ;;
      esac
      TMPDIR="${_tmpd}" _cgr_run_refusal_case "${_mode}" 1 "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_truncated
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
      run find "${_tmpd}" -mindepth 1
      assert_output ""
    done
  done
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0
  CGR_LOG_FORMAT=text _cgr_run_refusal_case native 1 "${_vars}" "${_keep}"
  assert_failure 1
  assert_output ""
  assert_stderr_contains "[config_gen] ERROR:"
  assert_stderr_contains "config_gen_run: the answer stream ended before a complete END trailer"
  refute_stderr_contains "ERROR: config_gen_stream_truncated"
}

@test "config-gen: run refuses trailing bytes after END trailer as config_gen_stream_malformed" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _tmpd="${BATS_TEST_TMPDIR}/trail-tmpd" _mode _tail
  mkdir -p "${_tmpd}"
  for _mode in image native; do
    for _tail in char newline nul; do
      _cgr_init_steps
      _cgr_set_step 1 0
      _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1
      case "${_tail}" in
        char) printf 'x' >> "${CGR_STEPS}/out.1" ;;
        newline) printf '\n' >> "${CGR_STEPS}/out.1" ;;
        nul) printf '\000' >> "${CGR_STEPS}/out.1" ;;
      esac
      TMPDIR="${_tmpd}" _cgr_run_refusal_case "${_mode}" 1 "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
      run find "${_tmpd}" -mindepth 1
      assert_output ""
    done
  done
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1
  printf 'x' >> "${CGR_STEPS}/out.1"
  CGR_LOG_FORMAT=text _cgr_run_refusal_case native 1 "${_vars}" "${_keep}"
  assert_failure 1
  assert_output ""
  assert_stderr_contains "[config_gen] ERROR:"
  assert_stderr_contains "config_gen_run: the answer stream does not match the expected format or query count"
  refute_stderr_contains "ERROR: config_gen_stream_malformed"
}

@test "config-gen: nonzero status suppresses complete and partial answers even with diagnostics" {
  _cgr_seed_subtree
  local _mode _rc _vars="$BATS_TEST_TMPDIR/vars" _keep="$BATS_TEST_TMPDIR/keep"
  local _tmp="$BATS_TEST_TMPDIR/scratch"
  mkdir "$_tmp"
  for _mode in image native; do
    for _rc in 1 4 7; do
      _cgr_init_steps
      _cgr_set_step 1 "$_rc"
      case "$_rc" in
        1) _cgr_write_tokens "$CGR_STEPS/out.1" CG1 A 0 present 1 1 k v END 1 ;;
        4)
          _cgr_write_tokens "$CGR_STEPS/out.1" CG1 A 0 present 1 1 k
          _cgr_write_tokens "$CGR_STEPS/err.1" D error config_gen_output_failed - 0 0 "" "write failed"
          ;;
      esac
      TMPDIR="$_tmp" _cgr_run_refusal_case "$_mode" 1 "$_vars" "$_keep"
      assert_refusal "$_rc" config_gen_run_failed "status=$_rc"
      if [[ "$_rc" == 4 ]]; then
        assert_logged_event config_gen_output_failed
        assert_stderr_contains "write failed"
      fi
      refute_stderr_contains config_gen_stream_
      [[ -f "$_vars" && ! -s "$_vars" ]]
      assert_equal "$(cat "$_keep")" /keep
      run find "$_tmp" -mindepth 1
      assert_output ""
    done
  done
}

@test "config-gen: a failed two-query run clears all five prior answers and preserves unrelated variables" {
  _cgr_seed_subtree
  local _mode
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "$CGR_STEPS/out.1" CG1 \
      A 0 present 1 1 k a A 1 present 1 1 k b A 2 present 1 1 k c \
      A 3 present 1 1 k d A 4 present 1 1 k e END 5
    _cgr_set_step 2 4
    _cgr_write_tokens "$CGR_STEPS/out.2" CG1 A 0 present 0
    _cgr_exec_mode "$_mode" "
source '$CG'
ans_dir=/keep
ans_4_value_extra=other
ans_x_name=label
config_gen_run ans 5 || exit \$?
[[ \${ans_4_value[0]} == e ]] || exit 90
config_gen_run ans 2
rc=\$?
[[ \$ans_dir == /keep && \$ans_4_value_extra == other && \$ans_x_name == label ]] || exit 91
compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' && exit 92
exit \$rc
"
    assert_refusal 4 config_gen_run_failed "status=4"
    assert_equal "$(cat "$CGR_STEP_COUNT")" 2
  done
}

@test "config-gen: invalid run arguments return usage status before selecting or starting a producer" {
  _cgr_seed_subtree
  local _args
  for _args in "" ans "'' 1" "9bad 1" "bad-name 1" "ans[0] 1" "_cgr_tmp 1" \
    "ans ''" "ans -1" "ans +1" "ans 01" "ans 08" "ans xyz" "ans 999999999999999999999999"; do
    _cgr_init_steps
    _cgr_exec_mode image "
source '$CG'
ans_status=(old)
ans_9_name=(key)
ans_dir=keep
config_gen_run $_args
rc=\$?
[[ \$ans_dir == keep ]] || exit 91
if [[ '$_args' == ans* && '$_args' != ans\[* ]]; then
  declare -p ans_status 2>/dev/null && exit 92
  declare -p ans_9_name 2>/dev/null && exit 93
fi
exit \$rc
"
    assert_refusal 2 config_gen_usage_invalid
    assert_cg_calls
    assert_equal "$(cat "$CGR_STEP_COUNT")" 0
  done
}

@test "config-gen: a failed run with only a diagnostic frame returns its status without config_gen_run_failed" {
  _cgr_seed_subtree
  local _mode _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 3
    _cgr_write_tokens "${CGR_STEPS}/err.1" D error config_gen_output_failed - 0 0 "" "disk full"
    rm -f -- "${_vars}" "${_keep}"
    _cgr_run_refusal_case "${_mode}" 1 "${_vars}" "${_keep}"
    assert_refusal 3 config_gen_output_failed "disk full"
    refute_stderr_contains config_gen_run_failed config_gen_stream_
    [[ -f "${_vars}" && ! -s "${_vars}" ]] || fail "answers left in ${_mode} mode: $(cat -- "${_vars}")"
    assert_equal "$(cat -- "${_keep}")" "/keep"
  done
}

@test "config-gen: run refuses a cut at every field, wrapping numbers and an answerless stream" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _shape _nq _pos _bad
  for _shape in hdr_only tag_only index_only status_only name_missing second_field second_record second_frame tag_nonul index_nonul nrec_nonul; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _nq=1
    case "${_shape}" in
      hdr_only) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 ;;
      tag_only) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A ;;
      index_only) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 ;;
      status_only) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present ;;
      name_missing) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 ;;
      second_field) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 2 k v ;;
      second_record) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 2 1 k v ;;
      second_frame) _nq=2; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 ;;
      tag_nonul) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1; printf 'A' >> "${CGR_STEPS}/out.1" ;;
      index_nonul) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A; printf '0' >> "${CGR_STEPS}/out.1" ;;
      nrec_nonul) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present; printf '0' >> "${CGR_STEPS}/out.1" ;;
    esac
    _cgr_run_refusal_case native "${_nq}" "${_vars}" "${_keep}"
    assert_refusal 1 config_gen_stream_truncated
    assert_equal "$(cat -- "${_vars}")" ""
  done
  for _pos in idx nrec nfield end; do
    for _bad in 9223372036854775808 18446744073709551616 18446744073709551617 " 0" $'0\n' 0x0; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_pos}" in
        idx) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A "${_bad}" present 0 END 1 ;;
        nrec) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present "${_bad}" END 1 ;;
        nfield) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 "${_bad}" END 1 ;;
        end) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END "${_bad}" ;;
      esac
      _cgr_run_refusal_case native 1 "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
    done
  done
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 END 0
  _cgr_run_refusal_case native 1 "${_vars}" "${_keep}"
  assert_refusal 1 config_gen_stream_malformed
  assert_equal "$(cat -- "${_vars}")" ""
}

@test "config-gen: run answers a set -euo pipefail caller and leaves no temp directory" {
  _cgr_seed_subtree
  local _mode _out_file="${BATS_TEST_TMPDIR}/strict.seen" _tmpd="${BATS_TEST_TMPDIR}/strict-tmpd"
  mkdir -p "${_tmpd}"
  local _body="
set -euo pipefail
source '${CG}'
export TMPDIR='${_tmpd}'
config_gen_run ans 3
set +u
printf '%s|%s|%s|%s|%s\n' \"\${ans_status[*]}\" \"\${ans_nrec[*]}\" \"\${ans_2_nfield[*]}\" \"\${ans_2_name[*]}\" \"\${ans_2_value[*]}\" > '${_out_file}'
"
  for _mode in image native; do
    rm -f -- "${_out_file}"
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 A 1 absent 0 A 2 present 2 0 1 k v END 3
    _cgr_exec_mode "${_mode}" "${_body}"
    assert_success
    assert_equal "${stderr}" ""
    assert_equal "$(cat -- "${_out_file}")" "present absent present|0 0 2|0 1|k|v"
    run find "${_tmpd}" -mindepth 1
    assert_output ""

    rm -f -- "${_out_file}"
    _cgr_init_steps
    _cgr_set_step 1 4
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0
    _cgr_exec_mode "${_mode}" "${_body}"
    assert_refusal 4 config_gen_run_failed "status=4"
    [[ ! -e "${_out_file}" ]] || fail "the caller went on after a failed run"
    run find "${_tmpd}" -mindepth 1
    assert_output ""

    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0
    _cgr_exec_mode "${_mode}" "${_body}"
    assert_refusal 1 config_gen_stream_truncated
    [[ ! -e "${_out_file}" ]] || fail "the caller went on after a truncated stream"
    run find "${_tmpd}" -mindepth 1
    assert_output ""
  done
}

@test "config-gen: run clears prior answers when no image can be built and keeps look-alike variables" {
  _cgr_seed_subtree
  _mock_docker fail
  _cg_poison_native
  CONFIG_GEN_FORCE_DOCKER=1 LOG_FORMAT=json _cgr_run_script "
source '${CG}'
ans_status=(old)
ans_nrec=(1)
ans_12_nfield=(1)
ans_12_name=(k)
ans_12_value=(v)
ans_b_status=(keep1)
ans_b_0_value=(keep2)
xans_status=(keep3)
ans_statusx=keep4
ans_nrec_total=keep5
ans_0_values=keep6
config_gen_run ans 1
rc=\$?
compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' && exit 92
[[ \"\${ans_b_status[0]-} \${ans_b_0_value[0]-} \${xans_status[0]-}\" == 'keep1 keep2 keep3' ]] || exit 93
[[ \"\${ans_statusx-} \${ans_nrec_total-} \${ans_0_values-}\" == 'keep4 keep5 keep6' ]] || exit 94
exit \"\${rc}\"
"
  assert_refusal 1 config_gen_build_failed
  assert_cg_calls image build image
}

@test "config-gen: run refuses a query count that wraps or carries an expression without evaluating it" {
  _cgr_seed_subtree
  local _nq _pwn="${BATS_TEST_TMPDIR}/count.pwned"
  for _nq in 9223372036854775808 18446744073709551617 " 1" $'1\n' 0x1 "1+0" "a[\$(touch '${_pwn}')]"; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1
    export CGR_NQ="${_nq}"
    _cgr_exec_mode native "
source '${CG}'
config_gen_run ans \"\${CGR_NQ}\"
"
    assert_refusal 2 config_gen_usage_invalid
    assert_equal "$(cat -- "${CGR_STEP_COUNT}")" 0
    [[ ! -e "${_pwn}" ]] || fail "query count expression was evaluated"
  done
}

@test "config-gen: run counts the frames themselves when END agrees with the query count" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _mode _shape _nq
  for _mode in image native; do
    for _shape in one_of_two two_of_one one_of_zero; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_shape}" in
        one_of_two) _nq=2; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 2 ;;
        two_of_one) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 A 1 present 0 END 1 ;;
        one_of_zero) _nq=0; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 0 ;;
      esac
      rm -f -- "${_vars}" "${_keep}"
      _cgr_run_refusal_case "${_mode}" "${_nq}" "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
    done
  done
}

@test "config-gen: a failed run leaves no prior answer visible behind the caller's local arrays" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen"
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0
  _cgr_exec_mode native "
source '${CG}'
ans_status=(global)
ans_nrec=(1)
ans_0_nfield=(1)
ans_0_name=(k)
ans_0_value=(global)
inner() {
  local -a ans_status=(inner) ans_nrec=(1) ans_0_nfield=(1) ans_0_name=(k) ans_0_value=(inner)
  local rc=0
  config_gen_run ans 1 || rc=\$?
  compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' > '${_vars}'
  return \"\${rc}\"
}
outer() {
  local -a ans_status=(outer) ans_nrec=(1) ans_0_nfield=(1) ans_0_name=(k) ans_0_value=(outer)
  inner
}
outer
"
  assert_refusal 1 config_gen_stream_truncated
  assert_equal "$(cat -- "${_vars}")" ""
}

@test "config-gen: run refuses a prefix that carries an expression or whitespace without evaluating it" {
  _cgr_seed_subtree
  local _prefix _pwn="${BATS_TEST_TMPDIR}/prefix.pwned"
  for _prefix in "a[\$(touch '${_pwn}')]" "ans;touch '${_pwn}'" "ans b" $'ans\n'; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1
    export CGR_PREFIX="${_prefix}"
    _cgr_exec_mode native "
source '${CG}'
config_gen_run \"\${CGR_PREFIX}\" 1
"
    assert_refusal 2 config_gen_usage_invalid
    assert_equal "$(cat -- "${CGR_STEP_COUNT}")" 0
    [[ ! -e "${_pwn}" ]] || fail "prefix expression was evaluated"
  done
}

@test "config-gen: run refuses a wrong END trailer tag as config_gen_stream_malformed" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/vars.seen" _keep="${BATS_TEST_TMPDIR}/keep.seen"
  local _mode _shape _nq
  for _mode in image native; do
    for _shape in bad_end_one bad_end_zero empty_end_tag; do
      _cgr_init_steps
      _cgr_set_step 1 0
      case "${_shape}" in
        bad_end_one) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 FIN 1 ;;
        bad_end_zero) _nq=0; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 FIN 0 ;;
        empty_end_tag) _nq=1; _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 "" 1 ;;
      esac
      rm -f -- "${_vars}" "${_keep}"
      _cgr_run_refusal_case "${_mode}" "${_nq}" "${_vars}" "${_keep}"
      assert_refusal 1 config_gen_stream_malformed
      assert_equal "$(cat -- "${_vars}")" ""
      assert_equal "$(cat -- "${_keep}")" "/keep"
    done
  done
}

@test "config-gen: run does not consume caller stdin in a while-read loop" {
  _cgr_seed_subtree
  local _mode _in="${BATS_TEST_TMPDIR}/lines.in" _out="${BATS_TEST_TMPDIR}/lines.out"
  printf 'a\nb\nc\n' > "${_in}"
  for _mode in image native; do
    _cgr_init_steps
    _cgr_set_step 1 0
    _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 k v1 END 1
    _cgr_set_step 2 0
    _cgr_write_tokens "${CGR_STEPS}/out.2" CG1 A 0 present 1 1 k v2 END 1
    _cgr_set_step 3 0
    _cgr_write_tokens "${CGR_STEPS}/out.3" CG1 A 0 present 1 1 k v3 END 1
    rm -f -- "${_out}"
    CGR_DRAIN_STDIN=1 _cgr_exec_mode "${_mode}" "
source '${CG}'
while IFS= read -r _line; do
  config_gen_run ans 1 || exit \$?
  printf '%s:%s\n' \"\${_line}\" \"\${ans_0_value[0]-}\"
done < '${_in}' > '${_out}'
"
    assert_success
    assert_output ""
    assert_equal "${stderr}" ""
    assert_equal "$(cat -- "${_out}")" $'a:v1\nb:v2\nc:v3'
    assert_equal "$(cat -- "${CGR_STEP_COUNT}")" 3
  done
}

@test "config-gen: run clears caller nameref answer names without looping or touching their targets" {
  _cgr_seed_subtree
  _cg_mock_docker 'exit 99'
  _cgr_stub_native_run
  local _out="${BATS_TEST_TMPDIR}/nameref.out" _vars="${BATS_TEST_TMPDIR}/nameref.vars"
  local _script="${BATS_TEST_TMPDIR}/nameref-driver.sh"

  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 k v END 1
  printf '%s\n' "
source '${CG}'
real=keep
declare -n ans_status=real
config_gen_run ans 1
rc=\$?
printf '%s|%s|%s\n' \"\${ans_status[0]-}\" \"\${ans_0_value[0]-}\" \"\${real-UNSET}\" > '${_out}'
exit \"\${rc}\"
" > "${_script}"
  PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=0 LOG_FORMAT=json run --separate-stderr timeout 10 bash "${_script}"
  assert_success
  assert_output ""
  assert_equal "${stderr}" ""
  assert_equal "$(cat -- "${_out}")" "present|v|keep"

  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0
  printf '%s\n' "
source '${CG}'
real=keep2
declare -n ans_0_value=real
config_gen_run ans 1
rc=\$?
compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' | LC_ALL=C sort > '${_vars}' || true
printf '%s\n' \"\${real-UNSET}\" > '${_out}'
exit \"\${rc}\"
" > "${_script}"
  PATH="${NATIVE_PATH}" CONFIG_GEN_FORCE_DOCKER=0 LOG_FORMAT=json run --separate-stderr timeout 10 bash "${_script}"
  assert_refusal 1 config_gen_stream_truncated
  assert_equal "$(cat -- "${_vars}")" ""
  assert_equal "$(cat -- "${_out}")" "keep2"
}

@test "config-gen: run strips pre-declared integer array attribute so answer values are not evaluated" {
  _cgr_seed_subtree
  local _pwn="${BATS_TEST_TMPDIR}/attr.pwned" _got="${BATS_TEST_TMPDIR}/attr.got"
  local _payload="a[\$(touch '${_pwn}')]"
  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 k "${_payload}" END 1
  _cgr_exec_mode native "
source '${CG}'
declare -ai ans_status
declare -ai ans_0_name
declare -ai ans_0_value
config_gen_run ans 1
rc=\$?
printf '%s|%s|%s' \"\${ans_status[0]-}\" \"\${ans_0_name[0]-}\" \"\${ans_0_value[0]-}\" > '${_got}'
exit \"\${rc}\"
"
  assert_success
  assert_output ""
  assert_equal "${stderr}" ""
  [[ ! -e "${_pwn}" ]] || fail "integer array attribute evaluated response value"
  cmp -s -- "${_got}" <(printf 'present|k|%s' "${_payload}") \
    || fail "decoded values differed: [$(cat -- "${_got}")], expected [present|k|${_payload}]"
}

@test "config-gen: run refuses wrong-case tags and statuses under nocasematch and preserves caller shopt" {
  _cgr_seed_subtree
  local _vars="${BATS_TEST_TMPDIR}/ncm.vars" _opt="${BATS_TEST_TMPDIR}/ncm.opt" _keep="${BATS_TEST_TMPDIR}/ncm.keep"
  local _shape
  for _shape in lower_hdr lower_tag upper_present upper_absent lower_end; do
    _cgr_init_steps
    _cgr_set_step 1 0
    case "${_shape}" in
      lower_hdr) _cgr_write_tokens "${CGR_STEPS}/out.1" cg1 A 0 present 0 END 1 ;;
      lower_tag) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 a 0 present 0 END 1 ;;
      upper_present) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 PRESENT 0 END 1 ;;
      upper_absent) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 ABSENT 0 END 1 ;;
      lower_end) _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 end 1 ;;
    esac
    rm -f -- "${_vars}" "${_opt}" "${_keep}"
    _cgr_exec_mode native "
source '${CG}'
ans_status=(stale)
ans_STATUS=keep
shopt -s nocasematch
config_gen_run ans 1
rc=\$?
shopt -q nocasematch && printf 'on\n' > '${_opt}' || printf 'off\n' > '${_opt}'
compgen -v | grep -E '^ans_(status|nrec|[0-9]+_(nfield|name|value))$' | LC_ALL=C sort > '${_vars}' || true
printf '%s\n' \"\${ans_STATUS-UNSET}\" > '${_keep}'
exit \"\${rc}\"
"
    assert_refusal 1 config_gen_stream_malformed
    assert_equal "$(cat -- "${_opt}")" "on"
    assert_equal "$(cat -- "${_vars}")" ""
    assert_equal "$(cat -- "${_keep}")" "keep"
  done

  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 1 1 k v END 1
  rm -f -- "${_opt}" "${_keep}"
  _cgr_exec_mode native "
source '${CG}'
ans_STATUS=keep
shopt -s nocasematch
config_gen_run ans 1
rc=\$?
shopt -q nocasematch && printf 'on\n' > '${_opt}' || printf 'off\n' > '${_opt}'
printf '%s|%s\n' \"\${ans_status[0]-}\" \"\${ans_STATUS-UNSET}\" > '${_keep}'
exit \"\${rc}\"
"
  assert_success
  assert_equal "$(cat -- "${_opt}")" "on"
  assert_equal "$(cat -- "${_keep}")" "present|keep"

  _cgr_init_steps
  _cgr_set_step 1 0
  _cgr_write_tokens "${CGR_STEPS}/out.1" CG1 A 0 present 0 END 1
  rm -f -- "${_opt}"
  _cgr_exec_mode native "
source '${CG}'
shopt -u nocasematch
config_gen_run ans 1
rc=\$?
shopt -q nocasematch && printf 'on\n' > '${_opt}' || printf 'off\n' > '${_opt}'
exit \"\${rc}\"
"
  assert_success
  assert_equal "$(cat -- "${_opt}")" "off"
}
