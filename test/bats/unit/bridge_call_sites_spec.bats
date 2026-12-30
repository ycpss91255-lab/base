#!/usr/bin/env bats
#
# Spec for doc/guide/bridge-call-sites.md -- the inventory that maps every
# toml_bridge_parse / toml_bridge_merge call site under dist/ to the Go
# config-gen command and slice issue that replaces it (base#1939, part of
# base#1395).
#
# why: the Go config-gen path replaces bridge call sites one by one while both
# paths coexist; without an inventory, progress is only answerable by grep.
# The spec scans dist/ for non-comment call sites outside toml_bridge.sh and
# compares the `file:func` set (with `#N` for repeated calls in one function
# and `<top>` outside functions) with the first column of the inventory table.
# Expected rows below are the worked literals from the issue, not recomputed
# from the scan.

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"

  ROOT="/source"
  DOC_REL="doc/guide/bridge-call-sites.md"
  LIB_REL="dist/script/docker/lib"
  SCRATCH="$(mktemp -d)"
  ROW_RE='^\|[[:space:]]*`[^`]+:[^`]+`'
}

teardown() {
  [[ -n "${SCRATCH:-}" ]] && rm -rf "${SCRATCH}"
  return 0
}

_scan_sites() {
  local _root="${1}"
  ( cd "${_root}/${LIB_REL}" \
    && find . -type f ! -path './toml_bridge.sh' -exec awk '
      FNR == 1 { fn = "<top>"; f = FILENAME; sub(/^\.\//, "", f) }
      /^\}/ { fn = "<top>" }
      /^[A-Za-z_][A-Za-z0-9_]*\(\)[ \t]*\{/ { fn = $0; sub(/\(\).*/, "", fn) }
      /^[^#]*toml_bridge_(parse|merge)/ {
        key = f ":" fn
        c[key]++
        print (c[key] == 1 ? key : key "#" c[key])
      }
    ' {} + | sort -u )
}

_doc_sites() {
  local _doc="${1}"
  grep -E "${ROW_RE}" "${_doc}" \
    | sed -E 's#^\|[[:space:]]*`([^`]+:[^`]+)`.*#\1#' || true
}

_check() {
  local _root="${1}" _doc _scan _listed _rc=0
  _doc="${_root}/${DOC_REL}"
  if [[ ! -f "${_doc}" ]]; then
    echo "missing inventory: ${DOC_REL}"
    return 1
  fi
  _scan="$(_scan_sites "${_root}")"
  _listed="$(_doc_sites "${_doc}")"
  local _x
  while IFS= read -r _x; do
    [[ -z "${_x}" ]] && continue
    grep -qxF -- "${_x}" <<<"${_listed}" || { echo "unlisted call site: ${_x}"; _rc=1; }
  done <<<"${_scan}"
  while IFS= read -r _x; do
    [[ -z "${_x}" ]] && continue
    grep -qxF -- "${_x}" <<<"${_scan}" || { echo "stale row: ${_x}"; _rc=1; }
  done <<<"$(sort -u <<<"${_listed}")"
  while IFS= read -r _x; do
    [[ -z "${_x}" ]] && continue
    echo "duplicate row: ${_x}"; _rc=1
  done <<<"$(sort <<<"${_listed}" | uniq -d)"
  return "${_rc}"
}

# Copy the real lib + inventory into SCRATCH so a case can mutate them.
_mk_scratch() {
  mkdir -p "${SCRATCH}/${LIB_REL}" "${SCRATCH}/doc/guide"
  cp -r "${ROOT}/${LIB_REL}/." "${SCRATCH}/${LIB_REL}/"
  cp "${ROOT}/${DOC_REL}" "${SCRATCH}/${DOC_REL}"
}

# why: the inventory is the artefact base#1939 asks for; every other case reads it, so its absence must fail on its own line.
@test "inventory doc exists" {
  [ -f "${ROOT}/${DOC_REL}" ]
}

# why: the load-bearing case: it ties the doc to the dist/ scan so a new or removed bridge call site cannot land without a row (base#1939).
@test "the real tree and the inventory agree" {
  run _check "${ROOT}"
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
}

# why: pins the twelve call sites named in the issue to their slice, so a row cannot be dropped or re-slotted silently.
@test "each known call site has exactly one row with its slice" {
  local _row
  while IFS='|' read -r _loc _slice; do
    _row="$(grep -E "^\|[[:space:]]*\`${_loc}\`" "${ROOT}/${DOC_REL}" || true)"
    [ -n "${_row}" ] && [ "$(wc -l <<<"${_row}")" -eq 1 ] || { echo "rows for ${_loc}: ${_row}"; false; }
    [[ "${_row}" == *"${_slice}"* ]] || { echo "${_loc}: want ${_slice}, got ${_row}"; false; }
  done <<'EOF'
conf.sh:_toml_tokenize|#1870
conf.sh:_conf_load_layers|#1870
conf.sh:_conf_toml_removal_applied|#1883
conf.sh:_conf_toml_removal_applied#2|#1883
conf.sh:_conf_toml_unasked_loss|#1883
conf.sh:_conf_toml_unasked_loss#2|#1883
conf.sh:_conf_commit_toml|#1883
setup_conf.sh:_setup_conf_local_sections|#1872
setup_cmd.sh:_setup_conf_check_known|#1871
config_summary.sh:_print_config_summary|#1881
dockerfile_migrate.sh:_dfm_conf_declares_redirect|#1882
ini_to_toml_migrate.sh:_ini_to_toml_commit|#1452
EOF
}

# why: a row without a Go command or status is an inventory that maps nothing; this stops placeholders being left blank.
@test "config-gen command and status columns are never empty" {
  local _line _n=0
  while IFS= read -r _line; do
    _n=$((_n + 1))
    local _cmd _status
    _cmd="$(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/,"",$4); print $4}' <<<"${_line}")"
    _status="$(awk -F'|' '{gsub(/^[ \t]+|[ \t]+$/,"",$6); print $6}' <<<"${_line}")"
    [ -n "${_cmd}" ] || { echo "empty command: ${_line}"; false; }
    [ -n "${_status}" ] || { echo "empty status: ${_line}"; false; }
  done < <(grep -E "${ROW_RE}" "${ROOT}/${DOC_REL}")
  [ "${_n}" -eq 12 ]
}

# why: proves the scan detects an unlisted site and tells the author where, not just that something is wrong.
@test "an unlisted call site fails the spec and names its key" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  printf '_extra_probe() {\n  toml_bridge_parse x --kv\n}\n' >> "${SCRATCH}/${LIB_REL}/conf.sh"
  run _check "${SCRATCH}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"unlisted call site: conf.sh:_extra_probe"* ]]
}

# why: proves a row whose call site is gone is reported, so the doc cannot rot after a refactor.
@test "a stale row fails the spec and names its key" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  sed -i '/toml_bridge_parse/d' "${SCRATCH}/${LIB_REL}/setup_cmd.sh"
  run _check "${SCRATCH}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"stale row: setup_cmd.sh:_setup_conf_check_known"* ]]
}

# why: proves one site cannot be listed twice, which would hide a missing neighbour behind a matching count.
@test "a duplicate row fails the spec" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  local _row
  _row="$(grep -E '^\|[[:space:]]*`setup_cmd.sh:_setup_conf_check_known`' "${SCRATCH}/${DOC_REL}")"
  [ -n "${_row}" ] || { echo "precondition: no setup_cmd.sh:_setup_conf_check_known row"; false; }
  printf '%s\n' "${_row}" >> "${SCRATCH}/${DOC_REL}"
  run _check "${SCRATCH}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"duplicate row: setup_cmd.sh:_setup_conf_check_known"* ]]
}

@test "prepending a line to a lib file keeps the inventory green" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  sed -i '1i # shift' "${SCRATCH}/${LIB_REL}/conf.sh"
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "${output}"; false; }
}

@test "an extra call inside a listed function fails and names its numbered key" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  awk '{print} /toml_bridge_parse/{print "  toml_bridge_parse x --kv"}' \
    "${SCRATCH}/${LIB_REL}/setup_cmd.sh" > "${SCRATCH}/setup_cmd.tmp"
  mv "${SCRATCH}/setup_cmd.tmp" "${SCRATCH}/${LIB_REL}/setup_cmd.sh"
  run _check "${SCRATCH}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"unlisted call site: setup_cmd.sh:_setup_conf_check_known#2"* ]]
}

@test "a call outside any function fails and names file:<top>" {
  _mk_scratch
  run _check "${SCRATCH}"
  [ "${status}" -eq 0 ] || { echo "precondition: ${output}"; false; }
  printf 'toml_bridge_parse x --kv\n' >> "${SCRATCH}/${LIB_REL}/conf.sh"
  run _check "${SCRATCH}"
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"unlisted call site: conf.sh:<top>"* ]]
}
