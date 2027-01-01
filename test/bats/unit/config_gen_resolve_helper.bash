#!/usr/bin/env bash

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  ROOT=/source
  unset CONFIG_GEN_IMAGE TOML_BRIDGE_IMAGE
  export TOML_BRIDGE_FORCE_DOCKER=1
}

teardown() {
  cleanup_mock_dir || true
}

# _seed_cg_subtree
#   A vendored subtree (prefix `vendored`, not `.base`: the prefix is the
#   consumer's to name) with its own lib copy, the config generator's build
#   inputs and the bridge's, and the `.version` + `dist/` markers.
_seed_cg_subtree() {
  SUB="${BATS_TEST_TMPDIR}/consumer/vendored"
  mkdir -p "${SUB}/dist/script/docker" "${SUB}/dockerfile"
  cp -a "${ROOT}/dist/script/docker/lib" "${SUB}/dist/script/docker/lib"
  cp -a "${ROOT}/dockerfile/Dockerfile.config-gen" "${SUB}/dockerfile/"
  cp -a "${ROOT}/dockerfile/config-gen" "${SUB}/dockerfile/config-gen"
  find "${SUB}/dockerfile/config-gen" \
    \( -type d -name testdata -o -type f -name '*_test.go' \) \
    -prune -exec rm -rf -- {} +
  cp -a "${ROOT}/dockerfile/Dockerfile.toml-bridge" "${SUB}/dockerfile/"
  cp -a "${ROOT}/dockerfile/toml_bridge.py" "${SUB}/dockerfile/"
  printf 'v0.0.0-test\n' > "${SUB}/.version"
  LIB="${SUB}/dist/script/docker/lib"
  CG="${LIB}/config_gen.sh"
  TB="${LIB}/toml_bridge.sh"
  CG_DF="${SUB}/dockerfile/Dockerfile.config-gen"
  CG_CTX="${SUB}/dockerfile/config-gen"
  export DOCKER_LOG="${BATS_TEST_TMPDIR}/docker.log"
  : > "${DOCKER_LOG}"
}

# _cg_mock_docker <body>
#   The only installer of a docker stub in this spec. The stub starts with
#   one recorder: each call's argv, NUL-joined, goes to ${CG_CALLS}/call.<n>
#   (n = 1, 2, ... in call order), and the `$*` line is appended to
#   DOCKER_LOG (read by _count_inspects and the resolve rows). The call
#   `docker __cg_probe` is recorded and answered with exit 0 and nothing
#   else; every other call then runs <body>. Whether a call is recorded no
#   longer depends on which stub a row installs (base#1470).
_cg_mock_docker() {
  export CG_CALLS="${BATS_TEST_TMPDIR}/calls"
  mkdir -p "${CG_CALLS}"
  create_mock_dir
  mock_cmd "docker" \
    '_cg_n=1
     while [[ -e "${CG_CALLS}/call.${_cg_n}" ]]; do _cg_n=$((_cg_n + 1)); done
     printf "%s\0" "$@" > "${CG_CALLS}/call.${_cg_n}"
     [[ $# -eq 1 && "$1" == __cg_probe ]] && exit 0
     printf "%s\n" "$*" >> "${DOCKER_LOG}"
     '"$1"
}

# _cg_call_files -- the recorded call files, one per line, in call order.
_cg_call_files() {
  local _n=1
  while [[ -e "${CG_CALLS}/call.${_n}" ]]; do
    printf '%s\n' "${CG_CALLS}/call.${_n}"
    _n=$((_n + 1))
  done
}

# _cg_assert_recording
#   A behavioural positive control: `docker __cg_probe`, run on the PATH
#   the shim runs on, must leave exactly one new call file whose bytes are
#   `__cg_probe` NUL; it is then removed. A stub that does not record, or a
#   PATH that no longer reaches the recording stub, fails here, so an
#   assertion about what was called cannot pass on a mute recorder.
_cg_assert_recording() {
  [[ -n "${CG_CALLS:-}" ]] || fail "no docker stub installed by _cg_mock_docker"
  local -a _before _after
  mapfile -t _before < <(_cg_call_files)
  docker __cg_probe || fail "docker __cg_probe exited $?"
  mapfile -t _after < <(_cg_call_files)
  ((${#_after[@]} == ${#_before[@]} + 1)) \
    || fail "docker __cg_probe left $((${#_after[@]} - ${#_before[@]})) call files, not 1: the stub does not record"
  local _last="${_after[${#_after[@]} - 1]}"
  cmp -s -- "${_last}" <(printf '%s\0' __cg_probe) \
    || fail "the probe's call file does not hold __cg_probe NUL"
  rm -f -- "${_last}"
}

# assert_cg_calls [<verb>...]
#   After _cg_assert_recording, argv[0] of every recorded call, in order,
#   equals the given list: exact and complete, so no verbs means no docker
#   call of any kind.
assert_cg_calls() {
  _cg_assert_recording
  local -a _seen=() _files
  local _f _v
  mapfile -t _files < <(_cg_call_files)
  for _f in "${_files[@]}"; do
    IFS= read -r -d '' _v < "${_f}" || true
    _seen+=("${_v}")
  done
  [[ "${_seen[*]}" == "$*" && ${#_seen[@]} -eq $# ]] \
    || fail "docker calls: [${_seen[*]}], expected [$*]"
}

# assert_cg_run_argv <word>...
#   After _cg_assert_recording, exactly one recorded call has argv[0]
#   `run`, and its bytes equal the given words NUL-joined: every word and
#   every word boundary.
assert_cg_run_argv() {
  _cg_assert_recording
  local -a _files _runs=()
  local _f _v
  mapfile -t _files < <(_cg_call_files)
  for _f in "${_files[@]}"; do
    IFS= read -r -d '' _v < "${_f}" || true
    [[ "${_v}" != run ]] || _runs+=("${_f}")
  done
  ((${#_runs[@]} == 1)) || fail "${#_runs[@]} docker run calls, not 1"
  cmp -s -- "${_runs[0]}" <(printf '%s\0' "$@") \
    || fail "docker run argv: [$(tr '\0' '|' < "${_runs[0]}")], expected [$(printf '%s|' "$@")]"
}

# _mock_docker [present|absent|fail]
#   docker records its argv. `image inspect` answers present (0) or absent
#   (1); `build` succeeds, or with `fail` prints two lines and exits 125.
_mock_docker() {
  local _mode="${1:-absent}"
  _cg_mock_docker \
    'case "$1" in
       image) [[ "'"${_mode}"'" == present ]] && exit 0; exit 1 ;;
       build)
         if [[ "'"${_mode}"'" == fail ]]; then
           echo "first-line of builder" >&2
           echo "second-line of builder" >&2
           exit 125
         fi
         exit 0 ;;
       *) exit 1 ;;
     esac'
}

# _derive -- the tag config_gen derives, printed. Runs in its own shell.
_derive() {
  bash -c "source '${CG}' && tool_image_derive config_gen"
}

# _expected_tag -- `config-gen:` + the first 12 hex of the digest over the
#   Dockerfile and the context dir, computed here from project_reclaim.sh.
_expected_tag() {
  local _h
  _h="$(bash -c "source '${LIB}/log.sh' && source '${LIB}/project_reclaim.sh' \
    && _reclaim_tool_dockerfile_hash '${CG_DF}' '${CG_CTX}'")"
  printf 'config-gen:%s\n' "${_h:0:12}"
}

# ── config_gen_tables (base#1470) ────────────────────────────────────────────

# _cg_poison_native
#   Unless a test put its own config-gen on PATH (under the test's temp
#   dir), put one first that carries this checkout's own digest and
#   answers every other call with nothing and status 0. It is the state a
#   test-tools image built with the digest stamped (base#2043) leaves PATH
#   in; a test that mocks docker to check the container path must not be
#   moved by it (base#2099).
_cg_poison_native() {
  local _bin="${BATS_TEST_TMPDIR}/poison-bin" _d _have
  _have="$(command -v config-gen 2> /dev/null || true)"
  [[ "${_have}" == "${BATS_TEST_TMPDIR}/"* ]] && return 0
  _d="$(_cg_own_digest)"
  mkdir -p "${_bin}"
  printf '#!/usr/bin/env bash\nif [[ "${1:-}" == version ]]; then printf "toolchain 1.27.2\\ndigest %%s\\n" "%s"; fi\nexit 0\n' "${_d}" > "${_bin}/config-gen"
  chmod +x "${_bin}/config-gen"
  PATH="${_bin}:${PATH}"
}

# _run_cg_tables <wd> <name>
#   `run` config_gen_tables <name> out from <wd> in a fresh shell with JSON
#   logs and stderr kept apart; out is preset to `stale`, so a value that
#   survives a refusal shows. _cg_tables_seen prints out's final value in
#   brackets. CONFIG_GEN_FORCE_DOCKER defaults to 1 so a docker-mock test
#   stays on the container whatever config-gen is on PATH (base#2099); a
#   native-path test sets it to 0. The timeout only turns a call that
#   never returns into rc 124; it is 60 s because one call takes several
#   seconds on a loaded runner and went past 10 s in the mutation probe's
#   whole-spec runs, which then read as a red baseline.
_run_cg_tables() {
  _cg_poison_native
  local _runner="${BATS_TEST_TMPDIR}/cg_tables.sh"
  cat > "${_runner}" <<'EOS'
cd "$1" || exit 9
if [[ -n "${CGT_STRICT:-}" ]]; then
  set -euo pipefail
fi
source "$2"
if [[ "${CGT_READONLY:-}" == 1 ]]; then
  readonly uid=42 gid=43 options=caller
fi
out=stale
config_gen_tables "${CGT_NAME}" out
rc=$?
printf '[%s]' "${out}" > "${BATS_TEST_TMPDIR}/out.seen"
exit "${rc}"
EOS
  CGT_NAME="$2" CGT_STRICT="${CGT_STRICT:-}" CONFIG_GEN_FORCE_DOCKER="${CONFIG_GEN_FORCE_DOCKER:-1}" LOG_FORMAT=json \
    run --separate-stderr timeout 60 bash "${_runner}" "$1" "${CG}"
}

_cg_tables_seen() {
  cat -- "${BATS_TEST_TMPDIR}/out.seen"
}

_mock_docker_tables_info() {
  printf '%s' '       info)
         [[ $# -eq 3 && "$2" == --format ]] || exit 1
         case "${CGT_MODE:-}" in
           rootless) opts=(name=seccomp,profile=builtin name=rootless name=cgroupns) ;;
           rootful) opts=(name=seccomp,profile=/etc/docker/rootless.json name=cgroupns) ;;
           *) echo "info unavailable" >&2; exit 1 ;;
         esac
         nl="$(printf "\n.")"
         nl="${nl%.}"
         case "$3" in
           "{{.SecurityOptions}}") printf "[%s]\n" "${opts[*]}" ;;
           "{{json .SecurityOptions}}")
             list="$(printf "\"%s\"," "${opts[@]}")"
             printf "[%s]\n" "${list%,}" ;;
           "{{range .SecurityOptions}}"*"{{end}}")
             item="${3#"{{range .SecurityOptions}}"}"
             item="${item%"{{end}}"}"
             item="${item//"{{println .}}"/"{{.}}${nl}"}"
             for opt in "${opts[@]}"; do
               printf "%s" "${item//"{{.}}"/"${opt}"}"
             done
             echo ;;
           *) echo "unsupported format: $3" >&2; exit 64 ;;
         esac ;;'
}

# _mock_docker_tables_exec
#   docker records its argv; `image inspect` answers present. `run` stands
#   in for the container: it execs the real binary (CONFIG_GEN_BIN,
#   provisioned by script/test/test.sh) on the argv after the image, with
#   the stdin docker -i hands it, so the answer is the binary's own. CGT_DROP_NAME=1 drops `--name <label>`, so the binary
#   itself sees a malformed call.
_mock_docker_tables_exec() {
  if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "${CONFIG_GEN_BIN}" ]]; then
    fail "ci_config_gen_unprovisioned: CONFIG_GEN_BIN='${CONFIG_GEN_BIN:-}' is not an executable config-gen binary; script/test/test.sh _prepare_config_gen_bin must provision it (base#1469)"
  fi
  export CONFIG_GEN_BIN
  _cg_mock_docker \
    'case "$1" in
       image) exit 0 ;;
'"$(_mock_docker_tables_info)"'
       run)
         shift
         src=""
         while (($#)); do
           case "$1" in
             --rm|-i) shift ;;
             --user)
               if [[ "${CGT_MODE:-}" == rootless ]] && ((${2%:*} > 65535 || ${2#*:} > 65535)); then
                 echo "invalid argument" >&2
                 exit 125
               fi
               shift 2 ;;
             *) shift; break ;;
           esac
         done
         args=()
         while (($#)); do
           if [[ "${CGT_DROP_NAME:-}" == 1 && "$1" == --name ]]; then
             shift 2
             continue
           fi
           args+=("$1")
           shift
         done
         if [[ -n "${CGT_AS_USER:-}" ]]; then
           exec su -s /bin/sh -c '"'"'exec "$0" "$@"'"'"' -- \
             "${CGT_AS_USER}" "${CONFIG_GEN_BIN}" "${args[@]}"
         fi
         exec "${CONFIG_GEN_BIN}" "${args[@]}" ;;
       *) exit 1 ;;
     esac'
}

# _cg_own_digest -- the 12 hex after the colon in the tag the shim derives.
_cg_own_digest() {
  local _tag
  _tag="$(_derive)"
  printf '%s' "${_tag#*:}"
}
