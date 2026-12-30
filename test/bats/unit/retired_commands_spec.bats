#!/usr/bin/env bats

setup() {
  load test_helper
  export LOG_FORMAT=text
  lib=/source/dist/script/docker/lib
  repo="${BATS_TEST_TMPDIR}/consumer"
  git init -q "$repo"
  cd "$repo"
  git config core.quotePath true
}

_scan() {
  assert [ -f "$lib/retired_commands.sh" ]
  run bash -eo pipefail -c '
    source "$1/i18n.sh"
    source "$1/log.sh"
    source "$1/retired_commands.sh"
    _LANG="$3"
    _warn_retired_command_docs "$2" doc/vendor
  ' bash "$lib" "${2:-$repo}" "${1:-en}"
  assert_success
}

_expect() {
  assert_line --partial "$1:$2: $3 -> $4"
}

@test "retired command mappings resolve to real docker and base recipes once per line" {
  local verb prefix old target line=0 count=0 module recipe
  local -a commands=() targets=()
  for verb in build run exec stop prune setup setup_tui tui; do
    commands+=("./$verb.sh")
    case "$verb" in
      tui|setup_tui) targets+=("docker setup-tui") ;;
      *) targets+=("docker $verb") ;;
    esac
  done
  for prefix in make just 'make -f Makefile.ci'; do
    if [[ "$prefix" == make\ * ]]; then
      commands+=("$prefix init")
      targets+=("base init")
    else
      for verb in build run start exec stop prune setup setup-tui; do
        commands+=("$prefix $verb")
        targets+=("docker $verb")
      done
    fi
    commands+=("$prefix upgrade" "$prefix upgrade-check")
    targets+=("base upgrade" "base update")
  done
  for old in "${commands[@]}"; do
    printf '%s && %s\n' "$old" "$old" >> README.md
  done
  git add README.md
  _scan
  for target in "${targets[@]}"; do
    old="${commands[line]}"
    line=$((line + 1))
    _expect README.md "$line" "$old" "just $target"
  done
  assert_equal "${#lines[@]}" "$((line + 1))"
  while read -r module recipe; do
    assert grep -Eq "^$recipe([[:blank:]]+[^:]*)?:" "/source/dist/script/$module/justfile.$module"
    count=$((count + 1))
  done < <(grep -Eo 'just (base|docker) [[:alnum:]_-]+' "$lib/retired_commands.sh" | cut -d' ' -f2-)
  assert [ "$count" -gt 0 ]
}
