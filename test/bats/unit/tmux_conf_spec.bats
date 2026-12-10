#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  CONF="/source/dist/config/shell/tmux/tmux.conf"
  README="/source/dist/config/shell/tmux/README.adoc"
}

# ════════════════════════════════════════════════════════════════════
# Core settings
# ════════════════════════════════════════════════════════════════════

# why: tmux prefix
@test "defines prefix key" {
  run grep -q "set-option -g prefix" "${CONF}"
  assert_success
}

# why: Shell setting
@test "sets default shell to bash" {
  run grep -q 'default-shell.*bash' "${CONF}"
  assert_success
}

# why: Terminal setting
@test "sets default terminal" {
  run grep -q "set -g default-terminal" "${CONF}"
  assert_success
}

# why: Mouse
@test "enables mouse support" {
  run grep -q "set -g mouse on" "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# Vi mode
# ════════════════════════════════════════════════════════════════════

# why: vi mode
@test "enables vi status-keys" {
  run grep -q "status-keys vi" "${CONF}"
  assert_success
}

# why: vi mode
@test "enables vi mode-keys" {
  run grep -q "mode-keys vi" "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# Key bindings
# ════════════════════════════════════════════════════════════════════

# why: Split bindings
@test "defines split-window bindings" {
  run grep -q "split-window" "${CONF}"
  assert_success
}

# why: Reload binding
@test "defines reload config binding" {
  run grep -q "source-file" "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# Status bar
# ════════════════════════════════════════════════════════════════════

# why: Status bar
@test "enables status bar" {
  run grep -q "set-option -g status on" "${CONF}"
  assert_success
}

# why: Status bar position
@test "sets status bar position" {
  run grep -q "status-position" "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# TPM (plugin manager)
# ════════════════════════════════════════════════════════════════════

# why: tpm plugin
@test "declares tpm plugin" {
  run grep -q "@plugin 'tmux-plugins/tpm'" "${CONF}"
  assert_success
}

# why: tpm init
@test "initializes tpm at end of file" {
  run grep -q "tpm/tpm" "${CONF}"
  assert_success
}

# ════════════════════════════════════════════════════════════════════
# README.adoc
# ════════════════════════════════════════════════════════════════════

_readme_tmux_key() {
  local _combo="${1:?}" _mod="" _part
  local -a _parts=()
  IFS=' ' read -r -a _parts <<< "${_combo// + / }"
  for _part in "${_parts[@]}"; do
    case "${_part}" in
      Ctrl) _mod+="C-" ;;
      Alt) _mod="M-${_mod}" ;;
      *) printf '%s%s\n' "${_mod}" "${_part}"; return 0 ;;
    esac
  done
  return 1
}

_conf_binding() {
  awk -v want_table="${1:?}" -v want_key="${2:?}" -v sq="'" '
    $1 == "bind-key" {
      table = "prefix"
      for (i = 2; $i ~ /^-./; i++) {
        if ($i ~ /^-[a-z]*n[a-z]*$/) table = "root"
        if ($i == "-T") table = $(++i)
      }
      key = $i
      if (key ~ /^".*"$/ || key ~ ("^" sq ".*" sq "$")) key = substr(key, 2, length(key) - 2)
      if (table != want_table || key != want_key) next
      out = ""
      for (j = i + 1; j <= NF; j++) out = out (out == "" ? "" : " ") $j
      print out
      exit
    }
  ' "${CONF}"
}

_readme_shortcut_problems() {
  local _line _cell _combo _command _table _key _bound _in_table=0 _rows=0
  local -A _builtin=([d]="detach-client" [D]="choose-client" [w]="choose-tree")
  local _prefix_row='^\|kbd:\[prefix\], kbd:\[(.+)\]$'
  local _root_row='^\|kbd:\[(.+)\]$'
  local _command_row='^\|`(.+)`$'
  while IFS= read -r _line; do
    if [[ "${_line}" == "|===" ]]; then
      _in_table=$(( 1 - _in_table ))
      continue
    fi
    [[ "${_line}" == "|"*"kbd:["* ]] || continue
    _cell="${_line}"
    _rows=$(( _rows + 1 ))
    if (( ! _in_table )); then
      printf 'outside the table: %s\n' "${_cell}"
      continue
    fi
    if [[ "${_cell}" =~ ${_prefix_row} ]]; then
      _table="prefix"
    elif [[ "${_cell}" =~ ${_root_row} ]]; then
      _table="root"
    else
      printf 'not one shortcut: %s\n' "${_cell}"
      continue
    fi
    _combo="${BASH_REMATCH[1]}"
    if ! _key="$(_readme_tmux_key "${_combo}")" || [[ "${_key}" == *[[:space:]]* ]]; then
      printf 'unreadable shortcut: %s\n' "${_cell}"
      continue
    fi
    IFS= read -r _line || true
    if ! [[ "${_line}" =~ ${_command_row} ]]; then
      printf 'no tmux command after: %s\n' "${_cell}"
      continue
    fi
    _command="${BASH_REMATCH[1]}"
    _bound="$(_conf_binding "${_table}" "${_key}")"
    if [[ -z "${_bound}" && "${_table}" == "prefix" ]] \
      && ! grep -qxF "unbind-key -T prefix ${_key}" "${CONF}"; then
      _bound="${_builtin[${_key}]:-}"
    fi
    [[ -n "${_bound}" && "${_bound}" == "${_command}"* ]] \
      || printf '%s: README says %s, tmux runs %s\n' "${_cell}" "${_command}" "${_bound:-nothing}"
  done < "${README}"
  (( _rows > 0 )) || printf 'no shortcut rows in %s\n' "${README}"
}

@test "README.adoc: the documented prefix key is the one tmux.conf sets (base#2562)" {
  local _prefix _documented
  _prefix="$(awk '$1 == "set-option" && $2 == "-g" && $3 == "prefix" { print $4 }' "${CONF}")"
  assert [ -n "${_prefix}" ]
  _documented="$(sed -n 's/^The prefix key is kbd:\[\(.*\)\]\.$/\1/p' "${README}")"
  [ -n "${_documented}" ] || fail "${README} does not state the prefix key"
  assert_equal "$(_readme_tmux_key "${_documented}")" "${_prefix}"
}

@test "README.adoc: every documented shortcut runs the command tmux binds it to (base#2562)" {
  run _readme_shortcut_problems
  assert_success
  assert_output ""
}

@test "README.adoc: every script it names ships next to it (base#2562)" {
  local _script _dir _seen=0
  _dir="$(dirname -- "${README}")"
  while IFS= read -r _script; do
    _seen=$(( _seen + 1 ))
    [ -f "${_dir}/${_script}" ] || fail "${README} names ${_script}, which is not in ${_dir}"
  done < <(grep -oE '[A-Za-z0-9_-]+\.sh\b' "${README}" | sort -u)
  assert [ "${_seen}" -gt 0 ]
}
