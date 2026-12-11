#!/usr/bin/env bash

load "${BATS_TEST_DIRNAME}/config_gen_gates_helper"

# The canned runner answers depend only on /source and the row table, so
# they are made once per file and _redpath_repo copies them (base#1555).
setup_file() {
  local S
  S="$(_canned_template)"
  mkdir -p "${S}"
  _canned_correct
}

# _canned_template -- where setup_file builds the file's one set of canned
# answers (under it, canned/), which every _redpath_repo copies (base#1555).
_canned_template() {
  printf '%s\n' "${BATS_FILE_TMPDIR}/canned-template"
}

# ── the redpath ─────────────────────────────────────────────────────────────

# _redpath_rows -- every case the redpath is required to run, one
# `<kind>|<case>|<want>` line each in the order it runs them (gate,
# refusal, stale, green, after, coverage). Written out here, not read from the
# redpath's own tables: a case dropped from the redpath must still get its
# canned answer and its expected runner call, so the full run below fails
# on it (base#1465). <want> is the gate (and, for a mutation case the
# redpath's _RP_MUTATION_FAILED names,
# `||config_gen_mutation_package_failed|<pkg>|<reason>|<measured>` of its
# one package failure record; for a sensitivity case its _RP_WEAK names,
# `|<line, may be empty>|<pkg>|<file>` of its one weak record; for a
# mutation case its _RP_MUTATION_EVENTS names, `|<line, may be
# empty>|<event>|<file>` of its one event record),
# the event id, `<file>|<reason>`,
# a green case's line (empty when _RP_GREEN_LINES names none, base#1467)
# and `|<pkg>` when _RP_GREEN_SCOPE names its one package (base#1615),
# `<gate>|<event>|<file>` (an after-admit case, base#1467), or
# `<event>|<pkg>|<file>` (file empty when the event names none).
_redpath_rows() {
  cat <<'EOF'
gate|fmt|fmt
gate|vet|vet
gate|lint|lint
gate|race|race
gate|race-fuzz|race
gate|coverage|coverage
gate|fmt-parse|fmt
gate|corpus-join|race
gate|corpus-helper|race
gate|corpus-var|race
gate|mut-unstaged|mutation||config_gen_mutation_package_failed|github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzmut|below|0.0
gate|mut-staged|mutation||config_gen_mutation_package_failed|github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzmut|below|0.0
gate|mut-timeout|mutation||config_gen_mutation_package_failed|github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzloop|below|75.0
gate|mut-untracked-lived|mutation||config_gen_mutation_package_failed|github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzlive|below|0.0
gate|corpus|mutation||config_gen_mutation_package_failed|github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzweak|below|0.0
gate|notes|mutation||config_gen_mutation_unmapped|dockerfile/config-gen/notes.txt
gate|sens-per-golden|corpus_sensitivity||github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/zzglob|golden/s1/zz.golden
refusal|no-context|config_gen_manifest_missing
stale|stale-edit|dockerfile/config-gen/cmd/config-gen/main.go|sha_mismatch
stale|stale-edit-locale|dockerfile/config-gen/cmd/config-gen/main.go|sha_mismatch
stale|stale-new-pkg|dockerfile/config-gen/internal/zznew/zznew.go|unlisted
stale|stale-delete|dockerfile/config-gen/cmd/config-gen/main_test.go|missing
stale|stale-symlink|dockerfile/config-gen/cmd/config-gen/zz.go|unlisted
stale|stale-dangling|dockerfile/config-gen/zz-dangling|not_regular
stale|stale-gomod|dockerfile/config-gen/go.mod|sha_mismatch
stale|stale-checker|dockerfile/config-gen/internal/buildgate/zz.go|unlisted
stale|stale-names|dockerfile/config-gen/cmd/config-gen/testdata/zznames/a%20b.txt|sha_mismatch
stale|stale-header|manifest|header
stale|no-checker|admit.sh|absent
stale|no-lib|config_gen_mutation_lang.sh|absent
stale|tamper-r-garbage|manifest|record
stale|tamper-r999|manifest|record
stale|tamper-r101|manifest|record
stale|tamper-copy|manifest|record
stale|tamper-arity|manifest|record
stale|tamper-rename-self|manifest|presence
stale|tamper-ghost|manifest|presence
stale|tamper-delete-listed|manifest|presence
stale|tamper-add-twice|manifest|duplicate
stale|tamper-src-twice|manifest|presence
stale|tamper-modify-over-src|manifest|presence
stale|tamper-header-mixed|manifest|header
stale|tamper-header-dirty|manifest|header
stale|tamper-header-context|manifest|header
stale|tamper-marker-twice|manifest|none_marker
stale|tamper-header-only|manifest|body_empty
stale|tamper-manifest-unterminated|manifest|malformed
stale|tamper-visible-unterminated|visible.sha256|malformed
stale|tamper-ignored-unterminated|ignored.sha256|malformed
stale|tamper-crlf|manifest|header
stale|tamper-dotdot|manifest|path
stale|tamper-outside|manifest|path
stale|tamper-visible-dup|visible.sha256|duplicate
stale|tamper-dual|ignored.sha256|dual
green|names||cmd/config-gen
green|rename-recreate||cmd/config-gen
green|untrack||cmd/config-gen
green|rename-move||cmd/config-gen
green|copies||cmd/config-gen
green|typechange||cmd/config-gen
green|ign-excluded|
green|ign-excluded-go|
green|docs-only|mutation targets none
after|ign|ignored|config_gen_mutation_ignored_input|dockerfile/config-gen/cmd/config-gen/zz_ign.go
after|untrack-ignored|ignored|config_gen_mutation_ignored_input|dockerfile/config-gen/cmd/config-gen/testdata/zzg/a.txt
coverage|cov-drop|config_gen_coverage_floor_below|cmd/config-gen|
coverage|cov-lowered|config_gen_coverage_floor_lowered|internal/buildgate|
coverage|cov-stale|config_gen_coverage_floor_stale|internal/buildgate|
coverage|cov-missing|config_gen_coverage_floor_missing|internal/zzmiss|
coverage|cov-duplicate|config_gen_coverage_floor_duplicate|internal/testcorpus|s1g.txt
coverage|cov-dropped|config_gen_coverage_floor_dropped|internal/testcorpus|
EOF
}

# _ran_cases -- the case each runner call was told, in call order.
_ran_cases() {
  local _n
  for (( _n = 1; _n <= $(cat "${S}/runner.n" 2>/dev/null || echo 0); _n++ )); do
    cat "${S}/runner.${_n}.case"
  done
}

# _redpath_repo -- a scratch copy of what the redpath reads, at ${S}/repo,
# with a recording stub in place of the runner. Call <n> of the stub
# writes its argv to ${S}/runner.<n>.argv and its CONFIG_GEN_REDPATH_CASE
# to ${S}/runner.<n>.case, records whether its --root held a config-gen
# tree and the LOG_FORMAT it was handed (${S}/runner.formats), appends the
# argv of every `timeout` process between it and REDPATH_TOP (the test's
# shell) to ${S}/runner.bounds, and answers
# from ${S}/canned/<case>.<k>.{out,err,rc} for the k-th call of that case
# when one exists, else ${S}/canned/<case>.{out,err,rc}. Before it exits,
# a call sleeps the seconds in ${S}/canned/<case>.sleep when that exists,
# and copies what the outermost redpath process has written to its stderr
# so far to ${S}/runner.<n>.snap when ${S}/canned/<case>.snap exists
# (base#1547), first waiting for the cases named in ${S}/canned/<case>.await
# to have their timed lines there (base#1547); it logs its start and end times to ${S}/runner.spans when
# ${S}/canned/<case>.span exists (base#1547). The retro call
# also prints the manifest header naming the base it was handed, dirty=no,
# or dirty=yes when ${S}/canned/retro.dirty exists. ${S}/canned is a
# private copy of setup_file's template; a missing template fails, naming
# base#1555, and is never rebuilt here, which would bring back the per-call
# cost.
_redpath_repo() {
  local _r="${S}/repo" _t
  _t="$(_canned_template)"
  mkdir -p "${_r}/script/test" "${_r}/dist/script/docker"
  cp -a /source/dockerfile "${_r}/"
  cp -a /source/dist/script/docker/lib "${_r}/dist/script/docker/"
  cp -a /source/script/test/. "${_r}/script/test/"
  cp -a /source/script/watch "${_r}/script/"
  mkdir -p "${_r}/test/fixtures"
  cp -a /source/test/fixtures/gomod "${_r}/test/fixtures/"
  _redpath_runner_stub "${_r}/script/test/config_gen_gates.sh"
  # A just or docker reached from the redpath would be a nested run.
  printf '#!%s\necho "$0 $*" >> "%s/nested"\nexit 0\n' "$(command -v bash)" "${S}" > "${S}/bin/just"
  cp "${S}/bin/just" "${S}/bin/docker"
  chmod +x "${S}/bin/just" "${S}/bin/docker"
  [[ -d "${_t}/canned" ]] \
    || fail "_redpath_repo: no canned template under ${BATS_FILE_TMPDIR}; setup_file builds it once per file (base#1555)"
  cp -a "${_t}/canned" "${S}/"
}

# _redpath_runner_stub <path> -- write _redpath_repo's recording runner
# stub to <path>, executable.
_redpath_runner_stub() {
  cat > "${1}" <<EOF
#!$(command -v bash)
root=""; prev=""
for a in "\$@"; do [[ "\${prev}" == --root ]] && root="\${a}"; prev="\${a}"; done
# fp -- one sha256 over the copy's files (outside .git), its index, its
# HEAD tree and its status: what a plant changes, in any of them.
fp() {
  ( cd "\${root}" || exit 1
    find . -path ./.git -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
    git ls-files -s; git rev-parse 'HEAD^{tree}'; git status --porcelain
  ) 2>/dev/null | sha256sum | cut -d' ' -f1
}
# A --steps-only call is the redpath's shared pass (base#1547): it is
# logged in runner.order, start and end, and is no case call; the
# fingerprint of its pristine copy goes to runner.pristine.fp.
for a in "\$@"; do
  [[ "\${a}" == --steps-only ]] || continue
  echo 'steps-only start' >> "${S}/runner.order"
  fp > "${S}/runner.pristine.fp"
  echo 'steps-only end' >> "${S}/runner.order"
  exit "\$(cat "${S}/canned/steps-only.rc" 2>/dev/null || echo 0)"
done
printf 'case %s\n' "\${CONFIG_GEN_REDPATH_CASE:-unset}" >> "${S}/runner.order"
# Cases may run in parallel (base#1547): the call counter is taken under
# a mkdir lock, so two calls never get one n.
until mkdir "${S}/runner.lock" 2>/dev/null; do sleep 0.01; done
n=\$(( \$(cat "${S}/runner.n" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "\${n}" > "${S}/runner.n"
rmdir "${S}/runner.lock"
printf '%s\n' "\$@" > "${S}/runner.\${n}.argv"
c="\${CONFIG_GEN_REDPATH_CASE:-unset}"
# A case with a canned <case>.span logs '<case> start|end <epoch>' to
# runner.spans as its call begins and just before it exits (base#1547).
[[ ! -e "${S}/canned/\${c}.span" ]] || printf '%s start %s\n' "\${c}" "\$(date +%s.%N)" >> "${S}/runner.spans"
printf '%s\n' "\${c}" > "${S}/runner.\${n}.case"
fp > "${S}/runner.\${n}.fp"
k=\$(( \$(cat "${S}/calls.\${c}" 2>/dev/null || echo 0) + 1 ))
printf '%s\n' "\${k}" > "${S}/calls.\${c}"
[[ -f "\${root}/dockerfile/Dockerfile.config-gen" ]] && echo tree >> "${S}/runner.trees"
printf '%s\n' "\${LOG_FORMAT:-unset}" >> "${S}/runner.formats"
printf '%s|%s\n' "\${LC_ALL-unset}" "\${LOCPATH-unset}" > "${S}/runner.\${n}.locale"
printf '%s\n' "\${CONFIG_GEN_STEPS_REUSED-unset}" > "${S}/runner.\${n}.reused"
for p in script/watch/lib.sh dist/script/docker/lib/log.sh test/fixtures/gomod; do
  [[ -e "\${root}/\${p}" ]] && printf '%s\n' "\${p}" >> "${S}/runner.\${n}.copied"
done
printf 'ctx=%s base=%s\n' "\${CONFIG_GEN_MUTATION_CONTEXT-unset}" "\${CONFIG_GEN_MUTATION_BASE+set}" >> "${S}/runner.mutenv"
git -C "\${root}" rev-parse --verify -q 'refs/remotes/origin/main^{commit}' >> "${S}/runner.git" 2>/dev/null || echo nogit >> "${S}/runner.git"
[[ -d "\${root}/dockerfile/config-gen" ]] && cp -a "\${root}/dockerfile/config-gen" "${S}/runner.\${n}.mod"
[[ -d "\${root}/script/test/config_gen_steps" ]] && cp -a "\${root}/script/test/config_gen_steps" "${S}/runner.\${n}.steps"
q="\${PPID}"; rp=''
while [[ "\${q}" =~ ^[0-9]+\$ ]] && (( q > 1 )) && [[ "\${q}" != "\${REDPATH_TOP:-}" ]]; do
  w=(); st=''
  mapfile -d '' -t w < "/proc/\${q}/cmdline" 2>/dev/null
  [[ "\${w[0]:-}" == timeout || "\${w[0]:-}" == */timeout ]] && printf '%s\n' "\${w[*]}" >> "${S}/runner.bounds"
  [[ "\${w[*]:-}" == *config_gen_redpath.sh* ]] && rp="\${q}"
  IFS= read -r st < "/proc/\${q}/stat" 2>/dev/null
  st="\${st##*) }"; st="\${st#* }"; q="\${st%% *}"
done
a="${S}/canned/\${c}"
[[ -e "\${a}.\${k}.rc" ]] && a="\${a}.\${k}"
cat "\${a}.out" 2>/dev/null
cat "\${a}.err" >&2 2>/dev/null
d=no; [[ -e "${S}/canned/retro.dirty" ]] && d=yes
[[ "\${c}" != retro ]] || printf 'config-gen redpath manifest: base=%s head=%s dirty=%s context=pr\n' \
  "\${CONFIG_GEN_MUTATION_BASE-}" "\$(git -C "\${root}" rev-parse HEAD)" "\${d}" >&2
[[ ! -e "${S}/canned/\${c}.sleep" ]] || sleep "\$(cat "${S}/canned/\${c}.sleep")"
# A case with a canned <case>.barrier marks itself arrived, then waits up
# to 30 s of wall clock for every barrier case to arrive; one that never
# sees them all records barrier.missed.<case> and exits 9 (base#1547).
# Only cases that run at the same time get past it: a serial loop leaves
# the first alone. The bound is wide because parallel cases reach the
# stub seconds apart on a loaded host (each first builds its own copy),
# and only a case left alone ever waits it out.
if [[ -e "${S}/canned/\${c}.barrier" ]]; then
  : > "${S}/barrier.arrived.\${c}"
  want=\$(find "${S}/canned" -maxdepth 1 -name '*.barrier' | wc -l)
  for (( t = SECONDS + 30; SECONDS < t; )); do
    (( \$(find "${S}" -maxdepth 1 -name 'barrier.arrived.*' | wc -l) >= want )) && break
    sleep 0.1
  done
  (( \$(find "${S}" -maxdepth 1 -name 'barrier.arrived.*' | wc -l) >= want )) \
    || { : > "${S}/barrier.missed.\${c}"; exit 9; }
fi
# A case with a canned <case>.await waits up to 20 s for the redpath's
# stderr to hold a timed line for every case named in it, and records
# await.missed.<case> when one never shows (base#1547). A redpath that
# prints a case's line only behind an older case still running never
# shows it while this case runs.
if [[ -e "${S}/canned/\${c}.await" && -n "\${rp}" ]]; then
  for (( t = 0; t < 200; t++ )); do
    miss=0
    for w in \$(cat "${S}/canned/\${c}.await"); do
      grep -qE "^config-gen redpath case=\${w} " "/proc/\${rp}/fd/2" 2>/dev/null || miss=1
    done
    (( miss == 0 )) && break
    sleep 0.1
  done
  (( miss == 0 )) || : > "${S}/await.missed.\${c}"
fi
[[ ! -e "${S}/canned/\${c}.snap" || -z "\${rp}" ]] || cat "/proc/\${rp}/fd/2" > "${S}/runner.\${n}.snap" 2>/dev/null
[[ ! -e "${S}/canned/\${c}.span" ]] || printf '%s end %s\n' "\${c}" "\$(date +%s.%N)" >> "${S}/runner.spans"
exit "\$(cat "\${a}.rc" 2>/dev/null || echo 9)"
EOF
  chmod +x "${1}"
}

# _gate_record <id> [attr=value...] -- the JSON log record the real runner
# writes on stderr for <id>, made by the real logger.
_gate_record() {
  LOG_FORMAT=json bash -c 'source "$1"; shift; _log_err config-gen "$@"' _ \
    /source/dist/script/docker/lib/log.sh "$@" 2>&1
}

# _ok_lines <gate> -- the ok lines of every gate before <gate> (all six
# when <gate> is empty), admission first.
_ok_lines() {
  local _g
  for _g in admission fmt vet lint race coverage; do
    [[ "${_g}" == "${1}" ]] && break
    printf 'gate=%s ok\n' "${_g}"
  done
}

# _canned_correct -- the runner answers each case as a correct build
# would: a gate case is every earlier gate ok, the build log line naming
# the case's gate, the runner's record of that gate id, rc 1; a refusal
# case (base#1465) is an empty stdout, the runner's record of its event and
# rc 1; a stale case is an empty stdout, the runner's records of
# config_gen_manifest_stale (the row's file and reason) and
# config_gen_gate_admission_failed, rc 1; a green case and both rerun
# calls are the six ok lines and rc 0; an after-admit case
# (base#1467) is the six ok lines, the runner's records of the row's gate
# id and of its event naming the row's file, rc 1; a coverage case is the
# five pre-coverage ok lines, the runner's records of the row's event
# (naming the row's pkg, and its file when it has one) and
# config_gen_gate_coverage_failed, rc 1.
_canned_correct() {
  local _kind _case _want _file _reason _extra _c
  # One line per generation, naming where it wrote, so a test can count
  # them (base#1555).
  printf '%s\n' "${S}" >> "${BATS_FILE_TMPDIR}/canned.generations"
  mkdir -p "${S}/canned"
  while IFS='|' read -r _kind _case _want _reason _extra; do
    _c="${S}/canned/${_case}"
    case "${_kind}" in
      gate)
        _ok_lines "${_want}" > "${_c}.out"
        printf '#9 0.31 config_gen_gate_%s_failed\n' "${_want}" > "${_c}.err"
        # Made from a registered gate id, so a gate the logger does not
        # list yet (corpus_sensitivity, base#1467) still gets a record;
        # only the body is the case's gate's.
        _gate_record config_gen_gate_fmt_failed "gate=${_want}" status=1 \
          "display=config-gen gate ${_want} failed (docker exited 1)" \
          | sed "s/\"body\":\"config_gen_gate_fmt_failed\"/\"body\":\"config_gen_gate_${_want}_failed\"/" >> "${_c}.err"
        # A mutation case's planted step prints the dirty manifest header
        # (base#1467).
        [[ "${_want}" != mutation ]] \
          || printf 'config-gen redpath manifest: base=%s head=%s dirty=yes context=pr\n' \
            "$(printf 'a%.0s' {1..40})" "$(printf 'b%.0s' {1..40})" >> "${_c}.err"
        # A gate row's fourth field is the line its gate prints, streamed
        # by the build log (base#1467).
        [[ -z "${_reason}" ]] || printf '#12 3.21 %s\n' "${_reason}" >> "${_c}.err"
        # Its fifth and sixth fields are the pkg and file of the one weak
        # record the sensitivity gate logs for it, or the event and file of
        # the one record the mutation gate's refusal leaves; a package
        # failure's are its event, pkg, reason and measured (base#1467).
        if [[ -n "${_extra}" && "${_want}" == corpus_sensitivity ]]; then
          _gate_record config_gen_corpus_sensitivity_weak "pkg=${_extra%%|*}" "file=${_extra#*|}" status=1 \
            "display=weak" >> "${_c}.err"
        elif [[ "${_extra}" == config_gen_mutation_package_failed\|* ]]; then
          IFS='|' read -r _ _file _reason _extra <<<"${_extra}"
          _gate_record config_gen_mutation_package_failed "pkg=${_file}" "reason=${_reason}" \
            "measured=${_extra}" status=1 "display=package failed" >> "${_c}.err"
        elif [[ -n "${_extra}" ]]; then
          _gate_record "${_extra%%|*}" "file=${_extra#*|}" status=1 "display=refused" >> "${_c}.err"
        fi
        ;;
      refusal)
        : > "${_c}.out"
        # Made from a registered id, so the logger writes a record and not
        # its unregistered-body notice; only the body is the refusal's.
        _gate_record config_gen_build_failed status=1 "display=refused" \
          | sed "s/\"body\":\"config_gen_build_failed\"/\"body\":\"${_want}\"/" > "${_c}.err"
        ;;
      stale)
        _file="${_want}"
        : > "${_c}.out"
        { _gate_record config_gen_manifest_stale "file=${_file}" "reason=${_reason}" status=1 "display=stale"
          _gate_record config_gen_gate_admission_failed gate=admission status=1 "display=admission"
        } > "${_c}.err"
        ;;
      green)
        _ok_lines "" > "${_c}.out"
        # A green row's third field is a line its build log must stream
        # (base#1467).
        : > "${_c}.err"
        [[ -z "${_want}" ]] || printf '#30 1.00 %s\n' "${_want}" > "${_c}.err"
        # Its fourth field is the one package, under the module, its
        # mutation gate passes (base#1615).
        [[ -z "${_reason}" ]] \
          || printf '#30 1.00 %s/%s ok efficacy=100.0\n' \
            "$(awk '$1 == "module" {print $2; exit}' /source/dockerfile/config-gen/go.mod)" "${_reason}" >> "${_c}.err"
        printf '0\n' > "${_c}.rc"
        continue
        ;;
      after)
        # Made from registered ids, as a gate case's are: only the bodies
        # are the row's gate id and event (base#1467).
        _ok_lines "" > "${_c}.out"
        { _gate_record config_gen_build_failed "file=${_extra}" status=1 "display=ignored" \
            | sed "s/\"body\":\"config_gen_build_failed\"/\"body\":\"${_reason}\"/"
          _gate_record config_gen_gate_fmt_failed "gate=${_want}" status=1 "display=after admit" \
            | sed "s/\"body\":\"config_gen_gate_fmt_failed\"/\"body\":\"config_gen_gate_${_want}_failed\"/"
        } > "${_c}.err"
        ;;
      coverage)
        _ok_lines coverage > "${_c}.out"
        { _gate_record "${_want}" "pkg=${_reason}" ${_extra:+"file=${_extra}"} status=1 "display=coverage event"
          _gate_record config_gen_gate_coverage_failed gate=coverage status=1 "display=coverage"
        } > "${_c}.err"
        ;;
    esac
    printf '1\n' > "${_c}.rc"
  done < <(_redpath_rows)
  _ok_lines "" > "${S}/canned/rerun.out"
  : > "${S}/canned/rerun.err"
  printf '0\n' > "${S}/canned/rerun.rc"
  # retro (base#1467): the six ok lines, one passing mutation line per
  # package of the module (each directory holding a .go file outside
  # testdata/), rc 0; the stub runner adds the manifest header naming the
  # base it was handed.
  local _mod
  _mod="$(awk '$1 == "module" {print $2; exit}' /source/dockerfile/config-gen/go.mod)"
  _ok_lines "" > "${S}/canned/retro.out"
  (cd /source/dockerfile/config-gen && find . -name '*.go' -not -path '*/testdata/*') \
    | sed -E 's#^\./##; s#/?[^/]*$##' | LC_ALL=C sort -u \
    | awk -v m="${_mod}" '{ printf "#30 1.00 %s%s ok efficacy=100.0\n", m, ($0 == "" ? "" : "/" $0) }' \
    > "${S}/canned/retro.err"
  printf '0\n' > "${S}/canned/retro.rc"
}

# _redpath_exec [VAR=value...] -- run the scratch redpath once, as bats
# `run --separate-stderr`, with the stubs first on PATH, LOG_FORMAT=json,
# no inherited CONFIG_GEN_REDPATH_ACTIVE or CONFIG_GEN_REDPATH_ONLY, and the
# given VAR=value words on top. Every redpath call in this spec goes through
# here. Each driver scales the bats per-test bound to its load (120 x jobs
# under mutation-required, x3 under kcov), so the run is then held to
# _redpath_bounds_check against that bound (base#1527).
_redpath_exec() {
  run --separate-stderr env -u CONFIG_GEN_REDPATH_ACTIVE -u CONFIG_GEN_REDPATH_ONLY \
      REDPATH_TOP="${BASHPID}" PATH="${S}/bin:${PATH}" LOG_FORMAT=json "$@" \
      bash "${S}/repo/script/test/config_gen_redpath.sh"
  _redpath_bounds_check "${BATS_TEST_TIMEOUT:-}"
}

# _redpath_seconds <duration> -- a coreutils `timeout` DURATION (a number,
# optional s, m, h or d) in seconds; non-zero when it is not one.
_redpath_seconds() {
  [[ "${1}" =~ ^([0-9]+(\.[0-9]*)?|\.[0-9]+)([smhd]?)$ ]] || return 1
  awk -v n="${BASH_REMATCH[1]}" -v u="${BASH_REMATCH[3]}" \
    'BEGIN { m = (u == "m") ? 60 : (u == "h") ? 3600 : (u == "d") ? 86400 : 1; print n * m }'
}

# _redpath_bounds_check <per-test-bound> -- fail when a runner call ran
# under a `timeout` (${S}/runner.bounds) whose duration is shorter than
# <per-test-bound> seconds: that bound would stop the run before the one
# the driver chose (base#1527). A bound at or above it, or a duration of 0
# (no limit), passes; an empty <per-test-bound> (bats run with no driver)
# checks nothing.
_redpath_bounds_check() {
  local _bound="${1}" _line _d _secs
  local -a _w
  [[ -n "${_bound}" && -s "${S}/runner.bounds" ]] || return 0
  while IFS= read -r _line; do
    read -r -a _w <<<"${_line}"
    _d=''
    set -- "${_w[@]:1}"
    while (( $# > 0 )); do
      case "${1}" in
        -k | -s | --kill-after | --signal) shift; (( $# == 0 )) || shift; continue ;;
        -*) shift; continue ;;
        *) _d="${1}"; break ;;
      esac
    done
    _secs="$(_redpath_seconds "${_d}")" \
      || fail "the redpath ran under '${_line}', whose duration '${_d}' this check cannot read (base#1527)"
    awk -v d="${_secs}" -v b="${_bound}" 'BEGIN { exit !(d > 0 && d < b) }' || continue
    fail "the redpath ran under '${_line}' (${_secs}s), shorter than the per-test bound of ${_bound}s, which stops the run first (base#1527)"
  done < "${S}/runner.bounds"
}

# _run_redpath [VAR=value...] <case>... -- the scratch redpath run on only
# the named cases (CONFIG_GEN_REDPATH_ONLY) and rerun, which runs whether
# named or not (base#1547), then held to exactly that: the runner was told
# each named case once and rerun twice, and nothing else. A whole redpath
# per test overran the per-test bound under parallel mutation probes;
# `just test go` and the one full run below keep every case (base#1465).
# Leading VAR=value words go to the redpath's environment. RERUN_CALLS
# (default 2) is how many rerun calls the test expects when it names
# rerun: 1 when its first call is the one that fails.
_run_redpath() {
  local -a _env=()
  while [[ "${1:-}" =~ ^[A-Z_]+= ]]; do _env+=("${1}"); shift; done
  (( $# > 0 )) || fail "_run_redpath: name the case(s) this test asserts"
  _redpath_exec "${_env[@]}" CONFIG_GEN_REDPATH_ONLY="$*"
  local _want _got
  local _calls=2 _c
  [[ " $* " == *" rerun "* ]] && _calls="${RERUN_CALLS:-2}"
  _want="$( { for _c in "$@"; do [[ "${_c}" == rerun ]] || echo "${_c}"; done
    for (( _c = 0; _c < _calls; _c++ )); do echo rerun; done; } | LC_ALL=C sort)"
  _got="$(_ran_cases | LC_ALL=C sort)"
  [[ "${_got}" == "${_want}" ]] \
    || fail "_run_redpath $*: the runner was told $(paste -sd' ' <<<"${_got}"), not $(paste -sd' ' <<<"${_want}")"
}

# _run_redpath_all [VAR=value...] -- the scratch redpath on every case, as
# `just test go` runs it, bounded only by the per-test bound (base#1527).
_run_redpath_all() {
  _redpath_exec "$@"
}

# _case_failures -- every config_gen_redpath_case_failed record in
# ${stderr} as `<case>|<reason>`, one per line.
_case_failures() {
  jq -rR 'fromjson? | select(.body == "config_gen_redpath_case_failed")
    | .attributes.case + "|" + .attributes.reason' <<<"${stderr}"
}
