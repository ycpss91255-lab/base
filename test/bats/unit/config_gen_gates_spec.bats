#!/usr/bin/env bats
#
# config_gen_gates_spec.bats -- the Go gates of the config generator and the
# two scripts that run them (base#1462).
#
# why: ADR-00000039 makes the config generator one typed Go program, and S1b
# lands its skeleton. Nothing runs Go gates anywhere before this slice:
# `just test go` is not a recipe, no Dockerfile builds the module and no CI
# job calls it. This spec pins the pieces that make one command, `just test
# go`, run the same gates in every environment (its redpath cases are in
# the config_gen_redpath_run, _table and _contract specs):
#
#   dockerfile/Dockerfile.config-gen  build, test and final (scratch) stages;
#                                     the test stage runs fmt, vet, lint,
#                                     race and coverage, one RUN each, in
#                                     that order.
#   script/test/config_gen_gates.sh   the runner: steps seam, named build
#                                     contexts, the docker build, the gate id
#                                     re-emitted, and the binary contract.
#   script/test/config_gen_redpath.sh one planted defect per gate plus an
#                                     unmodified copy run twice as rerun,
#                                     each through the runner on a scratch
#                                     copy.
#   `go` recipe in justfile.test      the runner, then the redpath.
#
# docker, just and the runner are stubbed here; the real `just test go` is
# the end-to-end proof that the planted defects go red.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/config_gen_gates_helper"

# ── fixtures ────────────────────────────────────────────────────────────────

# _root -- a minimal --root tree for the runner at ${S}/root: the Dockerfile
# path it checks, the module context and an empty steps directory.
_root() {
  mkdir -p "${S}/root/dockerfile/config-gen" "${S}/root/script/test/config_gen_steps"
  printf 'FROM scratch\n' > "${S}/root/dockerfile/Dockerfile.config-gen"
}

# _gate_log <gate>... -- the plain-progress lines a test-stage build prints
# when each named gate passed.
_gate_log() {
  local _g _n=7
  for _g in "$@"; do
    printf '#%s [test %s/6] RUN echo\n#%s 0.41 gate=%s ok\n' "${_n}" "${_n}" "${_n}" "${_g}"
    _n=$(( _n + 1 ))
  done
}

# _stub_docker -- a `docker` first on PATH. Each call writes its argv one
# argument per line to ${S}/docker.<n>.argv. `build --target test` prints
# ${S}/build_test.err on stderr (BuildKit plain progress goes there) and
# exits ${S}/build_test.rc. Any other build writes the image id to an
# --iidfile and, under -q, prints it. `run` prints ${S}/run.out with no
# newline and exits ${S}/run.rc.
_stub_docker() {
  _gate_log fmt vet lint race coverage > "${S}/build_test.err"
  printf '0\n' > "${S}/build_test.rc"
  printf '' > "${S}/run.out"
  printf '2\n' > "${S}/run.rc"
  cat > "${S}/bin/docker" <<EOF
#!$(command -v bash)
n=\$(( \$(cat "${S}/docker.n" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "\${n}" > "${S}/docker.n"
printf '%s\n' "\$@" > "${S}/docker.\${n}.argv"
case "\${1:-}" in
  build)
    target="" iid="" quiet=0 prev=""
    for a in "\$@"; do
      [[ "\${prev}" == --target ]] && target="\${a}"
      [[ "\${prev}" == --iidfile ]] && iid="\${a}"
      [[ "\${a}" == --target=* ]] && target="\${a#--target=}"
      [[ "\${a}" == --iidfile=* ]] && iid="\${a#--iidfile=}"
      [[ "\${a}" == -q || "\${a}" == --quiet ]] && quiet=1
      prev="\${a}"
    done
    if [[ "\${target}" == test ]]; then
      cat "${S}/build_test.err" >&2
      exit "\$(cat "${S}/build_test.rc")"
    fi
    [[ -n "\${iid}" ]] && printf 'sha256:stubiid' > "\${iid}"
    [[ "\${quiet}" -eq 1 ]] && printf 'sha256:stubiid\n'
    exit 0 ;;
  run)
    printf '%s' "\$(cat "${S}/run.out")"
    exit "\$(cat "${S}/run.rc")" ;;
esac
exit 0
EOF
  chmod +x "${S}/bin/docker"
}

# _docker_calls -- how many times the docker stub ran.
_docker_calls() {
  cat "${S}/docker.n" 2>/dev/null || echo 0
}

# _argv_with <a> <b> -- the docker.<n>.argv file in which argument <a> is
# directly followed by <b>; nothing when no call had that pair.
_argv_with() {
  local _f
  for _f in "${S}"/docker.*.argv; do
    [[ -f "${_f}" ]] || continue
    awk -v a="${1}" -v b="${2}" 'p == a && $0 == b {f=1} {p=$0} END {exit !f}' "${_f}" \
      && { printf '%s\n' "${_f}"; return 0; }
  done
  return 1
}

# _run_runner [args...] -- the runner against ${S}/root with the stubs first
# on PATH, JSON logging, stdout and stderr judged apart.
_run_runner() {
  run --separate-stderr env PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
      bash "${RUNNER}" --root "${S}/root" "$@"
}

# ── the Dockerfile ──────────────────────────────────────────────────────────

# _df_instructions -- the Dockerfile's instructions, continuation lines
# joined, comments dropped, one per line, each prefixed with the stage it
# sits in ("<stage>\t<instruction>").
_df_instructions() {
  awk '
    /^[[:space:]]*#/ {next}
    {
      line = line $0
      if (line ~ /\\$/) { sub(/\\$/, " ", line); next }
      if (line ~ /^[[:space:]]*$/) { line = ""; next }
      if (line ~ /^FROM /) {
        n = split(line, w, /[[:space:]]+/)
        stage = (n >= 4 && tolower(w[n-1]) == "as") ? w[n] : ""
      }
      print stage "\t" line
      line = ""
    }' "${DOCKERFILE}"
}

# why: Each gate is its own RUN so a red names its gate: one RUN running all
# five would leave the first id as the only record and stop the later gates
# from reading as "never reached" rather than "passed". The order is the one
# the redpath's earlier_gate_missing check reads.
@test "Dockerfile.config-gen: the test stage runs fmt, vet, lint, race, coverage, one RUN each, in that order (base#1462)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  local _gates
  _gates="$(_df_instructions | awk -F'\t' '$1 == "test" && $2 ~ /^RUN / {print $2}' \
      | grep -oE 'gate=[a-z]+ ok' | sed -E 's/^gate=([a-z]+) ok$/\1/' | paste -sd' ')"
  assert_equal "${_gates}" "fmt vet lint race coverage"
  # One gate per RUN: no test-stage RUN carries two ok lines.
  _df_instructions > "${S}/df"
  run awk -F'\t' '$1 == "test" && $2 ~ /^RUN / { n = gsub(/gate=[a-z]+ ok/, "&"); if (n > 1) print }' "${S}/df"
  assert_success
  assert_output ""
}

# why: The coverage gate is a script so the >= 90% rule and its refusals can
# be tested on the host with a stub go; an inline awk in the RUN could not be.
# It runs from the mutation context, where 01-admit installs it from the
# host checkout: a copy inside the module would be a module file no mapping
# rule of the mutation gate covers, so every change to it, and every run
# from an empty base, would be refused as unmapped (base#1467).
@test "Dockerfile.config-gen: the coverage RUN runs the coverage.sh 01-admit installs in the mutation context (base#1467)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _df_instructions > "${S}/df"
  run awk -F'\t' '$1 == "test" && $2 ~ /^RUN / && /gate=coverage ok/' "${S}/df"
  assert_success
  [[ -n "${output}" ]] || fail "no test-stage RUN prints gate=coverage ok"
  assert_output --partial 'bash /mutation/coverage.sh --measure'
  run grep -cxF 'install -m 0644 "${_root}/script/test/config_gen_coverage.sh" "${_dst}/coverage.sh"' \
    /source/script/test/config_gen_steps/01-admit.sh
  assert_success
  assert_output 1
}

# why: The race RUN and coverage.sh each ran go test over every package, so
# the tests ran twice per build (base#1547). Now the race RUN's go test is
# the only one in the test stage: it runs under -race and writes one
# atomic profile, and the coverage RUN, which comes after it, hands that
# same profile to coverage.sh --profile and runs no go test of its own.
@test "Dockerfile.config-gen: the race RUN's one go test writes the atomic profile the coverage RUN hands to coverage.sh --profile (base#1547)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _df_instructions > "${S}/df"
  awk -F'\t' '$1 == "test" && $2 ~ /^RUN /' "${S}/df" > "${S}/runs"
  assert_equal "$(grep -c 'go test ' "${S}/runs")" 1
  local _race _cov _prof
  _race="$(grep -n 'gate=race ok' "${S}/runs" | cut -d: -f1)"
  _cov="$(grep -n 'gate=coverage ok' "${S}/runs" | cut -d: -f1)"
  [[ -n "${_race}" && -n "${_cov}" ]] || fail "no race or no coverage RUN in the test stage"
  (( _race < _cov )) || fail "the race RUN is not before the coverage RUN"
  grep 'gate=race ok' "${S}/runs" > "${S}/race"
  grep -q 'go test ' "${S}/race" || fail "the one go test is not the race RUN's: $(grep 'go test ' "${S}/runs")"
  grep -qE 'go test [^;]*-race' "${S}/race" || fail "the race RUN's go test runs without -race"
  grep -qE 'go test [^;]*-covermode=atomic' "${S}/race" || fail "the race RUN's go test writes no atomic profile"
  _prof="$(grep -oE -- '-coverprofile=[^ ;"]+' "${S}/race" | sed 's/^-coverprofile=//')"
  [[ -n "${_prof}" ]] || fail "the race RUN's go test writes no -coverprofile"
  grep 'gate=coverage ok' "${S}/runs" | grep -qF -- "--profile ${_prof}" \
    || fail "the coverage RUN does not hand ${_prof} to coverage.sh --profile"
}

_race_run() {
  local _a="${S}/race" _body
  rm -rf "${_a}"
  mkdir -p "${_a}/src/testdata/corpus/s1" "${_a}/src/testdata/golden/s1" "${_a}/bin"
  printf '%s\n' "${1}" > "${_a}/src/testdata/large_tables.sh"
  _df_instructions > "${S}/df"
  _body="$(awk -F'\t' '$1 == "test" && $2 ~ /^RUN / && /gate=race ok/ {print $2}' "${S}/df" \
      | sed -E -e 's/^RUN //' -e 's/--mount=[^ ]+ +//g' \
        -e "s#/tmp/(config-gen-corpus-root|cg-cover)#${_a}/\1#g")"
  [[ -n "${_body}" ]] || fail "no test-stage RUN prints gate=race ok"
  printf '#!%s\n[[ "$*" == "list -m" ]] && { echo example.com/m; exit 0; }\necho "go $1" >> "%s/go.calls"\n' \
    "$(command -v bash)" "${_a}" > "${_a}/bin/go"
  chmod +x "${_a}/bin/go"
  run --separate-stderr env TMPDIR="${_a}" PATH="${_a}/bin:${PATH}" bash -c \
    'cd "$1" && _w() { set -euo pipefail; eval "$2"; }; _w "$@"' _ "${_a}/src" "${_body}"
}

@test "Dockerfile.config-gen: the race RUN generates large_tables into testdata before it moves the corpus, and fails as race when it cannot (base#2639)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _race_run 'echo t > "$1/corpus/s1/large_tables.toml"; echo g > "$1/golden/s1/large_tables.golden"'
  assert_equal "${status}:${output}:${stderr}" "0:gate=race ok:"
  local _root
  _root="$(sed 's/^[^=]*=//' "${S}/race/config-gen-corpus-root")"
  assert_equal "$(cat "${_root}/corpus/s1/large_tables.toml" "${_root}/golden/s1/large_tables.golden")" $'t\ng'
  assert_equal "$(cat "${S}/race/go.calls")" "go test"
  [[ ! -e "${S}/race/src/testdata" ]] || fail "the race RUN left testdata in the module"
  _race_run 'exit 3'
  assert_equal "${status}:${output}:${stderr}" "1::config_gen_gate_race_failed"
  [[ ! -e "${S}/race/go.calls" ]] || fail "go test ran without the generated files"
}

# why: The shipped stage holds only the binary; the runner's binary contract
# runs that stage, so a final stage built on the toolchain would let the
# contract pass on a binary nobody ships.
@test "Dockerfile.config-gen: declares build, test and a final stage FROM scratch (base#1462)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _df_instructions > "${S}/df"
  run awk -F'\t' '$2 ~ /^FROM / {print $2}' "${S}/df"
  assert_success
  assert_line --regexp '^FROM goenv (AS|as) build$'
  assert_line --regexp '^FROM goenv (AS|as) test$'
  assert_line --regexp '^FROM scratch (AS|as) final$'
}

# why: The pin-coverage lint and the tool-pin watch read the marker on the
# line above each version ARG; a pin with no marker is a version nothing
# watches. The race gate needs cgo and gcc, which the trixie image carries
# and alpine does not.
@test "Dockerfile.config-gen: the golang trixie image and golangci-lint are tool-pin marked ARGs (base#1462)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  run awk '
    /^ARG GO[A-Z_]*=golang:[^ ]*-trixie/ { if (p ~ /^# tool-pin: .*library\/golang/) go = 1 }
    /^ARG GOLANGCI_LINT_VERSION=[^ ]+/ { if (p ~ /^# tool-pin: .*golangci\/golangci-lint/) lint = 1 }
    {p = $0}
    END { if (!go) print "golang"; if (!lint) print "golangci-lint" }' "${DOCKERFILE}"
  assert_success
  assert_output ""
}

# ── the runner ──────────────────────────────────────────────────────────────

# why: The runner is the one command every environment calls; its whole
# green path is the test-stage build with the gates uncached, the final
# build and the binary contract, with each gate's ok line handed back.
@test "config_gen_gates.sh: a green run builds test then final, re-prints every gate ok and passes the binary contract (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  _run_runner
  assert_success
  run grep -E '^gate=[a-z]+ ok$' <<<"${output}"
  assert_output "$(printf 'gate=%s ok\n' fmt vet lint race coverage)"
  # f. argv is read as an array: the gates run uncached, on the test target,
  # from the config-gen Dockerfile and module context under --root.
  local _test
  _test="$(_argv_with --target test)" || fail "no docker call built --target test"
  _argv_with --no-cache-filter admit,test >/dev/null || fail "the test build does not pass --no-cache-filter admit,test"
  run cat "${_test}"
  assert_line 'build'
  assert_line '--progress=plain'
  assert_line "${S}/root/dockerfile/config-gen"
  awk -v d="${S}/root/dockerfile/Dockerfile.config-gen" 'p == "-f" && $0 == d {f=1} {p=$0} END {exit !f}' "${_test}" \
    || fail "the test build does not read -f ${S}/root/dockerfile/Dockerfile.config-gen: $(cat "${_test}")"
  _argv_with --target final >/dev/null || fail "no docker call built --target final"
  # The binary run is of the final image, removed after.
  run grep -lx 'sha256:stubiid' "${S}"/docker.*.argv
  assert_success
  run cat "${output}"
  assert_line 'run'
  assert_line '--rm'
}

# why: Without this a later slice's inputs would need a runner edit; the
# steps seam and named contexts are what keep the runner closed to them.
@test "config_gen_gates.sh: a step's context directory becomes a named build context, and none without one (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  _run_runner
  assert_success
  run grep -lx -- '--build-context' "${S}"/docker.*.argv
  assert_failure
  rm -f "${S}"/docker.*
  printf 'printf "%%s" "${CONFIG_GEN_CTX}" > "%s/ctx"\nmkdir -p "${CONFIG_GEN_CTX}/corpus"\n' "${S}" \
    > "${S}/root/script/test/config_gen_steps/10-a.sh"
  _run_runner
  assert_success
  _argv_with --build-context "$(cat "${S}/ctx")/corpus" >/dev/null && fail "the context was passed without its name"
  _argv_with --build-context "corpus=$(cat "${S}/ctx")/corpus" >/dev/null \
    || fail "no build passed --build-context corpus=<ctx>/corpus: $(cat "${S}"/docker.*.argv)"
}

# why: A step that failed and was carried past would build an image from
# inputs that were never prepared, and report its gates as if they were.
@test "config_gen_gates.sh: a failing step stops the run with its status before docker, in lexical order (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps"
  # Created out of lexical order: the run must not follow creation order.
  printf 'echo 30-c >> "%s/steps"\n' "${S}" > "${_d}/30-c.sh"
  printf 'echo 20-b >> "%s/steps"\nexit 3\n' "${S}" > "${_d}/20-b.sh"
  printf 'echo 10-a >> "%s/steps"\n' "${S}" > "${_d}/10-a.sh"
  _run_runner
  assert_refusal 3 config_gen_step_failed step=20-b status=3
  assert_equal "$(paste -sd' ' "${S}/steps")" "10-a 20-b"
  assert_equal "$(_docker_calls)" 0
}

# why: The config-gen job spent its time where no log said (base#1547): the
# runner printed nothing that named a stage and how long it took. Each
# stage the runner reaches now streams one stderr line, `config-gen
# stage=<step|gates|contract> start= end= secs= status=`, steps included,
# so a time spent before docker is shown too. 10-a sleeps 1 s, so a secs
# written down instead of measured fails; 20-b exits 3, so its line carries
# that status and no stage after it has a line.
@test "config_gen_gates.sh: each step it reaches streams a timed stage line with its status, and no later stage has one (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps"
  printf 'sleep 1\n' > "${_d}/10-a.sh"
  printf 'exit 3\n' > "${_d}/20-b.sh"
  printf 'true\n' > "${_d}/30-c.sh"
  _run_runner
  assert_failure 3
  local _lines _l _num='^[0-9]+(\.[0-9]+)?$'
  _lines="$(grep -E '^config-gen stage=' <<<"${stderr}" || true)"
  assert_equal "$(sed -E 's/^config-gen stage=([^ ]+) .*status=([0-9]+)$/\1 \2/' <<<"${_lines}" | paste -sd' ')" \
    "10-a 0 20-b 3"
  for _l in 10-a 20-b; do
    local _line _start _end _secs
    _line="$(grep -E "^config-gen stage=${_l} " <<<"${_lines}")"
    _start="$(sed -nE 's/.* start=([^ ]+).*/\1/p' <<<"${_line}")"
    _end="$(sed -nE 's/.* end=([^ ]+).*/\1/p' <<<"${_line}")"
    _secs="$(sed -nE 's/.* secs=([^ ]+).*/\1/p' <<<"${_line}")"
    [[ "${_start}" =~ ${_num} && "${_end}" =~ ${_num} && "${_secs}" =~ ${_num} ]] \
      || fail "${_l}'s stage line has no numeric start, end and secs: ${_line}"
    awk -v s="${_start}" -v e="${_end}" -v d="${_secs}" \
      'BEGIN { x = e - s - d; exit !(x <= 0.5 && x >= -0.5) }' \
      || fail "${_l}'s secs is not end minus start: ${_line}"
  done
  awk -v d="$(sed -nE 's/^config-gen stage=10-a .* secs=([^ ]+).*/\1/p' <<<"${_lines}")" 'BEGIN { exit !(d >= 1) }' \
    || fail "10-a slept 1 s, its stage line says less: ${_lines}"
  assert_equal "$(_docker_calls)" 0
}

# why: The redpath ran 20-gomod-oracle and 30-watch-gosum again in every
# one of its 75 runner calls, on inputs no plant touches (base#1547). A
# step named in CONFIG_GEN_STEPS_REUSED has a verdict its caller already
# holds, so the runner skips it and logs config_gen_step_reused with
# step=<n>; every other step still runs, in order. 20-x declares its
# inputs (20-x.inputs), which is what makes it reusable at all.
@test "config_gen_gates.sh: a step named in CONFIG_GEN_STEPS_REUSED is skipped and logged as reused, the others run (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps"
  printf 'echo 00-a >> "%s/steps"\n' "${S}" > "${_d}/00-a.sh"
  printf 'echo 20-x >> "%s/steps"\n' "${S}" > "${_d}/20-x.sh"
  printf 'script/test/config_gen_steps/20-x.sh\n' > "${_d}/20-x.inputs"
  printf 'echo 99-z >> "%s/steps"\n' "${S}" > "${_d}/99-z.sh"
  CONFIG_GEN_STEPS_REUSED=20-x _run_runner
  assert_success
  assert_equal "$(paste -sd' ' "${S}/steps")" "00-a 99-z"
  assert_logged_event config_gen_step_reused step=20-x
}

# why: CONFIG_GEN_STEPS_REUSED is matched against step names, so a typo in
# it (20-nope for 20-x) would match nothing and every step would run while
# the caller believed one was reused (base#1547). A name that is no step in
# config_gen_steps is a usage refusal: status 2, the name in the record,
# and no step or docker reached.
@test "config_gen_gates.sh: a CONFIG_GEN_STEPS_REUSED name that is no step is refused as usage before any step (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps"
  printf 'echo 00-a >> "%s/steps"\n' "${S}" > "${_d}/00-a.sh"
  printf 'echo 20-x >> "%s/steps"\n' "${S}" > "${_d}/20-x.sh"
  printf 'script/test/config_gen_steps/20-x.sh\n' > "${_d}/20-x.inputs"
  CONFIG_GEN_STEPS_REUSED='20-x 20-nope' _run_runner
  assert_refusal 2 config_gen_usage_invalid arg=CONFIG_GEN_STEPS_REUSED step=20-nope
  [[ ! -e "${S}/steps" ]] || fail "a step ran before the refusal: $(paste -sd' ' "${S}/steps")"
  assert_equal "$(_docker_calls)" 0
}

# why: A step's verdict may be reused only when the caller can prove its
# inputs unchanged, and the inputs it proves are the ones the step lists
# in <step>.inputs (base#1547). A step with no .inputs declares nothing a
# digest could cover, so reusing it would skip a check on inputs nobody
# compared. Naming such a step in CONFIG_GEN_STEPS_REUSED is a usage
# refusal: status 2, the step in the record, and no step or docker reached.
@test "config_gen_gates.sh: a CONFIG_GEN_STEPS_REUSED step with no .inputs is refused as usage before any step (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps"
  printf 'echo 00-a >> "%s/steps"\n' "${S}" > "${_d}/00-a.sh"
  printf 'echo 30-y >> "%s/steps"\n' "${S}" > "${_d}/30-y.sh"
  CONFIG_GEN_STEPS_REUSED=30-y _run_runner
  assert_refusal 2 config_gen_usage_invalid arg=CONFIG_GEN_STEPS_REUSED step=30-y
  [[ ! -e "${S}/steps" ]] || fail "a step ran before the refusal: $(paste -sd' ' "${S}/steps")"
  assert_equal "$(_docker_calls)" 0
}

# why: `just test go` runs the runner and then the redpath, and both ran
# steps 20 and 30 on the same checkout: the runner's steps, then the
# redpath's shared pass (base#1547 review round 1 finding 4). With
# CONFIG_GEN_STEPS_VERDICT_OUT=<file>, the runner writes, once its steps
# pass, `digest=<D> steps=<s>,... status=0`, where the steps are the ones
# with a .inputs that ran and D is _cg_inputs_digest over them on <root>,
# the line the redpath's CONFIG_GEN_STEPS_VERDICT accepts in place of its
# shared pass. A step with no .inputs is not named: nothing could show its
# verdict still holds. A red step writes no file, so no verdict outlives
# the steps that failed.
@test "config_gen_gates.sh: CONFIG_GEN_STEPS_VERDICT_OUT gets the digest of the declared steps once they pass, and nothing on a red step (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  local _d="${S}/root/script/test/config_gen_steps" _want
  printf 'true\n' > "${_d}/00-a.sh"
  printf 'true\n' > "${_d}/20-x.sh"
  printf 'script/test/config_gen_steps/00-a.sh\n' > "${_d}/20-x.inputs"
  printf 'true\n' > "${_d}/30-y.sh"
  printf 'dockerfile\n' > "${_d}/30-y.inputs"
  printf 'true\n' > "${_d}/99-z.sh"
  _digest_of "${S}/root" 20-x 30-y
  assert_success
  [[ "${output}" =~ ^[0-9a-f]{64}$ ]] || fail "no digest of the fixture's declared steps: '${output}'"
  _want="digest=${output} steps=20-x,30-y status=0"
  CONFIG_GEN_STEPS_VERDICT_OUT="${S}/steps.verdict" _run_runner --steps-only
  assert_success
  [[ -f "${S}/steps.verdict" ]] || fail "the runner wrote no steps verdict"
  assert_equal "$(cat "${S}/steps.verdict")" "${_want}"
  rm -f "${S}/steps.verdict"
  CONFIG_GEN_STEPS_VERDICT_OUT="${S}/steps.verdict" _run_runner
  assert_success
  assert_equal "$(cat "${S}/steps.verdict")" "${_want}"
  rm -f "${S}/steps.verdict"
  printf 'exit 3\n' > "${_d}/30-y.sh"
  CONFIG_GEN_STEPS_VERDICT_OUT="${S}/steps.verdict" _run_runner
  assert_equal "${status}" 3
  [[ ! -e "${S}/steps.verdict" ]] || fail "a red step still wrote a verdict: $(cat "${S}/steps.verdict")"
}

# _digest_tree <dir> -- a fixture tree for _cg_inputs_digest at <dir>: step
# 20-x with its .inputs listing the file lib/a.sh and the directory fix
# (fix/one.txt, fix/sub/two.txt), and other.txt, which nothing declares.
_digest_tree() {
  local _d="${1}/script/test/config_gen_steps"
  mkdir -p "${_d}" "${1}/lib" "${1}/fix/sub"
  printf 'echo x\n' > "${_d}/20-x.sh"
  printf 'lib/a.sh\nfix\n' > "${_d}/20-x.inputs"
  printf 'a\n' > "${1}/lib/a.sh"
  printf '1\n' > "${1}/fix/one.txt"
  printf '2\n' > "${1}/fix/sub/two.txt"
  printf 'o\n' > "${1}/other.txt"
}

# _digest_of <dir> <step>... -- _cg_inputs_digest run from <dir>, the
# runner sourced; the argument after the path keeps an unguarded main from
# reaching a step or docker.
_digest_of() {
  run --separate-stderr bash -c 'r="$1" d="$2"; shift 2; source "$r" --digest-probe; cd "$d"; _cg_inputs_digest "$@"' \
    _ "${RUNNER}" "$@"
}

# why: A step's verdict is reused only while its digest D is unchanged
# (base#1547). D must cover the step's own script, its .inputs and every
# file that .inputs lists, a listed directory expanded to each file under
# it, so editing the step, shrinking its declaration, adding a file to a
# declared fixture directory or renaming one there (same content) each
# change D, while a file nothing declares does not. The literals are
# sha256 over `<relpath>\0<sha256 of content>\n` per file in C-sorted path
# order, the design's definition, worked out apart from the runner.
@test "config_gen_gates.sh: _cg_inputs_digest covers the step script, its .inputs and every declared file, nothing else (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  local _base=2e75b8e63b65729e0019b8d07c8a35be9d1bee28a81408b3d42078e89d25f698
  local _s=script/test/config_gen_steps
  _digest_tree "${S}/t0"
  _digest_of "${S}/t0" 20-x
  assert_success
  assert_output "${_base}"
  _digest_tree "${S}/t1"
  printf 'echo y\n' > "${S}/t1/${_s}/20-x.sh"
  _digest_of "${S}/t1" 20-x
  assert_success
  assert_output 35edbd7b65dfcdba6f615ae0eaddaf80f313cd31292566fee65e40423b695f0a
  _digest_tree "${S}/t2"
  printf 'lib/a.sh\n' > "${S}/t2/${_s}/20-x.inputs"
  _digest_of "${S}/t2" 20-x
  assert_success
  assert_output 916e2398fc49c392076f832b690b7b326d2f6c2d3447ba4fc889c14aaf4211ec
  _digest_tree "${S}/t3"
  printf '3\n' > "${S}/t3/fix/sub/three.txt"
  _digest_of "${S}/t3" 20-x
  assert_success
  assert_output 22b7de88b7a9568255433b8cbea649cb7e17b91cd96976ef8e1a854d78a1eccf
  _digest_tree "${S}/t4"
  mv "${S}/t4/fix/one.txt" "${S}/t4/fix/uno.txt"
  _digest_of "${S}/t4" 20-x
  assert_success
  assert_output 49a16c4d3d6cd98c779847dcef8f945f37e708f0b6e24b3ae88b254eef61caa0
  _digest_tree "${S}/t5"
  printf 'changed\n' > "${S}/t5/other.txt"
  _digest_of "${S}/t5" 20-x
  assert_success
  assert_output "${_base}"
}

# why: D proves a reused step's inputs unchanged only over the files its
# .inputs names (base#1547). A listed path that does not exist (a renamed
# fixture, a typo) would add nothing to D, so the declaration would cover
# less than it says while D still matched. _cg_inputs_digest refuses it as
# usage: status 2, the step and the missing path in the record, no digest
# on stdout.
@test "config_gen_gates.sh: _cg_inputs_digest refuses a .inputs path that does not exist as usage (base#1547)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _digest_tree "${S}/t0"
  printf 'lib/a.sh\nlib/gone.sh\nfix\n' > "${S}/t0/script/test/config_gen_steps/20-x.inputs"
  _digest_of "${S}/t0" 20-x
  assert_refusal 2 config_gen_usage_invalid step=20-x path=lib/gone.sh
}

# why: The runner's stdout is its verdict: the ok lines it re-prints, which
# the redpath compares byte for byte (an unchanged rerun must print exactly
# the six ok lines, a refusal nothing at all; base#1465). A step's own
# report (20-gomod-oracle prints `gomod-oracle: <n> fixture(s) agree ...`,
# base#1463) is a log line, so it goes to stderr with the build log.
@test "config_gen_gates.sh: a step's stdout goes to stderr, so stdout holds only the ok lines (base#1465)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  printf 'echo step-report\n' > "${S}/root/script/test/config_gen_steps/10-a.sh"
  _run_runner
  assert_success
  assert_equal "${output}" "$(printf 'gate=%s ok\n' fmt vet lint race coverage)"
  assert_stderr_contains step-report
}

# why: A context name is spliced into `--build-context <name>=<path>`; a name
# carrying `=` or a path separator would name another context or path.
@test "config_gen_gates.sh: a context name outside [a-z0-9-] is refused before docker (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  printf 'mkdir -p "${CONFIG_GEN_CTX}/a=b"\n' > "${S}/root/script/test/config_gen_steps/10-a.sh"
  _run_runner
  assert_refusal 1 config_gen_context_invalid context=a=b
  assert_equal "$(_docker_calls)" 0
}

# why: A --root that is not a config-gen tree would build whatever sits
# there, or nothing, and still read as a verdict on the generator.
@test "config_gen_gates.sh: a --root that is missing or holds no Dockerfile.config-gen is refused (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _stub_docker
  run --separate-stderr env PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
      bash "${RUNNER}" --root "${S}/nope"
  assert_refusal 2 config_gen_root_invalid "root=${S}/nope"
  mkdir -p "${S}/empty"
  run --separate-stderr env PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
      bash "${RUNNER}" --root "${S}/empty"
  assert_refusal 2 config_gen_root_invalid "root=${S}/empty"
  assert_equal "$(_docker_calls)" 0
}

# why: A --root with no directory after it, or an argument the runner does
# not know, would otherwise run the gates on a tree the caller did not name
# and report that verdict as theirs. Each is a usage refusal: status 2,
# nothing on stdout, the argument named, and docker never reached.
@test "config_gen_gates.sh: --root without a directory is refused as usage before docker (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  run --separate-stderr env PATH="${S}/bin:${PATH}" LOG_FORMAT=json \
      bash "${RUNNER}" --root
  assert_refusal 2 config_gen_usage_invalid arg=--root
  assert_equal "$(_docker_calls)" 0
}

# why: The catch-all branch is the one a typo reaches; a runner that
# ignored an unknown flag would report on the default tree as if the
# caller had asked for that run.
@test "config_gen_gates.sh: an unknown argument is refused as usage before docker (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  _run_runner --bogus
  assert_refusal 2 config_gen_usage_invalid arg=--bogus
  assert_equal "$(_docker_calls)" 0
}

# why: The build's own log is long and plain; without the id re-emitted as
# an event the redpath, CI and a reader all have to scrape BuildKit output to
# learn which gate went red, and docker's status is the run's verdict.
@test "config_gen_gates.sh: a red gate propagates docker's status and re-emits the gate's id (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  { _gate_log fmt; printf '#8 0.52 config_gen_gate_vet_failed\n'; } > "${S}/build_test.err"
  printf '7\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 7
  assert_logged_event config_gen_gate_vet_failed gate=vet
  assert_line 'gate=fmt ok'
  refute_line 'gate=vet ok'
  _argv_with --target final >/dev/null && fail "the final stage was built after a red gate"
  true
}

# why: A coverage RUN that never got the corpus root record refuses with
# reason=corpus_root_missing and an empty pkg (base#1468). The runner must
# name the coverage gate from that printed refusal line, not from the RUN
# line BuildKit echoes, whose command text names coverage.sh too: the
# echoed line alone is a build that failed before any gate.
@test "config_gen_gates.sh: a coverage refusal for a missing corpus root names the coverage gate, the echoed RUN line alone does not (base#1468)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  { _gate_log fmt vet lint race
    printf '#12 [test 5/6] RUN bash /mutation/coverage.sh /tmp/config-gen-corpus-root\n'
    printf '#12 0.52 config_gen_gate_coverage_failed reason=corpus_root_missing pkg=\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  assert_logged_event config_gen_gate_coverage_failed gate=coverage
  { _gate_log fmt vet lint race
    printf '#12 [test 5/6] RUN bash /mutation/coverage.sh /tmp/config-gen-corpus-root\n'; } > "${S}/build_test.err"
  _run_runner
  assert_equal "${status}" 1
  assert_logged_event config_gen_build_failed status=1
  grep -qF '"body":"config_gen_gate_coverage_failed"' <<<"${stderr}" \
    && fail "the echoed RUN line was read as the coverage gate's refusal: ${stderr}"
  true
}

# why: The coverage ratchet prints one cg_event line per refusal, and one
# red build can carry several (a dropped fragment leaves a dropped and a
# missing package); each must reach the runner's records, in log order,
# before the gate's own, and an id outside the allowlist or a word outside
# file|reason|pkg|other|line|floor|measured|base must not, so the build log
# can never put an arbitrary body or attribute into them (base#1465).
@test "config_gen_gates.sh: a red build re-emits every allowlisted cg_event line in log order with only its allowed words, then the gate id (base#1465)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  { _gate_log admission fmt vet lint race
    printf '#12 [test 8/8] RUN g=coverage; bash /mutation/coverage.sh --measure /tmp/measured\n'
    printf '#12 1.069 cg_event config_gen_coverage_floor_dropped pkg=internal/testcorpus x=1\n'
    printf '#12 1.069 cg_event config_gen_coverage_floor_missing pkg=a%%20b\n'
    printf '#12 1.069 cg_event config_gen_coverage_floor_bogus pkg=z\n'
    printf '#12 1.069 cg_event config_gen_coverage_floor_below pkg=c measured=90.0 floor=95.0 display=spoof\n'
    printf '#12 1.069 config_gen_gate_coverage_failed\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  [[ "${stderr}" != *"unregistered log body"* ]] || fail "unregistered log body: ${stderr}"
  assert_equal "$(jq -rR 'fromjson? | select(.attributes."service.name" == "config-gen")
    | [.body, (.attributes | del(."service.name", ."service.lang", ."code.filepath", ."code.lineno",
      ."thread.id", .display, .status) | to_entries | map(.key + "=" + .value) | join(" "))] | join(" ")' <<<"${stderr}")" \
    "$(printf '%s\n' 'config_gen_coverage_floor_dropped pkg=internal/testcorpus' \
      'config_gen_coverage_floor_missing pkg=a%20b' \
      'config_gen_coverage_floor_below pkg=c measured=90.0 floor=95.0' \
      'config_gen_gate_coverage_failed gate=coverage')"
}

@test "config_gen_gates.sh: a mutation refusal record carries the surviving and timed-out counts (base#2731)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  { _gate_log admission fmt vet lint race coverage
    printf '#30 1.00 cg_event config_gen_mutation_package_failed pkg=a reason=below measured=61.9 lived=2 timed_out=67\n'
    printf '#30 1.00 config_gen_gate_mutation_failed\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  assert_equal "$(jq -rR 'fromjson? | select(.body == "config_gen_mutation_package_failed")
    | "\(.attributes.measured) \(.attributes.lived) \(.attributes.timed_out)"' <<<"${stderr}")" "61.9 2 67"
}

# why: cg-gates sensitivity refuses a testcorpus with no top-level func
# Glob by printing `cg_event config_gen_corpus_sensitivity_invalid
# reason=glob_not_found` on stdout (cmd/cg-gates TestSensitivity holds
# that exact line). Its only way into the JSON log is this runner, and the
# test above feeds every listed id a file= only: a runner that dropped
# reason= from its attributes, or skipped the event, would leave the
# refusal with no cause in the records (base#1467).
@test "config_gen_gates.sh: a corpus_sensitivity refusal reaches the runner's records with its reason (base#1467)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  { _gate_log admission fmt vet lint race coverage
    printf '#30 1.00 cg_event config_gen_corpus_sensitivity_invalid reason=glob_not_found\n'
    printf '#30 1.00 config_gen_gate_corpus_sensitivity_failed\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  [[ "${stderr}" != *"unregistered log body"* ]] || fail "unregistered log body: ${stderr}"
  assert_equal "$(jq -rR 'fromjson? | select(.attributes."service.name" == "config-gen")
    | .body + " " + (.attributes.reason // ("gate=" + .attributes.gate))' <<<"${stderr}")" \
    "$(printf '%s\n' 'config_gen_corpus_sensitivity_invalid glob_not_found' \
      'config_gen_gate_corpus_sensitivity_failed gate=corpus_sensitivity')"
}

# why: cg-gates mutation prints one `cg_event
# config_gen_mutation_package_failed pkg= reason= [measured=]` line on
# stderr, the writer gremlins shares, for each package it fails
# (cmd/cg-gates TestMutation holds those exact lines; base#1546). The issue's gremlins criterion is that any per-package
# failure fails the gate with pkg=; the build log reaches the JSON log
# only through this runner, so its record must keep the package, the
# reason and the measured efficacy, then the gate's own record (base#1467).
@test "config_gen_gates.sh: a per-package mutation failure reaches the runner's records with its pkg, reason and measured (base#1467)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  local _p=github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/locate
  _root
  _stub_docker
  { _gate_log admission fmt vet lint race coverage
    printf '#30 1.00 cg_event config_gen_mutation_package_failed pkg=%s reason=below measured=80.4\n' "${_p}"
    printf '#30 1.00 cg_event config_gen_mutation_package_failed pkg=%s/internal/schema reason=gremlins_failed\n' "${_p%/internal/locate}"
    printf '#30 1.00 config_gen_gate_mutation_failed\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  [[ "${stderr}" != *"unregistered log body"* ]] || fail "unregistered log body: ${stderr}"
  assert_equal "$(jq -rR 'fromjson? | select(.attributes."service.name" == "config-gen")
    | [.body, .attributes.pkg // "-", .attributes.reason // "-", .attributes.measured // "-",
      .attributes.gate // "-"] | join(" ")' <<<"${stderr}")" \
    "$(printf '%s\n' "config_gen_mutation_package_failed ${_p} below 80.4 -" \
      "config_gen_mutation_package_failed ${_p%/internal/locate}/internal/schema gremlins_failed - -" \
      'config_gen_gate_mutation_failed - - - mutation')"
}

# why: The ids the build may print are one table,
# dockerfile/config-gen/internal/buildgate/testdata/build-events.txt, which
# buildgate's own test holds every ev() id to. A runner with a second,
# hand-kept list dropped the mutation gate's unmapped, manifest_invalid
# and no_such_package refusals, so a notes.txt refusal reached the runner's
# records with no file= (base#1467). Every listed id must be re-emitted
# with its file=, and be registered with the logger.
@test "config_gen_gates.sh: every id build-events.txt lists is re-emitted with its file= and registered with the logger (base#1467)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  local _table=/source/dockerfile/config-gen/internal/buildgate/testdata/build-events.txt _id
  local -a _ids=()
  mapfile -t _ids < <(grep -vE '^(#|$)' "${_table}")
  (( ${#_ids[@]} >= 20 )) || fail "build-events.txt lists ${#_ids[@]} ids"
  for _id in "${_ids[@]}"; do
    grep -qxF -- "${_id}" /source/dist/script/docker/lib/log-events.txt \
      || fail "${_id} is not registered in log-events.txt"
  done
  _root
  _stub_docker
  { _gate_log admission fmt vet lint race coverage
    for _id in "${_ids[@]}"; do
      printf '#30 1.00 cg_event %s file=dockerfile/config-gen/%s\n' "${_id}" "${_id}"
    done
    printf '#30 1.00 config_gen_gate_mutation_failed\n'; } > "${S}/build_test.err"
  printf '1\n' > "${S}/build_test.rc"
  _run_runner
  assert_equal "${status}" 1
  [[ "${stderr}" != *"unregistered log body"* ]] || fail "unregistered log body: ${stderr}"
  assert_equal "$(jq -rR 'fromjson? | select(.attributes."service.name" == "config-gen")
    | .body + " " + (.attributes.file // .attributes.gate)' <<<"${stderr}")" \
    "$(for _id in "${_ids[@]}"; do printf '%s dockerfile/config-gen/%s\n' "${_id}" "${_id}"; done
      printf 'config_gen_gate_mutation_failed mutation\n')"
}

# why: The final image is what ships. A binary that exits 0 with no
# arguments, or writes usage to stdout, breaks the rc 2 / empty stdout
# contract callers rely on, whatever the gates said.
@test "config_gen_gates.sh: the built binary must exit 2 with empty stdout on no arguments (base#1462)" {
  assert_spec_subject "${RUNNER}" "the config-gen gates runner (base#1462)"
  _root
  _stub_docker
  printf '0\n' > "${S}/run.rc"
  _run_runner
  assert_equal "${status}" 1
  assert_logged_event config_gen_binary_contract_failed status=0 stdout_bytes=0
  printf '2\n' > "${S}/run.rc"
  printf 'x' > "${S}/run.out"
  _run_runner
  assert_equal "${status}" 1
  assert_logged_event config_gen_binary_contract_failed status=2 stdout_bytes=1
  printf '' > "${S}/run.out"
  _run_runner
  assert_success
}

# why: ADR-00000039 requires GOTOOLCHAIN=local so every gate runs the
# pinned toolchain or fails, never one go fetches for a newer go.mod. The
# golang image pinned today sets it itself, but a GO_IMAGE override or bump
# need not. admit, build and test are FROM goenv, so one ENV in goenv,
# ahead of its first RUN, covers every go command in all three (base#1462,
# base#1465).
@test "Dockerfile.config-gen: the goenv stage sets GOTOOLCHAIN=local before its first RUN, and nothing overrides it (base#1462)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _df_instructions > "${S}/df"
  run awk -F'\t' '$1 == "goenv" && $2 ~ /^(ENV|RUN) / {print $2; exit}' "${S}/df"
  assert_success
  assert_output 'ENV GOTOOLCHAIN=local'
  run awk -F'\t' '/GOTOOLCHAIN/ && $2 != "ENV GOTOOLCHAIN=local" {print}' "${S}/df"
  assert_success
  assert_output ""
  run awk -F'\t' '$2 ~ /^FROM / {print $2}' "${S}/df"
  assert_line --regexp '^FROM goenv (AS|as) admit$'
  assert_line --regexp '^FROM goenv (AS|as) build$'
  assert_line --regexp '^FROM goenv (AS|as) test$'
}

# _admit_run <setup> -- run the admit stage's RUN as the build would,
# outside a build: the RUN text is taken from the Dockerfile (its flags
# parsed, not assumed), every bind --mount target and the file the test
# stage copies from admit are moved under ${S}/adm, and the body runs under
# the goenv SHELL with the module bind as its working directory; stdout,
# stderr and status as `run --separate-stderr` leaves them, and the moved
# admitted file in ${ADMITTED}. <setup> fills the mutation bind: sentinel
# (the placeholder's file beside a passing checker), none (empty), dir
# (admit.sh a directory), fail (a checker that prints a stale line and
# exits 1), pass (a checker that records its arguments and exits 0).
_admit_run() {
  local _a="${S}/adm" _run _body _word _t _copy _from _to
  rm -rf "${_a}"
  mkdir -p "${_a}/mutation" "${_a}/src" "${_a}/root"
  _df_instructions > "${S}/df"
  _run="$(awk -F'\t' '$1 == "admit" && $2 ~ /^RUN / {print $2}' "${S}/df")"
  [[ -n "${_run}" && "$(grep -c . <<<"${_run}")" == 1 ]] || fail "admit has not exactly one RUN: ${_run}"
  _body="${_run#RUN }"
  local -a _targets=()
  while [[ "${_body}" =~ ^[[:space:]]*(--[^[:space:]]+)[[:space:]]+(.*)$ ]]; do
    _word="${BASH_REMATCH[1]}" _body="${BASH_REMATCH[2]}"
    [[ "${_word}" == --mount=* && ",${_word#--mount=}," == *,type=bind,* ]] \
      || fail "an admit RUN flag is not a bind mount: ${_word}"
    _targets+=("$(tr ',' '\n' <<<"${_word#--mount=}" | sed -n 's/^target=//p')")
  done
  _copy="$(awk -F'\t' '$1 == "test" && $2 ~ /^COPY --from=admit / {print $2}' "${S}/df")"
  _from="${_copy#COPY --from=admit }"
  _from="${_from%% *}"
  [[ "${_from}" == /* ]] || fail "the test stage copies no absolute path from admit: ${_copy}"
  for _t in "${_targets[@]}" "${_from}"; do
    case "${_t}" in
      /mutation) _to="${_a}/mutation" ;;
      /src) _to="${_a}/src" ;;
      *) _to="${_a}/root${_t}" ;;
    esac
    _body="$(sed -E "s#${_t}([/ ;]|\$)#${_to}\\1#g" <<<"${_body}")"
  done
  ADMITTED="${_a}/root${_from}"
  printf 'package main\n' > "${_a}/src/main.go"
  local _m="${_a}/mutation"
  case "${1}" in
    sentinel) : > "${_m}/no-mutation-context"
      printf 'exit 0\n' > "${_m}/admit.sh" ;;
    none) ;;
    dir) mkdir "${_m}/admit.sh" ;;
    fail) printf 'echo "cg_event config_gen_manifest_stale file=x reason=missing"\nexit 1\n' > "${_m}/admit.sh" ;;
    pass) printf 'printf "%%s\\n" "$@" > "%s/args"\nexit 0\n' "${_a}" > "${_m}/admit.sh" ;;
  esac
  # The goenv SHELL's -euo pipefail is set inside _w, not on the bash
  # command line: under `just test coverage-path` a top-level
  # `bash -euo pipefail -c` printed "BASH_SOURCE: unbound variable" to
  # stderr before the RUN text ran (the same shape as the manifest
  # writer test in config_gen_mutation_targets_spec).
  run --separate-stderr bash -c \
    'cd "$1" && _w() { set -euo pipefail; eval "$2"; }; _w "$@"' _ "${_a}/src" "${_body}"
}

# why: The admit RUN is the build's admission barrier, reached only through
# a real build, which no bats tier runs; each of its guards is a
# required-kill row (base#1465), so each needs a test that runs the RUN's
# own text and dies with the guard. Each row breaks one guard: the sentinel
# refused before the checker runs, an absent or non-file checker refused as
# stale admit.sh, a red checker stopping the RUN with the gate's id and no
# ok line, and a green checker, run on the context and the module, leaving
# the ok line and the file the test stage copies.
@test "Dockerfile.config-gen: the admit RUN refuses the sentinel, an absent or non-file checker and a red checker, and admits a green one (base#1465)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  _admit_run sentinel
  assert_equal "sentinel:${status}" sentinel:1
  assert_equal "sentinel:${output}" sentinel:
  assert_equal "sentinel:${stderr}" "sentinel:cg_event config_gen_manifest_missing"
  [[ ! -e "${ADMITTED}" ]] || fail "sentinel: admitted"
  local _setup
  for _setup in none dir; do
    _admit_run "${_setup}"
    assert_equal "${_setup}:${status}" "${_setup}:1"
    assert_equal "${_setup}:${output}" "${_setup}:cg_event config_gen_manifest_stale file=admit.sh reason=absent"
    assert_equal "${_setup}:${stderr}" "${_setup}:config_gen_gate_admission_failed"
    [[ ! -e "${ADMITTED}" ]] || fail "${_setup}: admitted"
  done
  _admit_run fail
  assert_equal "fail:${status}" fail:1
  assert_equal "fail:${output}" "fail:cg_event config_gen_manifest_stale file=x reason=missing"
  assert_equal "fail:${stderr}" "fail:config_gen_gate_admission_failed"
  [[ ! -e "${ADMITTED}" ]] || fail "fail: admitted"
  _admit_run pass
  assert_equal "pass:${status}" pass:0
  assert_equal "pass:${output}" "pass:gate=admission ok"
  assert_equal "pass:${stderr}" pass:
  [[ -f "${ADMITTED}" ]] || fail "pass: ${ADMITTED} not written"
  assert_equal "$(cat "${S}/adm/args")" "$(printf '%s\n' "${S}/adm/mutation" "${S}/adm/src")"
}

# _test_gate_run <gate> <rc> -- run the test-stage RUN that sets g=<gate>
# as the build would, outside a build, with cg-gates stubbed: the RUN text
# is taken from the Dockerfile, each bind --mount target is moved under
# ${S}/tg (a cache mount is dropped), /tmp/cg-gates is a stub that records
# its argv and GOFLAGS in ${S}/tg/argv and exits <rc>, the corpus root
# record the race RUN writes holds `example.com/m/internal/testcorpus.root=
# ${S}/tg/root`, and `go list -m` answers example.com/m (base#1467).
_test_gate_run() {
  local _a="${S}/tg" _run _body _word _t
  rm -rf "${_a}"
  mkdir -p "${_a}/mutation" "${_a}/ctx" "${_a}/src" "${_a}/bin"
  _df_instructions > "${S}/df"
  _run="$(awk -F'\t' -v g="g=${1};" '$1 == "test" && $2 ~ /^RUN / && index($2, g) {print $2}' "${S}/df")"
  [[ -n "${_run}" && "$(grep -c . <<<"${_run}")" == 1 ]] || fail "the test stage has not exactly one RUN with g=${1}: ${_run}"
  _body="${_run#RUN }"
  while [[ "${_body}" =~ ^[[:space:]]*(--[^[:space:]]+)[[:space:]]+(.*)$ ]]; do
    _word="${BASH_REMATCH[1]}" _body="${BASH_REMATCH[2]}"
    [[ "${_word}" == --mount=* ]] || fail "a ${1} RUN flag is not a mount: ${_word}"
    [[ ",${_word#--mount=}," == *,type=cache,* ]] && continue
    [[ ",${_word#--mount=}," == *,type=bind,* ]] || fail "a ${1} RUN mount is neither cache nor bind: ${_word}"
    _t="$(tr ',' '\n' <<<"${_word#--mount=}" | sed -n 's/^target=//p')"
    case "${_t}" in
      /mutation | /ctx) _body="$(sed -E "s#${_t}([/ ;]|\$)#${_a}${_t}\\1#g" <<<"${_body}")" ;;
      *) fail "a ${1} RUN binds an unexpected target: ${_t}" ;;
    esac
  done
  _body="$(sed -e "s#/tmp/cg-gates#${_a}/bin/cg-gates#g" -e "s#/tmp/config-gen-corpus-root#${_a}/corpus-root#g" <<<"${_body}")"
  printf 'example.com/m/internal/testcorpus.root=%s/root\n' "${_a}" > "${_a}/corpus-root"
  printf '#!%s\nprintf "%%s\\n" "$@" "GOFLAGS=${GOFLAGS-unset}" > "%s/argv"\necho "cg-gates said"\nexit %s\n' \
    "$(command -v bash)" "${_a}" "${2}" > "${_a}/bin/cg-gates"
  printf '#!%s\n[[ "$*" == "list -m" ]] && { echo example.com/m; exit 0; }\nexit 9\n' "$(command -v bash)" > "${_a}/bin/go"
  chmod +x "${_a}/bin/cg-gates" "${_a}/bin/go"
  run --separate-stderr env PATH="${_a}/bin:${PATH}" bash -c \
    'cd "$1" && _w() { set -euo pipefail; eval "$2"; }; _w "$@"' _ "${_a}/src" "${_body}"
}

# why: The ignored-input, corpus sensitivity and mutation gates are RUNs
# of the test stage, reached only through a real build, which no bats tier
# runs; each one's refusal is a required-kill row (base#1467). Each RUN
# must hand cg-gates the mutation context's inputs, the bound build
# context and the corpus root the race RUN wrote, stop with its gate's id
# when cg-gates refuses, and print neither the id nor an ok line when it
# passes (the green callers expect exactly the six S1b ok lines).
@test "Dockerfile.config-gen: the ignored, corpus_sensitivity and mutation RUNs run cg-gates on their inputs and stop with the gate's id on its refusal (base#1467)" {
  assert_spec_subject "${DOCKERFILE}" "the config generator's build/test/final Dockerfile (base#1462)"
  local _g _want
  for _g in ignored corpus_sensitivity mutation; do
    _test_gate_run "${_g}" 1
    assert_equal "${_g}:${status}" "${_g}:1"
    assert_equal "${_g}:${output}" "${_g}:cg-gates said"
    assert_equal "${_g}:${stderr}" "${_g}:config_gen_gate_${_g}_failed"
    _test_gate_run "${_g}" 0
    assert_equal "${_g}:${status}" "${_g}:0"
    assert_equal "${_g}:${output}" "${_g}:cg-gates said"
    assert_equal "${_g}:${stderr}" "${_g}:"
    case "${_g}" in
      ignored) _want="$(printf '%s\n' ignored --list "${S}/tg/mutation/ignored.sha256" --context "${S}/tg/ctx" GOFLAGS=unset)" ;;
      corpus_sensitivity) _want="$(printf '%s\n' sensitivity --module example.com/m --root "${S}/tg/root" --work)" ;;
      mutation) _want="$(printf '%s\n' mutation --manifest "${S}/tg/mutation/manifest" --module example.com/m --reports)" ;;
    esac
    [[ "$(cat "${S}/tg/argv")" == "${_want}"* ]] || fail "${_g}: cg-gates argv $(cat "${S}/tg/argv"), want ${_want}..."
  done
  # The mutation RUN hands every go test gremlins runs the corpus root.
  assert_equal "$(tail -n 1 "${S}/tg/argv")" "GOFLAGS=-ldflags=-X=example.com/m/internal/testcorpus.root=${S}/tg/root"
}

# ── the recipe ──────────────────────────────────────────────────────────────

# _recipe_repo <runner-rc> -- a scratch repo holding the justfiles and two
# stubs at ${S}/j. The runner stub logs `gates out=<set|unset>` to
# ${S}/order, writes `stub-verdict` to CONFIG_GEN_STEPS_VERDICT_OUT when
# that is set, and exits <runner-rc>. The redpath stub logs `redpath
# only=<ONLY> shard=<SHARD> verdict=<the file's line>`, each `unset` when
# not set.
_recipe_repo() {
  local _r="${S}/j"
  mkdir -p "${_r}/script/test"
  cp /source/justfile "${_r}/justfile"
  cp /source/script/test/justfile.test "${_r}/script/test/justfile.test"
  cat > "${_r}/script/test/config_gen_gates.sh" <<STUB
#!$(command -v bash)
if [[ -n "\${CONFIG_GEN_STEPS_VERDICT_OUT:-}" ]]; then
  echo "gates out=set" >> "${S}/order"
  echo stub-verdict > "\${CONFIG_GEN_STEPS_VERDICT_OUT}"
else
  echo "gates out=unset" >> "${S}/order"
fi
exit ${1}
STUB
  cat > "${_r}/script/test/config_gen_redpath.sh" <<STUB
#!$(command -v bash)
v=unset
[[ -z "\${CONFIG_GEN_STEPS_VERDICT:-}" ]] || v="\$(cat "\${CONFIG_GEN_STEPS_VERDICT}" 2>/dev/null || echo missing)"
echo "redpath only=\${CONFIG_GEN_REDPATH_ONLY-unset} shard=\${CONFIG_GEN_REDPATH_SHARD-unset} verdict=\${v}" >> "${S}/order"
exit 0
STUB
  chmod +x "${_r}/script/test/"config_gen_*.sh
}

# why: The one command a developer, the pre-PR mirror and the self-hosted
# job run. The order matters: the redpath on a tree whose gates are already
# red proves nothing, and `;` would run it after a red runner and report
# the redpath's status instead. The redpath it runs is the whole one: a
# CONFIG_GEN_REDPATH_ONLY or CONFIG_GEN_REDPATH_SHARD left in the caller's
# environment does not reach it (base#1465, base#1547). The runner writes
# its steps verdict to a file the recipe then hands the redpath, so steps
# 20 and 30 run once in the whole recipe, not once in the runner and again
# in the redpath's shared pass (base#1547 review round 1 finding 4).
@test "just test go: runs the runner, then the redpath, and stops at a red runner (base#1462)" {
  _recipe_repo 0
  run env CONFIG_GEN_REDPATH_ONLY=vet CONFIG_GEN_REDPATH_SHARD=2/5 bash -c "cd '${S}/j' && just test go"
  assert_success
  assert_equal "$(paste -sd' ' "${S}/order")" "gates out=set redpath only=unset shard=unset verdict=stub-verdict"
  rm -f "${S}/order"
  _recipe_repo 1
  run bash -c "cd '${S}/j' && just test go"
  assert_failure
  assert_equal "$(paste -sd' ' "${S}/order")" "gates out=set"
}

# why: CI splits `just test go` into one gates job and one job per redpath
# shard so each ends inside its bound (base#1547). go-gates is the runner
# alone; go-redpath <n>/<N> is the redpath on that shard, with no ONLY
# from the caller and no steps verdict to reuse, so each shard job runs
# its own shared pass. `just test go` runs these same two recipes.
@test "just test go-gates and go-redpath: the runner alone, and the redpath on one shard (base#1547)" {
  _recipe_repo 0
  run env CONFIG_GEN_REDPATH_ONLY=vet bash -c "cd '${S}/j' && just test go-gates"
  assert_success
  assert_equal "$(paste -sd' ' "${S}/order")" "gates out=unset"
  rm -f "${S}/order"
  run env CONFIG_GEN_REDPATH_ONLY=vet bash -c "cd '${S}/j' && just test go-redpath 2/5"
  assert_success
  assert_equal "$(paste -sd' ' "${S}/order")" "redpath only=unset shard=2/5 verdict=unset"
}

# why: CONFIG_GEN_REDPATH_ONLY is the one selector that appends rerun to a
# run by force (base#1547), so a CI job that set it would run the
# unmodified copy once per job again. Only the specs scope with it: no
# workflow names it, and every justfile.test line that does drops it.
@test "config-gen: no workflow sets CONFIG_GEN_REDPATH_ONLY, and the recipes only drop it (base#1547)" {
  run grep -rn CONFIG_GEN_REDPATH_ONLY /source/.github/workflows
  assert_failure
  run grep -n CONFIG_GEN_REDPATH_ONLY /source/script/test/justfile.test
  assert_success
  local _l
  while IFS= read -r _l; do
    [[ "${_l}" =~ ^[0-9]+:[[:space:]]*(#|unset\ CONFIG_GEN_REDPATH_ONLY\ ) || "${_l}" == *'-u CONFIG_GEN_REDPATH_ONLY'* ]] \
      || fail "justfile.test sets CONFIG_GEN_REDPATH_ONLY: ${_l}"
  done <<<"${output}"
}
