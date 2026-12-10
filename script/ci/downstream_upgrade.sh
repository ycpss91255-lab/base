#!/usr/bin/env bash

set -euo pipefail

_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")/../.." && pwd -P)"
readonly _ROOT
readonly _CANDIDATE="v99.0.0"
readonly _VIA="v0.43.0-rc9"
readonly _SCENARIOS=("from:v0.43.0-rc9" "from:v0.42.0")

_usage() {
  cat <<'EOF'
Usage: script/ci/downstream_upgrade.sh [SCENARIO...]

Upgrade throwaway downstream repos to this checkout's HEAD with the
upgrade.sh they already have installed, then build and run them.
With no SCENARIO every one below runs. Prints one Markdown table.

Scenarios:
  from:<tag>   a new repo on release <tag>, with user settings;
               v0.42.x goes to v0.43.0-rc9 first

Env:
  CI_RUN_KEY            required; every docker name carries it
  TEST_TOOLS_IMAGE      tooling image for the lint stage; built when unset
  GITHUB_STEP_SUMMARY   also receives the table when set

Exit: 0 every check passed, 1 a check failed, 2 bad usage or environment
EOF
}

_die() {
  echo "ERROR: downstream_upgrade.sh: $*" >&2
  exit 2
}

_row() {
  local label="${1//|/\\|}" status="$2" seconds="$3"
  printf '| %s | %s | %s | %s |\n' "${SCENARIO}" "${label}" "${status}" "${seconds}" >> "${TABLE}"
  [[ "${status}" == "pass" ]] || FAILED=1
}

_try() {
  local label="$1" start="${SECONDS}" rc=0
  shift
  printf '\n==> [%s] %s\n' "${SCENARIO}" "${label}"
  "$@" </dev/null || rc=$?
  if [[ "${rc}" == 0 ]]; then
    _row "${label}" pass "$(( SECONDS - start ))s"
  else
    _row "${label}" "FAIL (exit ${rc})" "$(( SECONDS - start ))s"
  fi
  return "${rc}"
}

_same() {
  echo "got '${1}', want '${2}'"
  [[ "${1}" == "${2}" ]]
}

_in_container() {
  QUIET=1 ./script/exec.sh "$@" </dev/null 2>/dev/null | tr -d '\r' | tail -n1
}

_clean_tree() {
  git status --short
  [[ -z "$(git status --porcelain)" ]]
}

_no_leftovers() {
  local names
  names="$(docker ps -a --format '{{.Names}}'; docker network ls --format '{{.Name}}')"
  ! grep -F "${REPO_NAME}" <<< "${names}"
}

_free_port() {
  local port _
  for _ in {1..50}; do
    port="$(( 20000 + RANDOM % 20000 ))"
    if ! (exec 3<> "/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
      echo "${port}"
      return 0
    fi
  done
  return 1
}

_prepare_candidate() {
  REMOTE="${WORK}/base"
  git clone -q "${_ROOT}" "${REMOTE}"
  git -C "${REMOTE}" checkout -q --detach "$(git -C "${_ROOT}" rev-parse HEAD)"
  echo "${_CANDIDATE}" > "${REMOTE}/.version"
  git -C "${REMOTE}" commit -q --no-verify -am "candidate ${_CANDIDATE}"
  git -C "${REMOTE}" tag "${_CANDIDATE}"
}

_new_repo() {
  REPO_NAME="$1"
  REPO_DIR="${WORK}/${REPO_NAME}_ws/src"
  mkdir -p "${REPO_DIR}"
  cd "${REPO_DIR}"
  git init -q -b main
  git commit -q --allow-empty -m init
}

_upgrade() {
  env TEMPLATE_REMOTE="${REMOTE}" ./.base/dist/script/base/upgrade.sh "$1"
}

_repo_state() {
  git rev-parse HEAD
  git write-tree
  git status --porcelain
}

_refused() {
  local before
  before="$(_repo_state)"
  if _upgrade "${_CANDIDATE}"; then
    echo "the direct upgrade was accepted"
    return 1
  fi
  _same "$(_repo_state)" "${before}"
}

_upgrade_via() {
  _upgrade "${_VIA}" || return 1
  [[ -n "$(git status --porcelain)" ]] || return 0
  git add -A && git commit -q --no-verify -m "after ${_VIA}"
}

_configure() {
  ./script/setup.sh set deploy.gpu_mode off || return 1
  ./script/setup.sh set network.mode bridge || return 1
  ./script/setup.sh add network.port "${PORT}:8080" || return 1
  ./script/setup.sh set network.ipc private || return 1
  ./script/setup.sh set resources.shm_size 256m || return 1
  ./script/setup.sh add volumes.mount "${DATA_DIR}:/data" || return 1
  ./script/setup.sh add environment.env E2E_SETUP=from-setup || return 1
  mkdir -p "${DATA_DIR}"
  echo from-host > "${DATA_DIR}/probe"
  echo E2E_LOCAL=from-local > "${LOCAL_ENV}"
  printf '#!/usr/bin/env bash\ntouch .git/e2e_hook\n' > script/hooks/pre/build.sh
  chmod +x script/hooks/pre/build.sh
  cp script/hooks/pre/build.sh "${WORK}/hook.sh"
  git add -A && git commit -q --no-verify -m "user settings"
}

_assert_container() {
  local cname
  _try "environment entry is in the container" \
    _same "$(_in_container printenv E2E_SETUP)" from-setup || true
  _try ".env.local entry is in the container" \
    _same "$(_in_container printenv E2E_LOCAL)" from-local || true
  _try "mounted host file is readable" \
    _same "$(_in_container cat /data/probe)" from-host || true
  _try "shm_size is applied" \
    _same "$(_in_container df -m --output=size /dev/shm | tr -d ' ')" 256 || true
  cname="$(docker ps --filter "name=${REPO_NAME}" --format '{{.Names}}')"
  _try "port is published" \
    _same "$(docker port "${cname}" 8080/tcp | sed -n '1s/.*://p')" "${PORT}" || true
}

_scenario_from() {
  local tag="$1" old=0 configured
  _new_repo "e2e_up_${tag//./-}-ci-${CI_RUN_KEY}"
  PORT="$(_free_port)" || return 1
  DATA_DIR="${WORK}/${REPO_NAME}_data"
  LOCAL_ENV=.env.local
  [[ "${tag}" == v0.42.* ]] && LOCAL_ENV=.env && old=1
  _try "install ${tag}" git subtree add -q --prefix=.base "${REMOTE}" "${tag}" --squash || return 1
  _try "init with ${tag}" ./.base/dist/script/base/init.sh || return 1
  _try "change settings" _configure || return 1
  configured="$(git rev-parse HEAD)"
  if [[ "${old}" == 1 ]]; then
    if grep -q require_support_floor "${REMOTE}/dist/script/base/init.sh"; then
      _try "direct upgrade is refused, repo unchanged" _refused || true
      git reset -q --hard "${configured}" && git clean -qfd
    fi
    _try "upgrade to ${_VIA} first" _upgrade_via || return 1
  fi
  _try "upgrade with the installed upgrade.sh" _upgrade "${_CANDIDATE}" || return 1
  _try ".base is the candidate" _same "$(cat .base/.version)" "${_CANDIDATE}" || true
  _try "working tree is clean" _clean_tree || true
  _try "user hook is unchanged" cmp "${WORK}/hook.sh" script/hooks/pre/build.sh || true
  _try "build test" ./script/build.sh test || return 1
  _try "user hook ran" test -e .git/e2e_hook || true
  _try "build devel" ./script/build.sh devel || return 1
  _try "run -d" ./script/run.sh -d || return 1
  _assert_container
  _try "stop" ./script/stop.sh || true
  _try "nothing is left behind" _no_leftovers || true
}

_cleanup() {
  rm -rf -- "${WORK}" 2>/dev/null || true
}

main() {
  local scenario tag
  local -a picked=()
  while (( $# > 0 )); do
    case "$1" in
      -h|--help) _usage; exit 0 ;;
      from:v*) picked+=("$1") ;;
      *) _usage >&2; _die "unknown scenario '$1'" ;;
    esac
    shift
  done
  (( ${#picked[@]} > 0 )) || picked=("${_SCENARIOS[@]}")
  [[ -n "${CI_RUN_KEY:-}" ]] || _die "CI_RUN_KEY is required"
  for scenario in "${picked[@]}"; do
    tag="${scenario#from:}"
    git -C "${_ROOT}" rev-parse -q --verify "refs/tags/${tag}^{commit}" >/dev/null \
      || _die "tag ${tag} is not in this checkout; fetch the tags first"
  done

  export GIT_AUTHOR_NAME=e2e GIT_AUTHOR_EMAIL=e2e@example.invalid
  export GIT_COMMITTER_NAME=e2e GIT_COMMITTER_EMAIL=e2e@example.invalid
  WORK="$(mktemp -d)"
  trap _cleanup EXIT
  TABLE="${WORK}/table.md"
  FAILED=0
  _prepare_candidate || _die "cannot prepare the candidate base"
  {
    printf '## Downstream upgrade: %s\n\n' "$(git -C "${_ROOT}" rev-parse HEAD)"
    printf '| Scenario | Step | Result | Time |\n|---|---|---|---|\n'
  } > "${TABLE}"

  for scenario in "${picked[@]}"; do
    SCENARIO="${scenario}"
    _scenario_from "${scenario#from:}" || FAILED=1
  done

  printf '\n'
  cat "${TABLE}"
  [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || cat "${TABLE}" >> "${GITHUB_STEP_SUMMARY}"
  return "${FAILED}"
}

main "$@"
