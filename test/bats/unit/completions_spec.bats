#!/usr/bin/env bats
#
# Unit tests for the opt-in shell tab-completion installer
# dist/script/base/completions.sh (ADR-00000011).
#
# Reached as `just base completions install|uninstall [--shell ...]`, it writes
# the DYNAMIC `just` completion loader into each shell's standard auto-load
# directory and never edits a shell rc. The tests sandbox HOME + the XDG dirs
# to a temp tree and stub `just` on PATH so `JUST_COMPLETE=<shell> just` emits
# a recognisable per-shell marker; they assert the written file contents,
# idempotency, the zsh fpath hint, default-shell detection, and uninstall.
#
# why: Unit tests for the opt-in shell tab-completion installer
# `dist/script/base/completions.sh` (#653, ADR-00000011), reached as `just
# base completions install|uninstall [--shell ...]`. Sandboxes HOME + the
# XDG dirs to a temp tree and stubs `just` on PATH so `JUST_COMPLETE=<shell>
# just` emits a per-shell marker; asserts the DYNAMIC loader is written to
# each shell's standard auto-load dir (no rc edits), idempotency, the zsh
# fpath hint, default `$SHELL` detection, and uninstall.

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  COMPLETIONS="/source/dist/script/base/completions.sh"

  SANDBOX="$(mktemp -d)"
  export SANDBOX
  export HOME="${SANDBOX}/home"
  export XDG_DATA_HOME="${SANDBOX}/data"
  export XDG_CONFIG_HOME="${SANDBOX}/config"
  mkdir -p "${HOME}" "${XDG_DATA_HOME}" "${XDG_CONFIG_HOME}"

  # Stub `just` on PATH: emit a per-shell dynamic-completer marker so the spec
  # can prove the installer captured `JUST_COMPLETE=<shell> just` output (fish
  # / zsh) rather than freezing a snapshot.
  create_mock_dir
  mock_cmd "just" 'printf "# dynamic-completer for %s\n" "${JUST_COMPLETE:-none}"'

  BASH_TARGET="${XDG_DATA_HOME}/bash-completion/completions/just"
  FISH_TARGET="${XDG_CONFIG_HOME}/fish/completions/just.fish"
  ZSH_TARGET="${XDG_DATA_HOME}/zsh/site-functions/_just"
}

teardown() {
  cleanup_mock_dir
  [[ -n "${SANDBOX:-}" ]] && rm -rf "${SANDBOX}"
}

# why: exact `eval "$(JUST_COMPLETE=bash just)"` content
@test "install bash writes the dynamic eval-loader file" {
  run "${COMPLETIONS}" install --shell bash
  assert_success
  assert [ -f "${BASH_TARGET}" ]
  run cat "${BASH_TARGET}"
  assert_output 'eval "$(JUST_COMPLETE=bash just)"'
}

# why: captures `JUST_COMPLETE=fish just`
@test "install fish writes the file with the dynamic completer output" {
  run "${COMPLETIONS}" install --shell fish
  assert_success
  assert [ -f "${FISH_TARGET}" ]
  run cat "${FISH_TARGET}"
  assert_output --partial "dynamic-completer for fish"
}

# why: `_just` + stdout fpath hint
@test "install zsh writes _just + prints the fpath hint when dir not on fpath" {
  run "${COMPLETIONS}" install --shell zsh
  assert_success
  assert [ -f "${ZSH_TARGET}" ]
  run cat "${ZSH_TARGET}"
  assert_output --partial "dynamic-completer for zsh"
  # The hint goes to stdout; the dir is not on the live $fpath (or zsh absent).
  run "${COMPLETIONS}" install --shell zsh
  assert_output --partial "fpath+=("
  assert_output --partial "autoload -U compinit"
}

@test "install zsh: a zsh still printing fpath cannot re-hint a dir already on it (#905)" {
  # `zsh -c 'print -l $fpath' | <reader>` where the reader stops reading:
  # it leaves on the matching directory, the zsh still printing the rest
  # of $fpath takes SIGPIPE and exits 141, completions.sh's file-scope
  # `pipefail` makes 141 the pipeline's status, and the `if` reads a
  # directory that IS on $fpath as absent. The hint is printed anyway --
  # advice to add something already there.
  #
  # This is the mildest of the five, and it is here for exactly that
  # reason: the same inverted answer costs a stray line here and a
  # container collision in run.sh. The mechanism is what is under test.
  local _dir="${XDG_DATA_HOME}/zsh/site-functions"
  shim_late_writer "${MOCK_DIR}" "zsh" "${_dir}" "/usr/share/zsh/site-functions"

  run "${COMPLETIONS}" install --shell zsh
  assert_success
  refute_output --partial "fpath+=("
}

# why: removes the loader
@test "uninstall removes the installed file" {
  "${COMPLETIONS}" install --shell bash
  assert [ -f "${BASH_TARGET}" ]
  run "${COMPLETIONS}" uninstall --shell bash
  assert_success
  assert [ ! -f "${BASH_TARGET}" ]
}

# why: safe no-op
@test "uninstall is idempotent when the file is absent (no error)" {
  run "${COMPLETIONS}" uninstall --shell bash
  assert_success
  assert [ ! -f "${BASH_TARGET}" ]
}

# why: bash + fish + zsh
@test "install --shell all installs all three shells" {
  run "${COMPLETIONS}" install --shell all
  assert_success
  assert [ -f "${BASH_TARGET}" ]
  assert [ -f "${FISH_TARGET}" ]
  assert [ -f "${ZSH_TARGET}" ]
}

# why: bash + fish + zsh removed
@test "uninstall --shell all removes all three shells" {
  "${COMPLETIONS}" install --shell all
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  assert [ ! -f "${BASH_TARGET}" ]
  assert [ ! -f "${FISH_TARGET}" ]
  assert [ ! -f "${ZSH_TARGET}" ]
}

# why: `$SHELL`-driven detection
@test "default --shell detects bash from \$SHELL basename" {
  SHELL="/usr/bin/bash" run "${COMPLETIONS}" install
  assert_success
  assert [ -f "${BASH_TARGET}" ]
}

# why: unknown -> error asking for --shell
@test "default --shell detection errors on an unknown shell" {
  SHELL="/usr/bin/tcsh" run "${COMPLETIONS}" install
  assert_failure
  assert_output --partial "--shell"
}

# why: exit 2 vs exit 1
@test "unknown argument is a usage error (exit 2), distinct from detection error (#692)" {
  # A bogus flag is a usage error: exit 2, not the exit 1 used for an
  # unsupported-shell detection error. The distinction must not collapse.
  run "${COMPLETIONS}" --bogus-flag
  assert_equal "${status}" 2
  assert_output --partial "unknown argument"
}

# why: missing install/uninstall -> exit 2
@test "missing action is a usage error (exit 2) (#692)" {
  # A valid --shell but no install|uninstall action: usage error, exit 2.
  run "${COMPLETIONS}" --shell bash
  assert_equal "${status}" 2
  assert_output --partial "missing action"
}

# why: help text
@test "-h / --help exits 0 with usage" {
  run "${COMPLETIONS}" --help
  assert_success
  assert_output --partial "Usage:"
  run "${COMPLETIONS}" -h
  assert_success
  assert_output --partial "install"
}

# why: overwrite-on-reinstall
@test "install is idempotent: a re-run overwrites cleanly" {
  "${COMPLETIONS}" install --shell bash
  run "${COMPLETIONS}" install --shell bash
  assert_success
  run cat "${BASH_TARGET}"
  assert_output 'eval "$(JUST_COMPLETE=bash just)"'
}

@test "--shell with no value is a usage error, not an infinite loop (#955)" {
  # `shift 2` with a single positional left fails and shifts NOTHING, so a
  # swallowed failure left `$1` as `--shell` and the arg loop spun
  # forever. The sibling `--lang` case already required its value; the
  # two flags must fail the same way.
  # A 124 here is the timeout firing, i.e. the loop is still infinite.
  run timeout 10 "${COMPLETIONS}" install --shell
  assert_equal "${status}" 2
  assert_output --partial "--shell requires a value"
}

assert_missing_completion_value() {
  local option="$1"
  shift
  run timeout 10 "$@"
  assert_failure 2
  assert_line "[completions] ERROR: $option requires a value"
  assert diff -r baseline home
  assert diff -r data-before data
  assert diff -r config-before config
}

@test "completions and just base completions reject missing values before install or uninstall" {
  cleanup_mock_dir
  cd "$SANDBOX"
  mkdir -p script/base script/docker/lib
  cp "$COMPLETIONS" /source/dist/script/base/justfile.base script/base/
  cp -a /source/dist/script/docker/lib/. script/docker/lib/
  printf "%s\n" "mod base 'script/base/justfile.base'" > justfile
  export SHELL=/bin/bash
  cp -r home baseline
  cp -r config config-before
  local entry action option value
  local -a cmd
  for action in install uninstall; do
    if [[ "$action" == uninstall ]]; then
      mkdir -p "$(dirname "$BASH_TARGET")"
      printf 'existing loader\n' > "$BASH_TARGET"
    fi
    cp -r data data-before
    for entry in direct recipe; do
      cmd=("$COMPLETIONS")
      if [[ "$entry" == recipe ]]; then
        cmd=(just base completions)
      fi
      for option in --lang --shell; do
        for value in --help --lang -h -- ""; do
          assert_missing_completion_value "$option" "${cmd[@]}" "$action" "$option" "$value"
        done
        assert_missing_completion_value "$option" "${cmd[@]}" "$action" "$option"
      done
    done
    mv data-before "$action-before"
  done
  for entry in direct recipe; do
    cmd=("$COMPLETIONS")
    if [[ "$entry" == recipe ]]; then
      cmd=(just base completions)
    fi
    run "${cmd[@]}" install --shell bash --lang xx
    assert_success
    assert_output --partial "unsupported --lang value xx"
    assert grep -F JUST_COMPLETE "$BASH_TARGET"
    run "${cmd[@]}" uninstall --shell bash
    assert_success
    assert [ ! -e "$BASH_TARGET" ]
  done
}

_backup_for() {
  if [[ "$1" == "${ZSH_TARGET}" ]]; then
    printf '%s/just.bak\n' "${ZSH_TARGET%/*}"
  else
    printf '%s.bak\n' "$1"
  fi
}

_mine() {
  mkdir -p "$(dirname "$1")"
  printf 'mine: %s\n' "$1" > "$1"
}

@test "install backs a user's own file up and prints where, for every shell (#2956)" {
  local _sh _file _backup
  while read -r _sh _file; do
    _mine "${_file}"
    LOG_FORMAT=text run "${COMPLETIONS}" install --shell "${_sh}"
    assert_success
    _backup="$(_backup_for "${_file}")"
    assert_equal "$(cat "${_backup}" 2>/dev/null)" "mine: ${_file}"
    assert_output --partial "${_backup}"
    assert_output --partial "cp -- ${_backup} ${_file}"
    run grep -cE "JUST_COMPLETE=bash|dynamic-completer" "${_file}"
    assert_output 1
  done <<< "bash ${BASH_TARGET}
fish ${FISH_TARGET}
zsh ${ZSH_TARGET}"
}

@test "installing again adds no backup and keeps the first one (#2956)" {
  local _file _backup
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do _mine "${_file}"; done
  "${COMPLETIONS}" install --shell all
  run "${COMPLETIONS}" install --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    _backup="$(_backup_for "${_file}")"
    assert_equal "$(cat "${_backup}" 2>/dev/null)" "mine: ${_file}"
    assert [ ! -e "${_backup}.1" ]
    printf 'second edit\n' > "${_file}"
  done
  run "${COMPLETIONS}" install --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    _backup="$(_backup_for "${_file}")"
    assert_equal "$(cat "${_backup}")" "mine: ${_file}"
    assert_equal "$(cat "${_backup}.1")" "second edit"
    _mine "${_file}"
  done
  run "${COMPLETIONS}" install --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    _backup="$(_backup_for "${_file}")"
    assert_equal "$(cat "${_backup}")" "mine: ${_file}"
    assert_equal "$(cat "${_backup}.1")" "second edit"
    assert [ ! -e "${_backup}.2" ]
  done
}

@test "installing over its own file makes no backup (#2956)" {
  "${COMPLETIONS}" install --shell all
  LOG_FORMAT=text run "${COMPLETIONS}" install --shell all
  assert_success
  refute_output --partial "backed up"
  run find "${SANDBOX}" -name '*.bak*'
  assert_output ""
}

@test "uninstall keeps a user's own file and prints where and why, for every shell (#2956)" {
  local _sh _file
  while read -r _sh _file; do
    _mine "${_file}"
    run "${COMPLETIONS}" uninstall --shell "${_sh}"
    assert_success
    assert_equal "$(cat "${_file}" 2>/dev/null)" "mine: ${_file}"
    assert_output --partial "kept ${_file}"
    assert_output --partial "older just"
    assert_output --partial "rm -- ${_file}"
  done <<< "bash ${BASH_TARGET}
fish ${FISH_TARGET}
zsh ${ZSH_TARGET}"
}

@test "uninstall keeps an installed file the user added a line to (#2956)" {
  local _file
  "${COMPLETIONS}" install --shell all
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do echo "# mine" >> "${_file}"; done
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert_equal "$(tail -n 1 "${_file}" 2>/dev/null)" "# mine"
    assert_output --partial "kept ${_file}"
  done
}

@test "install replaces a symbolic link and leaves the linked file alone (#2956)" {
  _mine "${SANDBOX}/dotfiles/just"
  mkdir -p "$(dirname "${BASH_TARGET}")"
  ln -s "${SANDBOX}/dotfiles/just" "${BASH_TARGET}"
  run "${COMPLETIONS}" install --shell bash
  assert_success
  assert_equal "$(cat "${SANDBOX}/dotfiles/just")" "mine: ${SANDBOX}/dotfiles/just"
  assert [ ! -L "${BASH_TARGET}.bak" ]
  assert_equal "$(cat "${BASH_TARGET}.bak")" "mine: ${SANDBOX}/dotfiles/just"
  assert [ ! -L "${BASH_TARGET}" ]
  assert_equal "$(cat "${BASH_TARGET}")" 'eval "$(JUST_COMPLETE=bash just)"'
}

@test "uninstall keeps a symbolic link, even to the same content (#2956)" {
  mkdir -p "${SANDBOX}/dotfiles" "$(dirname "${BASH_TARGET}")"
  printf 'eval "$(JUST_COMPLETE=bash just)"\n' > "${SANDBOX}/dotfiles/just"
  ln -s "${SANDBOX}/dotfiles/just" "${BASH_TARGET}"
  run "${COMPLETIONS}" uninstall --shell bash
  assert_success
  assert [ -L "${BASH_TARGET}" ]
  assert_output --partial "symbolic link"
  assert_output --partial "rm -- ${BASH_TARGET}"
}

@test "install leaves the other name of a hard-linked file alone (#2956)" {
  _mine "${BASH_TARGET}"
  ln "${BASH_TARGET}" "${SANDBOX}/other"
  run "${COMPLETIONS}" install --shell bash
  assert_success
  assert_equal "$(cat "${SANDBOX}/other")" "mine: ${BASH_TARGET}"
  assert_equal "$(cat "${BASH_TARGET}.bak")" "mine: ${BASH_TARGET}"
}

@test "install refuses a dangling link and a directory (#2956)" {
  mkdir -p "$(dirname "${BASH_TARGET}")"
  ln -s "${SANDBOX}/absent" "${BASH_TARGET}"
  run "${COMPLETIONS}" install --shell bash
  assert_failure
  assert [ -L "${BASH_TARGET}" ]
  assert [ ! -e "${SANDBOX}/absent" ]
  rm "${BASH_TARGET}"
  mkdir "${BASH_TARGET}"
  run "${COMPLETIONS}" install --shell bash
  assert_failure
  run ls -A "${BASH_TARGET}"
  assert_output ""
}

@test "a just that fails changes nothing on install or uninstall (#2956)" {
  mock_cmd "just" 'echo partial; exit 1'
  _mine "${FISH_TARGET}"
  run "${COMPLETIONS}" install --shell fish
  assert_failure
  assert_output --partial "${FISH_TARGET}"
  assert_equal "$(cat "${FISH_TARGET}")" "mine: ${FISH_TARGET}"
  assert [ ! -e "${FISH_TARGET}.bak" ]
  printf 'partial\n' > "${FISH_TARGET}"
  run "${COMPLETIONS}" uninstall --shell fish
  assert_success
  assert_equal "$(cat "${FISH_TARGET}" 2>/dev/null)" "partial"
  run "${COMPLETIONS}" install --shell zsh
  assert_failure
  assert [ ! -e "${ZSH_TARGET}" ]
}

@test "install changes nothing when the backup cannot be written (#2956)" {
  _mine "${BASH_TARGET}"
  mkdir "${BASH_TARGET}.bak"
  run "${COMPLETIONS}" install --shell bash
  assert_failure
  assert_equal "$(cat "${BASH_TARGET}")" "mine: ${BASH_TARGET}"
}

@test "install zsh prints nothing but the fpath hint on stdout, also with a backup (#2956)" {
  _mine "${ZSH_TARGET}"
  LOG_FORMAT=text run --separate-stderr "${COMPLETIONS}" install --shell zsh
  assert_success
  assert_output "fpath+=(${XDG_DATA_HOME}/zsh/site-functions); autoload -U compinit; compinit"
  assert [ -f "${ZSH_TARGET%/*}/just.bak" ]
  run printf '%s\n' "${stderr}"
  assert_output --partial "${ZSH_TARGET%/*}/just.bak"
  assert_output --partial "cp -- ${ZSH_TARGET%/*}/just.bak ${ZSH_TARGET}"
}

@test "a new loader gets the permissions of the umask (#2956)" {
  umask 022
  run "${COMPLETIONS}" install --shell all
  assert_success
  run stat -c %a "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"
  assert_output $'644\n644\n644'
}

@test "--help says what happens to a user's own file (#2956)" {
  run "${COMPLETIONS}" --help
  assert_success
  assert_output --partial ".bak"
  assert_output --partial "is kept"
}

@test "a file that differs only by a blank last line is kept by uninstall and backed up by install (#2956)" {
  local _file _backup
  "${COMPLETIONS}" install --shell all
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    echo >> "${_file}"
    cp "${_file}" "${SANDBOX}/${_file##*/}.expected"
  done
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    run cmp "${SANDBOX}/${_file##*/}.expected" "${_file}"
    assert_success
  done
  run "${COMPLETIONS}" install --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    _backup="$(_backup_for "${_file}")"
    run cmp "${SANDBOX}/${_file##*/}.expected" "${_backup}"
    assert_success
    run cmp -s "${_file}" "${_backup}"
    assert_failure
  done
}

@test "install replaces a fish or zsh symbolic link and leaves the linked file alone (#2956)" {
  local _sh _file _backup _linked
  for _sh in fish zsh; do
    _file="${FISH_TARGET}"
    [[ "${_sh}" == fish ]] || _file="${ZSH_TARGET}"
    _linked="${SANDBOX}/dotfiles/${_sh}"
    _mine "${_linked}"
    mkdir -p "$(dirname "${_file}")"
    ln -s "${_linked}" "${_file}"
    run "${COMPLETIONS}" install --shell "${_sh}"
    assert_success
    assert_equal "$(cat "${_linked}")" "mine: ${_linked}"
    _backup="$(_backup_for "${_file}")"
    assert [ ! -L "${_backup}" ]
    assert_equal "$(cat "${_backup}")" "mine: ${_linked}"
    assert [ ! -L "${_file}" ]
    assert_equal "$(cat "${_file}")" "# dynamic-completer for ${_sh}"
  done
}

@test "uninstall keeps a symbolic link for every shell, also a dangling one (#2956)" {
  local _file
  "${COMPLETIONS}" install --shell all
  mkdir -p "${SANDBOX}/dotfiles"
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    mv "${_file}" "${SANDBOX}/dotfiles/"
    ln -s "${SANDBOX}/dotfiles/${_file##*/}" "${_file}"
  done
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert [ -L "${_file}" ]
    assert [ -s "${_file}" ]
    assert_output --partial "rm -- ${_file}"
  done
  rm -r "${SANDBOX}/dotfiles"
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert [ -L "${_file}" ]
    assert_output --partial "rm -- ${_file}"
  done
}

@test "install --shell all with a failing just keeps the finished bash and leaves fish and zsh alone (#2956)" {
  local _file
  mock_cmd "just" 'echo partial; exit 1'
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do _mine "${_file}"; done
  run "${COMPLETIONS}" install --shell all
  assert_failure
  assert_equal "$(cat "${BASH_TARGET}.bak" 2>/dev/null)" "mine: ${BASH_TARGET}"
  assert_equal "$(cat "${BASH_TARGET}")" 'eval "$(JUST_COMPLETE=bash just)"'
  for _file in "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert_equal "$(cat "${_file}")" "mine: ${_file}"
    run ls -A "$(dirname "${_file}")"
    assert_output "${_file##*/}"
  done
}

@test "uninstall --shell all with a failing just removes the bash loader and keeps fish and zsh (#2956)" {
  local _file
  "${COMPLETIONS}" install --shell all
  mock_cmd "just" 'exit 1'
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  assert [ ! -e "${BASH_TARGET}" ]
  for _file in "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert [ -s "${_file}" ]
    assert_output --partial "kept ${_file}"
  done
}

@test "backups left after uninstall avoid all three shell autoload patterns (#2956)" {
  local _file _edit
  for _edit in first second second; do
    for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
      mkdir -p "${_file%/*}"
      echo "${_edit}" > "${_file}"
    done
    run "${COMPLETIONS}" install --shell all
    assert_success
    if [[ "${_edit}" == second ]]; then
      assert_output --partial "cp -- ${ZSH_TARGET%/*}/just.bak.1 ${ZSH_TARGET}"
    fi
  done
  run "${COMPLETIONS}" uninstall --shell all
  assert_success
  for _file in "${BASH_TARGET}" "${FISH_TARGET}" "${ZSH_TARGET}"; do
    assert_equal "$(cat "$(_backup_for "${_file}")")" first
    assert_equal "$(cat "$(_backup_for "${_file}").1")" second
    assert [ ! -e "$(_backup_for "${_file}").2" ]
  done
  run find "${BASH_TARGET%/*}" -name just -o -name just.bash -o -name _just
  assert_output ""
  run find "${FISH_TARGET%/*}" -name '*.fish'
  assert_output ""
  run find "${ZSH_TARGET%/*}" -name '_*'
  assert_output ""
}

@test "uninstall distinguishes equal and different files from cmp read errors (#2956)" {
  _mine "${BASH_TARGET}"
  mock_cmd cmp 'exit 1'
  run "${COMPLETIONS}" uninstall --shell bash
  assert_success
  assert_output --partial "content differs"
  assert_equal "$(cat "${BASH_TARGET}")" "mine: ${BASH_TARGET}"

  mock_cmd cmp 'exit 0'
  run "${COMPLETIONS}" uninstall --shell bash
  assert_success
  assert [ ! -e "${BASH_TARGET}" ]

  _mine "${BASH_TARGET}"
  mock_cmd cmp 'exit 2'
  run "${COMPLETIONS}" uninstall --shell bash
  assert_equal "$(cat "${BASH_TARGET}")" "mine: ${BASH_TARGET}"
  assert_failure
  assert_output --partial "${BASH_TARGET}"
  assert_output --regexp '(cannot|could not|failed to|unable to) read|read (error|failed)'
  refute_output --partial "content differs"
}

_check_generator_failure() {
  local _shell="$1" _file="$2" _code="$3"
  mock_cmd just "echo partial; exit ${_code}"
  _mine "${_file}"
  cp "${_file}" "${SANDBOX}/original"
  run "${COMPLETIONS}" uninstall --shell "${_shell}"
  assert_success
  assert_output --partial "kept ${_file}"
  assert_output --partial "could not generate"
  cmp "${SANDBOX}/original" "${_file}"

  run "${COMPLETIONS}" install --shell "${_shell}"
  local _actual="${status}"
  cmp "${SANDBOX}/original" "${_file}"
  run ls -A "${_file%/*}"
  assert_output "${_file##*/}"
  assert_equal "${_actual}" "${_code}"
}

@test "install propagates just exit 42 and uninstall keeps fish completions (#2956)" {
  _check_generator_failure fish "${FISH_TARGET}" 42
}

@test "install propagates just exit 127 and uninstall keeps zsh completions (#2956)" {
  _check_generator_failure zsh "${ZSH_TARGET}" 127
}

@test "uninstall removes identical content with a nonexistent TMPDIR (#2956)" {
  "${COMPLETIONS}" install --shell fish
  run env TMPDIR="${SANDBOX}/missing" "${COMPLETIONS}" uninstall --shell fish
  assert_success
  assert [ ! -e "${FISH_TARGET}" ]
}

@test "uninstall removes identical content under bash noclobber (#2956)" {
  "${COMPLETIONS}" install --shell zsh
  run bash -C "${COMPLETIONS}" uninstall --shell zsh
  assert_success
  assert [ ! -e "${ZSH_TARGET}" ]
}

@test "uninstall keeps a loader missing only the final newline (#2956)" {
  "${COMPLETIONS}" install --shell fish
  truncate -s -1 "${FISH_TARGET}"
  cp "${FISH_TARGET}" "${SANDBOX}/original"
  run "${COMPLETIONS}" uninstall --shell fish
  assert_success
  assert_output --partial "content differs"
  cmp "${SANDBOX}/original" "${FISH_TARGET}"
}

@test "uninstall reports a first-byte mismatch even with a large producer (#2956)" {
  mock_cmd just 'printf "A%8388608s\n" x'
  mkdir -p "${FISH_TARGET%/*}"
  printf 'B%8388608s\n' x > "${FISH_TARGET}"
  cp "${FISH_TARGET}" "${SANDBOX}/original"
  run "${COMPLETIONS}" uninstall --shell fish
  assert_success
  assert_output --partial "content differs"
  refute_output --partial "could not generate"
  cmp "${SANDBOX}/original" "${FISH_TARGET}"
}

@test "install zsh changes nothing when just.bak cannot be written (#2956)" {
  local _dir="${ZSH_TARGET%/*}"
  _mine "${ZSH_TARGET}"
  mkdir "${_dir}/just.bak"
  LOG_FORMAT=text run "${COMPLETIONS}" install --shell zsh
  assert_failure
  assert_output --partial "${_dir}/just.bak"
  assert_equal "$(cat "${ZSH_TARGET}")" "mine: ${ZSH_TARGET}"
  run find "${_dir}" -mindepth 1 ! -path "${ZSH_TARGET}" ! -path "${_dir}/just.bak"
  assert_output ""
}

_make_root_guard() {
  local _dir="$1" _log="$2" _cmd
  mkdir -p "${_dir}"
  : > "${_log}"
  for _cmd in mkdir mktemp mv rm cp rmdir cmp just; do
    printf '#!/bin/bash\nprintf "%%s %%s\\n" "%s" "$*" >> %q\nexit 99\n' "${_cmd}" "${_log}" > "${_dir}/${_cmd}"
    chmod +x "${_dir}/${_cmd}"
  done
}

_check_missing_home_and_xdg() {
  local _action="$1" _guard="${SANDBOX}/guard-bin" _log="${SANDBOX}/guard.log" _sh _xdg
  _make_root_guard "${_guard}" "${_log}"
  while read -r _sh _xdg; do
    : > "${_log}"
    run env -u HOME -u "${_xdg}" PATH="${_guard}:${PATH}" "${COMPLETIONS}" "${_action}" --shell "${_sh}"
    assert_failure
    refute_output --partial "/_just"
    assert_equal "$(cat "${_log}")" ""
  done <<< "bash XDG_DATA_HOME
zsh XDG_DATA_HOME
fish XDG_CONFIG_HOME"
}

@test "install fails without HOME and matching XDG and makes no root operations (#2956)" {
  _check_missing_home_and_xdg install
}

@test "uninstall fails without HOME and matching XDG and makes no root operations (#2956)" {
  _check_missing_home_and_xdg uninstall
}

@test "install and uninstall work with only matching XDG when HOME is unset (#2956)" {
  local _sh _unset_xdg _file
  while read -r _sh _unset_xdg _file; do
    run env -u HOME -u "${_unset_xdg}" "${COMPLETIONS}" install --shell "${_sh}"
    assert_success
    assert [ -f "${_file}" ]
    run env -u HOME -u "${_unset_xdg}" "${COMPLETIONS}" uninstall --shell "${_sh}"
    assert_success
    assert [ ! -e "${_file}" ]
  done <<< "bash XDG_CONFIG_HOME ${BASH_TARGET}
zsh XDG_CONFIG_HOME ${ZSH_TARGET}
fish XDG_DATA_HOME ${FISH_TARGET}"
}

@test "reinstalling an identical regular file skips mktemp for every shell (#2956)" {
  local _stub="${SANDBOX}/no-mktemp" _log="${SANDBOX}/mktemp.log" _sh _file
  "${COMPLETIONS}" install --shell all
  mkdir -p "${_stub}"
  : > "${_log}"
  printf '#!/bin/bash\nprintf "mktemp %%s\\n" "$*" >> %q\nexit 1\n' "${_log}" > "${_stub}/mktemp"
  chmod +x "${_stub}/mktemp"
  while read -r _sh _file; do
    cp "${_file}" "${SANDBOX}/${_sh}.before"
    if [[ "${_sh}" == zsh ]]; then
      run --separate-stderr env PATH="${_stub}:${PATH}" "${COMPLETIONS}" install --shell zsh
      assert_success
      assert_output "fpath+=(${XDG_DATA_HOME}/zsh/site-functions); autoload -U compinit; compinit"
    else
      run env PATH="${_stub}:${PATH}" "${COMPLETIONS}" install --shell "${_sh}"
      assert_success
    fi
    assert [ -f "${_file}" ]
    assert [ ! -L "${_file}" ]
    cmp "${SANDBOX}/${_sh}.before" "${_file}"
    run ls -A "${_file%/*}"
    assert_output "${_file##*/}"
    assert_equal "$(cat "${_log}")" ""
  done <<< "bash ${BASH_TARGET}
fish ${FISH_TARGET}
zsh ${ZSH_TARGET}"
}

_stub_cmp_fixed() {
  local _dir="$1" _code="$2"
  mkdir -p "${_dir}"
  printf '#!/bin/bash\nexit %s\n' "${_code}" > "${_dir}/cmp"
  chmod +x "${_dir}/cmp"
}

_stub_cmp_once() {
  local _dir="$1" _code="$2" _real="$3" _flag="${SANDBOX}/cmp.called"
  mkdir -p "${_dir}"
  rm -f "${_flag}"
  printf '#!/bin/bash\nif [[ ! -e %q ]]; then\n  : > %q\n  exit %s\nfi\nexec %q "$@"\n' \
    "${_flag}" "${_flag}" "${_code}" "${_real}" > "${_dir}/cmp"
  chmod +x "${_dir}/cmp"
}

_assert_install_cmp_read_error() {
  local _sh="$1" _file="$2" _stub="$3"
  _mine "${_file}"
  cp "${_file}" "${SANDBOX}/original"
  LOG_FORMAT=text run env PATH="${_stub}:${PATH}" "${COMPLETIONS}" install --shell "${_sh}"
  assert_failure
  assert_output --partial "${_file}"
  assert_output --regexp '(cannot|could not|failed to|unable to) read|read (error|failed)'
  refute_output --partial "backed up"
  refute_output --partial "could not back up"
  cmp "${SANDBOX}/original" "${_file}"
  run ls -A "${_file%/*}"
  assert_output "${_file##*/}"
}

@test "install fails with a read error and keeps the file when cmp always exits 2 (#2956)" {
  local _stub="${SANDBOX}/cmp-fixed"
  _stub_cmp_fixed "${_stub}" 2
  _assert_install_cmp_read_error bash "${BASH_TARGET}" "${_stub}"
  _assert_install_cmp_read_error fish "${FISH_TARGET}" "${_stub}"
}

@test "install fails with a read error and keeps the file when cmp exits 2 only once (#2956)" {
  local _real_cmp _stub="${SANDBOX}/cmp-once"
  _real_cmp="$(command -v cmp)"
  _stub_cmp_once "${_stub}" 2 "${_real_cmp}"
  _assert_install_cmp_read_error bash "${BASH_TARGET}" "${_stub}"
  assert [ -e "${SANDBOX}/cmp.called" ]
  _stub_cmp_once "${_stub}" 2 "${_real_cmp}"
  _assert_install_cmp_read_error fish "${FISH_TARGET}" "${_stub}"
  assert [ -e "${SANDBOX}/cmp.called" ]
}

@test "install backs up on cmp exit 1 and keeps generator exit 42 over cmp exit 2 (#2956)" {
  local _real_cmp _stub="${SANDBOX}/cmp-stub"
  _real_cmp="$(command -v cmp)"
  _mine "${BASH_TARGET}"
  _stub_cmp_once "${_stub}" 1 "${_real_cmp}"
  LOG_FORMAT=text run env PATH="${_stub}:${PATH}" "${COMPLETIONS}" install --shell bash
  assert_success
  assert [ -e "${SANDBOX}/cmp.called" ]
  assert_equal "$(cat "${BASH_TARGET}.bak")" "mine: ${BASH_TARGET}"
  assert_equal "$(cat "${BASH_TARGET}")" 'eval "$(JUST_COMPLETE=bash just)"'
  mock_cmd just 'echo partial; exit 42'
  _stub_cmp_fixed "${_stub}" 2
  _mine "${FISH_TARGET}"
  cp "${FISH_TARGET}" "${SANDBOX}/original"
  run env PATH="${_stub}:${PATH}" "${COMPLETIONS}" install --shell fish
  assert_equal "${status}" 42
  cmp "${SANDBOX}/original" "${FISH_TARGET}"
  run ls -A "${FISH_TARGET%/*}"
  assert_output "${FISH_TARGET##*/}"
}

@test "install zsh fails with a read error and keeps _just when cmp exits 2 (#2956)" {
  local _real_cmp _stub="${SANDBOX}/cmp-zsh"
  _real_cmp="$(command -v cmp)"
  _stub_cmp_once "${_stub}" 2 "${_real_cmp}"
  _assert_install_cmp_read_error zsh "${ZSH_TARGET}" "${_stub}"
  assert [ -e "${SANDBOX}/cmp.called" ]
  _stub_cmp_fixed "${_stub}" 2
  _assert_install_cmp_read_error zsh "${ZSH_TARGET}" "${_stub}"
}

@test "install replaces a symbolic link even to the same content, for every shell (#2956)" {
  local _sh _file _linked
  while read -r _sh _file; do
    "${COMPLETIONS}" install --shell "${_sh}"
    _linked="${SANDBOX}/dotfiles/${_sh}"
    mkdir -p "${SANDBOX}/dotfiles"
    mv "${_file}" "${_linked}"
    cp "${_linked}" "${SANDBOX}/${_sh}.before"
    ln -s "${_linked}" "${_file}"
    run "${COMPLETIONS}" install --shell "${_sh}"
    assert_success
    assert [ -f "${_file}" ]
    assert [ ! -L "${_file}" ]
    cmp "${SANDBOX}/${_sh}.before" "${_file}"
    cmp "${SANDBOX}/${_sh}.before" "${_linked}"
  done <<< "bash ${BASH_TARGET}
fish ${FISH_TARGET}
zsh ${ZSH_TARGET}"
}
