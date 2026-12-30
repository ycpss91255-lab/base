#!/usr/bin/env bats
#
# why: Mirrors `lib/drift.sh`. `_check_setup_drift` no-op / silent /
# non-zero paths when the conf hash or GPU detection changes against a
# cached `.env`.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

# ════════════════════════════════════════════════════════════════════
# _check_setup_drift
# ════════════════════════════════════════════════════════════════════
@test "_check_setup_drift no-op when .env missing" {
  run _check_setup_drift "${TEMP_DIR}"
  assert_success
}

@test "_check_setup_drift silent when nothing changed" {
  # Prime .env by running a full setup cycle (write_env + _compute_conf_hash)
  local _h=""
  _compute_conf_hash "${TEMP_DIR}" _h
  write_env "${TEMP_DIR}/.env.generated" \
    "user" "group" "$(id -u)" "$(id -g)" \
    "x86_64" "hub" "false" \
    "img" "${TEMP_DIR}" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" "all" "gpu" \
    "false" "${_h}" ""
  # stub detect_gui/detect_gpu to match stored false
  detect_gui() { local -n _o=$1; _o="false"; }
  detect_gpu() { local -n _o=$1; _o="false"; }

  run _check_setup_drift "${TEMP_DIR}"
  assert_success
  refute_output --partial "WARNING"
}

@test "_check_setup_drift warns and reports drift when grep has no -P (base#1644)" {
  # A grep without PCRE (BSD, busybox) fails every `grep -oP` read; each read
  # ends in `|| true`, so every stored value came back empty, every
  # comparison was skipped and drift was never reported, with no output.
  # The host check must say so, and must not claim the state is in sync.
  local _h=""
  _compute_conf_hash "${TEMP_DIR}" _h
  write_env "${TEMP_DIR}/.env.generated" \
    "user" "group" "$(id -u)" "$(id -g)" \
    "x86_64" "hub" "false" \
    "img" "${TEMP_DIR}" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" "all" "gpu" \
    "false" "${_h}" ""
  detect_gui() { local -n _o=$1; _o="false"; }
  detect_gpu() { local -n _o=$1; _o="false"; }
  grep() {
    local _a
    for _a in "$@"; do
      if [[ "${_a}" == -*P* ]]; then
        echo "grep: invalid option -- 'P'" >&2
        return 2
      fi
    done
    command grep "$@"
  }

  run --separate-stderr _check_setup_drift "${TEMP_DIR}"
  assert_failure
  [[ "${stderr}" == *"grep -P"* ]] \
    || fail "no diagnostic naming grep -P on stderr: ${stderr}"
}

@test "_check_setup_drift stays silent with a grep that supports -P (base#1644)" {
  local _h=""
  _compute_conf_hash "${TEMP_DIR}" _h
  write_env "${TEMP_DIR}/.env.generated" \
    "user" "group" "$(id -u)" "$(id -g)" \
    "x86_64" "hub" "false" \
    "img" "${TEMP_DIR}" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" "all" "gpu" \
    "false" "${_h}" ""
  detect_gui() { local -n _o=$1; _o="false"; }
  detect_gpu() { local -n _o=$1; _o="false"; }

  run --separate-stderr _check_setup_drift "${TEMP_DIR}"
  assert_success
  [[ -z "${stderr}" ]] || fail "unexpected stderr: ${stderr}"
}

@test "_check_setup_drift returns non-zero when conf hash changes" {
  local _h_old=""
  _compute_conf_hash "${TEMP_DIR}" _h_old
  write_env "${TEMP_DIR}/.env.generated" \
    "user" "group" "$(id -u)" "$(id -g)" \
    "x86_64" "hub" "false" \
    "img" "${TEMP_DIR}" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" "all" "gpu" \
    "false" "${_h_old}" ""
  detect_gui() { local -n _o=$1; _o="false"; }
  detect_gpu() { local -n _o=$1; _o="false"; }

  # Drop in a new per-repo setup.toml → hash differs
  cat > "${TEMP_DIR}/setup.toml" <<'EOF'
[gpu]
mode = "off"
EOF

  run _check_setup_drift "${TEMP_DIR}"
  # Non-zero exit lets build.sh/run.sh trigger auto-regen (v0.9.5+).
  assert_failure
  assert_output --partial "drift detected"
  assert_output --partial "setup.toml modified"
}

@test "_check_setup_drift returns non-zero when GPU detection changes" {
  local _h=""
  _compute_conf_hash "${TEMP_DIR}" _h
  # Store with GPU=false
  write_env "${TEMP_DIR}/.env.generated" \
    "user" "group" "$(id -u)" "$(id -g)" \
    "x86_64" "hub" "false" \
    "img" "${TEMP_DIR}" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "host" "host" "private" "true" "all" "gpu" \
    "false" "${_h}" ""
  # Now detection says true
  detect_gui() { local -n _o=$1; _o="false"; }
  detect_gpu() { local -n _o=$1; _o="true"; }

  run _check_setup_drift "${TEMP_DIR}"
  assert_failure
  assert_output --partial "GPU detection changed"
}

_i3037_drift_repo() {
  local _dir="$1" _with_bak="${2:-1}" _tree _side _merge
  mkdir -p "${_dir}/.base"
  cp -a /source/. "${_dir}/.base/"
  rm -rf "${_dir}/.base/.git"
  cp "${_dir}/.base/dist/dockerfile/Dockerfile" "${_dir}/Dockerfile"
  git -C "${_dir}" init -q -b main
  git -C "${_dir}" config user.email t@t
  git -C "${_dir}" config user.name t
  git -C "${_dir}" add -A
  git -C "${_dir}" commit -q -m "chore: init"
  _tree="$(git -C "${_dir}" rev-parse 'HEAD^{tree}')"
  _side="$(git -C "${_dir}" commit-tree "${_tree}" -m $'Squashed .base\n\ngit-subtree-dir: .base')"
  _merge="$(git -C "${_dir}" commit-tree "${_tree}" -p HEAD -p "${_side}" -m 'chore: upgrade .base')"
  git -C "${_dir}" update-ref HEAD "${_merge}"
  printf '[network]\nipc = private\n' > "${_dir}/.setup.conf"
  printf '[resources]\nshm_size = 777m\n' > "${_dir}/.setup.conf.local"
  chmod 600 "${_dir}/.setup.conf" "${_dir}/.setup.conf.local"
  cp "${_dir}/.setup.conf" "${TEMP_DIR}/orig.conf"
  cp "${_dir}/.setup.conf.local" "${TEMP_DIR}/orig.local"
  if [[ "${_with_bak}" == "1" ]]; then
    printf '# OLD\n' > "${_dir}/.setup.conf.bak"
    printf '# OLD local\n' > "${_dir}/.setup.conf.local.bak"
    chmod 600 "${_dir}/.setup.conf.bak" "${_dir}/.setup.conf.local.bak"
  fi
  ( cd "${_dir}" && env _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh ) >/dev/null 2>&1
  assert [ -f "${_dir}/.setup.conf" ]
  assert [ -f "${_dir}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_dir}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_dir}/.setup.conf.local"
}

_i3037_check_locale_warn() {
  local _repo="$1" _lang="$2" _src="$3" _dst="$4" _key="$5" _line _norm
  local -n _seen_ref="$6"
  _line="$(grep -F "${_src}" <<< "${output}" | grep -F "${_dst}" | head -n 1 || true)"
  [[ -n "${_line}" ]] || fail "${_lang} missing warning naming ${_src} and ${_dst}: ${output}"
  _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
  [[ -z "${_seen_ref[${_key}:${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen_ref[${_key}:${_norm}]}: ${_norm}"
  _seen_ref[${_key}:${_norm}]="${_lang}"
}

@test "setup check-drift reports pending retirement when upgraded INI matches converted TOML (#3037)" {
  local _repo="${TEMP_DIR}/pending"
  _i3037_drift_repo "${_repo}" 1
  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

@test "setup apply retires deferred INI layers preserving prior backups, permissions, and deduplication (#3037)" {
  local _repo="${TEMP_DIR}/retire" _f
  _i3037_drift_repo "${_repo}" 1
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  assert_output --partial '.setup.conf.bak.1'
  assert_output --partial '.setup.conf.local.bak.1'
  refute [ -e "${_repo}/.setup.conf" ]
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf.bak .setup.conf.bak.1 .setup.conf.local.bak .setup.conf.local.bak.1; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done
  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_success
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  assert_equal "$(find "${_repo}" -maxdepth 1 -name '.setup.conf.bak*' | wc -l)" "2"
  assert_equal "$(find "${_repo}" -maxdepth 1 -name '.setup.conf.local.bak*' | wc -l)" "2"

  _repo="${TEMP_DIR}/dedup"
  _i3037_drift_repo "${_repo}" 0
  cp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak"
  chmod 600 "${_repo}/.setup.conf.bak"
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  refute [ -e "${_repo}/.setup.conf" ]
  assert_equal "$(find "${_repo}" -maxdepth 1 -name '.setup.conf.bak*' | wc -l)" "1"
}

@test "setup apply prints distinct localized backup restore commands when retiring deferred INI (#3037)" {
  local _repo _lang _line _norm
  local -A _seen=()
  for _lang in en zh-TW zh-CN ja; do
    _repo="${TEMP_DIR}/bak-${_lang}"
    _i3037_drift_repo "${_repo}" 1
    run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --lang "${_lang}"
    assert_success
    _line="$(grep -F '.setup.conf.bak.1' <<< "${output}" | grep -F 'cp -- ' | head -n 1 || true)"
    [[ -n "${_line}" ]] || fail "${_lang} missing restore command for .setup.conf.bak.1: ${output}"
    _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
    [[ -z "${_seen[${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[${_norm}]}: ${_norm}"
    _seen[${_norm}]="${_lang}"
  done
}

@test "setup apply and check-drift keep INI modified after upgrade and warn in four locales (#3037)" {
  export LOG_FORMAT=text
  local _repo="${TEMP_DIR}/modified" _lang
  local -A _seen=()
  _i3037_drift_repo "${_repo}" 0
  printf 'mode = bridge\n' >> "${_repo}/.setup.conf"
  printf '[resources]\nshm_size = 999m\n' > "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf" "${TEMP_DIR}/mod.conf"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/mod.local"
  for _lang in en zh-TW zh-CN ja; do
    run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --lang "${_lang}"
    assert_success
    refute_output --partial './.base/dist/script/base/init.sh'
    _i3037_check_locale_warn "${_repo}" "${_lang}" '.setup.conf' 'setup.toml' 'apply-conf' _seen
    _i3037_check_locale_warn "${_repo}" "${_lang}" '.setup.conf.local' 'setup.local.toml' 'apply-local' _seen
    cmp "${TEMP_DIR}/mod.conf" "${_repo}/.setup.conf"
    cmp "${TEMP_DIR}/mod.local" "${_repo}/.setup.conf.local"
    refute [ -e "${_repo}/.setup.conf.bak" ]
    refute [ -e "${_repo}/.setup.conf.local.bak" ]
    grep -Fq 'shm_size = "777m"' "${_repo}/setup.local.toml"
    run grep -Fq 'mode = "bridge"' "${_repo}/setup.toml"
    assert_failure
    run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}" --lang "${_lang}"
    assert_success
    refute_output --partial './.base/dist/script/base/init.sh'
    _i3037_check_locale_warn "${_repo}" "${_lang}" '.setup.conf' 'setup.toml' 'drift-conf' _seen
    _i3037_check_locale_warn "${_repo}" "${_lang}" '.setup.conf.local' 'setup.local.toml' 'drift-local' _seen
  done
}

@test "setup apply decides each INI layer on its own when only one was modified after upgrade (#3037)" {
  local _repo _kept _moved _target _orig
  while read -r _kept _target _moved _orig; do
    _repo="${TEMP_DIR}/mixed${_kept}"
    _i3037_drift_repo "${_repo}" 1
    printf '# edited after upgrade\n' >> "${_repo}/${_kept}"
    cp "${_repo}/${_kept}" "${TEMP_DIR}/kept"
    run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --lang en
    assert_success
    grep -F "${_kept}" <<< "${output}" | grep -Fq "${_target}"
    cmp "${TEMP_DIR}/kept" "${_repo}/${_kept}"
    refute [ -e "${_repo}/${_kept}.bak.1" ]
    refute [ -e "${_repo}/${_moved}" ]
    cmp "${TEMP_DIR}/${_orig}" "${_repo}/${_moved}.bak.1"
    assert_equal "$(stat -c %a "${_repo}/${_moved}.bak.1")" "600"
    run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}" --lang en
    assert_success
  done <<'EOF'
.setup.conf setup.toml .setup.conf.local orig.local
.setup.conf.local setup.local.toml .setup.conf orig.conf
EOF
}

@test "during INI and TOML coexistence build, run, and setup apply agree and preserve setup.toml edits (#3037)" {
  local _repo="${TEMP_DIR}/coexist" _verb
  _i3037_drift_repo "${_repo}" 1
  sed -i 's/ipc = "private"/ipc = "shareable"/' "${_repo}/setup.toml"
  tar -C "${_repo}" -cf "${TEMP_DIR}/coexist.tar" .
  for _verb in apply build run; do
    rm -rf "${_repo}"
    mkdir -p "${_repo}"
    tar -C "${_repo}" -xf "${TEMP_DIR}/coexist.tar"
    if [[ "${_verb}" == "apply" ]]; then
      run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
    else
      run bash -c "cd '${_repo}' && bash 'script/${_verb}.sh' --dry-run"
    fi
    assert_success
    grep -Fq 'ipc = "shareable"' "${_repo}/setup.toml"
    grep -Fx 'IPC_MODE=shareable' "${_repo}/.env.generated"
    grep -qE 'shm_size:.*777m' "${_repo}/compose.yaml"
    refute [ -e "${_repo}/.setup.conf" ]
    refute [ -e "${_repo}/.setup.conf.local" ]
    cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
    cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
    assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
    assert_equal "$(stat -c %a "${_repo}/.setup.conf.bak.1")" "600"
    grep -v '^# Auto-generated' "${_repo}/compose.yaml" > "${TEMP_DIR}/compose.${_verb}"
    grep -vE '^(# Auto-generated|SETUP_TIMESTAMP=)' "${_repo}/.env.generated" > "${TEMP_DIR}/env.${_verb}"
  done
  cmp "${TEMP_DIR}/compose.apply" "${TEMP_DIR}/compose.build"
  cmp "${TEMP_DIR}/compose.apply" "${TEMP_DIR}/compose.run"
  cmp "${TEMP_DIR}/env.apply" "${TEMP_DIR}/env.build"
  cmp "${TEMP_DIR}/env.apply" "${TEMP_DIR}/env.run"
}

@test "setup apply keeps deferred INI files and exits non-zero when backup destination is unusable (#3037)" {
  local _repo="${TEMP_DIR}/unusable-bak"
  _i3037_drift_repo "${_repo}" 0
  mkdir "${_repo}/.setup.conf.bak" "${_repo}/.setup.conf.local.bak"
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_failure
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf")" "600"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
  assert_equal "$(ls -A "${_repo}/.setup.conf.bak")" ""
  assert_equal "$(ls -A "${_repo}/.setup.conf.local.bak")" ""
}

@test "setup apply --output keeps deferred INI files and backups untouched until plain apply (#3037)" {
  local _repo="${TEMP_DIR}/out-repo" _out="${TEMP_DIR}/out-dir" _f
  _i3037_drift_repo "${_repo}" 1
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --output "${_out}"
  assert_success
  assert [ -f "${_out}/.env.generated" ]
  assert [ -f "${_out}/compose.yaml" ]
  grep -Fx 'IPC_MODE=private' "${_out}/.env.generated"
  grep -qE 'shm_size:.*777m' "${_out}/compose.yaml"
  assert_equal "$(cd "${_repo}" && printf '%s\n' .setup.conf* | LC_ALL=C sort)" $'.setup.conf\n.setup.conf.bak\n.setup.conf.local\n.setup.conf.local.bak'
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf .setup.conf.local .setup.conf.bak .setup.conf.local.bak; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  refute [ -e "${_repo}/.setup.conf" ]
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf.bak .setup.conf.bak.1 .setup.conf.local.bak .setup.conf.local.bak.1; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done
  assert_equal "$(find "${_repo}" -maxdepth 1 -name '.setup.conf.bak*' | wc -l)" "2"
  assert_equal "$(find "${_repo}" -maxdepth 1 -name '.setup.conf.local.bak*' | wc -l)" "2"
}

@test "setup check-drift names pending INI source and target and still reports other drift (#3037)" {
  local _repo="${TEMP_DIR}/pending-and-drift" _line
  _i3037_drift_repo "${_repo}" 1
  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  _line="$(grep -F '.setup.conf' <<< "${output}" | grep -vF '.setup.conf.local' | grep -F 'setup.toml' | head -n 1 || true)"
  [[ -n "${_line}" ]] || fail "missing pending notice for .setup.conf -> setup.toml: ${output}"
  _line="$(grep -F '.setup.conf.local' <<< "${output}" | grep -F 'setup.local.toml' | head -n 1 || true)"
  [[ -n "${_line}" ]] || fail "missing pending notice for .setup.conf.local -> setup.local.toml: ${output}"
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  sed -i 's/ipc = "private"/ipc = "shareable"/' "${_repo}/setup.toml"
  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  _line="$(grep -F '.setup.conf' <<< "${output}" | grep -vF '.setup.conf.local' | grep -F 'setup.toml' | head -n 1 || true)"
  [[ -n "${_line}" ]] || fail "missing pending notice for .setup.conf -> setup.toml with other drift: ${output}"
  _line="$(grep -F '.setup.conf.local' <<< "${output}" | grep -F 'setup.local.toml' | head -n 1 || true)"
  [[ -n "${_line}" ]] || fail "missing pending notice for .setup.conf.local -> setup.local.toml with other drift: ${output}"
  assert_output --partial 'drift detected'
  assert_output --partial 'setup.toml modified'
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

@test "setup check-drift prints distinct localized pending INI notices in four locales (#3037)" {
  local _repo="${TEMP_DIR}/pending-locales" _lang _src _dst _line _norm
  local -A _seen=()
  _i3037_drift_repo "${_repo}" 1
  for _lang in en zh-TW zh-CN ja; do
    run env LOG_FORMAT=text bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}" --lang "${_lang}"
    assert_failure
    while read -r _src _dst; do
      _line="$(grep -F "${_src}" <<< "${output}" | grep -F "${_dst}" | head -n 1 || true)"
      [[ -n "${_line}" ]] || fail "${_lang} missing pending notice naming ${_src} and ${_dst}: ${output}"
      _norm="$(_i3037_norm_log_line "${_line}" "${_repo}")"
      [[ -z "${_seen[${_norm}]:-}" ]] || fail "${_lang} repeats ${_seen[${_norm}]}: ${_norm}"
      _seen[${_norm}]="${_lang}"
    done <<< $'.setup.conf setup.toml\n.setup.conf.local setup.local.toml'
    cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
    cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  done
}

@test "setup check-drift aborts non-zero on internal hash or uid errors instead of suppressing errexit (#3037)" {
  local _repo="${TEMP_DIR}/err-drift" _mock="${TEMP_DIR}/err-mock"
  mkdir -p "${_repo}/.base" "${_mock}"
  cp -a /source/. "${_repo}/.base/"
  rm -rf "${_repo}/.base/.git"
  cp "${_repo}/.base/dist/dockerfile/Dockerfile" "${_repo}/Dockerfile"
  git -C "${_repo}" init -q -b main
  git -C "${_repo}" config user.email t@t
  git -C "${_repo}" config user.name t
  git -C "${_repo}" add -A
  git -C "${_repo}" commit -q -m "chore: init"
  ( cd "${_repo}" && bash .base/dist/script/base/init.sh ) >/dev/null 2>&1
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_success
  cp "${_repo}/.env.generated" "${TEMP_DIR}/full.env"

  printf '#!/bin/sh\nexit 42\n' > "${_mock}/sha256sum"
  chmod +x "${_mock}/sha256sum"
  grep -vE '^SETUP_(CONF|DOCKERFILE)_HASH=' "${TEMP_DIR}/full.env" > "${_repo}/.env.generated"
  run env PATH="${_mock}:${PATH}" bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  refute_output --partial "drift detected"

  cp "${TEMP_DIR}/full.env" "${_repo}/.env.generated"
  run env PATH="${_mock}:${PATH}" bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  refute_output --partial "drift detected"
  rm -f "${_mock}/sha256sum"

  printf '#!/bin/sh\nexit 42\n' > "${_mock}/id"
  chmod +x "${_mock}/id"
  grep -v '^USER_UID=' "${TEMP_DIR}/full.env" > "${_repo}/.env.generated"
  run env PATH="${_mock}:${PATH}" bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  refute_output --partial "drift detected"

  cp "${TEMP_DIR}/full.env" "${_repo}/.env.generated"
  run env PATH="${_mock}:${PATH}" bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  refute_output --partial "drift detected"
}

@test "setup apply and check-drift fail with reason and keep INI files when git index is unreadable (#3037)" {
  local _repo="${TEMP_DIR}/corrupt-index"
  _i3037_drift_repo "${_repo}" 1
  git -C "${_repo}" add -f .setup.conf
  printf 'not-a-git-index\n' > "${_repo}/.git/index"

  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_failure
  assert_output --regexp 'fatal: .*index file '
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf")" "600"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]

  run bash "${_repo}/script/setup.sh" check-drift --base-path "${_repo}"
  assert_failure
  assert_output --regexp 'fatal: .*index file '
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.bak.1" ]
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
}

@test "setup apply --local-conf retires shared INI while leaving default local INI untouched and silent until plain apply (#3037)" {
  local _repo="${TEMP_DIR}/local-conf-repo" _alt="${TEMP_DIR}/alt.toml" _f
  printf '[resources]\nshm_size = "512m"\n' > "${_alt}"
  _i3037_drift_repo "${_repo}" 1
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --local-conf "${_alt}"
  assert_success
  grep -Fx 'IPC_MODE=private' "${_repo}/.env.generated"
  grep -qE 'shm_size:.*512m' "${_repo}/compose.yaml"
  refute [ -e "${_repo}/.setup.conf" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.bak")" '# OLD'
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.bak.1")" "600"
  assert [ -f "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
  assert_equal "$(stat -c %a "${_repo}/.setup.conf.local")" "600"
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  refute_output --partial '.setup.conf.local'
  refute_output --partial 'setup.local.toml'

  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}"
  assert_success
  grep -qE 'shm_size:.*777m' "${_repo}/compose.yaml"
  refute [ -e "${_repo}/.setup.conf.local" ]
  cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local.bak.1"
  assert_equal "$(cat "${_repo}/.setup.conf.local.bak")" '# OLD local'
  for _f in .setup.conf.bak .setup.conf.bak.1 .setup.conf.local.bak .setup.conf.local.bak.1; do
    assert_equal "$(stat -c %a "${_repo}/${_f}")" "600"
  done

  _repo="${TEMP_DIR}/local-conf-mod"
  _i3037_drift_repo "${_repo}" 1
  printf '[resources]\nshm_size = 999m\n' > "${_repo}/.setup.conf.local"
  cp "${_repo}/.setup.conf.local" "${TEMP_DIR}/mod.local"
  run bash "${_repo}/script/setup.sh" apply --base-path "${_repo}" --local-conf "${_alt}"
  assert_success
  refute [ -e "${_repo}/.setup.conf" ]
  cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf.bak.1"
  cmp "${TEMP_DIR}/mod.local" "${_repo}/.setup.conf.local"
  refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  refute_output --partial '.setup.conf.local'
  refute_output --partial 'setup.local.toml'
}

@test "setup check-drift and apply print the git error itself when the git index is corrupt (#3037)" {
  local _repo="${TEMP_DIR}/git-error-shown" _cmd
  _i3037_drift_repo "${_repo}" 1
  git -C "${_repo}" add -f .setup.conf
  printf 'not-a-git-index\n' > "${_repo}/.git/index"
  for _cmd in check-drift apply; do
    run bash "${_repo}/script/setup.sh" "${_cmd}" --base-path "${_repo}"
    assert_failure
    assert_output --regexp 'fatal: .*index file '
    cmp "${TEMP_DIR}/orig.conf" "${_repo}/.setup.conf"
    cmp "${TEMP_DIR}/orig.local" "${_repo}/.setup.conf.local"
    refute [ -e "${_repo}/.setup.conf.bak.1" ]
    refute [ -e "${_repo}/.setup.conf.local.bak.1" ]
  done
}

_i3037_unrecorded_pair() {
  local _dir="$1" _ipc="$2" _toml="$3" _verb
  rm -f "$_dir/.env.generated" "$_dir/setup.toml"
  printf '[network]\nipc = %s\n' "$_ipc" > "$_dir/.setup.conf"
  cp "$_dir/.setup.conf" "$TEMP_DIR/input"
  if [[ $_toml != absent ]]; then
    printf '[network]\nipc = "%s"\n' "$_toml" > "$_dir/setup.toml"
    cp "$_dir/setup.toml" "$TEMP_DIR/active"
  fi
  for _verb in check-drift apply check-drift; do
    run bash "$_repo/script/setup.sh" "$_verb" --base-path "$_dir"
    assert_success
    _i2923_team_warning
    refute [ -e "$TEMP_DIR/tracking" ]
    cmp "$TEMP_DIR/input" "$_dir/.setup.conf"
    refute [ -e "$_dir/.setup.conf.bak" ]
    if [[ $_toml != absent ]]; then
      cmp "$TEMP_DIR/active" "$_dir/setup.toml"
    elif [[ $_verb == apply ]]; then
      assert [ -f "$_dir/setup.toml" ]
    fi
  done
}

_i3037_unrecorded_dirs() {
  local _repo="$TEMP_DIR/source" _dir _ipc _toml _fail
  _i3037_drift_repo "$_repo" 0
  git init -q "$TEMP_DIR/tree"
  export REAL_GIT="$(command -v git)" TRACE_FILE="$TEMP_DIR/tracking"
  cat > "$MOCK_DIR/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" --error-unmatch "* && " $* " == *" .setup.conf "* ]]; then
  touch "$TRACE_FILE"
  if [[ $FAIL_TRACKING == yes ]]; then exit 128; fi
fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$MOCK_DIR/git"
  for _dir in "$1" "$1/sub"; do
    mkdir -p "$_dir"
    cp "$_repo/Dockerfile" "$_dir/"
    for _fail in no yes; do
      export FAIL_TRACKING="$_fail"
      for _ipc in private host; do
        for _toml in private host absent; do
          _i3037_unrecorded_pair "$_dir" "$_ipc" "$_toml"
        done
      done
    done
  done
}

@test "setup skips tracking but warns without conversion records outside Git (#3037)" {
  _i3037_unrecorded_dirs "$TEMP_DIR/out"
}

@test "setup skips tracking but warns without conversion records inside Git (#3037)" {
  _i3037_unrecorded_dirs "$TEMP_DIR/tree"
}

@test "setup apply in a child leaves matching INI and the parent conversion pending (#3037)" {
  local _repo="$TEMP_DIR/root" _dir="$TEMP_DIR/root/child" _verb
  _i3037_drift_repo "$_repo" 0
  mkdir "$_dir"
  cp "$_repo/Dockerfile" "$_repo"/setup*.toml "$_repo"/.setup.conf* "$_dir/"
  for _verb in apply check-drift; do
    run bash "$_repo/script/setup.sh" "$_verb" --base-path "$_dir"
    assert_success
    cmp "$TEMP_DIR/orig.conf" "$_dir/.setup.conf"
    cmp "$TEMP_DIR/orig.local" "$_dir/.setup.conf.local"
    refute [ -e "$_dir/.setup.conf.bak" ]
    refute [ -e "$_dir/.setup.conf.local.bak" ]
    _i2923_team_warning
  done
  run bash "$_repo/script/setup.sh" check-drift --base-path "$_repo"
  assert_failure 1
  assert_output --partial '.setup.conf.local'
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo"
  assert_success
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf.bak"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local.bak"
}

@test "setup reports conversion path failure without consuming either INI (#3037)" {
  local _repo="$TEMP_DIR/path" _verb
  _i3037_drift_repo "$_repo" 0
  export REAL_GIT="$(command -v git)"
  cat > "$MOCK_DIR/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" --git-path "* ]]; then
  echo 'fatal: conversion path unavailable' >&2
  exit 128
fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$MOCK_DIR/git"
  for _verb in check-drift apply; do
    run bash "$_repo/script/setup.sh" "$_verb" --base-path "$_repo"
    assert_failure
    assert_output --partial 'conversion path unavailable'
    cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf"
    cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local"
    refute [ -e "$_repo/.setup.conf.bak" ]
    refute [ -e "$_repo/.setup.conf.local.bak" ]
  done
}

_i3037_mock_tracking() {
  export REAL_GIT="$(command -v git)" TRACE_FILE="$TEMP_DIR/tracking" FAIL_TRACKING=no
  cat > "$MOCK_DIR/git" <<'EOF'
#!/bin/bash
if [[ " $* " == *" --error-unmatch "* && " $* " == *" .setup.conf "* ]]; then
  touch "$TRACE_FILE"
  if [[ $FAIL_TRACKING == yes ]]; then exit 128; fi
fi
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$MOCK_DIR/git"
}

@test "setup checks tracking only for the INI layer that has a conversion record (#3037)" {
  local _repo="$TEMP_DIR/one-record" _alt="$TEMP_DIR/alt.toml"
  _i3037_drift_repo "$_repo" 0
  printf '[resources]\nshm_size = "512m"\n' > "$_alt"
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo" --local-conf "$_alt"
  assert_success
  refute [ -e "$_repo/.setup.conf" ]
  cp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf"
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo" --local-conf "$_alt"
  assert_success
  _i2923_team_warning
  _i3037_mock_tracking
  FAIL_TRACKING=yes
  run bash "$_repo/script/setup.sh" check-drift --base-path "$_repo" --lang en
  assert_failure 1
  assert_output --partial '.setup.conf.local'
  _i2923_warning_line
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo" --lang en
  assert_success
  refute [ -e "$TRACE_FILE" ]
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf"
  refute [ -e "$_repo/.setup.conf.local" ]
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local.bak"
}

@test "setup outside Git keeps both INI layers without printing any Git error (#3037)" {
  local _dir="$TEMP_DIR/outside" _verb
  mkdir "$_dir"
  cp /source/dist/dockerfile/Dockerfile "$_dir/"
  printf '[network]\nipc = private\n' > "$_dir/.setup.conf"
  printf '[resources]\nshm_size = 777m\n' > "$_dir/.setup.conf.local"
  printf '[network]\nipc = "private"\n' > "$_dir/setup.toml"
  printf '[resources]\nshm_size = "777m"\n' > "$_dir/setup.local.toml"
  cp -a "$_dir" "$TEMP_DIR/before"
  for _verb in check-drift apply check-drift; do
    run bash /source/dist/script/docker/wrapper/setup.sh "$_verb" --base-path "$_dir"
    assert_success
    refute_output --partial 'fatal:'
    _i2923_team_warning
    cmp "$TEMP_DIR/before/.setup.conf" "$_dir/.setup.conf"
    cmp "$TEMP_DIR/before/.setup.conf.local" "$_dir/.setup.conf.local"
    refute [ -e "$_dir/.setup.conf.bak" ]
    refute [ -e "$_dir/.setup.conf.local.bak" ]
  done
}

@test "setup in a child ignores the parent conversion for every INI, TOML, and tracking state (#3037)" {
  local _repo="$TEMP_DIR/parent" _dir="$TEMP_DIR/parent/child" _ipc _toml _fail
  _i3037_drift_repo "$_repo" 0
  mkdir "$_dir"
  cp "$_repo/Dockerfile" "$_dir/"
  _i3037_mock_tracking
  for _fail in no yes; do
    FAIL_TRACKING="$_fail"
    for _ipc in private host; do
      for _toml in private host absent; do
        _i3037_unrecorded_pair "$_dir" "$_ipc" "$_toml"
      done
    done
  done
  rm "$MOCK_DIR/git"
  ln -s "$_repo" "$TEMP_DIR/link"
  run bash "$_repo/script/setup.sh" apply --base-path "$TEMP_DIR/link"
  assert_success
  refute [ -e "$_repo/.setup.conf" ]
  refute [ -e "$_repo/.setup.conf.local" ]
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf.bak"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local.bak"
}

@test "setup keeps recorded INI content when the converted TOML was deleted (#3037)" {
  local _repo="$TEMP_DIR/no-toml" _fail _ipc
  _i3037_drift_repo "$_repo" 0
  _i3037_mock_tracking
  rm -f "$_repo/setup.toml" "$_repo/setup.local.toml" "$_repo/.env.generated"
  for _ipc in host private; do
    printf '[network]\nipc = %s\n' "$_ipc" > "$_repo/.setup.conf"
    cp "$_repo/.setup.conf" "$TEMP_DIR/input"
    for _fail in no yes; do
      FAIL_TRACKING="$_fail"
      run bash "$_repo/script/setup.sh" check-drift --base-path "$_repo"
      assert_success
      _i2923_team_warning
      refute [ -e "$TRACE_FILE" ]
      cmp "$TEMP_DIR/input" "$_repo/.setup.conf"
      cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local"
    done
  done
  printf '[network]\nipc = host\n' > "$_repo/.setup.conf"
  cp "$_repo/.setup.conf" "$TEMP_DIR/input"
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo"
  assert_failure
  cmp "$TEMP_DIR/input" "$_repo/.setup.conf"
  FAIL_TRACKING=no
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo"
  assert_success
  assert [ -f "$_repo/setup.toml" ]
  cmp "$TEMP_DIR/input" "$_repo/.setup.conf"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local"
  refute [ -e "$_repo/.setup.conf.bak" ]
}

@test "upgrade init in a child records its own conversion and both directories retire their INI (#3037)" {
  local _repo="$TEMP_DIR/both" _dir="$TEMP_DIR/both/child"
  _i3037_drift_repo "$_repo" 0
  mkdir "$_dir"
  cp -a "$_repo/.base" "$_dir/.base"
  cp "$_repo/Dockerfile" "$_dir/"
  printf '[network]\nipc = host\n' > "$_dir/.setup.conf"
  cp "$_dir/.setup.conf" "$TEMP_DIR/child.conf"
  cd "$_dir"
  run env _WRAPPER_VERB=upgrade bash .base/dist/script/base/init.sh
  assert_success
  cmp "$TEMP_DIR/child.conf" "$_dir/.setup.conf"
  run bash "$_dir/script/setup.sh" apply --base-path "$_dir"
  assert_success
  refute [ -e "$_dir/.setup.conf" ]
  cmp "$TEMP_DIR/child.conf" "$_dir/.setup.conf.bak"
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local"
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo"
  assert_success
  refute [ -e "$_repo/.setup.conf" ]
  refute [ -e "$_repo/.setup.conf.local" ]
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf.bak"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local.bak"
}

@test "setup reads a gitfile without a trailing newline and retires only recorded INI (#3037)" {
  local _repo="$TEMP_DIR/source" _dir="$TEMP_DIR/unrecorded"
  _i3037_drift_repo "$_repo" 0
  git init -q --separate-git-dir="$TEMP_DIR/meta" "$_dir"
  printf 'gitdir: %s' "$TEMP_DIR/meta" > "$_dir/.git"
  cp "$_repo/Dockerfile" "$_dir/"
  _i3037_unrecorded_pair "$_dir" private host

  mv "$_repo/.git" "$TEMP_DIR/recorded"
  printf 'gitdir: %s' "$TEMP_DIR/recorded" > "$_repo/.git"
  run bash "$_repo/script/setup.sh" apply --base-path "$_repo"
  assert_success
  refute [ -e "$_repo/.setup.conf" ]
  refute [ -e "$_repo/.setup.conf.local" ]
  cmp "$TEMP_DIR/orig.conf" "$_repo/.setup.conf.bak"
  cmp "$TEMP_DIR/orig.local" "$_repo/.setup.conf.local.bak"
}

@test "setup preserves unrecorded INI with an empty gitfile (#3037)" {
  local _repo="$TEMP_DIR/source" _dir="$TEMP_DIR/unrecorded"
  _i3037_drift_repo "$_repo" 0
  mkdir "$_dir"
  : > "$_dir/.git"
  cp "$_repo/Dockerfile" "$_dir/"
  _i3037_unrecorded_pair "$_dir" private host
}

@test "setup does not suggest team conversion for a local INI alone (#2923)" {
  local _dir="$TEMP_DIR/local-only" _verb
  mkdir "$_dir"
  cp /source/dist/dockerfile/Dockerfile "$_dir/"
  printf '[resources]\nshm_size = 777m\n' > "$_dir/.setup.conf.local"
  for _verb in check-drift apply check-drift; do
    run env LOG_FORMAT=text bash /source/dist/script/docker/wrapper/setup.sh "$_verb" --base-path "$_dir"
    assert_success
    refute_output --partial '.setup.conf'
    refute_output --partial './.base/dist/script/base/init.sh'
  done
}

_i2923_warning_line() {
  assert_line --regexp 'WARN.*\.setup\.conf([^.]|$).*\./\.base/dist/script/base/init\.sh'
}

_i2923_team_warning() {
  _i2923_warning_line
  refute_output --partial '.setup.conf.local'
}

_i2923_repo() {
  mkdir -p "$1/.base"
  cp -a /source/. "$1/.base/"
  rm -rf "$1/.base/.git"
  cp "$1/.base/dist/dockerfile/Dockerfile" "$1/"
  git init -q "$1"
  cd "$1" || return 1
  printf '[network]\nipc = private\n[resources]\nshm_size = 72923m\n' > .setup.conf
  cp .setup.conf "$TEMP_DIR/input"
  export LOG_FORMAT=text
}

_i2923_english_warning() {
  _i2923_team_warning
  local _warning
  _warning="$(grep -F './.base/dist/script/base/init.sh' <<< "$output")"
  [[ $_warning =~ (not.*converted|unconverted) ]]
  [[ $_warning =~ (inactive|not.*(active|used|effect|applied)|isn.t|ignored) ]]
  local _active="${_warning%%[Ii]f *}"
  [[ $_active =~ $1 ]]
  [[ $_warning =~ rename.*\./\.base/dist/script/base/init\.sh.*move.*\.setup\.conf ]]
  [[ $_warning =~ (if|when).*setup\.toml.*exist ]]
  refute_output --partial '72923m'
  cmp "$TEMP_DIR/input" .setup.conf
  refute [ -e .setup.conf.bak ]
}

@test "setup warns on every check and apply as defaults give way to setup.toml (#2923)" {
  local _verb _source='template defaults'
  _i2923_repo "$TEMP_DIR/team"
  for _verb in check-drift apply check-drift apply; do
    run bash .base/dist/script/docker/wrapper/setup.sh "$_verb" --base-path "$PWD" --lang en
    assert_success
    _i2923_english_warning "$_source"
    if [[ $_verb == apply ]]; then
      grep -Fx 'IPC_MODE=host' .env.generated
      _source='(using|active|effect|source).*setup\.toml'
    fi
  done
}

@test "setup localizes the unconverted team warning in four languages (#2923)" {
  local _lang _warning
  local -A _seen=()
  _i2923_repo "$TEMP_DIR/locales"
  for _lang in en zh-TW zh-CN ja; do
    run bash .base/dist/script/docker/wrapper/setup.sh check-drift --base-path "$PWD" --lang "$_lang"
    assert_success
    _i2923_team_warning
    refute_output --partial '72923m'
    _warning="$(grep -F './.base/dist/script/base/init.sh' <<< "$output")"
    _warning="$(_i3037_norm_log_line "$_warning" "$PWD")"
    _seen["$_warning"]=1
  done
  assert_equal "${#_seen[@]}" 4
}

@test "setup stops warning after the suggested rename and init restore team settings (#2923)" {
  _i2923_repo "$TEMP_DIR/recover"
  run bash .base/dist/script/docker/wrapper/setup.sh apply --base-path "$PWD" --lang en
  assert_success
  local _before="$output"
  mv setup.toml setup.toml.saved
  ./.base/dist/script/base/init.sh
  run bash script/setup.sh apply --base-path "$PWD"
  assert_success
  refute_output --partial './.base/dist/script/base/init.sh'
  grep -Fx 'IPC_MODE=private' .env.generated
  grep -qE 'shm_size:.*72923m' compose.yaml
  [[ $_before == *'./.base/dist/script/base/init.sh'* ]]
}

_i2923_dry_run() {
  local _repo="$TEMP_DIR/ready" _files=(.env .env.generated compose.yaml) _before
  _i2923_repo "$_repo"
  mv .setup.conf "$TEMP_DIR/pending"
  ./.base/dist/script/base/init.sh
  mv "$TEMP_DIR/pending" .setup.conf
  bash script/build.sh --dry-run
  _before="$(stat -c '%i %y' "${_files[@]}")"
  run bash "script/$1.sh" --dry-run
  assert_success
  assert_equal "$(stat -c '%i %y' "${_files[@]}")" "$_before"
  _i2923_english_warning '(using|active|effect|source).*setup\.toml'
}

@test "build dry-run warns again without regenerating unchanged settings (#2923)" {
  _i2923_dry_run build
}

@test "run dry-run warns without regenerating unchanged settings (#2923)" {
  _i2923_dry_run run
}

_i2923_run_setup() {
  run bash /source/dist/script/docker/wrapper/setup.sh "$1" --base-path "$PWD" --lang "${2:-en}"
  assert_success
  _notice="$(grep -F './.base/dist/script/base/init.sh' <<< "$output" || true)"
}

_i2923_bare_dir() {
  mkdir "$1"
  cd "$1" || return 1
  cp /source/dist/dockerfile/Dockerfile .
}

@test "setup names the active source in four languages before and after setup.toml exists (#2923)" {
  local _lang _state _notice _norm
  local -A _notices=() _seen=()
  local -A _defaults=([en]='template defaults' [zh-TW]='(模板|範本).*預設' [zh-CN]='模板.*默认' [ja]='テンプレート.*(デフォルト|既定)')
  _i2923_bare_dir "$TEMP_DIR/states"
  printf '[network]\nipc = private\n' > .setup.conf
  for _state in absent present; do
    for _lang in en zh-TW zh-CN ja; do
      _i2923_run_setup check-drift "$_lang"
      _notices["$_state:$_lang"]="$_notice"
    done
    [[ $_state == present ]] || _i2923_run_setup apply
  done
  assert [ -f setup.toml ]
  for _lang in en zh-TW zh-CN ja; do
    [[ ${_notices["absent:$_lang"]} =~ ${_defaults[$_lang]} ]] || fail "$_lang does not name the defaults"
    for _state in absent present; do
      [[ ${_notices["$_state:$_lang"]} == *setup.toml* ]] || fail "$_state $_lang does not name setup.toml"
      _norm="$(_i3037_norm_log_line "${_notices["$_state:$_lang"]}" "$PWD")"
      _seen["$_norm"]=1
    done
  done
  assert_equal "${#_seen[@]}" 8
}

@test "setup names template defaults when a recorded setup.toml was deleted (#2923)" {
  local _repo="$TEMP_DIR/recorded" _verb _notice _missing=''
  _i3037_drift_repo "$_repo" 0
  cd "$_repo"
  printf '[network]\nipc = host\n' > .setup.conf
  cp .setup.conf "$TEMP_DIR/input"
  rm -f setup.toml setup.local.toml .env.generated
  for _verb in check-drift apply; do
    _i2923_run_setup "$_verb"
    [[ ${_notice%%[Ii]f *} == *'template defaults'* ]] || _missing+=" $_verb"
  done
  assert [ -f setup.toml ]
  _i2923_run_setup check-drift
  assert_equal "$_notice" ''
  assert_output --partial 'Kept .setup.conf.'
  cmp "$TEMP_DIR/input" .setup.conf
  assert_equal "$_missing" ''
}

@test "setup warns about the team INI next to a setup.toml without sections (#2923)" {
  local _notice
  _i2923_bare_dir "$TEMP_DIR/empty-toml"
  printf '[network]\nipc = private\n' > .setup.conf
  : > setup.toml
  _i2923_run_setup check-drift
  assert_output --partial 'per-repo setup.toml has no section overrides'
  [[ ${_notice%%[Ii]f *} == *setup.toml* ]]
}

@test "setup warns for a team INI that is empty or cannot be converted without printing it (#2923)" {
  local _content _verb _notice _missing='' _n=0
  for _content in '' 'not an ini canary2923' $'[environment]\nenv_1 = A=canary2923\nenv_1 = B=canary2923'; do
    _n=$((_n + 1))
    _i2923_bare_dir "$TEMP_DIR/content-$_n"
    printf '%s' "$_content" > .setup.conf
    cp .setup.conf "$TEMP_DIR/input"
    for _verb in check-drift apply check-drift; do
      _i2923_run_setup "$_verb"
      refute_output --partial 'canary2923'
      cmp "$TEMP_DIR/input" .setup.conf
      refute [ -e .setup.conf.bak ]
      [[ $_notice == *WARN*.setup.conf* ]] || _missing+=" $_n:$_verb"
    done
  done
  assert_equal "$_missing" ''
}

@test "setup logs setup_conf_unconverted with the file and its active source as fields (#2923)" {
  local _verb _absent _present _notice
  local _file='":"([^"]*/)?\.setup\.conf"' _toml='":"([^"]*/)?setup\.toml"'
  export LOG_FORMAT=json
  _i2923_bare_dir "$TEMP_DIR/event"
  printf '[network]\nipc = private\n' > .setup.conf
  _i2923_run_setup apply
  _absent="$(grep -F '"body":"setup_conf_unconverted"' <<< "$output" || true)"
  _i2923_run_setup check-drift
  _present="$(grep -F '"body":"setup_conf_unconverted"' <<< "$output" || true)"
  [[ $_absent == *'"severity_text":"WARN"'* && $_present == *'"severity_text":"WARN"'* ]]
  [[ $_absent =~ $_file ]]
  [[ $_present =~ $_file ]]
  [[ ! $_absent =~ $_toml ]]
  [[ $_present =~ $_toml ]]
}

@test "setup keeps setup.toml and stops warning once the team INI is moved away (#2923)" {
  local _before _verb _notice
  _i2923_bare_dir "$TEMP_DIR/keep-toml"
  printf '[network]\nipc = private\n' > .setup.conf
  printf '[network]\nipc = "shareable"\n' > setup.toml
  cp setup.toml "$TEMP_DIR/active"
  _i2923_run_setup apply
  _before="$_notice"
  mv .setup.conf "$TEMP_DIR/moved"
  for _verb in check-drift apply; do
    _i2923_run_setup "$_verb"
    refute_output --partial '.setup.conf'
  done
  cmp "$TEMP_DIR/active" setup.toml
  grep -Fx 'IPC_MODE=shareable' .env.generated
  [[ $_before == *.setup.conf* ]]
}
