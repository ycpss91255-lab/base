#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  export LOG_FORMAT=text
  export PROJECT_NAME=stop-test
  local tmp_root
  tmp_root="$(cd -- "${BATS_TEST_TMPDIR}" && pwd -P)"
  SANDBOX="${tmp_root}/repo"
  local docker_dir="${BATS_TEST_DIRNAME}/../../../dist/script/docker"
  local lib="${SANDBOX}/.base/dist/script/docker/lib"
  mkdir -p "${lib}"
  export HOOK_ARGV_DIR="${tmp_root}/hooks"
  seed_argv_hooks "${SANDBOX}" stop
  : > "${BATS_TEST_TMPDIR}/docker.log"
  cp "${docker_dir}"/lib/*.sh "${lib}/"
  ln -s "${docker_dir}/wrapper/stop.sh" "${SANDBOX}/stop.sh"
  cat >> "${lib}/_lib.sh" <<'EOF'

_compose_project() {
  printf 'project=%s dry=%s' "${FILE_PATH}" "${DRY_RUN}"
  printf ' <%s>' "$@"
  printf '\n'
}
docker() {
  printf 'docker %s\n' "$*" >> "${BATS_TEST_TMPDIR}/docker.log"
}
EOF
}

check_down() {
  local expected="$1" output
  shift
  output="$(bash "${SANDBOX}/stop.sh" "$@" 2>&1)" || { printf '%s\n' "${output}"; return 1; }
  printf '%s\n' "${output}"
  [[ "${output}" != *WARNING* ]]
  grep -Fx -- "project=${FILE_PATH_EXPECTED:-${SANDBOX}} dry=${DRY_RUN_EXPECTED:-false} <down> <--remove-orphans>${expected}" <<< "${output}"
}

@test "test_stop_separator_lang" {
  check_down ' <--lang> <xx>' -- --lang xx
}

@test "test_stop_separator_chdir" {
  check_down ' <-C> </tmp>' -- -C /tmp
}

@test "test_stop_separator_verbose" {
  check_down ' <-v>' -- -v
  assert_hook_argv pre -- -v
  assert_hook_argv post -- -v
  ! grep -q '^docker ps -a --filter label=com.docker.compose.project=' "${BATS_TEST_TMPDIR}/docker.log"
}

@test "test_stop_separator_dry_run" {
  DRY_RUN_EXPECTED=true check_down ' <--dry-run>' --prune -- --dry-run
  [[ ! -e "${HOOK_ARGV_DIR}/pre" && ! -e "${HOOK_ARGV_DIR}/post" ]]
  ! grep -Eq '^docker (network|image) prune ' "${BATS_TEST_TMPDIR}/docker.log"
}

@test "test_stop_separator_dry_run_after_option" {
  DRY_RUN_EXPECTED=true check_down ' <--timeout> <10> <--dry-run>' --prune -- --timeout 10 --dry-run
  [[ ! -e "${HOOK_ARGV_DIR}/pre" && ! -e "${HOOK_ARGV_DIR}/post" ]]
  ! grep -Eq '^docker (network|image) prune ' "${BATS_TEST_TMPDIR}/docker.log"
}

record_stop_effects() {
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOF'
_reclaim_orphan_projects() {
  if [[ "${DRY_RUN}" != true ]]; then
    touch "${BATS_TEST_TMPDIR}/reclaimed"
  fi
}
EOF
}

assert_no_stop_effects() {
  [[ ! -e "${HOOK_ARGV_DIR}/pre" && ! -e "${HOOK_ARGV_DIR}/post" ]]
  run grep -E '^docker (network|image) prune( |$)' "${BATS_TEST_TMPDIR}/docker.log"
  [ "$status" -eq 1 ]
  [[ ! -e "${BATS_TEST_TMPDIR}/reclaimed" ]]
}

@test "stop forwards --dry-run=true after -- and previews the entire stop (base#2573)" {
  record_stop_effects
  DRY_RUN_EXPECTED=true check_down ' <--dry-run=true>' --prune -- --dry-run=true
  assert_no_stop_effects
}

@test "stop forwards --dry-run=false after -- and runs hooks, prune and reclaim (base#2573)" {
  record_stop_effects
  check_down ' <--dry-run=false>' --prune -- --dry-run=false
  assert_hook_argv pre --prune -- --dry-run=false
  assert_hook_argv post --prune -- --dry-run=false
  grep -q '^docker network prune ' "${BATS_TEST_TMPDIR}/docker.log"
  grep -q '^docker image prune ' "${BATS_TEST_TMPDIR}/docker.log"
  [[ -e "${BATS_TEST_TMPDIR}/reclaimed" ]]
}

@test "stop forwards --help after -- without hooks or cleanup (base#2573)" {
  record_stop_effects
  check_down ' <--help>' --prune -- --help
  assert_no_stop_effects
}

@test "stop forwards -h after -- without hooks or cleanup (base#2573)" {
  record_stop_effects
  check_down ' <-h>' --prune -- -h
  assert_no_stop_effects
}

@test "stop forwards --help after another option behind -- without hooks or cleanup (base#2573)" {
  record_stop_effects
  check_down ' <--timeout> <10> <--help>' --prune -- --timeout 10 --help
  assert_no_stop_effects
}

@test "stop propagates compose failure for forwarded help without hooks or cleanup (base#2573)" {
  record_stop_effects
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOF'
_compose_project() {
  printf 'compose <%s>\n' "$*"
  return 42
}
EOF
  run -42 bash "${SANDBOX}/stop.sh" --prune -- --help
  grep -Fx 'compose <down --remove-orphans --help>' <<< "$output"
  assert_no_stop_effects
}

@test "test_stop_without_separator" {
  local alt="${SANDBOX%/*}/alt"
  mkdir -p "${alt}"
  cp -r "${SANDBOX}/.base" "${alt}/.base"
  FILE_PATH_EXPECTED="${alt}" check_down ' <--timeout> <10>' --lang zh-TW -C "${alt}" --timeout 10
}

@test "test_stop_help_separator_volumes" {
  local lang output snippet
  for lang in en zh-TW zh-CN ja; do
    output="$(bash "${SANDBOX}/stop.sh" --lang "${lang}" --help 2>&1)"
    printf '%s\n' "${lang}"
    [[ "${output}" == *"-v, --verbose"* ]]
    snippet="$(grep -A1 -F -- "-- -v" <<< "${output}")"
    case "${lang}" in
      en)
        grep -Eiq 'volume' <<< "${snippet}"
        grep -Eiq 'remove|delete' <<< "${snippet}"
        ;;
      zh-TW)
        grep -Eiq 'volume|卷' <<< "${snippet}"
        grep -Eq '刪除|移除' <<< "${snippet}"
        ;;
      zh-CN)
        grep -Eiq 'volume|卷' <<< "${snippet}"
        grep -Eq '删除|移除' <<< "${snippet}"
        ;;
      ja)
        grep -Eiq 'volume|ボリューム' <<< "${snippet}"
        grep -Eq '削除' <<< "${snippet}"
        ;;
    esac
  done
}

reset_stop_effects() {
  rm -f "${HOOK_ARGV_DIR}/pre" "${HOOK_ARGV_DIR}/post" "${BATS_TEST_TMPDIR}/reclaimed"
  : > "${BATS_TEST_TMPDIR}/docker.log"
}

format_expected_args() {
  local arg out=""
  for arg in "$@"; do
    out+=" <${arg}>"
  done
  printf '%s' "${out}"
}

assert_forwarded_help_skipped() {
  local expected
  expected="$(format_expected_args "$@")"
  reset_stop_effects
  printf 'input: --prune -- %s\n' "$*"
  check_down "${expected}" --prune -- "$@"
  assert_no_stop_effects
}

assert_normal_stop_flow() {
  local expected
  expected="$(format_expected_args "$@")"
  reset_stop_effects
  printf 'input: --prune -- %s\n' "$*"
  check_down "${expected}" --prune -- "$@"
  assert_hook_argv pre --prune -- "$@"
  assert_hook_argv post --prune -- "$@"
  grep -q '^docker network prune ' "${BATS_TEST_TMPDIR}/docker.log"
  grep -q '^docker image prune ' "${BATS_TEST_TMPDIR}/docker.log"
  [[ -e "${BATS_TEST_TMPDIR}/reclaimed" ]]
}

@test "stop skips hooks and cleanup for forwarded truthy --help values and short-flag clusters (base#2573)" {
  record_stop_effects
  local flag
  for flag in --help=true --help=1 --help=t --help=T --help=TRUE --help=True -vh -hv; do
    assert_forwarded_help_skipped "${flag}"
  done
  assert_forwarded_help_skipped --timeout=10 --help=true
  assert_forwarded_help_skipped --rmi=local -vh
  assert_forwarded_help_skipped --help=false --help=true
}

@test "stop runs normal flow for forwarded falsy --help values and non-help options (base#2573)" {
  record_stop_effects
  local flag
  for flag in --help=false --help=0 --help=f --help=F --help=FALSE --help=False -v -th; do
    assert_normal_stop_flow "${flag}"
  done
  assert_normal_stop_flow --timeout 10
  assert_normal_stop_flow -t 10
}

@test "stop runs normal flow when forwarded --help or -h is overridden, an option value, or after second -- (base#2573)" {
  record_stop_effects
  assert_normal_stop_flow --help --help=false
  assert_normal_stop_flow --timeout --help
  assert_normal_stop_flow -t -h
  assert_normal_stop_flow --rmi --help
  assert_normal_stop_flow -- --help
  assert_normal_stop_flow -- -h
}

assert_forwarded_dry_run_preview() {
  local expected
  expected="$(format_expected_args "$@")"
  reset_stop_effects
  printf 'input: --prune -- %s\n' "$*"
  DRY_RUN_EXPECTED=true check_down "${expected}" --prune -- "$@"
  assert_no_stop_effects
}

@test "stop previews the entire stop for forwarded truthy --dry-run values (base#2573)" {
  record_stop_effects
  local flag
  for flag in --dry-run=1 --dry-run=t --dry-run=T --dry-run=TRUE --dry-run=True; do
    assert_forwarded_dry_run_preview "${flag}"
  done
  assert_forwarded_dry_run_preview --dry-run=false --dry-run=1
  assert_forwarded_dry_run_preview --timeout=10 --dry-run=1
}

@test "stop runs normal flow for forwarded falsy --dry-run values and preserves wrapper --dry-run (base#2573)" {
  record_stop_effects
  local flag
  for flag in --dry-run=0 --dry-run=f --dry-run=F --dry-run=FALSE --dry-run=False; do
    assert_normal_stop_flow "${flag}"
  done
  for flag in --dry-run=false --dry-run=0; do
    reset_stop_effects
    printf 'input: --dry-run --prune -- %s\n' "${flag}"
    DRY_RUN_EXPECTED=true check_down " <${flag}>" --dry-run --prune -- "${flag}"
    assert_no_stop_effects
  done
}

@test "stop runs normal flow when forwarded --dry-run is overridden, an option value, or after second -- (base#2573)" {
  record_stop_effects
  assert_normal_stop_flow --dry-run --dry-run=false
  assert_normal_stop_flow --dry-run=true --dry-run=0
  assert_normal_stop_flow --rmi --dry-run
  assert_normal_stop_flow --timeout --dry-run
  assert_normal_stop_flow -t --dry-run
  assert_normal_stop_flow -- --dry-run
}

@test "stop propagates compose failure without hooks or cleanup for invalid forwarded boolean values (base#2573)" {
  record_stop_effects
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOF'
_compose_project() {
  printf 'compose dry=%s <%s>\n' "${DRY_RUN}" "$*"
  return 42
}
EOF
  local flag
  for flag in --dry-run=yes --help=yes --help= --dry-run=; do
    reset_stop_effects
    printf 'input: --prune -- %s\n' "${flag}"
    run -42 bash "${SANDBOX}/stop.sh" --prune -- "${flag}"
    grep -Fx -- "compose dry=false <down --remove-orphans ${flag}>" <<< "${output}"
    assert_no_stop_effects
  done
}

@test "stop skips hooks and cleanup for forwarded -h=true (base#2573)" {
  record_stop_effects
  assert_forwarded_help_skipped -h=true
}

@test "stop runs normal flow when forwarded -h is overridden by --help=false (base#2573)" {
  record_stop_effects
  assert_normal_stop_flow -h --help=false
}

@test "stop runs normal flow when a short-flag cluster ending in -t takes -h as its value (base#2573)" {
  record_stop_effects
  assert_normal_stop_flow -vt -h
}

@test "stop runs normal flow for forwarded -h=false alone or in a short-flag cluster (base#2573)" {
  record_stop_effects
  assert_normal_stop_flow -h=false
  assert_normal_stop_flow -vh=false
}

@test "stop skips hooks and cleanup for forwarded -h after an override, an attached value or a service name (base#2573)" {
  record_stop_effects
  assert_forwarded_help_skipped --help=false -h
  assert_forwarded_help_skipped -vt5 -h
  assert_forwarded_help_skipped -t=5 -h
  assert_forwarded_help_skipped foo --help
}

@test "stop skips hooks and cleanup when any forwarded boolean value is invalid (base#2573)" {
  record_stop_effects
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOF'
_compose_project() {
  printf 'compose dry=%s <%s>\n' "${DRY_RUN}" "$*"
  return 42
}
EOF
  local input
  local -a args
  for input in '--help=yes --help=false' '--dry-run=yes --dry-run=false' '-h=yes' '--help --help=yes' '--help --dry-run=yes'; do
    read -ra args <<< "${input}"
    reset_stop_effects
    printf 'input: --prune -- %s\n' "${input}"
    run -42 bash "${SANDBOX}/stop.sh" --prune -- "${args[@]}"
    grep -Fx -- "compose dry=false <down --remove-orphans ${input}>" <<< "${output}"
    assert_no_stop_effects
  done
}

@test "stop ignores COMPOSE_ONLY=true from .env.generated during --prune --dry-run (base#2573)" {
  record_stop_effects
  printf 'COMPOSE_ONLY=true\n' > "${SANDBOX}/.env.generated"
  DRY_RUN_EXPECTED=true check_down '' --prune --dry-run
  grep -q '^docker ps --all ' "${BATS_TEST_TMPDIR}/docker.log"
  assert_no_stop_effects
}

@test "stop ignores COMPOSE_ONLY=true from .env.generated during --prune (base#2573)" {
  record_stop_effects
  printf 'COMPOSE_ONLY=true\n' > "${SANDBOX}/.env.generated"
  check_down '' --prune
  grep -q '^docker ps --all ' "${BATS_TEST_TMPDIR}/docker.log"
  assert_hook_argv pre --prune
  assert_hook_argv post --prune
  grep -q '^docker network prune ' "${BATS_TEST_TMPDIR}/docker.log"
  grep -q '^docker image prune ' "${BATS_TEST_TMPDIR}/docker.log"
  [[ -e "${BATS_TEST_TMPDIR}/reclaimed" ]]
}

@test "stop ignores COMPOSE_ONLY=false from .env.generated for forwarded --help (base#2573)" {
  record_stop_effects
  printf 'COMPOSE_ONLY=false\n' > "${SANDBOX}/.env.generated"
  check_down ' <--help>' --prune -- --help
  assert_no_stop_effects
  run grep -E '^docker ps ' "${BATS_TEST_TMPDIR}/docker.log"
  [ "$status" -eq 1 ]
}

@test "stop preserves exported COMPOSE_ONLY and leaves it unset when absent for hooks and compose down (base#2573)" {
  local kind
  for kind in pre post; do
    cat >> "${SANDBOX}/script/hooks/${kind}/stop.sh" <<'EOF'
printf '%s=%s\n' "$(basename "$(dirname "$0")")" "${COMPOSE_ONLY-unset}" >> "${HOOK_ARGV_DIR}/env.log"
EOF
  done
  cat >> "${SANDBOX}/.base/dist/script/docker/lib/_lib.sh" <<'EOF'
_compose_project() {
  bash -c 'printf "%s=%s\n" "$1" "${COMPOSE_ONLY-unset}"' docker "$@" >> "${HOOK_ARGV_DIR}/env.log"
}
EOF

  unset COMPOSE_ONLY
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_equal "$(cat "${HOOK_ARGV_DIR}/env.log")" $'pre=unset\ndown=unset\npost=unset'

  : > "${HOOK_ARGV_DIR}/env.log"
  export COMPOSE_ONLY=custom
  run bash "${SANDBOX}/stop.sh"
  assert_success
  assert_equal "$(cat "${HOOK_ARGV_DIR}/env.log")" $'pre=custom\ndown=custom\npost=custom'
}
