#!/usr/bin/env bash
# stop.sh - Stop and remove Docker containers

set -euo pipefail

# Shared wrapper preamble (sub-task A): resolve FILE_PATH across the
# symlink / script-subfolder / direct / /lint layouts, honor -C/--chdir,
# and source _lib.sh -- all in lib/bootstrap.sh. See build.sh for the
# locator rationale.
_bootstrap_self="$(readlink -f -- "${BASH_SOURCE[0]:-$0}" 2>/dev/null || printf '%s' "${BASH_SOURCE[0]:-$0}")"
for _bootstrap_cand in \
  "$(dirname -- "${_bootstrap_self}")/../lib/bootstrap.sh" \
  "$(dirname -- "${_bootstrap_self}")/lib/bootstrap.sh" \
  "$(dirname -- "${_bootstrap_self}")/.base/dist/script/docker/lib/bootstrap.sh"; do
  if [[ -f "${_bootstrap_cand}" ]]; then
    # shellcheck source=dist/script/docker/lib/bootstrap.sh
    source "${_bootstrap_cand}"
    break
  fi
done
unset _bootstrap_self _bootstrap_cand
if ! declare -F _bootstrap >/dev/null 2>&1; then
  printf '[stop] ERROR: cannot find lib/bootstrap.sh (which sources _lib.sh) -- broken install?\n' >&2
  exit 1
fi
# _bootstrap also sources the wrapper runtime (lib/wrapper.sh) after
# _lib.sh, so _wrapper_lang_prepass is in scope below.
_bootstrap "$@"

usage() {
  case "${_LANG}" in
    zh-TW)
      cat >&2 <<'EOF'
用法: ./stop.sh [-h] [-C|--chdir DIR] [--prune] [--dry-run] [-v|--verbose] [-vv|--very-verbose] [--lang LANG] [--] [COMPOSE_ARGS...]

停止並移除容器。

選項:
  -h, --help        顯示此說明
  -C, --chdir DIR   對 DIR 下的 repo 執行（不改變呼叫者 cwd），類似 git -C
  --prune           stop 完後順手清 orphan networks (--filter until=10m) +
                    dangling images (--filter until=24h)。完整 prune（含
                    buildx cache / volumes）請用 ./prune.sh。
  --lang LANG       設定訊息語言（預設: en）
  --dry-run         只印出將執行的 docker 指令，不實際執行
  -v, --verbose     先列出該 compose project 下的 container（名稱 + 狀態），
                    再執行 down。讓 stop 流程的可見訊號跟 build/run/exec 對齊。
  -vv, --very-verbose
                    -v 再加 wrapper 本身的 bash trace（set -x）。
  --                停止解析 wrapper 選項，後續參數原樣交給 docker compose down。
                    注意：stop -v 在停止前列出容器，stop -- -v 會刪除專案的 volume。
                    -- 後的 --dry-run 預覽整個流程，--help 或 -h（含 -vh）直接顯示 Compose 說明。
                    兩者可用 = 指定布林值，省略為真。真值 1/t/T/true/True/TRUE，假值 0/f/F/false/False/FALSE。
                    預覽、說明或布林值無效時，略過 hook、清理與回收。
EOF
      ;;
    zh-CN)
      cat >&2 <<'EOF'
用法: ./stop.sh [-h] [-C|--chdir DIR] [--prune] [--dry-run] [-v|--verbose] [-vv|--very-verbose] [--lang LANG] [--] [COMPOSE_ARGS...]

停止并移除容器。

选项:
  -h, --help        显示此说明
  -C, --chdir DIR   对 DIR 下的 repo 执行（不改变调用者 cwd），类似 git -C
  --prune           stop 完后顺手清 orphan networks (--filter until=10m) +
                    dangling images (--filter until=24h)。完整 prune（含
                    buildx cache / volumes）请用 ./prune.sh。
  --lang LANG       设置消息语言（默认: en）
  --dry-run         只打印将执行的 docker 命令，不实际执行
  -v, --verbose     先列出该 compose project 下的 container（名称 + 状态），
                    再执行 down。让 stop 流程的可见信号跟 build/run/exec 对齐。
  -vv, --very-verbose
                    -v 再加 wrapper 本身的 bash trace（set -x）。
  --                停止解析 wrapper 选项，后续参数原样交给 docker compose down。
                    注意：stop -v 在停止前列出容器，stop -- -v 会删除项目的 volume。
                    -- 后的 --dry-run 预览整个流程，--help 或 -h（含 -vh）直接显示 Compose 帮助。
                    两者可用 = 指定布尔值，省略为真。真值 1/t/T/true/True/TRUE，假值 0/f/F/false/False/FALSE。
                    预览、帮助或布尔值无效时，跳过 hook、清理与回收。
EOF
      ;;
    ja)
      cat >&2 <<'EOF'
使用法: ./stop.sh [-h] [-C|--chdir DIR] [--prune] [--dry-run] [-v|--verbose] [-vv|--very-verbose] [--lang LANG] [--] [COMPOSE_ARGS...]

コンテナを停止・削除します。

オプション:
  -h, --help        このヘルプを表示
  -C, --chdir DIR   DIR 配下の repo に対して実行（呼び出し側の cwd は変えない）
  --prune           stop 完了後に orphan network (--filter until=10m) と
                    dangling image (--filter until=24h) も整理。完全 prune
                    （buildx cache / volume 含む）は ./prune.sh を使用。
  --lang LANG       メッセージ言語を設定（デフォルト: en）
  --dry-run         実行される docker コマンドを表示するのみ（実行はしない）
  -v, --verbose     compose project 配下のコンテナ（名前と状態）を down の
                    前に出力。stop の可視シグナルを build/run/exec と揃える。
  -vv, --very-verbose
                    -v に加え wrapper 自体の bash trace（set -x）。
  --                wrapper オプションの解析を終了し、以降の引数をそのまま docker compose down に渡す。
                    注意：stop -v は停止前にコンテナ一覧を表示し、stop -- -v はプロジェクトの volume を削除します。
                    -- の後の --dry-run は全処理をプレビューし、--help または -h（-vh も可）は Compose のヘルプを表示します。
                    どちらも = で真偽値を指定できます。真は 1/t/T/true/True/TRUE（省略時）、偽は 0/f/F/false/False/FALSE です。
                    プレビュー、ヘルプ表示、無効な真偽値の場合は hook、削除、自動回収を省略します。
EOF
      ;;
    *)
      cat >&2 <<'EOF'
Usage: ./stop.sh [-h] [-C|--chdir DIR] [--prune] [--dry-run] [-v|--verbose] [-vv|--very-verbose] [--lang LANG] [--] [COMPOSE_ARGS...]

Stop and remove containers.

Options:
  -h, --help        Show this help
  -C, --chdir DIR   Operate on the repo at DIR without changing the caller's cwd
                    (mirrors git -C)
  --prune           After stopping, also reclaim orphan networks
                    (--filter until=10m) and dangling images
                    (--filter until=24h). For a richer clean (buildx
                    cache / volumes), use ./prune.sh.
  --lang LANG       Set message language (default: en)
  --dry-run         Print the docker commands that would run, but do not execute
  -v, --verbose     List the containers belonging to this compose project (name
                    + state) before tearing them down. Gives the stop flow a
                    real visible signal in parity with build/run/exec, instead
                    of the previous no-op BUILDKIT_PROGRESS=plain export.
  -vv, --very-verbose
                    -v plus bash trace (set -x) on the wrapper itself.
  --                Stop parsing wrapper options and forward remaining arguments
                    as-is to docker compose down.
                    Warning: stop -v lists containers, whereas stop -- -v
                    removes project volumes.
                    After --, --dry-run previews the entire stop. --help or -h
                    (including -vh) shows Compose help directly. Both accept
                    =1/t/T/true/True/TRUE (default true) or =0/f/F/false/False/FALSE.
                    Preview, help and invalid boolean values skip hooks,
                    pruning and automatic reclamation.
EOF
      ;;
  esac
  exit 0
}

PASSTHROUGH=()

# COMPOSE_PROFILES='*' (compose v2.32+ wildcard) activates every profile in
# compose.yaml so `compose down` actually visits profile-gated services
# (auto-emitted headless / gui / test stages). Without this, profile-
# gated containers are silently skipped and remain running. --remove-orphans
# additionally catches containers from prior compose.yaml shapes that the
# current file no longer declares.
#
# -v / --verbose: list the containers belonging to the compose project
# before tearing them down. This gives the user a real signal instead of
# the previous no-op (the BUILDKIT_PROGRESS=plain env had zero effect on
# `compose down`,).
_down_project() {
  _compute_project_name
  if [[ "${VERBOSE:-}" == true ]]; then
    # _compute_project_name above guarantees PROJECT_NAME. Re-deriving a
    # fallback here would be a second producer of the same name, and the
    # -p that follows would not necessarily use it.
    local _project_name="${PROJECT_NAME}"
    local _matches
    _matches="$(docker ps -a \
      --filter "label=com.docker.compose.project=${_project_name}" \
      --format '{{.Names}} ({{.State}})' 2>/dev/null || true)"
    if [[ -n "${_matches}" ]]; then
      _log_info stop stop_teardown "display=Tearing down containers in project ${_project_name}:" "project=${_project_name}"
      printf '%s\n' "${_matches}" | sed 's/^/  /' >&2
    else
      _log_info stop stop_no_containers "display=No containers found for project ${_project_name}" "project=${_project_name}"
    fi
  fi
  _wrapper_down_project stop "${PASSTHROUGH[@]}"
}

_compose_bool() {
  case "$1" in
    1|t|T|TRUE|true|True) printf true ;;
    0|f|F|FALSE|false|False) printf false ;;
    *) return 1 ;;
  esac
}

_check_passthrough_flags() {
  local arg short value preview=false help=false
  while (( $# )); do
    arg="$1"
    shift
    case "${arg}" in
      --) break ;;
      --rmi|--timeout)
        if (( $# )); then shift; fi
        ;;
      --help|--dry-run) set -- "${arg}=true" "$@" ;;
      --help=*|--dry-run=*)
        if ! value="$(_compose_bool "${arg#*=}")"; then
          _STOP_COMPOSE_ONLY=true
          return
        fi
        if [[ "${arg}" == --help=* ]]; then
          help="${value}"
        else
          preview="${value}"
        fi
        ;;
      --*) ;;
      -?*)
        short="${arg#-}"
        while [[ -n "${short}" ]]; do
          case "${short}" in
            t) if (( $# )); then shift; fi; break ;;
            t*|v=*) break ;;
            h=*) set -- "--help${short#h}" "$@"; break ;;
            h*) help=true ;;
            v*) ;;
            *) break ;;
          esac
          short="${short:1}"
        done
        ;;
    esac
  done
  _STOP_COMPOSE_ONLY="${help}"
  if [[ "${preview}" == true ]]; then DRY_RUN=true; fi
}

_parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --)
        shift
        PASSTHROUGH+=("$@")
        _check_passthrough_flags "$@"
        break
        ;;
      -h|--help)
        usage
        ;;
      -C|--chdir)
        shift 2
        ;;
      --prune)
        DO_PRUNE=true
        shift
        ;;
      --dry-run)
        DRY_RUN=true
        shift
        ;;
      -v|--verbose)
        VERBOSE=true
        export BUILDKIT_PROGRESS=plain
        shift
        ;;
      -vv|--very-verbose)
        VERBOSE=true
        export BUILDKIT_PROGRESS=plain
        set -x
        shift
        ;;
      --lang)
        _LANG="${2:?"--lang requires a value (en|zh-TW|zh-CN|ja)"}"
        _sanitize_lang _LANG "stop"
        shift 2
        ;;
      *)
        PASSTHROUGH+=("$1")
        shift
        ;;
    esac
  done
}

main() {
  local -a ORIG_ARGV=("$@")
  _transcript_begin
  _wrapper_lang_prepass stop "$@"

  local DO_PRUNE=false
  local _STOP_COMPOSE_ONLY=false
  local VERBOSE=false
  DRY_RUN=false

  _parse_args "$@"
  export DRY_RUN
  _run_stop "${_STOP_COMPOSE_ONLY}" "${PASSTHROUGH[@]}"
}

_run_stop() {
  # Load .env.generated so DOCKER_HUB_USER / IMAGE_NAME are available
  # below. OPTIONAL: a self-managed checkout (base itself) has no such
  # cache and never will, and the verb that ENDS a flow must not be the
  # one verb in it that refuses to run there.
  _load_env_optional "${FILE_PATH}/.env.generated"

  PASSTHROUGH=("${@:2}")
  if [[ "$1" == true ]]; then
    _compute_project_name
    DRY_RUN=false COMPOSE_PROFILES='*' _compose_project down --remove-orphans "${PASSTHROUGH[@]}"
    return
  fi

  # pre-stop hook fires after env load, before docker stop.
  # Skipped under --dry-run.
  _run_pre_hook stop "${ORIG_ARGV[@]+"${ORIG_ARGV[@]}"}" || exit $?

  _down_project

  _maybe_prune

  _reclaim_after_stop || true

  # post-stop hook fires at end of main, after compose down +
  # opt-in prune are complete.
  _run_post_hook stop "${ORIG_ARGV[@]+"${ORIG_ARGV[@]}"}"
}

# _maybe_prune runs the opt-in --prune cleanup after compose down has
# released the active networks/containers for this project. Lightweight
# fixed-grace prune (10m for networks, 24h for images); for richer
# control use ./prune.sh. No-op when --prune was not passed.
_maybe_prune() {
  [[ "${DO_PRUNE}" == true ]] || return 0
  local -a _net_cmd=(docker network prune -f --filter "until=10m")
  local -a _img_cmd=(docker image   prune -f --filter "until=24h")
  if [[ "${DRY_RUN}" == true ]]; then
    _dry_run_cmd "${_net_cmd[@]}"
    _dry_run_cmd "${_img_cmd[@]}"
    return 0
  fi
  _log_info stop stop_prune_networks "display=Pruning orphan networks (until=10m)..."
  "${_net_cmd[@]}" || true
  _log_info stop stop_prune_images "display=Pruning dangling images (until=24h)..."
  "${_img_cmd[@]}" || true
}

# _reclaim_after_stop runs the scoped reclaim (lib/project_reclaim.sh)
# unconditionally after the project is down.
#
# `stop` is the verb a user reaches for when they are DONE, so it is the
# verb that has to leave the machine as it found it. It was reasonable to
# expect that it already did: the gap the 417 orphaned networks came
# through was not a missing tool, it was that the only tool was
# opt-in (`--prune`) and daemon-wide, so nobody could reach for it without
# first judging what else on a shared host was mid-flight.
#
# UNCONDITIONAL, where --prune stays opt-in, because the two are not the
# same act. --prune runs `docker {network,image} prune` across the whole
# daemon and can reach a sibling tenant's artifacts; this removes only what
# it can prove belongs to a base checkout that no longer exists, so there
# is nothing for the user to weigh and therefore nothing to ask.
#
# The caller discards the status (`|| true`) on purpose. `stop` reports
# whether the project came down; a network that could not be collected is
# not a failure to stop, and a stop that started reporting one would be a
# stop people stop trusting. The reclaim logs its own refusal, and the next
# stop or test sweeps again.
#
# It is handed no root, and that is what makes it safe to ship. This file
# is vendored into every downstream repo as `.base/`, so the sweep it calls
# runs from a consumer's checkout far more often than from base's. The rule
# that came first took a root, enumerated THAT repository's worktrees and
# deleted every base project outside them -- so in a consumer, where none
# of base's checkouts is in the list, it removed the network of every live
# base project on the host. The sweep now reads the checkout path off each
# artifact, which is the same answer in a consumer as it is in base: it
# collects base's dead-checkout networks wherever it is run, and touches
# nothing that a consumer's own compose created, because a consumer's
# compose stamps no such label.
_reclaim_after_stop() {
  _reclaim_orphan_projects \
    || _log_warn stop stop_reclaim_failed \
      "display=scoped reclaim after stop failed; leaving it for the next run (the stop itself succeeded)."
}

main "$@"
