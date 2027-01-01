#!/usr/bin/env bash
#
# ini_to_toml_migrate.sh - one-time INI-to-TOML migration for downstream repos.
#
# stale-path-lint: allow-begin -- the header states the conversion this module performs, which is the retired spellings and their targets
# Converts the pre-ADR-37 INI config files to their TOML equivalents
# during the first init.sh resync after a base upgrade:
#
#   .setup.conf        -> setup.toml
#   .setup.conf.local  -> setup.local.toml
#   .env.local         -> env.local.toml
#
# ── Verify before retiring the source ─────────────────────────────────
#
# The rename used to be unconditional, so an input the converter could
# not render as valid TOML took the operator's only copy of the
# configuration with it: the repo was left with an unparseable
# setup.toml, a .setup.conf.bak that the shipped .gitignore excludes,
# and an idempotency gate that will never convert again because the
# target now exists. The log line said the settings "were converted".
# stale-path-lint: allow-end
#
# Each conversion therefore lands on a temp file, hands that temp file
# to the SHIPPED bridge, and only promotes it to the target once the
# parse succeeds. A parse that fails writes nothing, renames nothing,
# removes the temp file and says which input it could not convert and
# what the parser objected to. The refusal is recoverable; the rename
# was not.
#
# ── Numbered-key -> array-of-tables mapping ────────────────────────
#
# A numbered INI key becomes the `[[array of tables]]` block the SHIPPED
# WRITER puts it in, and the conversion is DERIVED from that writer rather
# than listed here: _conf_toml_aot_slot says which array path a
# `<section>.<key>` belongs to, and _conf_toml_aot_fields renders the one
# block's body. Those are the same two functions `setup.sh set` / `add`
# write through, and the bridge's array spec is the other side of them.
#
# Why derived and not a table of its own. A converted file is read back by
# the bridge, and a field name only the converter knows reads back as an
# empty entry: a `[[volumes]]` block carrying `path` -- which is what a
# hand-written table here said -- loses every mount on the upgrade that
# converts the repo, silently, with the INI already renamed to .bak. The
# same holds for a numbered key with NO array home at all.
#
# What has no array home stays a quoted scalar under its own table, which
# is again what the writer does and what the runtime readers look for:
# `[environment] env_N`. The direct-key `[environment] KEY = "V"` form
# the template documents is the D5 / D6 destination; until those readers
# land, `_conf_list_sorted ... environment env_` is what reads the
# section, so unpacking here would drop the variable.
#
# `[security] cap_drop_N` used to be in that list and is not: carried as
# a scalar it merged key by key, while the LIST it represents used to be
# replaced whole with its section -- so a layer that replaced the drop
# list stopped replacing it, and the layer below kept contributing drops
# the conversion should have cleared. A surviving drop REMOVES a
# capability, so the converted container is narrower than the operator's
# own layering asked for.
# Its two siblings in the same section, read by the identical
# `_conf_list_sorted` call, already had array homes, so the missing one
# was an omission and `security.cap_drop` now exists. `[environment]` is
# NOT the same case: ADR-00000037 splits it along the service boundary,
# so where its entries belong is a question the readers above answer,
# not a slot waiting to be filled.

# Guard against double-sourcing.
if [[ -n "${_DOCKER_LIB_INI_TO_TOML_MIGRATE_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_INI_TO_TOML_MIGRATE_SOURCED=1

_ini_to_toml_migrate_lib_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd -P)"
# shellcheck source=dist/script/docker/lib/conf.sh
source "${_ini_to_toml_migrate_lib_dir}/conf.sh"
unset _ini_to_toml_migrate_lib_dir

# ── TOML value formatting ─────────────────────────────────────────────

# _ini_to_toml_format_value <value>
#
# Format a value as the TOML scalar that reads back to the same bash
# string, by delegating to conf.sh's _conf_toml_scalar -- the renderer the
# shipped writers already use.
#
# Not a second implementation: this one escaped a double quote and nothing
# else, so an ordinary INI value carrying a backslash (a watchdog `pgrep`
# pattern, a Windows-style path) came out as an undefined TOML escape and
# made the WHOLE converted file unparseable -- after the INI had been
# renamed to .bak, so the only copy of the configuration was the broken
# one. _conf_toml_scalar escapes backslash, double quote and tab, keeps a
# boolean and a CANONICAL integer bare, and quotes every other text that
# merely looks numeric -- a leading-zero number TOML would reject, and
# `-0` / `+1` / `0x10` / `1_000`, which TOML accepts and reads back as 0,
# 1, 16 and 1000, so a bare render would lose the spelling the operator's
# INI carried (base#1234).
_ini_to_toml_format_value() {
  local _fv_out=""
  _conf_toml_scalar "${1-}" _fv_out
  printf '%s' "${_fv_out}"
}

# ── Numbered-key detection ─────────────────────────────────────────────

# _ini_to_toml_is_numbered <section> <key>
#
# Return 0 when <key> is a numbered key that HAS an array-of-tables home,
# asked of the shipped writer rather than re-matched here. A numbered key
# with no array home (`env_N`) answers 1 and is carried over as a scalar,
# which is where every reader looks for it.
#
# The out-variable names are prefixed, like every nameref target in this
# tree: _conf_toml_aot_slot has locals of its own called `_path` and
# `_idx`, and a nameref pointing at either of those names resolves to the
# callee's local instead of ours -- it comes back empty, and the key then
# reads as one with no array home.
_ini_to_toml_is_numbered() {
  local _itn_path="" _itn_idx=""
  _conf_toml_aot_slot "${1-}" "${2-}" _itn_path _itn_idx
}

# ── Numbered-key -> AoT emission ──────────────────────────────────────

# _ini_to_toml_emit_aot <path> <value> <outvar>
#
# Append the one `[[<path>]]` block one slot of a numbered family becomes
# to <outvar>. The body comes from the shipped writer
# (_conf_toml_aot_fields), so the field names are the ones the bridge's
# array spec reads back and there is no second spelling to drift. The
# PATH is the caller's, because the caller has already asked
# _conf_toml_aot_slot for it -- and because a hole in the family has no
# INI key to ask about.
#
# An EMPTIED slot becomes a FIELD-LESS block, which is what keeps the
# family's positions. Writing no block at all is what loses them, and
# that is the whole reason this renders a header with no body. A block
# with no fields reads back empty for every family: each serialiser in
# the bridge's array spec answers "" for an absent field, the two-field
# ones are gated on the first half being present, and the join is over
# the fields a block HAS.
#
# Rendering the empty value instead used to produce the NON-EMPTY `"="`
# and `":"` -- bogus entries `_conf_list_sorted` does not skip, because
# it skips only an empty value. base#1234 closed that from the other
# side as well: a block whose fields are all empty now reads back empty
# whatever put it there. The field-less block stays the spelling here,
# because it is the one that says "this slot holds nothing" rather than
# "this slot holds nothing in particular".
_ini_to_toml_emit_aot() {
  local _eao_p="$1" _eao_v="$2"
  local -n _aot_out="$3"

  local _eao_fields=""
  if [[ -n "${_eao_v}" ]]; then
    _conf_toml_aot_fields "${_eao_p}" "${_eao_v}" _eao_fields
  fi

  _aot_out+="[[${_eao_p}]]"$'\n'
  # A populated slot whose body came back empty still keeps its block:
  # dropping it would renumber every slot after it, which is the defect
  # this function's field-less block exists to prevent.
  if [[ -n "${_eao_fields}" ]]; then
    _aot_out+="${_eao_fields}"$'\n'
  fi
  _aot_out+=$'\n'
}

# ── Commit gate ───────────────────────────────────────────────────────

# _ini_to_toml_commit <source_file> <tmp_file> <toml_file>
#
# Promote a just-written conversion to <toml_file>, but only after the
# SHIPPED bridge has parsed it. On a parse failure: remove the temp file,
# leave <toml_file> absent, say which input could not be converted and
# what the parser objected to, and answer non-zero so the caller does not
# retire <source_file>.
#
# The parse goes through toml_bridge_parse, not a regex of our own. The
# whole point is to ask the reader that will have to read this file once
# the source is gone, and a second opinion written here would be exactly
# the drift the derived placement above exists to avoid.
#
# It parses in --kv mode, the mode the load reads setup.toml in
# (conf.sh's toml_bridge_parse/toml_bridge_merge --kv). JSON mode
# accepts files the load refuses, such as an array of tables under a key
# no numbered family carries (base#1307); a gate in that mode commits a
# file the next load cannot read, after the source is renamed (base#1397).
#
# An unavailable bridge reads as a refusal, not as a pass. That is the
# safe direction: an unverified conversion whose source has been renamed
# is the unrecoverable outcome, while a refusal costs the operator one
# re-run. Which hosts can run the bridge at all is a separate open
# question on this epic (ADR-00000037); it does not change which way an
# unanswered question should fail.
#
# The parser diagnostic is folded onto one line: it reaches the log as an
# attribute value, and the text sink renders a body on one line.
_ini_to_toml_commit() {
  local _src="${1:?"${FUNCNAME[0]}: missing source file"}"
  local _tmp="${2:?"${FUNCNAME[0]}: missing tmp file"}"
  local _toml="${3:?"${FUNCNAME[0]}: missing toml file"}"

  local _why=""
  if _why="$(toml_bridge_parse "${_tmp}" --kv 2>&1 >/dev/null)"; then
    mv -f -- "${_tmp}" "${_toml}" || return 1
    return 0
  fi

  rm -f -- "${_tmp}"
  _why="${_why//$'\n'/ }"
  _log_warn init ini_to_toml_migration_declined \
    "display=MIGRATION DECLINED for ${_src}: the INI-to-TOML conversion (ADR-00000037) produced a file the TOML parser refuses, so nothing was written and nothing was renamed -- your configuration is still at ${_src}, unchanged. Parser said: ${_why:-the TOML parser could not be run}. Convert the file into ${_toml} by hand and re-run \`just base init\`, or report the file on the base issue tracker." \
    "path=${_src}" \
    "target=${_toml}" \
    "reason=${_why}"
  return 1
}

# ── Core converter ────────────────────────────────────────────────────

# _ini_to_toml_convert <ini_file> <toml_file>
#
# Read an INI file and write its TOML equivalent. Uses _ini_tokenize
# from conf.sh for parsing. Writes to a temp file, which
# _ini_to_toml_commit promotes to <toml_file> only once the bridge has
# parsed it; answers non-zero, having written no <toml_file>, when it has
# not.
_ini_to_toml_convert() {
  local _ini="${1:?"${FUNCNAME[0]}: missing ini file"}"
  local _toml="${2:?"${FUNCNAME[0]}: missing toml file"}"

  local -a _sects=() _es=() _keys=() _vals=()
  _ini_tokenize "${_ini}" _sects _es _keys _vals

  local _result="" _root_decls=""
  local _s _i _j

  for _s in ${_sects[@]+"${_sects[@]}"}; do
    # Separate scalar and numbered keys for this section.
    #
    # A repeated scalar key collapses to its LAST occurrence, held at the
    # position of its first. An INI is free to name a key twice -- the
    # chain accessors `_conf_get` / `_conf_get_into` keep assigning as
    # they walk, so `[gui] mode = off` followed by `mode = auto`
    # resolved to `auto` -- but TOML refuses a key written twice
    # (`Cannot overwrite a value`) and stops parsing the whole file. The
    # commit gate caught that, so the outcome was a DECLINED conversion
    # with the INI intact rather than data loss; it was still a repo that
    # could not complete an upgrade, declining again on every re-run,
    # until someone hand-resolved the duplicate.
    #
    # (`_get_conf_value`, the raw-array accessor in setup_conf.sh,
    # answers the FIRST occurrence instead. That divergence predates this
    # file; the chain accessor is the one the layer merge reads through,
    # and its answer is what a converted file has to keep.)
    # The collapse is for a key a SCALAR accessor reads. A key shaped
    # `<prefix>_<digits>` is read by the list accessors instead, and
    # those are not last-wins: `_conf_list_sorted` collects every
    # non-empty entry, so `[environment] env_1` named twice is a
    # TWO-variable list. The one with no array-of-tables home --
    # `env_N` -- stays a quoted scalar here, which is where every reader
    # of it looks, so collapsing it would drop a variable from a file the
    # parser accepts and from an INI already renamed to .bak. So no key
    # shaped `<prefix>_<digits>` is collapsed, whether it has a home or
    # not; the two kinds are declined by different gates but neither
    # loses a line. A homeless one reaches the commit gate as the
    # unrenderable TOML it is, the conversion is DECLINED, and the
    # operator's two lines are still there; one with a home is refused
    # earlier, by the duplicate-index check below, which can say which
    # key to renumber. A decline is recoverable; a silent loss is not. The
    # price is that such a repo cannot upgrade until the duplicate is
    # resolved by hand, and that is the deliberate trade: see the
    # repeated-scalar-key cases in the spec for the shape that IS
    # collapsed.
    local -a _sc_keys=() _sc_vals=()
    local -a _num_order=()
    local -A _sc_at=() _sc_ne=()
    local _aot_buf="" _decl_buf=""

    # The deprecated GPU-runtime key is written under its canonical name
    # (base#1327): `[deploy] runtime` becomes `gpu_runtime`, and the
    # per-stage `deploy.runtime` becomes `deploy.gpu_runtime`. Converted
    # verbatim, the new setup.toml carried the legacy key and the first
    # `setup apply` warned about a file the upgrade had just written.
    # When the section also names the canonical key, that one wins
    # (doc/deprecations.md), so the legacy line is dropped rather than
    # renamed into a duplicate.
    local _rt_old="" _rt_new="" _rt_has_new=0 _rt_note=""
    case "${_s}" in
      deploy)  _rt_old="runtime";        _rt_new="gpu_runtime" ;;
      stage:*) _rt_old="deploy.runtime"; _rt_new="deploy.gpu_runtime" ;;
    esac
    if [[ -n "${_rt_old}" ]]; then
      for (( _i = 0; _i < ${#_keys[@]}; _i++ )); do
        if [[ "${_es[_i]}" == "${_s}" && "${_keys[_i]}" == "${_rt_new}" ]]; then
          _rt_has_new=1
          break
        fi
      done
    fi

    for (( _i = 0; _i < ${#_keys[@]}; _i++ )); do
      [[ "${_es[_i]}" == "${_s}" ]] || continue
      if [[ -n "${_rt_old}" && "${_keys[_i]}" == "${_rt_old}" ]]; then
        if (( _rt_has_new )); then
          _rt_note="dropped"
          continue
        fi
        _keys[_i]="${_rt_new}"
        _rt_note="renamed"
      fi
      if _ini_to_toml_is_numbered "${_s}" "${_keys[_i]}"; then
        _num_order+=("${_i}")
      elif [[ -z "${_sc_at[${_keys[_i]}]+set}" ]]; then
        _sc_at["${_keys[_i]}"]="${#_sc_keys[@]}"
        _sc_ne["${_keys[_i]}"]=0
        [[ -z "${_vals[_i]}" ]] || _sc_ne["${_keys[_i]}"]=1
        _sc_keys+=("${_keys[_i]}")
        _sc_vals+=("${_vals[_i]}")
      elif [[ "${_keys[_i]}" =~ ^.+_[0-9]+$ ]] \
          && (( ${_sc_ne[${_keys[_i]}]} > 0 )); then
        # A LIST key whose earlier occurrence carried a value. Collapsing
        # would drop an entry: a second occurrence APPENDS to the list,
        # and an emptied one does not retract the first. Appended as the
        # duplicate TOML key it is, so the commit gate declines and both
        # lines stay on disk.
        _sc_keys+=("${_keys[_i]}")
        _sc_vals+=("${_vals[_i]}")
      else
        _sc_vals["${_sc_at[${_keys[_i]}]}"]="${_vals[_i]}"
        [[ -z "${_vals[_i]}" ]] || _sc_ne["${_keys[_i]}"]=1
      fi
    done

    case "${_rt_note}" in
      renamed)
        _log_info init ini_to_toml_runtime_renamed \
          "display=MIGRATION: [${_s}] ${_rt_old} is deprecated; the converted file spells it ${_rt_new} (doc/deprecations.md)." \
          "path=${_ini}" "section=${_s}" "key=${_rt_old}" "target_key=${_rt_new}" ;;
      dropped)
        _log_info init ini_to_toml_runtime_dropped \
          "display=MIGRATION: [${_s}] names both ${_rt_old} and ${_rt_new}; ${_rt_new} wins, so the deprecated ${_rt_old} line is not carried into the converted file (doc/deprecations.md)." \
          "path=${_ini}" "section=${_s}" "key=${_rt_old}" "target_key=${_rt_new}" ;;
    esac

    # ── Numbered families ─────────────────────────────────────────────
    #
    # Each family is emitted DENSE from index 1 up to its highest
    # POPULATED index, and nothing above that; a family this section
    # OWNS but populates nowhere becomes the writer's `path = []`
    # declaration instead of blocks.
    #
    # Why dense, and why from 1. A numbered family is addressed by
    # POSITION on both sides: the N-th `[[volumes]]` block IS
    # `volumes.mount_N`, because that is how the bridge numbers the
    # blocks it meets. So an emptied slot that is not emitted does not
    # just disappear -- it renumbers every slot after it.
    # `_reconcile_workspace_path` reads slot 1 as the workspace bind, and
    # clearing `mount_1` is the published opt-out (README; v0.9), so an
    # INI with an empty `mount_1` and a `mount_2 = /data:/data` converted
    # into ONE block makes the operator's data directory the workspace --
    # silently, because an absolute source that exists is honoured as a
    # pinned path and warns about nothing. The shipped INI template's
    # `[volumes]` IS `mount_1 =`, so that is the seeded state of every
    # downstream repo, not an edge case. The same renumbering under
    # `[[image.rules]]` changes the image name the repo builds under,
    # which this converter has already been fixed for once (v0.43).
    #
    # Dense from 1 rather than "every index the INI names": a hole below
    # the highest populated slot need not be a key at all. A `[volumes]`
    # carrying only `mount_2 = ...` still means the extra bind is the
    # SECOND entry, because that is the name the operator gave it, and a
    # present-keys-only rule would hand it position 1.
    #
    # Nothing above the highest populated index, because a trailing run
    # of emptied slots carries no position for anything to be displaced
    # from.
    #
    # An emptied slot is emitted field-less, NOT with an empty body: see
    # _ini_to_toml_emit_aot for what rendering the empty value costs.
    #
    # Dense emission trades ABSENCE for EMPTY at a key lookup, in both
    # directions: a hole below the highest populated slot gains a key
    # that was not there (`port_1` where only `port_2` was named), and a
    # trailing emptied slot loses one (`port_2 =` above nothing). Both
    # read back as the empty string, so a lookup with an empty default --
    # which is every array-family lookup this tree makes, `mount_1`
    # included -- answers the same either way; only a lookup carrying a
    # NON-empty default could tell them apart, and no caller of an array
    # family has one. The list readers are unaffected, which is what the
    # positions exist for.
    #
    # ── What a numbered family has no rendering for ───────────────────
    #
    # A POPULATED entry's suffix must be the plain decimal spelling of
    # its own index, or the conversion declines. Index N of the array IS
    # the key `<prefix>_N`, so a suffix spelled any other way changes
    # what a LOOKUP of that key answers even when the LIST is unchanged:
    # a `[volumes]` whose only entry is `mount_01 = /data:/data` has an
    # EMPTY `mount_1` before conversion -- the workspace opt-out -- and
    # `/data:/data` at `mount_1` after it, which, existing locally, is
    # honoured as a deliberately pinned workspace with no warning. The
    # same check catches the index the arithmetic cannot hold: `10#`
    # fixes the BASE -- bash reads a zero-padded value as octal and `08`
    # is not a valid octal literal, which base#1097 lost time to -- but
    # not the RANGE, and a suffix past 2^63 wraps to 1 and is emitted
    # ahead of entry 2, where both readers sort it last.
    #
    # ONE POPULATED OCCURRENCE PER INDEX, and it must be the LAST
    # occurrence of that index, or the conversion declines. The two sides
    # disagree otherwise: the LIST readers (`_conf_list_sorted`,
    # `_get_conf_list_sorted`) collect every non-empty entry, so
    # `port_1` named twice is a two-entry list, while a key lookup
    # (`_conf_get`) answers the last occurrence alone. Honouring the list
    # means two blocks, which moves whichever value is not first into
    # position 2 -- and for `[volumes]` position 1 is the workspace bind.
    # Honouring the lookup drops an entry the list had. A converter that
    # renames the source away may do neither.
    #
    # An EMPTY occurrence is never any of these. It carries no value, so
    # it names no position and both sides agree it contributes nothing:
    # `port_1 =` twice, or a `rule_<huge> =` no arithmetic can hold, is
    # an opt-out like any other. It still OWNS its family, which is what
    # decides whether a cleared list owes a declaration.
    local -A _itc_val=() _itc_max=() _itc_key=()
    local _ni _itc_path _itc_suf _itc_n _itc_cur _itc_at
    for _ni in ${_num_order[@]+"${_num_order[@]}"}; do
      _itc_path=""
      _itc_suf=""
      _conf_toml_aot_slot "${_s}" "${_keys[_ni]}" _itc_path _itc_suf || continue
      if [[ "${3:-}" == local && ! "${_itc_suf}" =~ ^([1-9][0-9]{0,2}|1000)$ ]]; then
        return 1
      fi
      # The arithmetic is read BEFORE the value, because the index is what
      # says whether two occurrences are the same entry -- but nothing is
      # refused on it until a value is in hand.
      _itc_n=$(( 10#${_itc_suf} ))
      _itc_at="${_itc_path}"$'\t'"${_itc_n}"
      if [[ -z "${_vals[_ni]}" ]]; then
        # An emptied occurrence AFTER a populated one at the same index is
        # the disagreement from the other side: the list readers keep the
        # value they already collected, a key lookup reads the clear. An
        # emptied occurrence BEFORE one is not -- both sides answer the
        # populated value -- and an emptied occurrence whose suffix is not
        # its own spelling names no entry to collide with at all.
        if [[ "${_itc_suf}" == "${_itc_n}" ]] && (( _itc_n >= 1 )) \
            && [[ -n "${_itc_key[${_itc_at}]+set}" ]]; then
          _log_warn init ini_to_toml_duplicate_index \
            "display=MIGRATION DECLINED for ${_ini}: \`[${_s}] ${_keys[_ni]}\` clears entry ${_itc_n} of that list, which \`${_itc_key[${_itc_at}]}\` already filled. A key lookup reads the clear and the list readers keep the value, so the converted file would have to be both -- and for \`[volumes]\` entry 1 is the workspace bind. Nothing was written and nothing was renamed -- your configuration is still at ${_ini}, unchanged. Delete whichever of the two lines you do not want and re-run \`just base init\`." \
            "path=${_ini}" \
            "key=${_s}.${_keys[_ni]}" \
            "other=${_itc_key[${_itc_at}]}"
          return 1
        fi
        continue
      fi
      if [[ "${_itc_suf}" != "${_itc_n}" ]] || (( _itc_n < 1 )); then
        _log_warn init ini_to_toml_index_unrepresentable \
          "display=MIGRATION DECLINED for ${_ini}: \`[${_s}] ${_keys[_ni]}\` does not number a list entry the converted file's array can hold. An entry of a TOML array of tables IS the key \`<name>_N\` with N its plain 1-based position, so a number written any other way -- padded, or past what the arithmetic holds -- would be read back under a different name. The value is not unrepresentable in TOML; it is unrepresentable at the position it claims. Nothing was written and nothing was renamed -- your configuration is still at ${_ini}, unchanged. Renumber the entries of that list from 1, consecutively, and re-run \`just base init\`." \
          "path=${_ini}" \
          "key=${_s}.${_keys[_ni]}"
        return 1
      fi
      if [[ -n "${_itc_key[${_itc_at}]+set}" ]]; then
        _log_warn init ini_to_toml_duplicate_index \
          "display=MIGRATION DECLINED for ${_ini}: \`[${_s}] ${_keys[_ni]}\` is entry ${_itc_n} of that list a second time, after \`${_itc_key[${_itc_at}]}\`. The list readers count two entries there and a key lookup reads one value, so the converted file would have to be both -- and for \`[volumes]\` entry 1 is the workspace bind. Nothing was written and nothing was renamed -- your configuration is still at ${_ini}, unchanged. Give the entries different numbers, or delete the one you do not want, and re-run \`just base init\`." \
          "path=${_ini}" \
          "key=${_s}.${_keys[_ni]}" \
          "other=${_itc_key[${_itc_at}]}"
        return 1
      fi
      _itc_key["${_itc_at}"]="${_s}.${_keys[_ni]}"
      _itc_val["${_itc_at}"]="${_vals[_ni]}"
      _itc_cur="${_itc_max[${_itc_path}]-0}"
      if (( _itc_n > _itc_cur )); then
        _itc_max["${_itc_path}"]="${_itc_n}"
      fi
    done

    # stale-path-lint: allow-begin -- the INI section-replace semantics this note explains are the reason the TOML merge needs the whole family
    # Every family this section HOSTS, not only the ones it names a key
    # of. Under the INI chain a section was replaced WHOLE by the highest
    # layer that put an entry in it (_conf_load_layers picks one owner
    # per section), so a `.setup.conf.local` naming `[security]` at all
    # left the layer below with no cap_add entries -- and the TOML merge
    # is key-level, so a converted file that simply omits the array lets
    # that list come back. `_conf_toml_aot_section` is the writer's own
    # answer to which arrays a section has, so there is no second list to
    # keep in agreement with it.
    # stale-path-lint: allow-end
    #
    # Gated on the section OWNING something here. A header with no
    # entries at all names no owner in the INI chain either -- the
    # shipped template's empty `[additional_contexts]` is exactly that --
    # so it must not clear anything.
    local -a _itc_fams=()
    local _itc_f
    if (( ${#_sc_keys[@]} + ${#_num_order[@]} > 0 )) \
        && _conf_toml_aot_section "${_s}" _itc_fams; then
      for _itc_f in ${_itc_fams[@]+"${_itc_fams[@]}"}; do
        _itc_path="${_itc_f#*=}"
        _itc_cur="${_itc_max[${_itc_path}]-0}"
        if (( _itc_cur == 0 )); then
          # A list the operator REPLACED WITH NOTHING. Emitting no blocks
          # makes the TOML key ABSENT, the one state that is not a
          # replacement, and the key-level merge then inherits the layer
          # below. The writer's own `path = []` declaration is the
          # replacement with nothing, and _conf_toml_array_decl is the
          # writer's answer to WHERE it goes: inside the owning table for
          # a dotted path, and in the root-key region -- the only home
          # TOML gives a root key -- for a path that has no table.
          #
          # A root-level family whose section ALSO carries a scalar key
          # (`[volumes] label = ...`) has no rendering at all: TOML will
          # not let `volumes` be an empty array and a table in one
          # document, and that is true of the populated case too, where
          # the `[[volumes]]` blocks collide with the `[volumes]` table.
          # The commit gate refuses such a file and the INI survives,
          # which is the right end for an input with no representation.
          # No schema key of this tree is a scalar under one of those
          # three sections.
          local _itc_t="" _itc_k=""
          _conf_toml_array_decl "${_itc_path}" _itc_t _itc_k
          if [[ -n "${_itc_t}" ]]; then
            _decl_buf+="${_itc_k} = []"$'\n'
          else
            _root_decls+="${_itc_k} = []"$'\n'
          fi
          continue
        fi
        for (( _itc_n = 1; _itc_n <= _itc_cur; _itc_n++ )); do
          _ini_to_toml_emit_aot "${_itc_path}" \
            "${_itc_val["${_itc_path}"$'\t'"${_itc_n}"]-}" _aot_buf
        done
      done
    fi

    # Emit section header + scalar keys. The header is emitted for a
    # section that has only an emptied family too: the declaration is an
    # ordinary key of the table and has nowhere else to go, so the table
    # a `[build]` with nothing but `arg_1 =` never declared is declared
    # here.
    if (( ${#_sc_keys[@]} > 0 )) || [[ -n "${_decl_buf}" ]]; then
      if [[ "${_s}" == *:* ]]; then
        _result+="[\"${_s}\"]"$'\n'
      else
        _result+="[${_s}]"$'\n'
      fi
      for (( _j = 0; _j < ${#_sc_keys[@]}; _j++ )); do
        local _fk="${_sc_keys[_j]}"
        # Quote keys that contain dots (dotted keys in stage overrides).
        if [[ "${_fk}" == *.* ]]; then
          _fk="\"${_fk}\""
        fi
        _result+="${_fk} = $(_ini_to_toml_format_value "${_sc_vals[_j]}")"$'\n'
      done
      _result+="${_decl_buf}"
      _result+=$'\n'
    fi

    # Emit array-of-tables entries (after the section's scalars).
    if [[ -n "${_aot_buf}" ]]; then
      _result+="${_aot_buf}"
    fi
  done

  # A root-level array's declaration goes in the root-key region, ahead
  # of every table header the walk above wrote.
  if [[ -n "${_root_decls}" ]]; then
    _result="${_root_decls}"$'\n'"${_result}"
  fi

  # Write to a temp file, and let the commit gate decide whether it
  # becomes the configuration.
  local _tmp="${_toml}.$$"
  printf '%s' "${_result}" > "${_tmp}"
  _ini_to_toml_commit "${_ini}" "${_tmp}" "${_toml}"
}

# ── The conversions this module performs ──────────────────────────────

# _ini_to_toml_conversions
#
# One row per conversion _migrate_ini_to_toml performs, as
# `source<TAB>target`, repo-root-relative.
#
# THE table. The converter below walks it instead of spelling each
# conversion out, and init.sh derives this migration's entries of the
# rollback surface from it (_init_protected_paths via
# _ini_to_toml_migration_paths), so a conversion added here is covered by
# the edit that adds it. The alternative is a second list of "files the
# rollback should care about", kept in agreement with this one by
# somebody remembering -- the shape base#1090 and base#1113 spent PRs
# removing.
#
# _migrate_env_local_to_toml's own pair is deliberately NOT a row here.
# It has no caller in the resync until base#1163 restores one, so the
# resync cannot touch those names and a rollback has nothing of theirs
# to put back; the change that restores the caller adds the row.
# stale-path-lint: allow-begin -- _ini_to_toml_conversions IS the retired-to-current table the stale-path lint derives its population from; its rows are the retired spellings by definition
_ini_to_toml_conversions() {
  cat <<'EOF'
.setup.conf	setup.toml
.setup.conf.local	setup.local.toml
EOF
}
# stale-path-lint: allow-end

_ini_to_toml_backup_slots() {
  local _root="${1%/}" _src="$2" _f _suffix _n=1
  local _ini="${_root}/${_src}"
  for _f in "${_ini}".bak.[0-9]*; do
    _suffix="${_f#"${_ini}.bak."}"
    if [[ "${_suffix}" =~ ^[0-9]+$ ]] && [[ -e "${_f}" || -L "${_f}" ]]; then
      printf '%s\n' "${_src}.bak.${_suffix}"
    fi
  done
  if [[ -f "${_ini}" ]]; then
    _f="$(_config_backup_path "${_ini}")"
    [[ "${_f}" == "${_ini}.bak" ]] || printf '%s\n' "${_f#"${_root}/"}"
    return 0
  fi
  if [[ -f "${_ini}.bak" || -L "${_ini}.bak" ]]; then
    while [[ -f "${_ini}.bak.${_n}" || -L "${_ini}.bak.${_n}" ]]; do
      _n=$(( _n + 1 ))
    done
    printf '%s\n' "${_src}.bak.${_n}"
  fi
}

_ini_to_toml_migration_paths() {
  local _root="${1:-}" _src _dst
  while IFS=$'\t' read -r _src _dst; do
    [[ -n "${_src}" && -n "${_dst}" ]] || continue
    printf '%s\n%s.bak\n%s\n' "${_src}" "${_src}" "${_dst}"
    if [[ -n "${_root}" ]]; then
      _ini_to_toml_backup_slots "${_root}" "${_src}"
    fi
  done < <(_ini_to_toml_conversions)
}

# _ini_to_toml_record <repo-relative-path>
#
# Record a path this migration wrote, so `_stage_resync_output` puts it in
# the upgrade commit. init.sh's `_init_record_write` is the only record
# that step reads, and since base#1097 it stages EVERY recorded path
# rather than using the record as a filter over two closed lists -- which
# is the mechanism a migration's output needs, because no list written
# before the migration existed can name it.
#
# A no-op where `_init_record_write` is not defined. The lib is also
# sourced on its own -- by the unit specs, and by anything driving a
# conversion outside a resync -- and there is no commit to stage into
# there.
_ini_to_toml_record() {
  declare -F _init_record_write > /dev/null 2>&1 || return 0
  _init_record_write "${1:?"${FUNCNAME[0]}: missing repo-relative path"}"
}

# ── Migration entry points ────────────────────────────────────────────

_ini_digest() {
  local _sum
  _sum="$(sha256sum < "$1")" || return 1
  printf '%s' "${_sum%% *}"
}

_ini_conversion_path() {
  local _dir _top _gitdir _path _key="base-converted$2" _hash
  _dir="$(cd -- "$1" && pwd -P)" || return 1
  _top="${_dir}"
  while [[ ! -e "${_top}/.git" ]]; do
    [[ "${_top}" != / ]] || return 0
    _top="${_top%/*}"
    _top="${_top:-/}"
  done
  _gitdir="${_top}/.git"
  if [[ -f "${_gitdir}" ]]; then
    { read -r _gitdir || :; } < "${_gitdir}" || return 1
    [[ -n "${_gitdir}" ]] || return 0
    _gitdir="${_gitdir#gitdir: }"
    [[ "${_gitdir}" == /* ]] || _gitdir="${_top}/${_gitdir}"
  fi
  if [[ "${_dir}" != "${_top}" ]]; then
    _hash="$(printf '%s' "${_dir#"${_top}"/}" | sha256sum)" || return 1
    _key+=".${_hash%% *}"
  fi
  [[ "$3" == create || -f "${_gitdir}/${_key}" ]] || return 0
  _path="$(git -C "${_dir}" rev-parse --git-path "${_key}")" || return 1
  [[ "${_path}" == /* ]] || _path="${_dir}/${_path}"
  printf '%s\n' "${_path}"
}

_ini_upgrade_notice() {
  local _service="$1" _src="$2" _dst="$3" _event="$4" _message
  if [[ "${_event}" == upgrade_source_kept ]]; then
    case "${_LANG:-en}" in
      zh-TW) _message="${_src} 已轉換成 ${_dst}，現在以 ${_dst} 為準。下次執行 just docker build、run 或 setup apply 時會將原檔移成備份" ;;
      zh-CN) _message="${_src} 已转换为 ${_dst}，现在以 ${_dst} 为准。下次执行 just docker build、run 或 setup apply 时会将原文件移为备份" ;;
      ja) _message="${_src} を ${_dst} に変換しました。現在は ${_dst} が有効です。次の just docker build、run または setup apply で元のファイルをバックアップに移します" ;;
      *) _message="${_src} was converted to ${_dst}, which is now in effect. The next just docker build, run or setup apply moves the original to a backup" ;;
    esac
  else
    case "${_LANG:-en}" in
      zh-TW) _message="已保留 ${_src}。目前生效的是 ${_dst}，請將需要的設定寫入 ${_dst}" ;;
      zh-CN) _message="已保留 ${_src}。当前生效的是 ${_dst}，请将需要的设置写入 ${_dst}" ;;
      ja) _message="${_src} はそのまま残しました。現在有効な ${_dst} に必要な設定を書き込んでください" ;;
      *) _message="Kept ${_src}. Put any settings you need in ${_dst}, which is in effect" ;;
    esac
  fi
  _log_warn "${_service}" "${_event}" "display=${_message}" "path=${_src}" "target=${_dst}" "upgrade_state=upgrade"
}

_ini_tracking() {
  local _root="$1" _mode="$2" _src _dst _err _status
  local -n _states="$3" _record_paths="$4"
  local _lookup _path _service=setup
  [[ "${_mode}" != init ]] || _service=init
  while IFS=$'\t' read -r _src _dst; do
    [[ -f "${_root}/${_src}" ]] || continue
    if [[ "${_mode}" != init ]]; then
      [[ -f "${_root}/${_dst}" ]] || continue
      if [[ "${_dst}" == setup.local.toml && -n "${_SETUP_CONF_LOCAL:-}" &&
          ! "${_SETUP_CONF_LOCAL}" -ef "${_root}/${_dst}" ]]; then
        continue
      fi
    fi
    _lookup=existing
    if [[ "${_mode}" == init && ! -e "${_root}/${_dst}" ]]; then
      _lookup=create
    fi
    if ! _path="$(_ini_conversion_path "${_root}" "${_src}" "${_lookup}")"; then
      [[ "${_mode}" != init && "${_dst}" == setup.local.toml ]] || return 1
      _ini_local_kept "${_src}" git
      continue
    fi
    if [[ -z "${_path}" ]]; then
      if [[ "${_mode}" == init ]]; then
        [[ "${_lookup}" != create ]] || return 1
        _states["${_src}"]=unrecorded
      fi
      continue
    fi
    _record_paths["${_src}"]="${_path}"
    if _err="$(git -C "${_root}" ls-files --error-unmatch -- "${_src}" 2>&1 >/dev/null)"; then
      _states["${_src}"]=tracked
    else
      _status=$?
      if (( _status != 1 )); then
        if [[ "${_mode}" != init && "${_dst}" == setup.local.toml ]]; then
          _ini_local_kept "${_src}" git
          continue
        fi
        _log_err "${_service}" ini_to_toml_tracking_failed \
          "display=${_err:-git ls-files failed (${_status})}"
        return "${_status}"
      fi
      _states["${_src}"]=untracked
    fi
  done < <(_ini_to_toml_conversions)
}

_ini_upgrade_active() {
  local _root="$1" _commit _type _rc
  local -a _merges=()
  read -r -a _merges <<< "$2"
  (( ${#_merges[@]} )) || return 0
  for _commit in "${_merges[@]}"; do
    [[ "${_commit}" =~ ^([0-9a-f]{40}|[0-9a-f]{64})$ ]] || return 0
    _type="$(git -C "${_root}" cat-file --batch-check='%(objecttype)' <<< "${_commit}")" || return 2
    [[ "${_type}" != "${_commit} missing" ]] || continue
    [[ "${_type}" == commit ]] || return 2
    if git -C "${_root}" merge-base --is-ancestor "${_commit}" HEAD^1; then
      return 0
    else
      _rc=$?
      (( _rc == 1 )) || return 2
    fi
  done
  return 1
}

_ini_upgrade_convert() {
  local _root="$1" _src="$2" _dst="$3" _record="$4" _before _after _merge
  local _ini="$1/$2" _toml="$1/$3" _old_ini _old_toml _merges _active=0
  _merge="$(git -C "${_root}" rev-parse HEAD)" || return 1
  if [[ -e "${_toml}" ]]; then
    if [[ -L "${_toml}" || ! -f "${_toml}" || ! -f "${_record}" ]] ||
        ! read -r _old_ini _old_toml _merges < "${_record}"; then
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_ignored
      return
    fi
    _after="$(_ini_digest "${_toml}")" || return 1
    if [[ "${_old_toml}" != "${_after}" ]]; then
      rm -f -- "${_record}" || return 1
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_ignored
      return
    fi
    if ! _before="$(_ini_digest "${_ini}")"; then
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_ignored
      return
    fi
    if [[ "${_before}" == "${_old_ini}" ]]; then
      if [[ -n "${_merges}" && " ${_merges} " != *" ${_merge} "* ]]; then
        printf '%s %s %s %s\n' "${_before}" "${_old_toml}" "${_merges}" "${_merge}" > "${_record}" || return 1
      fi
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_kept
      return
    fi
    _ini_upgrade_active "${_root}" "${_merges}" || _active=$?
    if (( _active == 0 )); then
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_ignored
      return
    fi
    (( _active == 1 )) || return 1
    _config_backup init "${_toml}" || return 1
  else
    _before="$(_ini_digest "${_ini}")" || return 1
  fi
  _ini_to_toml_convert "${_ini}" "${_toml}" || return 1
  _after="$(_ini_digest "${_toml}")" || return 1
  printf '%s %s %s\n' "${_before}" "${_after}" "${_merge}" > "${_record}" || return 1
  _ini_to_toml_record "${_dst}"
  _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_kept
}

_ini_local_names() {
  local -a _sections=() _entries=() _keys=() _values=() _new_entries=() _new_keys=()
  local _i _j _names=""
  _ini_tokenize "$1" _sections _entries _keys _values
  if [[ -f "$2" ]]; then
    _toml_tokenize "$2" _sections _new_entries _new_keys _values 2>/dev/null || return 1
  fi
  for _i in "${!_keys[@]}"; do
    [[ -n "${_keys[_i]}" ]] || continue
    for _j in "${!_new_keys[@]}"; do
      if [[ "${_entries[_i]}" == "${_new_entries[_j]}" && "${_keys[_i]}" == "${_new_keys[_j]}" ]]; then
        continue 2
      fi
    done
    _names+="${_names:+, }${_entries[_i]}.${_keys[_i]}"
  done
  printf '%s' "${_names}"
}

_ini_local_notice() {
  local _src="${1##*/}" _dst="${2##*/}" _text _names
  _names="$(_ini_local_names "$1" "$2")" || _names=""
  if [[ "$3" == both && -z "${_names}" ]]; then
    case "${_LANG:-en}" in
      zh-TW) _text="目前生效的個人設定檔是 ${_dst}" ;;
      zh-CN) _text="当前生效的个人配置文件是 ${_dst}" ;;
      ja) _text="現在有効な個人設定ファイルは ${_dst} です" ;;
      *) _text="${_dst} is the local configuration in effect" ;;
    esac
    _log_warn setup ini_local_settings "display=${_text}" "reason=$3" >&2
    return
  fi
  case "$3:${_LANG:-en}" in
    both:zh-TW) _text="${_dst} 生效。請將只在 ${_src} 的必要設定移入 ${_dst}" ;;
    both:zh-CN) _text="${_dst} 生效。请将只在 ${_src} 的必要设置移入 ${_dst}" ;;
    both:ja) _text="${_dst} が有効です。${_src} にしかない必要な設定を ${_dst} に移してください" ;;
    both:*) _text="${_dst} is in effect. Copy any needed settings found only in ${_src} to ${_dst}" ;;
    pending:zh-TW) _text="${_src} 尚未生效。請執行 just docker setup apply 轉成 ${_dst}" ;;
    pending:zh-CN) _text="${_src} 尚未生效。请执行 just docker setup apply 转成 ${_dst}" ;;
    pending:ja) _text="${_src} は未適用です。just docker setup apply で ${_dst} に変換してください" ;;
    pending:*) _text="${_src} is not in effect. Run just docker setup apply to convert it to ${_dst}" ;;
    failed:zh-TW) _text="無法轉換 ${_src}。請將未生效的設定手動寫入 ${_dst}" ;;
    failed:zh-CN) _text="无法转换 ${_src}。请将未生效的设置手动写入 ${_dst}" ;;
    failed:ja) _text="${_src} を変換できません。未適用の設定を手動で ${_dst} に記入してください" ;;
    failed:*) _text="Could not convert ${_src}. Manually add the inactive settings to ${_dst}" ;;
  esac
  _log_warn setup ini_local_settings "display=${_text}${_names:+: ${_names}}" "reason=$3" >&2
}

_ini_local_kept() {
  local _text _src="${1##*/}" _dst=setup.local.toml
  case "$2:${_LANG:-en}" in
    backup:zh-TW) _text="無法備份 ${_src}，已保留原檔。${_dst} 生效" ;;
    backup:zh-CN) _text="无法备份 ${_src}，已保留原文件。${_dst} 生效" ;;
    backup:ja) _text="${_src} をバックアップできないため保持しました。${_dst} が有効です" ;;
    backup:*) _text="Could not back up ${_src}. Kept the original. ${_dst} is in effect" ;;
    remove:zh-TW) _text="無法移除 ${_src}。${_dst} 生效" ;;
    remove:zh-CN) _text="无法移除 ${_src}。${_dst} 生效" ;;
    remove:ja) _text="${_src} を削除できません。${_dst} が有効です" ;;
    remove:*) _text="Could not remove ${_src}. ${_dst} is in effect" ;;
    git:zh-TW) _text="無法確認 Git 追蹤狀態，已保留 ${_src}。${_dst} 生效" ;;
    git:zh-CN) _text="无法确认 Git 跟踪状态，已保留 ${_src}。${_dst} 生效" ;;
    git:ja) _text="Git の追跡状態を確認できないため ${_src} を保持しました。${_dst} が有効です" ;;
    git:*) _text="Could not verify Git tracking. Kept ${_src}. ${_dst} is in effect" ;;
    changed:zh-TW) _text="${_src} 在轉換期間有變動，已保留原檔。${_dst} 生效" ;;
    changed:zh-CN) _text="${_src} 在转换期间有变动，已保留原文件。${_dst} 生效" ;;
    changed:ja) _text="変換中に ${_src} が変更されたため保持しました。${_dst} が有効です" ;;
    changed:*) _text="${_src} changed during conversion and was kept. ${_dst} is in effect" ;;
  esac
  _log_warn setup ini_local_settings "display=${_text}" "reason=$2" >&2
}

_ini_local_unchanged() {
  [[ ! -L "$1" && "$(_ini_digest "$1")" == "$2" ]]
}

_ini_local_retire() {
  local _ini="$1" _bak _dir
  if ! _ini_local_unchanged "$@"; then
    _ini_local_kept "$1" changed
    return
  fi
  _dir="$(cd -- "${_ini%/*}" && pwd -P)" || return 1
  while [[ "${_dir}" != / && ! -e "${_dir}/.git" ]]; do
    _dir="${_dir%/*}"
    _dir="${_dir:-/}"
  done
  if [[ -e "${_dir}/.git" ]]; then
    if git -C "${_ini%/*}" ls-files --error-unmatch -- "${_ini##*/}" >/dev/null 2>&1; then
      _ini_local_notice "${_ini}" "${_ini%/*}/setup.local.toml" both
      return 0
    elif (( $? != 1 )); then
      _ini_local_kept "$1" git
      return
    fi
  fi
  if ! _bak="$(_config_backup_path "${_ini}")" ||
      ! _config_backup setup "${_ini}" 1 2>/dev/null || ! _config_backup_is_copy "${_ini}" "${_bak}"; then
    if _ini_local_unchanged "$@"; then
      _ini_local_kept "$1" backup
      return
    fi
    _ini_local_kept "$1" changed
    return
  fi
  if ! _ini_local_unchanged "$@"; then
    _ini_local_kept "$1" changed
    return
  fi
  if ! rm -f -- "${_ini}"; then
    _ini_local_kept "$1" remove
    return
  fi
  _log_warn setup ini_to_toml_migrated \
    "display=$(_ini_to_toml_migrated_message "${_ini##*/}" setup.local.toml "${_bak}" "${_ini}")" >&2
}

_ini_local_conflict() {
  local _text
  case "${_LANG:-en}" in
    zh-TW) _text="無法建立 setup.local.toml，若檔案已存在則不會覆寫" ;;
    zh-CN) _text="无法创建 setup.local.toml，如果文件已存在则不会覆盖" ;;
    ja) _text="setup.local.toml を作成できません。既存のファイルは上書きしません" ;;
    *) _text="Could not create setup.local.toml. An existing file will not be overwritten" ;;
  esac
  _log_warn setup ini_local_settings "display=${_text}" "reason=conflict" >&2
  return 1
}

_ini_local_publish() (
  local _copy _private
  ln -T -- "$1" "$2" 2>/dev/null && return 0
  [[ ! -e "$2" && ! -L "$2" ]] || return 1
  _private="$(mktemp -d "${2}.XXXXXXXX")" || return 1
  trap 'rm -rf -- "${_private}"' EXIT
  trap 'exit 130' HUP INT TERM
  _copy="${_private}/copy"
  cp --preserve=mode -- "$1" "${_copy}" || return 1
  mv -nT -- "${_copy}" "$2" && [[ ! -e "${_copy}" ]]
)

_ini_local_trial() (
  local _preview="$3" _gui="${_gui_override:-}"
  mkdir -- "${_preview}" || return 1
  if [[ -f "$1/setup.toml" ]]; then
    cp -- "$1/setup.toml" "${_preview}/setup.toml" || return 1
  fi
  _setup_apply --base-path "${_preview}" --local-conf "$2" --gui="${_gui}" --no-x11-cookie
)

_ini_local_convert() (
  local _stage _candidate
  umask 077
  _stage="$(mktemp -d "${2}.XXXXXXXX")" || return 1
  trap 'rm -rf -- "${_stage}"' EXIT
  trap 'exit 130' HUP INT TERM
  _candidate="${_stage}/setup.local.toml"
  _ini_to_toml_convert "$1" "${_candidate}" local || return 1
  _setup_conf_check_known "${_stage}" || return 1
  if ! _ini_local_trial "${1%/*}" "${_candidate}" "${_stage}/preview"; then
    : > "${_stage}/empty.toml" || return 4
    if _ini_local_trial "${1%/*}" "${_stage}/empty.toml" "${_stage}/baseline"; then
      return 1
    fi
    [[ "$3" == edit ]] || return 4
    _ini_local_trial "${_stage}" "${_candidate}" "${_stage}/isolated" || return 1
  fi
  chmod --reference="$1" -- "${_candidate}" || return 1
  _ini_local_publish "${_candidate}" "$2" || return 3
)

_ini_local_fingerprint() {
  local _hash
  if [[ -L "$1" ]]; then
    printf 'link'
  elif _hash="$(_ini_digest "$1" 2>/dev/null)"; then
    printf '%s' "${_hash}"
  else
    printf 'unreadable'
  fi
}

_ini_local_check() {
  local _env="${1%/*}/.env.generated"
  if [[ -f "${_env}" ]] && grep -Fqx "# setup-local-skipped $(_ini_local_fingerprint "$1")" "${_env}"; then
    _ini_local_notice "$1" "$2" failed
    return 0
  fi
  [[ "${_BASE_AUTO_DRIFT:-}" == 1 ]] || _ini_local_notice "$1" "$2" pending
  return 1
}

_ini_local_prepare() {
  local _root="$1" _mode="$2" _src _dst _ini _toml _record _sum _target
  [[ "${_BASE_INIT_APPLY:-}" != 1 && -z "${_SETUP_CONF_LOCAL:-}" ]] || return 0
  while IFS=$'\t' read -r _src _dst; do
    [[ "${_dst}" == setup.local.toml ]] || continue
    _ini="${_root}/${_src}"
    _toml="${_root}/${_dst}"
    [[ -f "${_ini}" ]] || return 0
    if ! _record="$(_ini_conversion_path "${_root}" "${_src}" existing)"; then
      [[ "${_mode}" != edit ]] || _ini_local_kept "${_src}" git
      return 0
    fi
    [[ -z "${_record}" ]] || return 0
    if [[ -f "${_toml}" ]]; then
      _ini_local_notice "${_ini}" "${_toml}" both
      return 0
    fi
    [[ ! -e "${_toml}" && ! -L "${_toml}" ]] || return 0
    case "${_mode}" in
      check) _ini_local_check "${_ini}" "${_toml}"; return ;;
      output) _ini_local_notice "${_ini}" "${_toml}" pending; return 0 ;;
    esac
    _target="${_toml}"
    if [[ "${_mode}" == apply ]]; then
      _target="${_CONF_LAYERS_MEMO_DIR:+${_CONF_LAYERS_MEMO_DIR}/${_dst}}"
    fi
    if [[ -n "${_target}" && ! -L "${_ini}" && ! -e "${_toml}" && ! -L "${_toml}" ]] &&
        _sum="$(_ini_digest "${_ini}")" &&
        _ini_local_convert "${_ini}" "${_target}" "${_mode}" >/dev/null 2>&1; then
      if [[ "${_mode}" == apply ]]; then
        _SETUP_CONF_LOCAL="${_target}"
        _pending_ini="${_ini}"
        _pending_digest="${_sum}"
      else
        _ini_local_retire "${_ini}" "${_sum}" || return 1
      fi
    else
      case $? in
        3) _ini_local_conflict; return 1 ;;
        129|130|143) return 1 ;;
        4) [[ "${_mode}" == apply ]]; return ;;
      esac
      _ini_local_notice "${_ini}" "${_toml}" failed
      if [[ "${_mode}" == apply ]]; then
        _ini_skipped="${_sum:-$(_ini_local_fingerprint "${_ini}")}"
      fi
    fi
  done < <(_ini_to_toml_conversions)
}

_ini_upgrade_finish() {
  local _root="${1%/}" _mode="$2" _src _dst _record _ini _sum _rest _bak _rc=0
  [[ "${_BASE_INIT_APPLY:-}" != 1 ]] || return 0
  if [[ "${_mode}" == apply && -n "${_pending_ini:-}" ]]; then
    _ini_local_retire "${_pending_ini}" "${_pending_digest}" || return 1
  fi
  local -A _tracking=() _records=()
  _ini_tracking "${_root}" "${_mode}" _tracking _records || return 1
  while IFS=$'\t' read -r _src _dst; do
    _ini="${_root}/${_src}"
    [[ -n "${_tracking[${_src}]:-}" ]] || continue
    _record="${_records[${_src}]}"
    if [[ ! -f "${_record}" || -L "${_ini}" ]] ||
        ! read -r _sum _rest < "${_record}" ||
        [[ -z "${_sum}" || "${_sum}" != "$(_ini_digest "${_ini}")" ]] ||
        [[ "${_tracking[${_src}]}" == tracked ]]; then
      _ini_upgrade_notice setup "${_src}" "${_dst}" upgrade_source_ignored >&2
    elif [[ "${_mode}" == check ]]; then
      _ini_upgrade_notice setup "${_src}" "${_dst}" upgrade_source_kept >&2
      _rc=1
    else
      _bak="$(_config_backup_path "${_ini}")" || return 1
      _config_backup setup "${_ini}" >&2 || return 1
      _config_backup_is_copy "${_ini}" "${_bak}" || return 1
      rm -f -- "${_ini}" "${_record}" || return 1
    fi
  done < <(_ini_to_toml_conversions)
  return "${_rc}"
}

_migrate_ini_to_toml() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo_root"}"
  local _rc=0
  local -A _tracking=() _records=()
  if [[ "${2:-0}" == 1 ]]; then
    _ini_tracking "${_root}" init _tracking _records || return 1
  fi

  local _src _dst _ini _toml _bak
  while IFS=$'\t' read -r _src _dst; do
    [[ -n "${_src}" && -n "${_dst}" ]] || continue
    _ini="${_root%/}/${_src}"
    _toml="${_root%/}/${_dst}"
    [[ -f "${_ini}" ]] || continue
    if [[ "${_tracking[${_src}]:-}" == unrecorded ]]; then
      _ini_upgrade_notice init "${_src}" "${_dst}" upgrade_source_ignored
      continue
    fi
    if [[ "${_tracking[${_src}]:-}" == untracked ]]; then
      _ini_upgrade_convert "${_root}" "${_src}" "${_dst}" "${_records[${_src}]}" || _rc=1
      continue
    fi
    [[ ! -f "${_toml}" ]] || continue
    if _ini_to_toml_convert "${_ini}" "${_toml}"; then
      _bak="$(_config_backup_path "${_ini}")"
      if ! _config_backup init "${_ini}" 1 \
          || ! _config_backup_is_copy "${_ini}" "${_bak}" \
          || ! rm -f -- "${_ini}"; then
        rm -f -- "${_toml}"
        _rc=1
        continue
      fi
      _ini_to_toml_record "${_dst}"
      _ini_to_toml_record "${_src}"
      _log_warn init ini_to_toml_migrated \
        "display=$(_ini_to_toml_migrated_message "${_src}" "${_dst}" "${_bak}" "${_ini}")" \
        "path=${_toml}"
    else
      _rc=1
    fi
  done < <(_ini_to_toml_conversions)

  return "${_rc}"
}

_ini_to_toml_migrated_message() {
  local _src="$1" _dst="$2" _bak="$3" _ini="$4" _restore
  printf -v _restore 'cp -- %q %q' "${_bak}" "${_ini}"
  case "${_LANG:-en}" in
    zh-TW) printf 'MIGRATION: %s -> %s。設定檔格式已從 INI 改為 TOML（ADR-00000037）。設定已轉換，原檔備份在 %s；還原指令：%s' "${_src}" "${_dst}" "${_bak##*/}" "${_restore}" ;;
    zh-CN) printf 'MIGRATION: %s -> %s。配置文件格式已从 INI 改为 TOML（ADR-00000037）。设置已转换，原文件备份在 %s；还原命令：%s' "${_src}" "${_dst}" "${_bak##*/}" "${_restore}" ;;
    ja) printf 'MIGRATION: %s -> %s。設定ファイルの形式が INI から TOML に変わりました（ADR-00000037）。設定は変換済みで、元のファイルは %s にバックアップしました。復元コマンド: %s' "${_src}" "${_dst}" "${_bak##*/}" "${_restore}" ;;
    *) printf 'MIGRATION: %s -> %s. The configuration format has been upgraded from INI to TOML (ADR-00000037). Your settings were converted and the original was backed up to %s; to restore it: %s' "${_src}" "${_dst}" "${_bak##*/}" "${_restore}" ;;
  esac
}

# _migrate_env_local_to_toml <repo_root>
#
# Convert .env.local (flat KEY=VALUE) -> env.local.toml (TOML with
# [environment] section). Gated on [[ -f .env.local && ! -f
# env.local.toml ]], and the rename of the source gated again on the
# conversion having parsed, for the reason the file header gives. A
# refusal answers non-zero, like the sibling above: this one has no
# caller yet, and the caller base#1163 restores needs the same signal.
_migrate_env_local_to_toml() {
  local _root="${1:?"${FUNCNAME[0]}: missing repo_root"}"
  local _env="${_root%/}/.env.local"
  local _toml="${_root%/}/env.local.toml"

  [[ -f "${_env}" && ! -f "${_toml}" ]] || return 0

  local _result
  _result=$'[environment]\n'

  local _line _k _v
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    # Skip comments and blank lines.
    [[ -z "${_line}" || "${_line}" =~ ^[[:space:]]*# ]] && continue
    # Skip lines without =
    [[ "${_line}" == *=* ]] || continue
    _k="${_line%%=*}"
    _v="${_line#*=}"
    # Trim whitespace.
    _k="${_k#"${_k%%[![:space:]]*}"}"
    _k="${_k%"${_k##*[![:space:]]}"}"
    _v="${_v#"${_v%%[![:space:]]*}"}"
    _v="${_v%"${_v##*[![:space:]]}"}"
    [[ -n "${_k}" ]] || continue
    # Strip matching outer quotes (docker compose convention).
    if [[ "${_v}" =~ ^\"(.*)\"$ ]]; then
      _v="${BASH_REMATCH[1]}"
    elif [[ "${_v}" =~ ^\'(.*)\'$ ]]; then
      _v="${BASH_REMATCH[1]}"
    fi
    _result+="${_k} = \"${_v}\""$'\n'
  done < "${_env}"

  local _tmp="${_toml}.$$"
  printf '%s' "${_result}" > "${_tmp}"
  _ini_to_toml_commit "${_env}" "${_tmp}" "${_toml}" || return 1
  local _bak _restore
  _bak="$(_config_backup_path "${_env}")"
  if ! _config_backup init "${_env}" 1 \
      || ! _config_backup_is_copy "${_env}" "${_bak}" \
      || ! rm -f -- "${_env}"; then
    rm -f -- "${_toml}"
    return 1
  fi
  printf -v _restore 'cp -- %q %q' "${_bak}" "${_env}"
  _log_warn init env_local_to_toml_migrated \
    "display=MIGRATION: .env.local -> env.local.toml. The per-instance env override was converted from flat KEY=VALUE to TOML (ADR-00000037) and the original was backed up to ${_bak##*/}; to restore it: ${_restore}" \
    "path=${_toml}"
}
