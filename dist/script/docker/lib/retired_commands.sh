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
      make)
        [[ ! -f "$root/GNUmakefile" && ! -f "$root/makefile" && ! -f "$root/Makefile" ]] || continue ;;
      'make -f Makefile.ci') [[ ! -f "$root/Makefile.ci" ]] || continue ;;
      just)
        if [[ -f "$recipes" ]] && grep -Eq \
          -e "^@?$name([[:blank:]]+[^:]*)?:([^=]|$)" \
          -e "^mod[?]?[[:blank:]]+$name([[:blank:]]|$)" \
          -e "^alias[[:blank:]]+${name}[[:blank:]]*:=" "$recipes"; then
          continue
        fi ;;
    esac
    targets["$old"]="$target"
  done
}

_RETIRED_SCAN_AWK='
  function script_name(word,    path) {
    if (!index(word, "./")) return ""
    sub(/^.*[("\047=][.]\//, "./", word)
    sub(/^[*]+/, "", word)
    sub(/([])"\047*.,:!?]|。|，|：|！|？)+$/, "", word)
    if (word in retired) emit(word)
    else if (word !~ /^[.]\/script\/(build|run|exec|stop|prune|setup|setup_tui)[.]sh$/) return ""
    path = word
    sub(/^.*\//, "", path)
    sub(/[.]sh$/, "", path)
    return path
  }
  function scan(part,    words, count, j, cmd, word, verb, start, stopped, value, script) {
    count = split(part, words, " ")
    cmd = words[1] " " words[2]
    start = 3
    if (cmd == "make -f") {
      cmd = cmd " " words[3] " " words[4]
      start = 5
    }
    if (cmd in retired) {
      emit(cmd)
      verb = words[start - 1]
    } else if (words[1] == "just" && words[2] == "docker") {
      verb = words[3]
      start = 4
    } else start = 1
    for (j = start; j <= count; j++) {
      word = words[j]
      script = script_name(word)
      if (word == "--" || word ~ /^#/) stopped = 1
      if (stopped) continue
      if (value) { value = 0; continue }
      if (script != "" && !verb) { verb = script; continue }
      if (!verb) continue
      if (verb == "run" || verb == "exec") {
        if (word !~ /^-/ || word == "-") { stopped = 1; continue }
        value = word ~ /^(-t|--target|-C|--chdir|--lang)$/ || (verb == "run" && word == "--gui")
      }
      if (word == "--no-env") emit(word)
      if (verb == "build" && word ~ /^--build-arg(=|$)/) emit("--build-arg")
    }
  }
'

_retired_matches() {
  local IFS='|'
  LC_ALL=C tr '\000' '\037' | LC_ALL=C awk -v keys="${!targets[*]}" "$_RETIRED_SCAN_AWK"'
    BEGIN {
      FS = "\037"
      n = split(keys, names, /[|]/)
      for (i = 1; i <= n; i++) if (names[i] !~ /^--/) retired[names[i]] = 1
    }
    function emit(key) {
      if (seen[key] == NR) return
      seen[key] = NR
      printf "%s\037%s\037%s\n", $1, $2, key
    }
    {
      line = substr($0, length($1) + length($2) + 3)
      sub(/\r$/, "", line)
      if ($1 ~ /^Dockerfile/ && !sub(/^[[:blank:]]*#/, "", line)) next
      blocks = split(line, block, /`/)
      for (b = 1; b <= blocks; b++) {
        sub(/^[[:blank:]]*[$][[:blank:]]+/, "", block[b])
        parts = split(block[b], part, /&&|[;|]/)
        for (p = 1; p <= parts; p++) scan(part[p])
      }
    }' | LC_ALL=C tr '\037' '\000'
}

_warn_retired_command_docs() {
  local root="$1" subtree="${2%/}" file number old heading remove
  local -A targets=()
  case "${_LANG:-en}" in
    zh-TW) heading='文件中仍有已移除的指令，請更新下列位置。'; remove='刪除這個選項' ;;
    zh-CN) heading='文档中仍有已移除的命令，请更新以下位置。'; remove='删除这个选项' ;;
    ja) heading='ドキュメントに廃止されたコマンドがあります。次の箇所を更新してください。'; remove='このオプションを削除してください' ;;
    *) heading='Update these retired commands in your documentation.'; remove='Remove this option' ;;
  esac
  _retired_targets
  targets[--no-env]="$remove"
  targets[--build-arg]='setup.toml [[build.args]]'
  while IFS= read -r -d '' file && IFS= read -r -d '' number && IFS= read -r old; do
    [[ "$file" != "$subtree/"* && "${file##*/}" != CHANGELOG* ]] || continue
    [[ "$file" == doc/* || "$file" != */* ]] || continue
    if [[ -n "$heading" ]]; then
      _log_warn init retired_command_in_docs "display=$heading" || :
      heading=''
    fi
    _log_warn init retired_command_in_docs "display=$file:$number: $old -> ${targets[$old]}" || :
  done < <(git -C "$root" grep --no-color --no-column -znIE '([.]/|make|just)' -- \
    ':(glob)README*' ':(glob)Dockerfile' ':(glob)Dockerfile.*' doc/ \
    ':!doc/changelog/' ':!doc/adr/' 2>/dev/null | _retired_matches)
  return 0
}
