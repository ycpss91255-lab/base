#!/usr/bin/env bash
# drivers/self_hosted_guard.sh - "a job that can land on a self-hosted
# runner must be guarded to same-repository events" per-tool driver for
# the self-test dispatcher.
#
# Sourced library (no main): test.sh sources this near the top, after
# _lib.sh, so the _log_* / _die helpers are available. Provides
# _run_self_hosted_guard. Follows drivers/home_literal.sh /
# drivers/i18n_orphan.sh conventions (sourced lib, uses ${REPO_ROOT},
# _log_* / _die, no main).
#
# ── The hazard ──────────────────────────────────────────────────────────────
#
# This is a PUBLIC repo and the org has a self-hosted runner registered at
# org level, in the Default runner group, with visibility `all` and
# `allows_public_repositories: true`. That runner is a developer
# workstation shared with unrelated tenants. A fork PR's workflow is
# attacker-authored code; if it ever lands on that machine it runs as the
# runner user, with the machine's docker socket and the machine's other
# work alongside it. Secrets are a separate (already-closed) question --
# this is arbitrary code execution on hardware, which no secret policy
# addresses.
#
# ── Why a lint and not N hand-applied `if:` lines ───────────────────────────
#
# A hand-applied condition on today's jobs decays at job N+1: whoever adds
# the next job has no reason to know the rule exists. That is precisely
# how the _LINT_TOOLS completeness gap, the downstream roster and the
# release archive's path list each decayed in this repo. So the rule is
# expressed once, here, over the SHAPE of the workflow tree rather than
# over a remembered list of job names, and it runs in the lint phase with
# its own lint-static CI job.
#
# ── The eligibility rule ────────────────────────────────────────────────────
#
# A job is SELF-HOSTED-ELIGIBLE unless this lint can PROVE, statically,
# that every label its `runs-on` can resolve to is a reserved
# GitHub-hosted label. Proof, not assumption: anything unproven defaults
# to eligible, so a spelling the resolver does not understand fails
# closed.
#
# Resolution sources, in order:
#
#   1. A literal scalar (`runs-on: ubuntu-latest`), a literal flow
#      sequence (`runs-on: [self-hosted, gpu]`) or the block `- ` form.
#   2. `runs-on: ${{ matrix.<key> }}` resolved against the job's OWN
#      literal `strategy.matrix` -- both the `include:` entry form and the
#      bare `<key>:` list form.
#
# Everything else is eligible:
#
#   - `runs-on:` with a `group:` child -- a runner GROUP is a self-hosted
#     / larger-runner concept by construction; there is no hosted reading
#     of it.
#   - `matrix: ${{ fromJSON(...) }}` -- the label set is computed at
#     runtime by a script this lint does not execute. Today all three such
#     jobs (build-worker `build`, publish-worker `publish`,
#     release-test-tools `build`) take their labels from a
#     platform->runner map that emits only hosted labels, but that map is
#     ONE edit away from emitting a self-hosted label and no static check
#     would see it. Those are also the likeliest first stop of a
#     self-hosted migration -- they are already the "pick a machine per
#     shard" jobs -- so they are exactly where the insurance belongs.
#   - `runs-on: ${{ inputs.runner }}` or any other expression --
#     caller-supplied, unknowable here. The one exception is
#     `${{ fromJSON(needs.classify.outputs.runs_on_cpu) }}` (or its
#     runs_on_cpu_cores_<N> form, base#2499): classify's
#     select_runner.sh gives the cpu fleet only to a trusted event, so the
#     job needs no guard (base#2286).
#   - A job with no `runs-on` that calls a REMOTE reusable workflow
#     (`uses: owner/repo/...@ref`): the callee picks the machine and the
#     callee is not in this tree. A LOCAL call (`uses: ./...`) is exempt,
#     because the callee's own jobs are checked where they are defined.
#     So is a call that names a workflow THIS tree ships by this repo's
#     own slug (`uses: <slug>/.github/workflows/<file>@<ref>`): a reusable
#     workflow cannot call its next level by `./` and still start for a
#     caller that names it by an annotated tag, so that is how one worker
#     calls another, and the callee's jobs are again the ones checked
#     here. The ref is held to this tree's release by
#     multi_distro_build_worker_yaml_spec.bats.
#
# Why the hosted allow-list is a label FAMILY pattern rather than a job
# roster: `ubuntu-*`, `windows-*` and `macos-*` are reserved by GitHub and
# cannot be assigned to a self-hosted runner, so membership is a property
# of the label, decided by GitHub, not a list this repo maintains. It
# therefore survives a migration untouched -- the day a `runs-on` stops
# naming one of those families, that job needs the guard, whether it was
# written today or years from now. The org's actual runner carries
# `self-hosted,Linux,X64,gpu`; note that `Linux` and `X64` fall outside
# the allow-list too, which is the intended reading.
#
# ── The guard itself ────────────────────────────────────────────────────────
#
# base#2501 (SF#83): an eligible job needs a gate job. The gate is a
# GitHub-hosted job bound to `environment: self-hosted-approval` whose `if:`
# reads select_runner.sh's approval_required, so only an external PR waits
# for the owner (the environment's required reviewer is a GitHub setting
# outside this tree). The eligible job itself must NOT bind the environment:
# that would stop every event, push to main and the owner's own PRs
# included. GitHub's docs do not say what an empty environment expression
# means, so the documented gate-job pattern is used instead. It replaces
# the earlier `if:` head-repo guard alone, which let any same-repository PR
# through without approval.
#
# A `pull_request_target` or `workflow_run` workflow carries the base branch's
# context and is started by external PRs, so no job under those triggers may
# use a self-hosted label or the classify cpu fleet, environment or not.
#
# select_runner.sh is the other half: classify gives the cpu fleet only to a
# same-repository PR whose author is OWNER or MEMBER.

# ── Guard vocabulary ────────────────────────────────────────────────────────

readonly _SHG_ENV_NAME='self-hosted-approval'

# The block form to paste, for the failure message.
readonly _SHG_ENV_SNIPPET="    environment: ${_SHG_ENV_NAME}"

# Triggers whose runs carry the base branch's context and are started by
# external PRs; no job under them may use a self-hosted label, base#2501.
readonly _SHG_PRIVILEGED_RE='^(pull_request_target|workflow_run)$'

# Reserved GitHub-hosted label families. A self-hosted runner cannot
# register under these, which is what makes the pattern a proof rather
# than a convention.
readonly _SHG_HOSTED_RE='^(ubuntu|windows|macos)-[A-Za-z0-9._-]+$'

# Where workflows live. A directory, not a file list, so a workflow added
# tomorrow is scanned without touching this driver.
readonly _SHG_WORKFLOW_DIR_REL='.github/workflows'

readonly _SHG_MERGE_GROUP_TRIGGER_RE='^(merge_group|workflow_call)$'
readonly _SHG_SAME_REPO="github.event.pull_request.head.repo.full_name==github.repository"
readonly _SHG_FORK_GUARD="github.event_name!='pull_request'&&github.event_name!='merge_group'||${_SHG_SAME_REPO}"
readonly _SHG_FORK_GUARD_WIDENED="${_SHG_FORK_GUARD}||github.event_name=='merge_group'&&inputs.merge_group_same_repo=='true'"

# The opener of a GitHub expression, as a literal. Named rather than
# inlined because the SC2016 suppression it needs cannot sit in front of
# an `elif` branch, and the comparison that uses it is one.
# shellcheck disable=SC2016 # the literal expression opener, not an expansion.
readonly _SHG_EXPR_OPEN='${{'

# ── The workflow reader ─────────────────────────────────────────────────────

# Flattens one workflow file into a tagged record stream, one record per
# line, tab-separated:
#
#   JOB        <name>             a job block starts
#   RUNSON     <raw>              inline `runs-on:` value (may be an
#                                 expression or a `[a, b]` flow sequence)
#   RUNSONITEM <label>            one entry of a block-form `runs-on:`
#   RUNSONGROUP                   `runs-on:` names a runner group
#   MATRIXKV   <key> <value>      one candidate value of a literal matrix key
#   MATRIXDYN                     `matrix:` is an expression, not a literal
#   USES       <value>            the job calls a reusable workflow
#   ENV        <name>             the job's `environment:` (scalar or `name:`)
#   NEED       <job>              one entry of the job's `needs:`, base#2501
#   IF         <text>             the job's `if:` (a folded block is one record
#                                 per line), base#2501
#   TRIGGER    <event>            one event of the workflow's top-level `on:`
#
# Written for busybox-awk / mawk / gawk alike (the three the test-tools
# image carries): no gensub, no three-argument match, no non-POSIX
# character classes.
#
# shellcheck disable=SC2016 # awk program; $-vars are awk's, not the shell's.
readonly _SHG_AWK='
function trim(s) {
  sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s
}
function unquote(s) {
  if (s ~ /^".*"$/ || s ~ /^'"'"'.*'"'"'$/) s = substr(s, 2, length(s) - 2)
  return s
}
function is_event(s) { return unquote(trim(s)) ~ /^[a-z_]+$/ }
function events_read(s,   n, i, parts) {
  if (s !~ /^\[.*\]$/) return is_event(s)
  n = split(substr(s, 2, length(s) - 2), parts, ",")
  for (i = 1; i <= n; i++) if (!is_event(parts[i])) return 0
  return n > 0
}
BEGIN { injobs = 0; mode = ""; mkey = ""; inon = 0; onseen = 0; onbad = 0; ntrig = 0 }
END { if (onseen == 1 && onbad == 0) print "TRIGGERSREAD" }
inon == 1 && /^-/ { onbad = 1 }
inon == 1 && /^[ \t]*[^ \t#]/ && !/^[^ \t]/ && !/^  [A-Za-z0-9_-]+:/ && (!/^   / || ntrig == 0) { onbad = 1 }
# base#2501: the workflow triggers, read from the top-level `on:` key.
/^[^ \t#]/ { inon = 0 }
/^(on|"on"|'"'"'on'"'"'):/ {
  inon = 1; onseen++; ntrig = 0
  val = $0; sub(/^[^:]*:/, "", val); sub(/(^|[ \t]+)#.*$/, "", val); val = trim(val)
  if (val != "" && !events_read(val)) onbad = 1
  val = $0; sub(/^[^:]*:/, "", val); val = trim(val)
  sub(/[ \t]+#.*$/, "", val)
  gsub(/[\[\]{}]/, "", val)
  if (val != "") {
    n = split(val, parts, ",")
    for (i = 1; i <= n; i++) { p = trim(parts[i]); sub(/:.*$/, "", p); if (p != "") print "TRIGGER\t" unquote(p) }
  }
  next
}
inon == 1 && /^  [A-Za-z0-9_-]+:/ {
  ntrig++
  t = $0; sub(/^  /, "", t); sub(/:.*$/, "", t); print "TRIGGER\t" t; next
}
# `jobs:` opens the only region read here; any other column-0 key closes it.
/^jobs:[ \t]*$/ { injobs = 1; next }
/^[^ \t#]/      { injobs = 0; next }
injobs != 1     { next }
/^[ \t]*#/      { next }
/^[ \t]*$/      { next }
# A job name: exactly two spaces of indent, nothing after the colon.
/^  [A-Za-z0-9_.-]+:[ \t]*$/ {
  name = $0; sub(/^  /, "", name); sub(/:[ \t]*$/, "", name)
  print "JOB\t" name
  mode = ""; mkey = ""
  next
}
# A job key: exactly four spaces of indent.
/^    [A-Za-z0-9_-]+:/ {
  key = $0; sub(/^    /, "", key); sub(/:.*$/, "", key)
  val = $0; sub(/^    [A-Za-z0-9_-]+:/, "", val); val = trim(val)
  mode = ""; mkey = ""
  if (key == "runs-on") {
    if (val == "") { mode = "runson" } else { print "RUNSON\t" unquote(val) }
  } else if (key == "environment") {
    if (val == "") { mode = "env" } else { print "ENV\t" unquote(val) }
  } else if (key == "needs") {
    if (val == "") { mode = "needs" }
    else {
      gsub(/[\[\]]/, "", val)
      n = split(val, parts, ",")
      for (i = 1; i <= n; i++) { p = unquote(trim(parts[i])); if (p != "") print "NEED\t" p }
    }
  } else if (key == "if") {
    if (val ~ /^[>|]/ && val !~ /^[>|][0-9]*-/) print "IFNEWLINE"
    if (val == "" || val ~ /^[>|]/) { mode = "if" } else { print "IF\t" val }
  } else if (key == "strategy") {
    mode = "strategy"
  } else if (key == "uses") {
    print "USES\t" unquote(val)
  }
  next
}
# Continuation lines (six or more spaces), dispatched by the open mode.
mode == "runson" {
  t = trim($0)
  if (t ~ /^group:/) { print "RUNSONGROUP" }
  else if (t ~ /^- /) { sub(/^- /, "", t); print "RUNSONITEM\t" unquote(trim(t)) }
  next
}
mode == "needs" {
  t = trim($0)
  if (t ~ /^- /) { sub(/^- /, "", t); print "NEED\t" unquote(trim(t)) }
  next
}
mode == "if" {
  print "IF\t" trim($0)
  next
}
mode == "env" {
  t = trim($0)
  if (t ~ /^name:/) { sub(/^name:/, "", t); print "ENV\t" unquote(trim(t)) }
  next
}
mode == "strategy" {
  if ($0 ~ /^      matrix:/) {
    val = $0; sub(/^      matrix:/, "", val); val = trim(val)
    if (val == "") { mode = "matrix"; mkey = "" }
    else { print "MATRIXDYN" }
  }
  next
}
mode == "matrix" {
  t = trim($0)
  sub(/^-[ \t]*/, "", t)
  if (t ~ /^[A-Za-z0-9_-]+:/) {
    k = t; sub(/:.*$/, "", k)
    v = t; sub(/^[A-Za-z0-9_-]+:/, "", v); v = trim(v)
    if (v == "") { mkey = k }
    else if (v ~ /^\[/) {
      mkey = k
      sub(/^\[/, "", v); sub(/\]$/, "", v)
      n = split(v, parts, ",")
      for (i = 1; i <= n; i++) print "MATRIXKV\t" k "\t" unquote(trim(parts[i]))
    }
    else { print "MATRIXKV\t" k "\t" unquote(v) }
  } else if (t != "" && mkey != "") {
    print "MATRIXKV\t" mkey "\t" unquote(t)
  }
  next
}
'

# ── Per-job state ───────────────────────────────────────────────────────────
#
# The record reader is a stream, so the classifier needs the job it has
# just finished reading. These carry it. Declared at file scope rather
# than nested inside the loop so the classifier is an ordinary,
# separately testable function; _shg_reset_job is the one place that
# defines "a fresh job".
_SHG_JOB=""
_SHG_FILE=""
_SHG_RUNSON=""
_SHG_GROUP=0
_SHG_MATRIX_DYN=0
_SHG_USES=""
_SHG_ENV=""
_SHG_NEEDS=""
_SHG_IF=""
_SHG_IF_NEWLINE=0
_SHG_GATES=""
_SHG_PENDING=()
_SHG_TRIGGERS=""
_SHG_TRIGGERS_READ=0
_SHG_RUNSON_ITEMS=()
_SHG_TERMS=()
# `-g` because this file is SOURCED, and a bare `declare -A` inside a
# function body (a bats `setup`, or any caller that sources drivers from a
# function) would make the map local to that call and leave the classifier
# reading an undefined name. The plain assignments above are global by
# default; an associative array has no such default.
declare -gA _SHG_MATRIX=()
declare -gA _SHG_GATE_NEEDS=()
declare -gA _SHG_GATE_VERDICT=()

# Counters, drained by _run_self_hosted_guard.
_SHG_JOBS_SEEN=0
_SHG_ELIGIBLE=0
_SHG_VIOLATIONS=0

# _shg_reset_job <name>
_shg_reset_job() {
  _SHG_JOB="${1}"
  _SHG_RUNSON=""
  _SHG_GROUP=0
  _SHG_MATRIX_DYN=0
  _SHG_USES=""
  _SHG_ENV=""
  _SHG_NEEDS=""
  _SHG_IF=""
  _SHG_IF_NEWLINE=0
  _SHG_RUNSON_ITEMS=()
  _SHG_MATRIX=()
}

# ── Classification ──────────────────────────────────────────────────────────

# _shg_is_hosted_label <label>
#
# True when <label> is a reserved GitHub-hosted label. Anything else --
# `self-hosted`, `gpu`, `Linux`, a bare hostname -- is not.
_shg_is_hosted_label() {
  [[ "${1}" =~ ${_SHG_HOSTED_RE} ]]
}

# _shg_binds_approval_env
#
# True when the current job binds the approval environment, base#2501.
_shg_binds_approval_env() {
  [[ "${_SHG_ENV}" == "${_SHG_ENV_NAME}" ]]
}

# _shg_reads_approval_required
#
# True when the current job's `if:` reads `approval_required`, the output
# select_runner.sh prints, base#2501.
_shg_reads_approval_required() {
  [[ "${_SHG_IF}" == *approval_required* ]]
}

_shg_merge_group_can_run() {
  local _t
  (( _SHG_TRIGGERS_READ == 1 )) || return 0
  for _t in ${_SHG_TRIGGERS}; do
    [[ "${_t}" =~ ${_SHG_MERGE_GROUP_TRIGGER_RE} ]] && return 0
  done
  return 1
}

_shg_split_and() {
  local _in="${1}" _cur="" _c _i _depth=0 _quoted=0 _part
  local -a _parts=()
  for (( _i = 0; _i < ${#_in}; _i++ )); do
    _c="${_in:_i:1}"
    case "${_quoted}${_c}" in
      "1'") _quoted=0 ;;
      1*) ;;
      0[[:space:]]) _c="" ;;
      "0'") _quoted=1 ;;
      '0(' | '0[') _depth=$(( _depth + 1 )) ;;
      '0)' | '0]')
        _depth=$(( _depth - 1 ))
        (( _depth >= 0 )) || return 1
        ;;
      '0|') (( _depth > 0 )) || return 1 ;;
      '0&') (( _depth > 0 )) || _c=$'\x1f' ;;
    esac
    _cur+="${_c}"
  done
  (( _depth == 0 && _quoted == 0 )) || return 1
  mapfile -t -d $'\x1f' _parts < <(printf '%s' "${_cur}")
  for _part in "${_parts[@]}"; do
    [[ -n "${_part}" ]] || continue
    if [[ "${_part}" == '('*')' ]] && _shg_split_and "${_part:1:${#_part}-2}"; then
      continue
    fi
    _SHG_TERMS+=("${_part}")
  done
  return 0
}

_shg_read_terms() {
  local _expr="${1}" _newline="${2}"
  _SHG_TERMS=()
  _expr="${_expr#"${_expr%%[![:space:]]*}"}"
  _expr="${_expr%"${_expr##*[![:space:]]}"}"
  if [[ "${_expr}" == '"'*'"' ]]; then
    _expr="${_expr:1:${#_expr}-2}"
  fi
  if [[ "${_expr}" == "${_SHG_EXPR_OPEN}"*'}}' ]]; then
    (( _newline == 0 )) || return 0
    _expr="${_expr:3:${#_expr}-5}"
  fi
  [[ "${_expr}" != *"${_SHG_EXPR_OPEN}"* && "${_expr}" != *'}}'* ]] || return 0
  _shg_split_and "${_expr}" || _SHG_TERMS=()
}

_shg_has_term() {
  local _term
  for _term in "${_SHG_TERMS[@]}"; do
    [[ "${_term}" == "${1}" ]] && return 0
  done
  return 1
}

_shg_approval_is_top_level() {
  local _verdict="${1}" _gate="${2}"
  _shg_has_term '!cancelled()' || return 1
  _shg_has_term "needs.${_verdict}.result=='success'" || return 1
  _shg_has_term "needs.${_gate}.result=='success'" && return 0
  _shg_has_term "(needs.${_verdict}.outputs.approval_required!='true'||needs.${_gate}.result=='success')"
}

_shg_fork_guard_is_exact() {
  local _term _found=0
  for _term in "${_SHG_TERMS[@]}"; do
    [[ "${_term}" == *"${_SHG_SAME_REPO}"* ]] || continue
    case "${_term}" in
      "(${_SHG_FORK_GUARD})" | "(${_SHG_FORK_GUARD_WIDENED})") _found=1 ;;
      *) return 1 ;;
    esac
  done
  (( _found == 1 )) || ! _shg_merge_group_can_run
}

# _shg_privileged_trigger
#
# Print the first pull_request_target / workflow_run event of the current
# workflow, or nothing.
_shg_privileged_trigger() {
  local _t
  for _t in ${_SHG_TRIGGERS}; do
    if [[ "${_t}" =~ ${_SHG_PRIVILEGED_RE} ]]; then
      printf '%s' "${_t}"
      return 0
    fi
  done
  return 0
}

# _shg_uses_classify_cpu
#
# True when the job's runs-on can resolve to the classify cpu fleet.
_shg_uses_classify_cpu() {
  [[ "${_SHG_RUNSON}" == *needs.classify.outputs.runs_on_cpu* ]] && return 0
  [[ "${_SHG_MATRIX[*]}" == *needs.classify.outputs.runs_on_cpu* ]]
}

# _shg_split_flow <flow-sequence>
#
# Print one entry per line for a `[a, b]` flow sequence, unquoted and
# trimmed.
_shg_split_flow() {
  local _inner="${1#\[}"
  _inner="${_inner%\]}"
  local _item _old_ifs="${IFS}"
  IFS=','
  # shellcheck disable=SC2206 # deliberate word-split on the comma IFS.
  local _parts=(${_inner})
  IFS="${_old_ifs}"
  for _item in "${_parts[@]}"; do
    _item="${_item#"${_item%%[![:space:]]*}"}"
    _item="${_item%"${_item##*[![:space:]]}"}"
    _item="${_item#[\'\"]}"
    _item="${_item%[\'\"]}"
    [[ -n "${_item}" ]] && printf '%s\n' "${_item}"
  done
}

# _shg_eligibility_reason
#
# Print WHY the current job is self-hosted-eligible, or nothing at all
# when the lint can prove it is GitHub-hosted-only. Exits non-zero
# (printing nothing) for a job that is out of scope entirely -- today,
# only a local reusable-workflow call, whose own jobs are checked where
# they are defined.
_shg_eligibility_reason() {
  local -a _labels=()
  local _label _value _key _item

  if [[ "${_SHG_GROUP}" -eq 1 ]]; then
    printf 'runs-on names a runner group\n'
    return 0
  fi

  if [[ -n "${_SHG_RUNSON}" ]]; then
    if [[ "${_SHG_RUNSON}" == \[*\] ]]; then
      while IFS= read -r _label; do
        _labels+=("${_label}")
      done < <(_shg_split_flow "${_SHG_RUNSON}")
    elif [[ "${_SHG_RUNSON}" =~ ^\$\{\{[[:space:]]*matrix\.([A-Za-z0-9_]+)[[:space:]]*\}\}$ ]]; then
      _key="${BASH_REMATCH[1]}"
      if [[ "${_SHG_MATRIX_DYN}" -eq 1 ]]; then
        printf 'runs-on reads matrix.%s and the matrix is computed at runtime\n' "${_key}"
        return 0
      fi
      if [[ -z "${_SHG_MATRIX["${_key}"]:-}" ]]; then
        printf 'runs-on reads matrix.%s but the job declares no literal value for it\n' "${_key}"
        return 0
      fi
      for _value in ${_SHG_MATRIX["${_key}"]}; do
        _labels+=("${_value}")
      done
    elif [[ "${_SHG_RUNSON}" =~ ^\$\{\{[[:space:]]*fromJSON\(needs\.classify\.outputs\.runs_on_cpu(_cores_[0-9a-z]+)?\)[[:space:]]*\}\}$ ]]; then
      # base#2286: select_runner.sh hands the cpu fleet only to a trusted
      # event and ubuntu-latest otherwise, so a fork PR stays hosted. The
      # runs_on_cpu_cores_<N> outputs carry the same guarantee (base#2499).
      return 0
    elif [[ "${_SHG_RUNSON}" =~ ^\$\{\{[[:space:]]*fromJSON\(matrix\.([A-Za-z0-9_]+)\)[[:space:]]*\}\}$ ]]; then
      # base#2270: the matrix value is a JSON label list. The classify
      # expression is the guarded cpu fleet; every other value must be a
      # list of hosted labels.
      _key="${BASH_REMATCH[1]}"
      if [[ "${_SHG_MATRIX_DYN}" -eq 1 || -z "${_SHG_MATRIX["${_key}"]:-}" ]]; then
        printf 'runs-on reads fromJSON(matrix.%s) and its value is not knowable here\n' "${_key}"
        return 0
      fi
      _value="${_SHG_MATRIX["${_key}"]}"
      _value="$(sed -E 's/\$\{\{ needs\.classify\.outputs\.runs_on_cpu(_cores_[0-9a-z]+)? \}\}//g' <<<"${_value}")"
      for _item in ${_value}; do
        if [[ "${_item}" != \[*\] ]]; then
          printf "runs-on reads fromJSON(matrix.%s) with the value '%s', which is not a label list\n" \
            "${_key}" "${_item}"
          return 0
        fi
        while IFS= read -r _label; do
          _labels+=("${_label}")
        done < <(_shg_split_flow "${_item}")
      done
    elif [[ "${_SHG_RUNSON}" == *"${_SHG_EXPR_OPEN}"* ]]; then
      printf "runs-on is the expression '%s', whose value is not knowable here\n" \
        "${_SHG_RUNSON}"
      return 0
    else
      _labels+=("${_SHG_RUNSON}")
    fi
  elif [[ "${#_SHG_RUNSON_ITEMS[@]}" -gt 0 ]]; then
    _labels=("${_SHG_RUNSON_ITEMS[@]}")
  elif [[ -n "${_SHG_USES}" ]]; then
    if [[ "${_SHG_USES}" == ./* ]] || _shg_calls_own_workflow "${_SHG_USES}"; then
      return 1
    fi
    printf "calls the remote reusable workflow '%s', which picks its own runner\n" \
      "${_SHG_USES}"
    return 0
  else
    printf 'declares neither runs-on nor uses\n'
    return 0
  fi

  for _label in "${_labels[@]}"; do
    if ! _shg_is_hosted_label "${_label}"; then
      printf "runs-on can resolve to the label '%s', which is not a reserved GitHub-hosted label\n" \
        "${_label}"
      return 0
    fi
  done
  return 0
}

# _shg_calls_own_workflow <uses>
#
# Success when <uses> names, by this repo's own slug, a workflow file this
# tree ships. The slug is read from the one file that defines it; a tree
# without that file, or a callee this tree does not carry, is not exempt.
_shg_calls_own_workflow() {
  local _uses="${1}" _upstream="${REPO_ROOT}/dist/script/base/upstream.sh"
  local _slug _file
  [[ -r "${_upstream}" ]] || return 1
  _slug="$(
    unset _BASE_UPSTREAM_SOURCED BASE_UPSTREAM_SLUG
    # shellcheck source=dist/script/base/upstream.sh
    source "${_upstream}" >/dev/null 2>&1 || true
    printf '%s' "${BASE_UPSTREAM_SLUG:-}"
  )"
  [[ -n "${_slug}" ]] || return 1
  [[ "${_uses}" == "${_slug}/${_SHG_WORKFLOW_DIR_REL}/"*@?* ]] || return 1
  _file="${_uses#"${_slug}/${_SHG_WORKFLOW_DIR_REL}/"}"
  _file="${_file%%@*}"
  [[ "${_file}" != */* ]] || return 1
  [[ -f "${REPO_ROOT}/${_SHG_WORKFLOW_DIR_REL}/${_file}" ]]
}

# _shg_classify_job
#
# Score the job the reader has just finished. Prints one violation line
# per unguarded eligible job and advances the counters. A no-op when no
# job is open (start of file).
_shg_classify_job() {
  [[ -z "${_SHG_JOB}" ]] && return 0
  # Counted before the out-of-scope branch below, so the non-vacuity check
  # measures "did the reader see jobs", not "did the reader see jobs this
  # lint has an opinion about". A workflow made entirely of local
  # reusable-workflow calls is a real, parseable workflow.
  _SHG_JOBS_SEEN=$(( _SHG_JOBS_SEEN + 1 ))
  local _why _trig
  _trig="$(_shg_privileged_trigger)"
  _why="$(_shg_eligibility_reason)" || { _SHG_JOB=""; return 0; }
  if [[ -n "${_trig}" ]] && { [[ -n "${_why}" ]] || _shg_uses_classify_cpu; }; then
    # base#2501: neither an environment nor the classify verdict makes this
    # trigger safe, so it is its own violation.
    printf '%s: job %s: a %s job must not run on a self-hosted runner -- %s\n' \
      "${_SHG_FILE}" "${_SHG_JOB}" "${_trig}" "${_why:-runs-on is the classify cpu fleet}"
    _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
  elif [[ -n "${_why}" ]]; then
    _SHG_ELIGIBLE=$(( _SHG_ELIGIBLE + 1 ))
    if _shg_binds_approval_env; then
      # base#2501 (SF#83): a literal environment on a self-hosted job stops
      # every event, the owner's own push included, not only external PRs.
      printf '%s: job %s: %s -- but it binds the %s environment unconditionally; bind it on a gate job whose if: reads approval_required and make this job need that gate\n' \
        "${_SHG_FILE}" "${_SHG_JOB}" "${_why}" "${_SHG_ENV_NAME}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
    else
      # Whether a gate job is among its needs is known only once the whole
      # file is read, so the verdict is deferred to _shg_resolve_pending.
      _SHG_PENDING+=("${_SHG_JOB}"$'\x1f'"${_SHG_NEEDS}"$'\x1f'"${_why}"$'\x1f'"${_SHG_IF_NEWLINE}"$'\x1f'"${_SHG_IF}")
    fi
  elif _shg_binds_approval_env; then
    # A hosted job bound to the environment is the approval gate; it only
    # works if it runs for external PRs alone.
    if _shg_reads_approval_required; then
      _SHG_GATES+=" ${_SHG_JOB} "
      _SHG_GATE_NEEDS["${_SHG_JOB}"]="${_SHG_NEEDS}"
      if [[ "${_SHG_IF}" =~ needs\.([A-Za-z0-9_-]+)\.outputs\.approval_required ]]; then
        _SHG_GATE_VERDICT["${_SHG_JOB}"]="${BASH_REMATCH[1]}"
      fi
    else
      printf '%s: job %s: binds the %s environment but its if: does not read approval_required, so every event would wait for approval\n' \
        "${_SHG_FILE}" "${_SHG_JOB}" "${_SHG_ENV_NAME}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
    fi
  fi
  _SHG_JOB=""
}

_shg_check_yaml_if() {
  local _job="${1}" _verdict="${2}" _gate="${3}" _expr
  if ! _expr=$(SHG_JOB="${_job}" yq -r '.jobs[strenv(SHG_JOB)].if' "${REPO_ROOT}/${_SHG_FILE}" 2>/dev/null); then
    printf '%s: job %s: yq could not read the workflow if: condition\n' "${_SHG_FILE}" "${_job}"
  else
    _shg_read_terms "${_expr}" 0
    if _shg_approval_is_top_level "${_verdict}" "${_gate}" && _shg_fork_guard_is_exact; then
      return 0
    fi
    printf '%s: job %s: the YAML parser reads a different condition than this lint; rewrite it on one line or use an if: >- block\n' \
      "${_SHG_FILE}" "${_job}"
  fi
  _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
}

# _shg_resolve_pending
#
# Score the self-hosted jobs of the file just read: each must need a gate job
# of the same file, base#2501.
_shg_resolve_pending() {
  local _rec _job _needs _why _if _n _gate _cls _norm _verdict _newline
  for _rec in "${_SHG_PENDING[@]}"; do
    IFS=$'\x1f' read -r _job _needs _why _newline _if <<<"${_rec}"
    _gate=""
    for _n in ${_needs}; do
      [[ "${_SHG_GATES}" == *" ${_n} "* ]] && _gate="${_n}"
    done
    if [[ -z "${_gate}" ]]; then
      printf '%s: job %s: %s -- but it does not need an approval gate job (a hosted job bound to the %s environment whose if: reads approval_required)\n' \
        "${_SHG_FILE}" "${_job}" "${_why}" "${_SHG_ENV_NAME}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
      continue
    fi
    # base#2501 (SF#83): fail closed. The job runs only when the gate's
    # classify job succeeded AND (no approval is required OR the gate
    # succeeded); `!cancelled()` keeps it from being skipped on every event
    # that skips the gate.
    _cls="${_SHG_GATE_NEEDS["${_gate}"]# }"
    _cls="${_cls%% *}"
    _norm="${_if//\"/\'}"
    if [[ "${_norm}" != *'!cancelled()'* ]] \
      || [[ -z "${_cls}" || "${_norm}" != *"needs.${_cls}.result == 'success'"* ]] \
      || [[ "${_norm}" != *"needs.${_gate}.result == 'success'"* ]]; then
      printf '%s: job %s: needs the %s gate but its if: is not fail-closed; it must carry !cancelled(), needs.%s.result == '"'success'"', and needs.%s.result == '"'success'"' (or approval_required != '"'true'"') so a failed classify or gate never lets it run\n' \
        "${_SHG_FILE}" "${_job}" "${_gate}" "${_cls:-<classify>}" "${_gate}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
      continue
    fi
    _verdict="${_SHG_GATE_VERDICT["${_gate}"]:-${_cls}}"
    _shg_read_terms "${_if}" "${_newline}"
    if ! _shg_approval_is_top_level "${_verdict}" "${_gate}"; then
      printf "%s: job %s: needs the %s gate but another term can open its if:; these must each be a top-level && term with no || beside them: !cancelled(), needs.%s.result == 'success', and (needs.%s.outputs.approval_required != 'true' || needs.%s.result == 'success')\n" \
        "${_SHG_FILE}" "${_job}" "${_gate}" "${_verdict}" "${_verdict}" "${_gate}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
    elif ! _shg_fork_guard_is_exact; then
      printf "%s: job %s: its if: needs the fork guard as a top-level && term, because an unproven merge group asks for no approval: (github.event_name != 'pull_request' && github.event_name != 'merge_group' || github.event.pull_request.head.repo.full_name == github.repository); the only || term it may add is github.event_name == 'merge_group' && inputs.merge_group_same_repo == 'true'\n" \
        "${_SHG_FILE}" "${_job}"
      _SHG_VIOLATIONS=$(( _SHG_VIOLATIONS + 1 ))
    else
      _shg_check_yaml_if "${_job}" "${_verdict}" "${_gate}"
    fi
  done
  _SHG_PENDING=()
  _SHG_GATES=""
  _SHG_GATE_NEEDS=()
  _SHG_GATE_VERDICT=()
}

# ── The lint ────────────────────────────────────────────────────────────────

_run_self_hosted_guard() {
  echo "--- Running self-hosted runner guard lint ---"

  local _dir="${REPO_ROOT}/${_SHG_WORKFLOW_DIR_REL}"
  if [[ ! -d "${_dir}" ]]; then
    _die ci_self_hosted_guard \
      "workflow directory '${_SHG_WORKFLOW_DIR_REL}/' not found under ${REPO_ROOT} -- there is nothing to scan, so the guard would pass vacuously."
    return 1
  fi

  local -a _files=()
  local _file
  while IFS= read -r -d '' _file; do
    _files+=("${_file}")
  done < <(find "${_dir}" -maxdepth 1 -type f \( -name '*.yaml' -o -name '*.yml' \) \
             -print0 2>/dev/null | sort -z)
  if [[ "${#_files[@]}" -eq 0 ]]; then
    _die ci_self_hosted_guard \
      "no workflow under '${_SHG_WORKFLOW_DIR_REL}/' -- nothing was scanned, so the guard would pass vacuously."
    return 1
  fi

  _SHG_JOBS_SEEN=0
  _SHG_ELIGIBLE=0
  _SHG_VIOLATIONS=0

  local _tag _a _b
  for _file in "${_files[@]}"; do
    _SHG_FILE="${_file#"${REPO_ROOT}"/}"
    _shg_reset_job ""
    _SHG_TRIGGERS=""
    _SHG_TRIGGERS_READ=0
    _SHG_PENDING=()
    _SHG_GATES=""
    while IFS=$'\t' read -r _tag _a _b; do
      case "${_tag}" in
        JOB)
          _shg_classify_job
          _shg_reset_job "${_a}"
          ;;
        RUNSON)      _SHG_RUNSON="${_a}" ;;
        RUNSONITEM)  _SHG_RUNSON_ITEMS+=("${_a}") ;;
        RUNSONGROUP) _SHG_GROUP=1 ;;
        MATRIXDYN)   _SHG_MATRIX_DYN=1 ;;
        MATRIXKV)    _SHG_MATRIX["${_a}"]="${_SHG_MATRIX["${_a}"]:-} ${_b}" ;;
        USES)        _SHG_USES="${_a}" ;;
        ENV)         _SHG_ENV="${_a}" ;;
        NEED)        _SHG_NEEDS+=" ${_a}" ;;
        IFNEWLINE)   _SHG_IF_NEWLINE=1 ;;
        TRIGGERSREAD) _SHG_TRIGGERS_READ=1 ;;
        IF)          _SHG_IF+=" ${_a}" ;;
        TRIGGER)     _SHG_TRIGGERS+=" ${_a}" ;;
      esac
    done < <(awk "${_SHG_AWK}" "${_file}")
    _shg_classify_job
    _shg_resolve_pending
  done

  # Non-vacuity. A reader regression that stopped recognising job blocks
  # would report zero violations forever, in silence -- the same failure
  # mode this guard exists to prevent, one level up.
  if [[ "${_SHG_JOBS_SEEN}" -eq 0 ]]; then
    _die ci_self_hosted_guard \
      "the ${#_files[@]} workflow(s) under '${_SHG_WORKFLOW_DIR_REL}/' yielded no job at all -- nothing was classified, so the lint would pass vacuously. The record reader, not the workflows, is what to look at."
    return 1
  fi

  if [[ "${_SHG_VIOLATIONS}" -gt 0 ]]; then
    _die ci_self_hosted_guard \
      "${_SHG_VIOLATIONS} job(s) can land on a self-hosted runner without owner approval. This org registers a self-hosted runner at org level with public-repo access, so an unapproved eligible job is external PR code executing on that machine (SF#83, base#2501). Add a gate job that runs only for an external PR and binds the environment (its if: reads the approval_required output of select_runner.sh), and make each job listed above need it:
${_SHG_ENV_SNIPPET}
(the environment's required reviewer is the owner only; a literal environment on the self-hosted job itself would stop every event). A pull_request_target or workflow_run job must not use a self-hosted label at all. If the job is genuinely GitHub-hosted-only, spell its runs-on as a literal reserved label (ubuntu-* / windows-* / macos-*) rather than an expression."
    return 1
  fi

  echo "self-hosted runner guard lint: clean (${_SHG_JOBS_SEEN} job(s) across ${#_files[@]} workflow(s); ${_SHG_ELIGIBLE} self-hosted-eligible, all guarded)"
}
