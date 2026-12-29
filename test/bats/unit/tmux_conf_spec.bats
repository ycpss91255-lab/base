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

_tmux_conf_key_for() {
  awk -v pat="$1" '
    /^[[:space:]]*bind-key[[:space:]]+/ {
      i = 2
      while (i <= NF && $i ~ /^-/) {
        if ($i == "-T" || $i == "-N") i += 2
        else i += 1
      }
      key = $i
      rest = ""
      for (j = i + 1; j <= NF; j++) rest = rest (j == i + 1 ? "" : " ") $j
      if (rest ~ pat) { print key; exit }
    }
  ' "${CONF}"
}

_tmux_shortcut_uses_prefix() {
  awk '
    {
      s = tolower($0)
      gsub(/(no|without)[[:space:]-]+prefix/, "", s)
      if (s ~ /prefix/) found = 1
    }
    END { exit(found ? 0 : 1) }
  '
}

@test "README.adoc shortcut table omits unbound and nonexistent bindings" {
  local _rows _bad _unbound _uk
  _rows="$(_tmux_readme_shortcut_rows)"
  assert [ -n "${_rows}" ]

  _bad="$(awk -F'\t' '
    {
      k = $1
      gsub(/kbd:/, "", k)
      if (k ~ /(^|[^A-Za-z0-9])F12([^A-Za-z0-9]|$)/) print "F12: " $0
      if (k ~ /(^|[^A-Za-z])[SHLJK]([^A-Za-z]|$)/) print "nonexistent-upper: " $0
      if (k ~ /(Alt[^A-Za-z]*r|M-r)([^A-Za-z]|$)/) print "Alt-r: " $0
      if (k ~ /(Ctrl[^A-Za-z]*c|C-c)([^A-Za-z]|$)/) print "Ctrl-c: " $0
      if (k ~ /(Ctrl[^A-Za-z]*r|C-r)([^A-Za-z]|$)/) print "Ctrl-r: " $0
      if ($1 ~ /kbd:\[[+=<>]\]/) print "resize-symbol: " $0
    }
  ' <<< "${_rows}")"
  assert_equal "${_bad}" ""

  _unbound="$(awk '/^[[:space:]]*unbind-key[[:space:]]+-T[[:space:]]+prefix[[:space:]]+/ { print $4 }' "${CONF}")"
  while IFS= read -r _uk; do
    [[ -n "${_uk}" ]] || continue
    _bad="$(awk -F'\t' -v uk="${_uk}" '
      {
        k = $1
        gsub(/kbd:/, "", k)
        s = tolower(k)
        gsub(/(no|without)[[:space:]-]+prefix/, "", s)
        if (s ~ /prefix/ && k ~ ("(^|[^A-Za-z])" uk "([^A-Za-z]|$)")) print $0
      }
    ' <<< "${_rows}")"
    assert_equal "${_bad}" ""
  done <<< "${_unbound}"
}

@test "README.adoc shortcut table bindings align with tmux.conf actions" {
  local _rows _reload _rename_sess _rename_win _new_sess _new_win _htop _keys
  _rows="$(_tmux_readme_shortcut_rows)"
  assert [ -n "${_rows}" ]

  _reload="$(_tmux_conf_key_for 'source-file')"
  _rename_sess="$(_tmux_conf_key_for 'rename-session')"
  _rename_win="$(_tmux_conf_key_for 'rename-window')"
  _new_sess="$(_tmux_conf_key_for 'new-session')"
  _new_win="$(_tmux_conf_key_for 'new-window')"
  _htop="$(_tmux_conf_key_for 'htop')"

  assert [ -n "${_reload}" ]
  assert [ -n "${_rename_sess}" ]
  assert [ -n "${_rename_win}" ]
  assert [ -n "${_new_sess}" ]
  assert [ -n "${_new_win}" ]
  assert [ -n "${_htop}" ]

  _keys="$(awk -F'\t' 'tolower($2) ~ /reload|source-file/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Fq "${_reload}" <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])r([^A-Za-z]|$)' <<< "${_keys}"
  assert_failure

  _keys="$(awk -F'\t' 'tolower($2) ~ /rename.*session/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq "(^|[^A-Za-z])${_rename_sess}([^A-Za-z]|$)" <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) ~ /rename.*window/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq "(^|[^A-Za-z])${_rename_win}([^A-Za-z]|$)" <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) ~ /new.*session/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq "(^|[^A-Za-z])${_new_sess}([^A-Za-z]|$)" <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) ~ /new.*window/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq "(^|[^A-Za-z])${_new_win}([^A-Za-z]|$)" <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) ~ /resize.*pane/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq '(Alt|M-)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])h([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])l([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])k([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])j([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run _tmux_shortcut_uses_prefix <<< "${_keys}"
  assert_failure

  _keys="$(awk -F'\t' 'tolower($2) !~ /swap/ && tolower($2) ~ /(switch|select|navigate|move|previous|next).*window|window.*(previous|next)/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq '(Ctrl|C-)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])h([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])l([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run _tmux_shortcut_uses_prefix <<< "${_keys}"
  assert_failure

  _keys="$(awk -F'\t' 'tolower($2) ~ /swap.*window/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run _tmux_shortcut_uses_prefix <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])h([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])l([^A-Za-z]|$)' <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) !~ /swap|resize/ && tolower($2) ~ /(switch|select|navigate|move|previous|next).*pane|pane.*(previous|next)/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run grep -Eq '(Ctrl|C-)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])j([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])k([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run _tmux_shortcut_uses_prefix <<< "${_keys}"
  assert_failure

  _keys="$(awk -F'\t' 'tolower($2) ~ /swap.*pane/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  assert [ -n "${_keys}" ]
  run _tmux_shortcut_uses_prefix <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])j([^A-Za-z]|$)' <<< "${_keys}"
  assert_success
  run grep -Eq '(^|[^A-Za-z])k([^A-Za-z]|$)' <<< "${_keys}"
  assert_success

  _keys="$(awk -F'\t' 'tolower($2) ~ /htop/ { k = $1; gsub(/kbd:/, "", k); print k }' <<< "${_rows}")"
  if [[ -n "${_keys}" ]]; then
    run grep -Eq "(^|[^A-Za-z0-9])${_htop}([^A-Za-z0-9]|$)" <<< "${_keys}"
    assert_success
    run _tmux_shortcut_uses_prefix <<< "${_keys}"
    assert_failure
  fi
}

_tmux_documentable_chords() {
  awk '
    function bare(s) {
      if (length(s) > 2 && s ~ /^["\047].*["\047]$/) return substr(s, 2, length(s) - 2)
      return s
    }
    BEGIN { bound["prefix\td"]; bound["prefix\tw"]; bound["prefix\tD"] }
    /^[[:space:]]*set(-option)?[[:space:]]+-g[[:space:]]+prefix[[:space:]]/ { bound["prefix-key\t" $4] }
    /^[[:space:]]*(un)?bind-key[[:space:]]/ {
      table = "prefix"
      for (i = 2; i < NF && $i ~ /^-./; i++) {
        if ($i == "-T") table = $(++i)
        else if ($i == "-N") i++
        else if ($i ~ /n/) table = "root"
      }
      if ($1 == "unbind-key") delete bound[table "\t" bare($i)]
      else bound[table "\t" bare($i)]
    }
    END { for (chord in bound) print chord }
  ' "${CONF}"
}

_tmux_readme_row_chords() {
  awk -F'\t' '
    function is_mod(s) { return tolower(s) ~ /^(prefix|ctrl|control|alt|meta)$/ }
    function add_mod(s) {
      s = tolower(s)
      if (s ~ /^c/) ctrl = "C-"
      else if (s != "prefix") alt = "M-"
    }
    function emit(key) {
      print table "\t" alt ctrl key "\t" $1 " => " $2
      seen++; ctrl = base_ctrl; alt = base_alt
    }
    function token(s, parts, count, j) {
      while (match(s, /^[A-Za-z]+[+-]./) && (is_mod(substr(s, 1, RLENGTH - 2)) || s ~ /^[CM]-/)) {
        add_mod(substr(s, 1, RLENGTH - 2))
        s = substr(s, RLENGTH)
      }
      if (is_mod(s)) { add_mod(s); return }
      count = (length(s) > 1) ? split(s, parts, "/") : 0
      if (count < 2) { emit(s); return }
      for (j = 1; j <= count; j++) emit(parts[j])
    }
    function gap(s) {
      if (s ~ />/) ctrl = alt = base_ctrl = base_alt = ""
      if (s ~ /</) { base_ctrl = ctrl; base_alt = alt }
    }
    {
      cell = $1; seen = 0; ctrl = alt = base_ctrl = base_alt = ""
      plain = tolower(cell); gsub(/(no|without)[[:space:]-]+prefix/, "", plain)
      table = (plain ~ /prefix/) ? "prefix" : "root"
      if (table == "root" && tolower($2) ~ /^[^a-z]*prefix([[:space:]]+key)?[^a-z]*$/) table = "prefix-key"
      while (match(cell, /kbd:\[[^]]*\]|`[^`]+`/)) {
        gap(substr(cell, 1, RSTART - 1))
        body = substr(cell, RSTART, RLENGTH); cell = substr(cell, RSTART + RLENGTH)
        sub(/^(kbd:\[|`)/, "", body); sub(/[]`]$/, "", body)
        n = split(body, word, /[[:space:],]+/)
        for (i = 1; i <= n; i++) if (word[i] != "" && (word[i] != "+" || i == n)) token(word[i])
      }
      if (!seen) print table "\t(no key)\t" $1 " => " $2
    }
  '
}

@test "README.adoc shortcut table rows all resolve to a tmux.conf or default binding" {
  local _rows _unresolved
  _rows="$(_tmux_readme_shortcut_rows)"
  assert [ -n "${_rows}" ]

  _unresolved="$(awk -F'\t' '
    NR == FNR { bound[$1 FS $2]; next }
    !(($1 FS $2) in bound) { print $1 " " $2 ": " $3 }
  ' <(_tmux_documentable_chords) <(_tmux_readme_row_chords <<< "${_rows}"))"
  assert_equal "${_unresolved}" ""
}
