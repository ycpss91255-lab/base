#!/usr/bin/env bats

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  TMUX_DIR="/source/dist/config/shell/tmux"
  CONF="${TMUX_DIR}/tmux.conf"
  README="${TMUX_DIR}/README.adoc"
}

_tmux_readme_shortcut_rows() {
  awk '
    function trim(s) {
      sub(/^[[:space:]]+/, "", s)
      sub(/[[:space:]]+$/, "", s)
      return s
    }
    function flush_row() {
      if (have_k && have_d) {
        if (!(tolower(k) == "shortcut" && tolower(d) == "description")) {
          printf "%s\t%s\n", k, d
        }
      }
      have_k = 0; have_d = 0; k = ""; d = ""
    }
    /^[[:space:]]*\|===[[:space:]]*$/ {
      if (in_table) flush_row()
      in_table = !in_table
      next
    }
    !in_table { next }
    /^[[:space:]]*$/ { flush_row(); next }
    /^\/\// { next }
    /^[0-9]+\+[^|]*\|/ { flush_row(); next }
    /^\|/ {
      rest = substr($0, 2)
      if (index(rest, "|") > 0) {
        flush_row()
        pos = index(rest, "|")
        k = trim(substr(rest, 1, pos - 1))
        d = trim(substr(rest, pos + 1))
        have_k = 1; have_d = 1
      } else if (!have_k) {
        k = trim(rest); have_k = 1
      } else if (!have_d) {
        d = trim(rest); have_d = 1
      } else {
        flush_row()
        k = trim(rest); have_k = 1
      }
      next
    }
    {
      if (have_d) d = d " " trim($0)
      else if (have_k) k = k " " trim($0)
    }
    END { if (in_table) flush_row() }
  ' "${README}"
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

@test "README.adoc prefix key matches tmux.conf prefix" {
  local _conf_prefix _prefix_cell _key _stripped
  _conf_prefix="$(awk '/^[[:space:]]*set(-option)?[[:space:]]+-g[[:space:]]+prefix[[:space:]]+/ { print $4; exit }' "${CONF}")"
  assert [ -n "${_conf_prefix}" ]

  _prefix_cell="$(_tmux_readme_shortcut_rows | awk -F'\t' '
    tolower($2) ~ /prefix[[:space:]]+key/ || tolower($2) ~ /^[[:space:]_*`]*prefix[[:space:]_*`.]*$/ {
      print $1
      exit
    }
  ')"
  assert [ -n "${_prefix_cell}" ]

  _stripped="${_prefix_cell//kbd:/}"
  if [[ "${_conf_prefix}" == C-* ]]; then
    _key="${_conf_prefix#C-}"
    run grep -Eq "(Ctrl[^A-Za-z]*${_key}|C-${_key})([^A-Za-z]|$)" <<< "${_stripped}"
    assert_success
  elif [[ "${_conf_prefix}" == M-* ]]; then
    _key="${_conf_prefix#M-}"
    run grep -Eq "(Alt[^A-Za-z]*${_key}|M-${_key})([^A-Za-z]|$)" <<< "${_stripped}"
    assert_success
  else
    run grep -Fq "${_conf_prefix}" <<< "${_stripped}"
    assert_success
  fi

  run grep -Fq 'Ctrl], kbd:[w]' "${README}"
  assert_failure
}

@test "README.adoc install docs reference setup.sh and omit nonexistent scripts" {
  local _script _scripts
  assert [ -f "${TMUX_DIR}/setup.sh" ]

  run grep -q 'setup\.sh' "${README}"
  assert_success

  run grep -q 'install\.sh' "${README}"
  assert_failure

  run grep -q 'remove\.sh' "${README}"
  assert_failure

  _scripts="$(awk '{
    s = $0
    while (match(s, /[A-Za-z0-9_.-]+\.sh/)) {
      print substr(s, RSTART, RLENGTH)
      s = substr(s, RSTART + RLENGTH)
    }
  }' "${README}" | sort -u)"
  assert [ -n "${_scripts}" ]
  while IFS= read -r _script; do
    [[ -n "${_script}" ]] || continue
    assert [ -f "${TMUX_DIR}/${_script}" ]
  done <<< "${_scripts}"

  if [[ ! -f "${TMUX_DIR}/remove.sh" ]]; then
    run grep -Eq '^==+[[:space:]]+Remove([[:space:]]|$)' "${README}"
    assert_failure
  fi
}

@test "README.adoc has no TODO comments or stray table cells outside table blocks" {
  local _delim_count _stray
  run grep -q 'TODO' "${README}"
  assert_failure

  _delim_count="$(awk '/^[[:space:]]*\|===[[:space:]]*$/ { c++ } END { print c + 0 }' "${README}")"
  assert [ "${_delim_count}" -ge 2 ]
  assert [ "$(( _delim_count % 2 ))" -eq 0 ]

  _stray="$(awk '
    /^[[:space:]]*----[[:space:]]*$/ { in_code = !in_code; next }
    in_code { next }
    /^[[:space:]]*\|===[[:space:]]*$/ { in_table = !in_table; next }
    !in_table && /^\|/ { printf "%d:%s\n", NR, $0 }
  ' "${README}")"
  assert_equal "${_stray}" ""
}
