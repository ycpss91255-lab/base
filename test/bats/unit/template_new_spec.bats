#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  SANDBOX="$(mktemp -d)"
  export SANDBOX
  # Mirror the shipped template tree so new.sh resolves skel/ relative to
  # itself, then run it with the sandbox as cwd (the [no-cd] recipe's cwd
  # is the repo root in production).
  mkdir -p "${SANDBOX}/script/template/skel" "${SANDBOX}/script/local" \
           "${SANDBOX}/script/docker/lib"
  cp /source/dist/script/template/new.sh "${SANDBOX}/script/template/new.sh"
  cp /source/dist/script/template/skel/justfile.skel "${SANDBOX}/script/template/skel/justfile.skel"
  cp /source/dist/script/template/skel/skel.sh "${SANDBOX}/script/template/skel/skel.sh"
  # new.sh sources ../docker/lib/i18n.sh for --lang; mirror it so the
  # source resolves relative to the copied new.sh.
  cp /source/dist/script/docker/lib/i18n.sh "${SANDBOX}/script/docker/lib/i18n.sh"
  chmod +x "${SANDBOX}/script/template/new.sh"
}

teardown() {
  if [[ -n "${SANDBOX:-}" ]]; then
    rm -rf "${SANDBOX}"
  fi
}

# why: files created + executable
@test "new.sh scaffolds script/local/<name>/{justfile.<name>,<name>.sh} from skel" {
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  assert_success
  assert [ -f "${SANDBOX}/script/local/deploy/justfile.deploy" ]
  assert [ -f "${SANDBOX}/script/local/deploy/deploy.sh" ]
  assert [ -x "${SANDBOX}/script/local/deploy/deploy.sh" ]
}

# why: placeholder replaced
@test "new.sh substitutes __NAME__ in the scaffolded files" {
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  assert_success
  run grep -F '__NAME__' "${SANDBOX}/script/local/deploy/justfile.deploy" "${SANDBOX}/script/local/deploy/deploy.sh"
  assert_failure
  run grep -F 'deploy' "${SANDBOX}/script/local/deploy/deploy.sh"
  assert_success
}

# why: registry append
@test "new.sh registers the group in script/local/justfile.local (mod? line)" {
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  assert_success
  run grep -F "mod? deploy 'deploy/justfile.deploy'" "${SANDBOX}/script/local/justfile.local"
  assert_success
}

# why: safe no-overwrite
@test "new.sh refuses to clobber an existing group" {
  bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  assert_failure
  assert_output --partial "already exists"
}

# why: one mod? per group
@test "new.sh does not duplicate the registry line on a second distinct group" {
  bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh backup"
  assert_success
  run grep -c '^mod? ' "${SANDBOX}/script/local/justfile.local"
  assert_output "2"
}

# why: name validation
@test "new.sh rejects an invalid group name" {
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh 'Bad Name'"
  assert_failure
  assert_output --partial "invalid group name"
}

# why: arg guard
@test "new.sh errors with usage when no name given" {
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh"
  assert_failure
  assert_output --partial "usage"
}

@test "new.sh registers a real mod? line even when the seed registry only COMMENTS that name (#785)" {
  # Regression: init.sh seeds script/local/justfile.local with a
  # COMMENTED example `#   mod? deploy 'deploy/justfile.deploy'`. The
  # idempotency guard used `grep -qF` (substring), which matched that
  # comment line, so `just template new deploy` -- the literal documented
  # example name -- reported "already registered" and appended NO real
  # mod? line, leaving `just deploy` undispatchable. The guard must match
  # a whole real registration line, not a commented example.
  mkdir -p "${SANDBOX}/script/local"
  cat > "${SANDBOX}/script/local/justfile.local" <<'REG'
# Repo-local just command groups (registry).
#
#   mod? deploy 'deploy/justfile.deploy'
#
# then `just deploy <recipe>` runs it.
REG
  run bash -c "cd '${SANDBOX}' && ./script/template/new.sh deploy"
  assert_success
  # A real (line-start, non-commented) registration line must now exist.
  run grep -Ec "^mod\\? deploy 'deploy/justfile.deploy'\$" "${SANDBOX}/script/local/justfile.local"
  assert_output "1"
}

@test "new.sh source ships with the executable bit set (recipe invokes it directly) (#785)" {
  assert [ -x "/source/dist/script/template/new.sh" ]
}

setup_template_recipe() {
  cd "${SANDBOX}"
  cp /source/dist/script/template/justfile.template script/template/
  printf "%s\n" "mod template 'script/template/justfile.template'" > justfile
  export SETUP_LANG=en
  export LC_ALL=C.UTF-8
}

assert_missing_template_lang() {
  run "$@"
  assert_failure 2
  assert_line "[template new] ERROR: --lang requires a value"
  assert_equal "$(find script/local -mindepth 1)" "script/local/justfile.local"
  assert cmp seed script/local/justfile.local
}

@test "new.sh and just template new reject missing --lang values before scaffolding" {
  setup_template_recipe
  printf '# existing group\n' > seed
  cp seed script/local/justfile.local
  local entry value
  local -a cmd
  for entry in direct recipe; do
    cmd=(./script/template/new.sh)
    if [[ "$entry" == recipe ]]; then
      cmd=(just template new)
    fi
    for value in -h --dry-run -- ""; do
      assert_missing_template_lang "${cmd[@]}" --lang "$value" grpx
    done
    assert_missing_template_lang "${cmd[@]}" grpx --lang
    run "${cmd[@]}" --lang xx "$entry"
    assert_success
    assert_output --partial "unsupported --lang value xx"
    assert [ -f "script/local/$entry/$entry.sh" ]
    if [[ "$entry" == direct ]]; then
      mv script/local/direct direct
      cp seed script/local/justfile.local
    fi
  done
}

@test "just template new demo --lang ja creates the group with a Japanese message" {
  setup_template_recipe
  run just template new demo --lang ja
  assert_success
  assert [ -d script/local/demo ]
  assert_output --partial "demo"
  assert_output --regexp '[ぁ-んァ-ン]'
}

@test "just template new accepts --lang before the name and preserves the name-only default" {
  setup_template_recipe
  run just template new deploy
  assert_success
  assert [ -d script/local/deploy ]
  assert_output --partial "created group deploy"
  run just template new --lang ja demo
  assert_success
  assert [ -d script/local/demo ]
  assert_output --partial "demo"
  assert_output --regexp '[ぁ-んァ-ン]'
}

@test "just template new passes a spaced name intact for validation with --lang" {
  setup_template_recipe
  run just template new 'two words' --lang en
  assert_failure
  assert_output --partial 'invalid group name two\ words'
  assert [ ! -d script/local/words ]
  assert [ ! -d 'script/local/two words' ]
}

assert_rejected_template_args() {
  setup_template_recipe
  printf '%s\n' '# existing registry' > registry.before
  cp registry.before script/local/justfile.local
  run just template new "$@"
  assert_failure
  assert_equal "$(find script/local -mindepth 1 -type d)" ""
  assert cmp registry.before script/local/justfile.local
}

@test "just template new rejects two names without registering a group" {
  assert_rejected_template_args foo bar
}

@test "just template new rejects two names before --lang without registering a group" {
  assert_rejected_template_args two words --lang ja
}

@test "just template new rejects --lang=ja before a name without registering a group" {
  assert_rejected_template_args --lang=ja demo
}

@test "just template new lets new.sh reject a leading dash with --lang" {
  setup_template_recipe
  run just template new -demo --lang en
  assert_failure
  assert_output --partial 'invalid group name -demo'
  assert [ ! -d script/local/-demo ]
}

@test "just template new delivers the --lang value to new.sh on either side of the name" {
  setup_template_recipe
  export LANG=C
  run just template new first --lang xx
  assert_success
  assert_output --partial "unsupported --lang value xx"
  assert [ -d script/local/first ]
  run just template new --lang xx second
  assert_success
  assert_output --partial "unsupported --lang value xx"
  assert [ -d script/local/second ]
}

@test "just template new --lang zh-TW and zh-CN print the message in the requested script" {
  setup_template_recipe
  run just template new first --lang zh-TW
  assert_success
  assert [ -d script/local/first ]
  assert_output --partial "first"
  assert_output --partial "組"
  run just template new second --lang zh-CN
  assert_success
  assert [ -d script/local/second ]
  assert_output --partial "second"
  assert_output --partial "组"
}
