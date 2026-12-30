#!/usr/bin/env bash

_RETIRED_COMMANDS=(
  'script|build.sh|just docker build'
  'script|run.sh|just docker run'
  'script|exec.sh|just docker exec'
  'script|stop.sh|just docker stop'
  'script|prune.sh|just docker prune'
  'script|setup.sh|just docker setup'
  'script|setup_tui.sh|just docker setup-tui'
  'script|tui.sh|just docker setup-tui'
  'make|build|just docker build'
  'make|run|just docker run'
  'make|start|just docker start'
  'make|exec|just docker exec'
  'make|stop|just docker stop'
  'make|prune|just docker prune'
  'make|setup|just docker setup'
  'make|setup-tui|just docker setup-tui'
  'make|upgrade|just base upgrade'
  'make|upgrade-check|just base update'
  'just|build|just docker build'
  'just|run|just docker run'
  'just|start|just docker start'
  'just|exec|just docker exec'
  'just|stop|just docker stop'
  'just|prune|just docker prune'
  'just|setup|just docker setup'
  'just|setup-tui|just docker setup-tui'
  'just|upgrade|just base upgrade'
  'just|upgrade-check|just base update'
  'make -f Makefile.ci|init|just base init'
  'make -f Makefile.ci|upgrade|just base upgrade'
  'make -f Makefile.ci|upgrade-check|just base update'
)

_retired_targets() {
  local row entry name target old recipes="$root/script/local/justfile.local"
  for row in "${_RETIRED_COMMANDS[@]}"; do
    IFS='|' read -r entry name target <<< "$row"
    old="$entry $name"
    case "$entry" in
      script)
        [[ ! -f "$root/$name" ]] || continue
        old="./$name" ;;
      make*) [[ ! -f "$root/Makefile" ]] || continue ;;
      just)
        if [[ -f "$recipes" ]] && grep -Eq "^$name([[:blank:]]+[^:]*)?:([^=]|$)" "$recipes"; then
          continue
        fi ;;
    esac
    targets["$old"]="$target"
  done
}

_retired_hit() {
  local old="$1"
  [[ -z "${seen[$old]:-}" ]] || return 0
  seen["$old"]=1
  if [[ -n "$heading" ]]; then
    _log_warn init retired_command_in_docs "display=$heading"
    heading=''
  fi
  _log_warn init retired_command_in_docs "display=$file:$number: $old -> $2"
}

_retired_segment() {
  local segment="$1" token old rest
  local -a words=()
  local command='^[[:blank:]]*((make|just)[[:blank:]]+(-f[[:blank:]]+Makefile[.]ci[[:blank:]]+|docker[[:blank:]]+)?[[:alnum:]_-]+)([[:space:]]|$)'
  local script='(^|[[:space:]("'\''])([.]/(script/)?[[:alnum:]_-]+[.]sh)([[:space:])"'\'',]|$)'
  if [[ "$segment" =~ $command ]]; then
    read -r -a words <<< "${BASH_REMATCH[1]}"
    old="${words[*]}"
    rest="${segment#"${BASH_REMATCH[0]}"}"
    _retired_wrapper "$old" "$rest"
  fi
  while [[ "$segment" =~ $script ]]; do
    token="${BASH_REMATCH[0]}"
    old="${BASH_REMATCH[2]}"
    segment=" ${segment#*"$token"}"
    _retired_wrapper "$old" "$segment"
  done
}

_retired_wrapper() {
  local old="$1" args=" $2 "
  if [[ -n "${targets[$old]:-}" ]]; then
    _retired_hit "$old" "${targets[$old]}"
  elif [[ "$old" != ./script/*.sh && "$old" != 'just docker '* ]]; then
    return 0
  fi
  args="${args%% #*} "
  if [[ "$args" =~ [[:space:]]--no-env[[:space:]] ]]; then
    _retired_hit --no-env "$remove"
  fi
  if [[ "${targets[$old]:-$old}" == 'just docker build' || "$old" == ./script/build.sh ]]; then
    if [[ "$args" =~ [[:space:]]--build-arg[=[:space:]] ]]; then
      _retired_hit --build-arg 'setup.toml [[build.args]]'
    fi
  fi
}

_retired_line() {
  local line="$1" separator='&&|[;|$`]' delimiter
  local -A seen=()
  if [[ "$file" == Dockerfile* ]]; then
    [[ "$line" =~ ^[[:blank:]]*# ]] || return 0
    line="${line#*#}"
  fi
  while [[ "$line" =~ $separator ]]; do
    delimiter="${BASH_REMATCH[0]}"
    _retired_segment "${line%%"$delimiter"*}"
    line="${line#*"$delimiter"}"
  done
  _retired_segment "$line"
}

_warn_retired_command_docs() {
  local root="$1" subtree="${2%/}" file number line heading remove
  local -A targets=()
  case "${_LANG:-en}" in
    zh-TW) heading='文件中仍有已移除的指令，請更新下列位置。'; remove='刪除這個選項' ;;
    zh-CN) heading='文档中仍有已移除的命令，请更新以下位置。'; remove='删除这个选项' ;;
    ja) heading='ドキュメントに廃止されたコマンドがあります。次の箇所を更新してください。'; remove='このオプションを削除してください' ;;
    *) heading='Update these retired commands in your documentation.'; remove='Remove this option' ;;
  esac
  _retired_targets
  while IFS= read -r -d '' file && IFS= read -r -d '' number && IFS= read -r line; do
    [[ "$file" != "$subtree/"* && "${file##*/}" != CHANGELOG* ]] || continue
    [[ "$file" == doc/* || "$file" != */* ]] || continue
    _retired_line "$line" || :
  done < <(git -C "$root" grep -znIE '([.]/|make|just)' -- \
    ':(glob)README*' ':(glob)Dockerfile' ':(glob)Dockerfile.*' doc/ \
    ':!doc/changelog/' ':!doc/adr/' 2>/dev/null)
  return 0
}
