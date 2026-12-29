#!/usr/bin/env bats
#
# config_gen_schema_values_spec.bats -- the shell half of "Validation
# matches schema.sh" (base#1442).
#
# why: The Go generator's schema.Validate and the shell's _schema_validate
# must accept and refuse the same values. Both read one shared table,
# dockerfile/config-gen/testdata/corpus/s6/s6_scalar_values.tsv; the Go
# half asserts what Validate answers, and this half asserts that every
# verdict in the table is what the shell answers on the bridge's text, so
# the table is the shell's word and not the Go package's.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  TEMP_DIR="$(mktemp -d)"
  LIB=/source/dist/script/docker/lib
  TABLE=/source/dockerfile/config-gen/testdata/corpus/s6/s6_scalar_values.tsv
  TEXTS=/source/dockerfile/config-gen/testdata/corpus/s6/s6_scalar_texts.tsv
  LAYERS=/source/dockerfile/config-gen/testdata/corpus/s6/s6_layers.tsv
  export LC_ALL=C
  # shellcheck disable=SC1091
  source "${LIB}/schema.sh"
  # shellcheck disable=SC1091
  source "${LIB}/toml_bridge.sh"
  # shellcheck disable=SC1091
  source "${LIB}/setup_cmd.sh"
  load "${BATS_TEST_DIRNAME}/config_gen_layer_helper"
  create_mock_dir
  mock_config_gen_docker
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

# _quoted_header <section> -- print the TOML header for a section text:
# each dot-separated part as a quoted key, so `stage:dev.logging` (the
# bridge's dotted name for `["stage:dev".logging]`) is
# `["stage:dev"."logging"]`. The Go half (rowText) writes the same header.
_quoted_header() {
  local -a _parts
  local _out
  IFS=. read -ra _parts <<< "${1}"
  printf -v _out '"%s".' "${_parts[@]}"
  printf '[%s]\n' "${_out%.}"
}

# why: Each class=value row's literal goes through the bridge's --kv, the
# text the shell reads, and _schema_validate on that text must give the
# row's verdict: rc 0 for accept, non-zero for refuse. The Go half holds
# schema.Validate on the same text to the same verdict, with no exception
# column: a value outside its field's type is s6_kinds.tsv's. The section
# column is the shell's section text, the bridge's dotted name for the
# table, so a stage or a per-service section (`stage:dev.logging`,
# `logging.web`) is the name _schema_validate is asked about; the bridge
# must name the written table exactly so (base#1442 review round 2).
@test "s6_scalar_values: every class=value verdict is _schema_validate's on the bridge text" {
  local _class _section _key _lit _verdict _event _branch _kv _text _rc
  local _rows=0 _bad=()
  while IFS=$'\t' read -r _class _section _key _lit _verdict _event _branch; do
    [[ "${_class}" == \#* ]] && continue
    [[ "${_class}" == value ]] || { _bad+=("class ${_class}"); continue; }
    # toml-fixture-lint: allow the body is built from a table row; the bridge parses each row and a refusal is reported
    { _quoted_header "${_section}"; printf '%s = %s\n' "${_key}" "${_lit}"; } > "${TEMP_DIR}/in.toml"
    _kv="$(toml_bridge_parse "${TEMP_DIR}/in.toml" --kv)" \
      || { _bad+=("${_section}.${_key}=${_lit}: bridge failed"); continue; }
    [[ "${_kv%%$'\t'*}" == "${_section}" ]] \
      || _bad+=("${_section}.${_key}=${_lit}: bridge section '${_kv%%$'\t'*}'")
    _text="${_kv#*$'\t'*$'\t'}"
    _rc=0
    _schema_validate "${_section}" "${_key}" "${_text}" || _rc=$?
    if [[ "${_verdict}" == accept && "${_rc}" -ne 0 ]] \
      || [[ "${_verdict}" == refuse && "${_rc}" -eq 0 ]]; then
      _bad+=("${_section}.${_key}=${_lit} (${_branch}): shell rc=${_rc}, table ${_verdict}")
    fi
    case "${_verdict}" in
      accept|refuse) ;;
      *) _bad+=("${_section}.${_key}=${_lit}: verdict ${_verdict}") ;;
    esac
    _rows=$((_rows + 1))
  done < "${TABLE}"
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${_rows}" -gt 0 ]
}

# why: Every alternative of every list validator (a case word, an image
# rule prefix, a mount mode word, a size unit, container:, a <placeholder>
# for a numeric or GID branch) is a row of the shared s6_alternatives.tsv,
# written from _tui_conf.sh, naming the s6_scalar_values.tsv row that goes
# through it (base#1442 review round 2). The witness row must be an accept
# row at a key _schema_canonical_key resolves to the alternative's
# validator key, _schema_validate must accept its bridge text, and a word
# alternative must appear in that text, ASCII case folded. The Go half
# holds schema.Validate to the same rows.
@test "s6_alternatives: every alternative's witness row is one _schema_validate accepts through it" {
  local _alts=/source/dockerfile/config-gen/testdata/corpus/s6/s6_alternatives.tsv
  local _canon _alt _section _key _lit _verdict _got _kv _text
  local _rows=0 _bad=()
  while IFS=$'\t' read -r _canon _alt _section _key _lit; do
    [[ "${_canon}" == \#* ]] && continue
    _verdict="$(awk -F'\t' -v s="${_section}" -v k="${_key}" -v l="${_lit}" \
      '$1 == "value" && $2 == s && $3 == k && $4 == l { print $5 }' "${TABLE}")"
    [[ "${_verdict}" == accept ]] \
      || { _bad+=("${_canon} ${_alt}: witness ${_section}.${_key}=${_lit} verdict '${_verdict}'"); continue; }
    _schema_canonical_key "${_section}" "${_key}" _got
    [[ "${_got}" == "${_canon}" ]] || _bad+=("${_canon} ${_alt}: ${_section}.${_key} resolves to '${_got}'")
    # toml-fixture-lint: allow the body is built from a table row; the bridge parses each row and a refusal is reported
    { _quoted_header "${_section}"; printf '%s = %s\n' "${_key}" "${_lit}"; } > "${TEMP_DIR}/in.toml"
    _kv="$(toml_bridge_parse "${TEMP_DIR}/in.toml" --kv)" \
      || { _bad+=("${_canon} ${_alt}: bridge failed"); continue; }
    _text="${_kv#*$'\t'*$'\t'}"
    _schema_validate "${_section}" "${_key}" "${_text}" \
      || _bad+=("${_canon} ${_alt}: _schema_validate refuses '${_text}'")
    [[ "${_alt}" == *'<'* || "${_text,,}" == *"${_alt}"* ]] \
      || _bad+=("${_canon} ${_alt}: witness text '${_text}' does not carry it")
    _rows=$((_rows + 1))
  done < "${_alts}"
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${_rows}" -gt 0 ]
}

# why: Every key of schema.sh's SCHEMA_VALIDATOR has a row of the shared
# table the shell accepts with a non-empty bridge text and a row it
# refuses, each resolved to that key by _schema_canonical_key, so no
# validator is judged on the empty policy alone or only ever accepts. The
# obligation is read off the shell contract, not off the Go package's
# validator representation (base#1442 implementation review round 2);
# the Go half holds schema.Validate to every row. The watchdog commands
# are the exception: _validate_watchdog_cmd refuses only an empty or a
# multi-line text, the empty one never reaches it and the bridge's --kv
# refuses a newline, so no row can be refused there; an exception with a
# refused row fails, so the list cannot go stale.
@test "s6_scalar_values: every SCHEMA_VALIDATOR key has an accepted and a refused row" {
  local _class _section _key _lit _verdict _event _branch _canon _kv _text
  local -A _accepted=() _refused=()
  local -A _never=([lifecycle.watchdog_check]=1 [lifecycle.watchdog_notify]=1)
  local _bad=()
  while IFS=$'\t' read -r _class _section _key _lit _verdict _event _branch; do
    [[ "${_class}" == value ]] || continue
    _schema_canonical_key "${_section}" "${_key}" _canon
    [[ -n "${_canon}" ]] || continue
    if [[ "${_verdict}" == refuse ]]; then
      _refused[${_canon}]=1
      continue
    fi
    # toml-fixture-lint: allow the body is built from a table row; the bridge parses each row and a refusal is reported
    { _quoted_header "${_section}"; printf '%s = %s\n' "${_key}" "${_lit}"; } > "${TEMP_DIR}/in.toml"
    _kv="$(toml_bridge_parse "${TEMP_DIR}/in.toml" --kv)" \
      || { _bad+=("${_section}.${_key}=${_lit}: bridge failed"); continue; }
    _text="${_kv#*$'\t'*$'\t'}"
    [[ -n "${_text}" ]] && _accepted[${_canon}]=1
  done < "${TABLE}"
  for _canon in "${!SCHEMA_VALIDATOR[@]}"; do
    [[ -v "_accepted[${_canon}]" ]] || _bad+=("${_canon}: no accepted row with a non-empty text")
    if [[ -v "_never[${_canon}]" ]]; then
      [[ -v "_refused[${_canon}]" ]] && _bad+=("${_canon}: a refused row, but listed as never refused")
    else
      [[ -v "_refused[${_canon}]" ]] || _bad+=("${_canon}: no refused row")
    fi
  done
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${#SCHEMA_VALIDATOR[@]}" -gt 0 ]
}

# why: Go's Scalar text for each TOML scalar kind (a local time, a local
# datetime, a fractional datetime among them) must be the text the shell
# reads from the bridge's --kv for the same literal; each row of the shared
# s6_scalar_texts.tsv names that text and the Go half asserts the same.
@test "s6_scalar_texts: every bridge-text column is the bridge's --kv text" {
  local _section _key _lit _kind _want _kv _text
  local _rows=0 _bad=()
  while IFS=$'\t' read -r _section _key _lit _kind _want; do
    [[ "${_section}" == \#* ]] && continue
    # toml-fixture-lint: allow the body is built from a table row; the bridge parses each row and a refusal is reported
    printf '[%s]\n%s = %s\n' "${_section}" "${_key}" "${_lit}" > "${TEMP_DIR}/in.toml"
    _kv="$(toml_bridge_parse "${TEMP_DIR}/in.toml" --kv)" \
      || { _bad+=("${_section}.${_key}=${_lit}: bridge failed"); continue; }
    _text="${_kv#*$'\t'*$'\t'}"
    [[ "${_text}" == "${_want}" ]] \
      || _bad+=("${_section}.${_key}=${_lit} (${_kind}): bridge text '${_text}', table '${_want}'")
    _rows=$((_rows + 1))
  done < "${TEXTS}"
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${_rows}" -gt 0 ]
}

# why: Go's schema.Decode must give the shell's verdict on a whole layer,
# not only on one value (base#1442 review round 2). Each row of the shared
# s6_layers.tsv is a layer written with printf %b escapes; the shell's
# verdict on it (_layer_verdict) must be the row's: accept for accept,
# refuse for refuse, and accept for a differs:<exception> row, which the
# generator refuses on purpose under ADR-00000039 (wrong type, U+0000)
# while the shell passes it. The Go half asserts Decode's verdict, event
# and line on the same rows.
@test "s6_layers: every layer verdict is the bridge's and apply's checks'" {
  local _class _layer _verdict _event _line _branch _got
  local _rows=0 _bad=()
  while IFS=$'\t' read -r _class _layer _verdict _event _line _branch; do
    [[ "${_class}" == \#* ]] && continue
    # toml-fixture-lint: allow the body is built from a table row; the bridge parses each row and a refusal is reported
    printf '%b' "${_layer}" > "${TEMP_DIR}/in.toml"
    _got="$(_layer_verdict "${TEMP_DIR}/in.toml")"
    case "${_verdict}" in
      accept|differs:*) [[ "${_got}" == accept ]] || _bad+=("${_branch}: shell ${_got}, table ${_verdict}") ;;
      refuse) [[ "${_got}" == refuse ]] || _bad+=("${_branch}: shell ${_got}, table ${_verdict}") ;;
      *) _bad+=("${_branch}: verdict ${_verdict}") ;;
    esac
    _rows=$((_rows + 1))
  done < "${LAYERS}"
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${_rows}" -gt 0 ]
}

# why: The Go half holds the sections Decode knows equal to the table's
# section:<name> rows; this half holds those rows equal to SCHEMA_SECTIONS,
# so a section added to schema.sh fails one of the two until both know it.
@test "s6_layers: the section:<name> rows are exactly SCHEMA_SECTIONS" {
  local _class _layer _verdict _event _line _branch
  local -a _rows=()
  while IFS=$'\t' read -r _class _layer _verdict _event _line _branch; do
    [[ "${_class}" == \#* ]] && continue
    [[ "${_branch}" == section:* && "${_branch}" != section:stage ]] || continue
    _rows+=("${_branch#section:}")
  done < "${LAYERS}"
  run diff <(printf '%s\n' "${_rows[@]}" | sort) <(printf '%s\n' "${SCHEMA_SECTIONS[@]}" | sort)
  [ "${status}" -eq 0 ]
}

# _check_known_events <file> -- print one "<event> <key>" line per
# refusal the real _setup_conf_check_known logs for <file> as a layer:
# apply_unknown_table as conf_unknown_table <table>, apply_unknown_key as
# conf_unknown_key <table>.<key>, sorted.
_check_known_events() {
  local _file="${1}" _base _line _body _table _key
  _base="$(mktemp -d "${TEMP_DIR}/base.XXXXXX")"
  cp "${_file}" "${_base}/setup.toml"
  while IFS= read -r _line; do
    [[ "${_line}" =~ \"body\":\"(apply_unknown_[a-z]+)\" ]] || continue
    _body="${BASH_REMATCH[1]}"
    [[ "${_line}" =~ \"table\":\"([^\"]*)\" ]] && _table="${BASH_REMATCH[1]}"
    case "${_body}" in
      apply_unknown_table) printf 'conf_unknown_table %s\n' "${_table}" ;;
      apply_unknown_key)
        [[ "${_line}" =~ \"key\":\"([^\"]*)\" ]] && _key="${BASH_REMATCH[1]}"
        printf 'conf_unknown_key %s.%s\n' "${_table}" "${_key}" ;;
    esac
  done < <(LOG_FORMAT=json bash -c 'source "$1/_lib.sh" && _setup_conf_check_known "$2"' _ "${LIB}" "${_base}" 2>&1) | sort
}

# why: The Go half (TestCheckSectionsCorpus) holds config-gen check on
# every corpus/s6/sections/ file equal to s6_sections.tsv. This half holds
# the table's source=shell rows equal to what the real
# _setup_conf_check_known reports for the same file, so the section-text
# classification ([logging.""], stage tables, empty arrays judged by
# their first entry's row) is the shell's, not the Go package's
# (base#1442 review round 3 finding 1).
@test "s6_sections: every source=shell row is what _setup_conf_check_known reports" {
  local _dir=/source/dockerfile/config-gen/testdata/corpus/s6/sections
  local _table=/source/dockerfile/config-gen/testdata/corpus/s6/s6_sections.tsv
  local _f _base _want _got _files=0 _bad=()
  local -x _CONFIG_GEN_NATIVE_PINNED
  count_sha256sum_runs
  _CONFIG_GEN_NATIVE_PINNED="$(bash -c 'source "$1/_lib.sh" || exit; _config_gen_use_native && echo 1 || echo 0' _ "${LIB}")"
  for _f in "${_dir}"/*.toml; do
    _base="${_f##*/}"
    _want="$(awk -F'\t' -v f="${_base}" '$1 == f && $5 == "shell" && $2 != "-" { print $2 " " $4 }' "${_table}" | sort)"
    grep -q "^${_base}"$'\t' "${_table}" || _bad+=("${_base}: no row in s6_sections.tsv")
    _got="$(_check_known_events "${_f}")"
    [[ "${_got}" == "${_want}" ]] || _bad+=("${_base}: shell '${_got//$'\n'/; }', table '${_want//$'\n'/; }'")
    _files=$((_files + 1))
  done
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ "${_files}" -gt 0 ]
  assert_sha256sum_runs 1
}

# _probe_kind <canonical key> -- print int, bool or string: how
# _schema_validate types the key on the pinned probe texts. A key is bool
# when it accepts exactly true and false, int when it accepts at least
# one probe and only decimal integers, string otherwise. The probe set
# holds a word, a size, a list and the GPU words (all, auto, 3,4) so a
# string key that also takes integers is not read as int (base#1442).
_probe_kind() {
  local _canon="${1}" _section _key _p _acc=()
  local -a _probes=(3 0 x 1g true false 3a 1.5 all video utility 3,4 auto)
  _section="${_canon%%.*}"
  _key="${_canon#*.}"
  [[ "${_key}" == *_ ]] && _key="${_key}1"
  for _p in "${_probes[@]}"; do
    _schema_validate "${_section}" "${_key}" "${_p}" && _acc+=("${_p}")
  done
  if [[ " ${_acc[*]} " == " true false " ]]; then
    echo bool
  elif [[ "${#_acc[@]}" -gt 0 && ! " ${_acc[*]} " =~ [^0-9\ ] ]]; then
    echo int
  else
    echo string
  fi
}

# why: The Go half (TestCheckKinds) refuses a value of another TOML kind
# at every key s6_kinds.tsv marks int or bool. This half holds that set
# equal to the keys schema.sh itself types, read off _schema_validate on a
# pinned probe set for every SCHEMA_VALIDATOR key, in both directions: a
# typed key added to schema.sh with no rows fails here, and so does a row
# marking a key the shell does not type. Each typed key must also carry
# every wrong-kind row for its kind (int: "3", 3.0, true, 1979-05-27;
# bool: "true", 1, 1.0) and an accept row (base#1442 review round 3).
@test "s6_kinds: the int and bool keys are the keys _schema_validate types, each with every wrong-kind row" {
  local _kinds=/source/dockerfile/config-gen/testdata/corpus/s6/s6_kinds.tsv
  local _canon _kind _lit _want _bad=() _probed="" _tabled=""
  for _canon in "${!SCHEMA_VALIDATOR[@]}"; do
    _kind="$(_probe_kind "${_canon}")"
    [[ "${_kind}" == string ]] && continue
    _probed+="${_canon} ${_kind}"$'\n'
    case "${_kind}" in
      int) _want=('"3"' '3.0' 'true' '1979-05-27') ;;
      bool) _want=('"true"' '1' '1.0') ;;
    esac
    for _lit in "${_want[@]}"; do
      awk -F'\t' -v c="${_canon}" -v l="${_lit}" -v k="${_kind}" \
        '$1 "." $2 == c && $3 == l && $4 == k && $5 == "conf_value_type_refused" { f = 1 } END { exit !f }' "${_kinds}" \
        || _bad+=("${_canon} (${_kind}): no conf_value_type_refused row for ${_lit}")
    done
    awk -F'\t' -v c="${_canon}" -v k="${_kind}" '$1 "." $2 == c && $4 == k && $5 == "-" { f = 1 } END { exit !f }' "${_kinds}" \
      || _bad+=("${_canon} (${_kind}): no accept row")
  done
  _tabled="$(awk -F'\t' '$1 !~ /^#/ && ($4 == "int" || $4 == "bool") { print $1 "." $2 " " $4 }' "${_kinds}" | sort -u)"
  _probed="$(printf '%s' "${_probed}" | sort -u)"
  [[ "${_probed}" == "${_tabled}" ]] \
    || _bad+=("typed keys differ: probe '${_probed//$'\n'/; }', table '${_tabled//$'\n'/; }'")
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
  [ -n "${_probed}" ]
}

_parity_check_case() {
  local _want="${1}" _name="${2}" _base_toml="${3}" _local_toml="${4-}" _expect_file="${5-}"
  local _bin="${CONFIG_GEN_BIN:-config-gen}"
  local _dir="${TEMP_DIR}/parity_${_name}"
  local _sh_rc=0 _cg_rc=0 _sh_out="" _cg_out=""
  mkdir -p "${_dir}"
  # toml-fixture-lint: allow helper receives valid TOML literal from caller
  printf '%b' "${_base_toml}" > "${_dir}/setup.toml"
  local -a _sh_args=(apply --base-path "${_dir}")
  local -a _cg_args=(check "${_dir}/setup.toml")
  if [[ -n "${_local_toml}" ]]; then
    # toml-fixture-lint: allow helper receives valid TOML literal from caller
    printf '%b' "${_local_toml}" > "${_dir}/override.toml"
    _sh_args+=(--local-conf "${_dir}/override.toml")
    _cg_args+=("${_dir}/override.toml")
  fi
  _sh_out="$(SETUP_LANG=en WRAPPER_TRANSCRIPT=false LOG_FORMAT=text \
    bash /source/dist/script/docker/wrapper/setup.sh "${_sh_args[@]}" 2>&1)" || _sh_rc=$?
  _cg_out="$("${_bin}" "${_cg_args[@]}" 2>&1)" || _cg_rc=$?
  if [[ "${_want}" == refuse ]]; then
    [[ "${_sh_rc}" -ne 0 && "${_cg_rc}" -eq 1 ]] \
      || { printf '%s: want refuse, got shell=%s config-gen=%s\n' "${_name}" "${_sh_rc}" "${_cg_rc}"; return 1; }
    if [[ -n "${_expect_file}" ]]; then
      [[ "${_sh_out}" == *"${_dir}/${_expect_file}"* && "${_cg_out}" == *"${_dir}/${_expect_file}"* ]] \
        || { printf '%s: want file %s in both outputs\n' "${_name}" "${_expect_file}"; return 1; }
    fi
  else
    [[ "${_sh_rc}" -eq 0 && "${_cg_rc}" -eq 0 ]] \
      || { printf '%s: want accept, got shell=%s config-gen=%s\n' "${_name}" "${_sh_rc}" "${_cg_rc}"; return 1; }
  fi
}

@test "reserved build args: shell and config-gen check agree on USER_*, TARGETARCH and allowed args (#3071)" {
  local _bad=() _out=""
  local _k _v
  for _k in USER_NAME USER_GROUP USER_UID USER_GID; do
    for _v in validval ""; do
      _out="$(_parity_check_case refuse "${_k}_${_v:-empty}" \
        "[[build.args]]\nkey = \"${_k}\"\nvalue = \"${_v}\"\n")" || _bad+=("${_out}")
    done
  done
  _out="$(_parity_check_case refuse "targetarch_same" \
    "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case refuse "targetarch_cross" \
    "[build]\ntarget_arch = \"arm64\"\n" \
    "[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case accept "targetarch_alone" \
    "[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"arm64\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case accept "targetarch_cleared" \
    "[build]\ntarget_arch = \"arm64\"\n" \
    "[build]\ntarget_arch = \"\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n")" || _bad+=("${_out}")
  for _k in APT_MIRROR_UBUNTU APT_MIRROR_DEBIAN TZ PYTHON_VERSION MY_USER_GROUP; do
    _out="$(_parity_check_case accept "allow_${_k}" \
      "[[build.args]]\nkey = \"${_k}\"\nvalue = \"val\"\n")" || _bad+=("${_out}")
  done
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

@test "reserved build args: shell and config-gen check agree on an empty TARGETARCH and on merged layers (#3071)" {
  local _bad=() _out="" _k
  local _both="[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
  local _custom="[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"
  _out="$(_parity_check_case refuse "targetarch_empty" \
    "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case accept "upper_clears_target_arch" "${_both}" \
    "[build]\ntarget_arch = \"\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case accept "upper_replaces_args" "${_both}" "${_custom}")" || _bad+=("${_out}")
  for _k in USER_NAME USER_GROUP USER_UID USER_GID; do
    _out="$(_parity_check_case refuse "hidden_${_k}" \
      "[[build.args]]\nkey = \"${_k}\"\nvalue = \"val\"\n" "${_custom}" "setup.toml")" || _bad+=("${_out}")
    _out="$(_parity_check_case refuse "upper_${_k}" \
      "${_custom}" "[[build.args]]\nkey = \"${_k}\"\nvalue = \"val\"\n" "override.toml")" || _bad+=("${_out}")
  done
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

@test "reserved build args: shell and config-gen check both leave stage build args unjudged (#3071)" {
  local _bad=() _out="" _k
  for _k in USER_NAME USER_GROUP USER_UID USER_GID PYTHON_VERSION; do
    _out="$(_parity_check_case accept "stage_${_k}" \
      "[[\"stage:dev\".build.args]]\nkey = \"${_k}\"\nvalue = \"val\"\n")" || _bad+=("${_out}")
  done
  _out="$(_parity_check_case accept "stage_TARGETARCH" \
    "[build]\ntarget_arch = \"arm64\"\n\n[[\"stage:dev\".build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n")" || _bad+=("${_out}")
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

_assert_targetarch_cross_frame() {
  local _dir="${1}" _want_file="${2}" _want_line="${3}"
  local _bin="${CONFIG_GEN_BIN:-config-gen}"
  local _sh_rc=0 _cg_rc=0
  SETUP_LANG=en WRAPPER_TRANSCRIPT=false LOG_FORMAT=text \
    bash /source/dist/script/docker/wrapper/setup.sh apply \
      --base-path "${_dir}" --local-conf "${_dir}/override.toml" >/dev/null 2>&1 || _sh_rc=$?
  [ "${_sh_rc}" -ne 0 ]
  "${_bin}" check "${_dir}/setup.toml" "${_dir}/override.toml" 2>"${_dir}/cg.err" || _cg_rc=$?
  [ "${_cg_rc}" -eq 1 ]
  local -a _f=()
  mapfile -d '' -t _f < "${_dir}/cg.err"
  [ "${#_f[@]}" -eq 8 ]
  [ "${_f[2]}" = "conf_build_arg_targetarch_conflict" ]
  [ "${_f[3]}" = "${_dir}/${_want_file}" ]
  [ "${_f[4]}" = "${_want_line}" ]
  [[ "${_f[7]}" == *TARGETARCH* && "${_f[7]}" == *target_arch* ]]
}

@test "reserved build args: config-gen check reports cross-layer TARGETARCH conflict at the TARGETARCH layer file and line (#3071)" {
  local _d1="${TEMP_DIR}/cross_lower_arg" _d2="${TEMP_DIR}/cross_upper_arg"
  mkdir -p "${_d1}" "${_d2}"
  cat > "${_d1}/setup.toml" <<'TOML'
[[build.args]]
key = "PYTHON_VERSION"
value = "3.12"

[[build.args]]
key = "TARGETARCH"
value = "amd64"
TOML
  cat > "${_d1}/override.toml" <<'TOML'
[build]
target_arch = "arm64"
TOML
  _assert_targetarch_cross_frame "${_d1}" "setup.toml" "6"

  cat > "${_d2}/setup.toml" <<'TOML'
[build]
target_arch = "arm64"
TOML
  cat > "${_d2}/override.toml" <<'TOML'
[[build.args]]
key = "PYTHON_VERSION"
value = "3.12"

[[build.args]]
key = "TARGETARCH"
value = "amd64"
TOML
  _assert_targetarch_cross_frame "${_d2}" "override.toml" "6"
}

@test "reserved build args: shell and config-gen check both refuse keys containing equals for USER_* and conflicting TARGETARCH (#3071)" {
  local _bad=() _out="" _k
  for _k in USER_NAME USER_GROUP USER_UID USER_GID; do
    _out="$(_parity_check_case refuse "eq_${_k}" \
      "[[build.args]]\nkey = \"${_k}=x\"\nvalue = \"y\"\n" "" "setup.toml")" || _bad+=("${_out}")
    _out="$(_parity_check_case refuse "eq_${_k}_noval" \
      "[[build.args]]\nkey = \"${_k}=x\"\n" "" "setup.toml")" || _bad+=("${_out}")
  done
  _out="$(_parity_check_case refuse "eq_targetarch_same" \
    "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH=x\"\nvalue = \"y\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case refuse "eq_targetarch_lower" \
    "[[build.args]]\nkey = \"TARGETARCH=x\"\nvalue = \"y\"\n" \
    "[build]\ntarget_arch = \"arm64\"\n")" || _bad+=("${_out}")
  _out="$(_parity_check_case refuse "eq_targetarch_upper" \
    "[build]\ntarget_arch = \"arm64\"\n" \
    "[[build.args]]\nkey = \"TARGETARCH=x\"\nvalue = \"y\"\n")" || _bad+=("${_out}")
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

@test "reserved build args: shell and config-gen check both accept keys containing equals that name no reserved arg (#3071)" {
  local _bad=() _out="" _k
  for _k in MYARG MY_USER_GROUP USER_NAMES TARGETARCH; do
    _out="$(_parity_check_case accept "eq_allow_${_k}" \
      "[[build.args]]\nkey = \"${_k}=x\"\nvalue = \"y\"\n")" || _bad+=("${_out}")
  done
  _out="$(_parity_check_case accept "eq_allow_with_target_arch" \
    "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"MYARG=TARGETARCH\"\nvalue = \"y\"\n")" || _bad+=("${_out}")
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

@test "reserved build args: config-gen check reports a three-layer TARGETARCH conflict at the layer whose args take effect (#3071)" {
  local _bin="${CONFIG_GEN_BIN:-config-gen}" _rc=0
  local -a _f=()
  cat > "${TEMP_DIR}/lower.toml" <<'TOML'
[[build.args]]
key = "TARGETARCH"
value = "386"
TOML
  cat > "${TEMP_DIR}/middle.toml" <<'TOML'
[[build.args]]
key = "PYTHON_VERSION"
value = "3.12"

[[build.args]]
key = "TARGETARCH"
value = "amd64"
TOML
  cat > "${TEMP_DIR}/upper.toml" <<'TOML'
[build]
target_arch = "arm64"
TOML
  "${_bin}" check "${TEMP_DIR}/lower.toml" "${TEMP_DIR}/middle.toml" "${TEMP_DIR}/upper.toml" \
    2>"${TEMP_DIR}/three.err" || _rc=$?
  [ "${_rc}" -eq 1 ]
  mapfile -d '' -t _f < "${TEMP_DIR}/three.err"
  printf 'field: %s\n' "${_f[@]}"
  [ "${#_f[@]}" -eq 8 ]
  [ "${_f[2]}" = "conf_build_arg_targetarch_conflict" ]
  [ "${_f[4]}" = "6" ]
  [ "${_f[3]}" = "${TEMP_DIR}/middle.toml" ]
}

_write_numbered_fixtures() {
  local _f="${1}"
  mkdir -p "${_f}"
  cat > "${_f}/both.toml" <<'TOML'
[build]
target_arch = "arm64"
arg_1 = "TARGETARCH=amd64"
TOML
  cat > "${_f}/empty_val.toml" <<'TOML'
[build]
target_arch = "arm64"
arg_2 = "TARGETARCH="
TOML
  cat > "${_f}/arch.toml" <<'TOML'
[build]
target_arch = "arm64"
TOML
  cat > "${_f}/arg.toml" <<'TOML'
[build]
arg_1 = "PYTHON_VERSION=3.12"
arg_2 = "TARGETARCH=amd64"
TOML
  cat > "${_f}/alone.toml" <<'TOML'
[build]
arg_1 = "TARGETARCH=arm64"
TOML
  cat > "${_f}/clear_arch.toml" <<'TOML'
[build]
target_arch = ""
TOML
  cat > "${_f}/clear_arg.toml" <<'TOML'
[build]
arg_1 = ""
TOML
  cat > "${_f}/replace_arg.toml" <<'TOML'
[build]
arg_1 = "PYTHON_VERSION=3.12"
TOML
  cat > "${_f}/others.toml" <<'TOML'
[build]
target_arch = "arm64"
arg_1 = "APT_MIRROR_UBUNTU=mirror.example.org"
arg_2 = "APT_MIRROR_DEBIAN=deb.example.org"
arg_3 = "TZ=Asia/Tokyo"
arg_4 = "PYTHON_VERSION=3.12"
arg_5 = "MYARG=TARGETARCH"
TOML
}

_parity_numbered_case() {
  local _want="${1}" _name="${2}" _base_src="${3}" _local_src="${4-}"
  local _bin="${CONFIG_GEN_BIN:-config-gen}"
  local _notpl="${TEMP_DIR}/notpl"
  local _dir="${TEMP_DIR}/num_${_name}"
  local _sh_rc=0 _cg_rc=0 _sh_out=""
  if [[ ! -f "${_notpl}/script/docker/wrapper/setup.sh" ]]; then
    mkdir -p "${_notpl}/script/docker/wrapper"
    cp /source/dist/script/docker/wrapper/setup.sh "${_notpl}/script/docker/wrapper/setup.sh"
    ln -s /source/dist/script/docker/lib "${_notpl}/script/docker/lib"
  fi
  mkdir -p "${_dir}"
  cp "${_base_src}" "${_dir}/setup.toml"
  local -a _sh_args=(apply --base-path "${_dir}")
  local -a _cg_args=(check "${_dir}/setup.toml")
  if [[ -n "${_local_src}" ]]; then
    cp "${_local_src}" "${_dir}/override.toml"
    _sh_args+=(--local-conf "${_dir}/override.toml")
    _cg_args+=("${_dir}/override.toml")
  fi
  _sh_out="$(SETUP_LANG=en WRAPPER_TRANSCRIPT=false LOG_FORMAT=text \
    bash "${_notpl}/script/docker/wrapper/setup.sh" "${_sh_args[@]}" 2>&1)" || _sh_rc=$?
  "${_bin}" "${_cg_args[@]}" >/dev/null 2>&1 || _cg_rc=$?
  if [[ "${_want}" == refuse ]]; then
    [[ "${_sh_rc}" -ne 0 && "${_sh_out}" == *TARGETARCH* && "${_sh_out}" == *target_arch* && "${_cg_rc}" -eq 1 ]] \
      || { printf '%s: want targetarch refuse, got shell=%s config-gen=%s (%s)\n' "${_name}" "${_sh_rc}" "${_cg_rc}" "${_sh_out//$'\n'/ }"; return 1; }
  else
    [[ "${_sh_rc}" -eq 0 && "${_cg_rc}" -eq 0 ]] \
      || { printf '%s: want accept, got shell=%s config-gen=%s (%s)\n' "${_name}" "${_sh_rc}" "${_cg_rc}" "${_sh_out//$'\n'/ }"; return 1; }
  fi
}

_assert_targetarch_numbered_frame() {
  local _want_file="${1}" _want_line="${2}" _want_key="${3}"
  shift 3
  local _bin="${CONFIG_GEN_BIN:-config-gen}" _rc=0
  local -a _f=()
  "${_bin}" check "$@" 2>"${TEMP_DIR}/numbered.err" || _rc=$?
  [ "${_rc}" -eq 1 ]
  mapfile -d '' -t _f < "${TEMP_DIR}/numbered.err"
  [ "${#_f[@]}" -eq 8 ]
  [ "${_f[2]}" = "conf_build_arg_targetarch_conflict" ]
  [ "${_f[3]}" = "${_want_file}" ]
  [ "${_f[4]}" = "${_want_line}" ]
  [ "${_f[6]}" = "${_want_key}" ]
  [[ "${_f[7]}" == *TARGETARCH* && "${_f[7]}" == *target_arch* ]]
}

@test "reserved build args: shell and config-gen check agree on numbered arg_N TARGETARCH conflicts and guards (#3071)" {
  local _f="${TEMP_DIR}/num_fx" _bad=() _out=""
  _write_numbered_fixtures "${_f}"
  _out="$(_parity_numbered_case refuse "same" "${_f}/both.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case refuse "empty" "${_f}/empty_val.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case refuse "lower_arch" "${_f}/arch.toml" "${_f}/arg.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case refuse "lower_arg" "${_f}/arg.toml" "${_f}/arch.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case accept "alone" "${_f}/alone.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case accept "cleared_arch" "${_f}/both.toml" "${_f}/clear_arch.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case accept "cleared_arg" "${_f}/both.toml" "${_f}/clear_arg.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case accept "replaced_arg" "${_f}/both.toml" "${_f}/replace_arg.toml")" || _bad+=("${_out}")
  _out="$(_parity_numbered_case accept "others" "${_f}/others.toml")" || _bad+=("${_out}")
  printf '%s\n' "${_bad[@]}"
  [ "${#_bad[@]}" -eq 0 ]
}

@test "reserved build args: config-gen check reports numbered arg_N TARGETARCH conflict at the numbered key file and line (#3071)" {
  local _d="${TEMP_DIR}/num_diag"
  mkdir -p "${_d}"
  cat > "${_d}/same.toml" <<'TOML'
[build]
target_arch = "arm64"
arg_1 = "TARGETARCH=amd64"
TOML
  _assert_targetarch_numbered_frame "${_d}/same.toml" "3" "build.arg_1" "${_d}/same.toml"

  cat > "${_d}/arch.toml" <<'TOML'
[build]
target_arch = "arm64"
TOML
  cat > "${_d}/arg.toml" <<'TOML'
[build]
arg_1 = "PYTHON_VERSION=3.12"
arg_2 = "TARGETARCH=amd64"
TOML
  _assert_targetarch_numbered_frame "${_d}/arg.toml" "3" "build.arg_2" "${_d}/arg.toml" "${_d}/arch.toml"
  _assert_targetarch_numbered_frame "${_d}/arg.toml" "3" "build.arg_2" "${_d}/arch.toml" "${_d}/arg.toml"

  cat > "${_d}/lower.toml" <<'TOML'
[build]
arg_1 = "TARGETARCH=386"
TOML
  cat > "${_d}/middle.toml" <<'TOML'
[build]
arg_2 = "PYTHON_VERSION=3.12"
arg_1 = "TARGETARCH=amd64"
TOML
  _assert_targetarch_numbered_frame "${_d}/middle.toml" "3" "build.arg_1" \
    "${_d}/lower.toml" "${_d}/middle.toml" "${_d}/arch.toml"
}
