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
  cat > "${BATS_TEST_TMPDIR}/scan.sh" <<'EOF'
source "$1/i18n.sh"
source "$1/log.sh"
source "$1/retired_commands.sh"
_LANG="$3"
_warn_retired_command_docs "$2" doc/vendor
EOF
  local -a prefix=("${@:3}")
  run "${prefix[@]}" bash -euo pipefail "${BATS_TEST_TMPDIR}/scan.sh" "$lib" "${2:-$repo}" "${1:-en}"
  assert_success
}

_expect() {
  local line want="$1:$2: $3 -> $4"
  for line in "${lines[@]}"; do
    [[ "$line" != "$want" && "$line" != *" $want" ]] || return 0
  done
  fail "missing line: $want
$output"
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

@test "scan limits tracked docs and Dockerfile comments by path and preserves filenames" {
  mkdir -p doc/{adr,changelog,vendor,guides} .base other
  local file
  for file in doc/adr/a.md doc/changelog/a.md doc/vendor/README.md doc/guides/CHANGELOG.txt \
    .base/README.md other/README.md other/Dockerfile notes.txt; do
    echo './run.sh' > "$file"
  done
  echo './build.sh' > 'doc/guides/使用 手冊.txt'
  echo './stop.sh' > README.fr
  printf 'binary\0./run.sh\n' > doc/blob
  for file in Dockerfile Dockerfile.dev; do
    printf '%s\n' 'RUN ./run.sh' '  # just run' 'RUN true # ./stop.sh' > "$file"
  done
  git add -A
  echo './run.sh' > README.untracked
  _scan
  _expect 'doc/guides/使用 手冊.txt' 1 ./build.sh 'just docker build'
  _expect README.fr 1 ./stop.sh 'just docker stop'
  for file in Dockerfile Dockerfile.dev; do
    _expect "$file" 2 'just run' 'just docker run'
  done
  assert_equal "${#lines[@]}" 5
}

@test "scan matches complete commands at shell positions and ignores prose and valid paths" {
  printf '%s\n' 'make build && just run; make stop | just exec' '$ just start' \
    'Use `make prune` now' 'We just build images and make setup easy' \
    './build.sh.bak ./.base/dist/script/build.sh ../build.sh foo/build.sh' \
    'make builder' 'just build-x' './script/build.sh' 'just docker build' \
    'docker build --build-arg A=B .' 'setup.conf .env.example' > README
  git add README
  _scan
  _expect README 1 'make build' 'just docker build'
  _expect README 1 'just run' 'just docker run'
  _expect README 1 'make stop' 'just docker stop'
  _expect README 1 'just exec' 'just docker exec'
  _expect README 2 'just start' 'just docker start'
  _expect README 3 'make prune' 'just docker prune'
  assert_equal "${#lines[@]}" 7
}

@test "retired options belong only to the preceding wrapper in the same command" {
  printf '%s\n' './build.sh --no-env --build-arg A=B' './script/build.sh --build-arg X=Y' \
    'just docker build --no-env --build-arg Z=W' './script/run.sh --no-env' \
    'just docker run --build-arg A=B' 'just docker build && docker build --build-arg A=B' \
    './script/build.sh; echo --no-env' 'echo --no-env | just docker build' > README
  git add README
  _scan
  _expect README 1 ./build.sh 'just docker build'
  local n
  for n in 1 2 3; do
    assert_line --regexp "README:$n: --build-arg -> .*setup[.]toml.*\[\[build[.]args\]\]"
  done
  for n in 1 3 4; do
    assert_line --regexp "README:$n: --no-env -> .+"
  done
  assert_equal "${#lines[@]}" 8
}

@test "consumer scripts Makefile and local recipes suppress only owned commands" {
  mkdir -p script/local
  touch build.sh
  chmod +x build.sh
  echo 'run:' > Makefile
  echo 'stop:' > script/local/justfile.local
  printf '%s\n' './build.sh' 'make run' 'just stop' './run.sh' 'just build' > README
  git add -A
  _scan
  _expect README 4 ./run.sh 'just docker run'
  _expect README 5 'just build' 'just docker build'
  assert_equal "${#lines[@]}" 3
}

@test "scan stays silent outside git and for empty or current docs under pipefail" {
  mkdir "$BATS_TEST_TMPDIR/plain"
  echo './run.sh' > "$BATS_TEST_TMPDIR/plain/README"
  _scan
  assert_output ''
  echo 'just docker build' > README
  git add README
  _scan
  assert_output ''
  echo './run.sh' > README
  git add README
  _scan
  _expect README 1 ./run.sh 'just docker run'
  _scan en "$BATS_TEST_TMPDIR/plain"
  assert_output ''
}

@test "init warnings translate the heading and option removal in all four languages" {
  echo './build.sh --no-env' > README
  git add README
  local lang heading removal
  local -A headings=() removals=()
  for lang in en zh-TW zh-CN ja; do
    _scan "$lang"
    assert_equal "${#lines[@]}" 3
    assert_line --index 0 --regexp 'WARN +: .+'
    heading="${lines[0]#*WARN }"
    _expect README 1 ./build.sh 'just docker build'
    assert_line --regexp 'README:1: --no-env -> .+'
    removal="${output#*README:1: --no-env -> }"
    removal="${removal%%$'\n'*}"
    assert [ -n "$removal" ]
    headings["$heading"]=1
    removals["$removal"]=1
  done
  assert_equal "${#headings[@]}" 4
  assert_equal "${#removals[@]}" 4
}

@test "scan emits registered init warnings in structured output" {
  export LOG_FORMAT=json
  echo './run.sh' > README
  git add README
  _scan
  assert_output --partial 'README:1: ./run.sh -> just docker run'
  local line
  for line in "${lines[@]}"; do
    assert_regex "$line" '"severity_text":"WARN"'
    assert_regex "$line" '"body":"retired_command_in_docs"'
    assert_regex "$line" '"service.name":"init"'
  done
}

@test "init warnings use the script of the selected language" {
  local LC_ALL=C lang text
  local cjk=$'[\xe4-\xe9]' kana=$'\xe3[\x81-\x83]'
  echo './build.sh --no-env' > README
  git add README
  for lang in en zh-TW zh-CN ja; do
    _scan "$lang"
    assert_equal "${#lines[@]}" 3
    for text in "${lines[0]}" "$(grep -aF -e '--no-env -> ' <<< "$output")"; do
      case "$lang" in
        en) refute_regex "$text" "$cjk|$kana" ;;
        ja) assert_regex "$text" "$kana" ;;
        *)
          assert_regex "$text" "$cjk"
          refute_regex "$text" "$kana"
          ;;
      esac
    done
  done
}

@test "consumer Makefile owns every make command and local recipes match by full name" {
  mkdir -p script/local
  echo 'all:' > Makefile
  printf '%s\n' 'exec *args:' '    true' 'build-all:' '    true' > script/local/justfile.local
  printf '%s\n' 'make build' 'make upgrade' 'just exec' 'just build' './exec.sh' > README
  git add -A
  _scan
  _expect README 4 'just build' 'just docker build'
  _expect README 5 ./exec.sh 'just docker exec'
  assert_equal "${#lines[@]}" 3
}

@test "retired options are reported after retired make and just commands" {
  printf '%s\n' 'make build --no-env' 'just run --no-env' 'just build --build-arg A=B' \
    'just run --build-arg A=B' > README
  git add README
  _scan
  _expect README 1 'make build' 'just docker build'
  _expect README 2 'just run' 'just docker run'
  _expect README 3 'just build' 'just docker build'
  _expect README 4 'just run' 'just docker run'
  assert_line --regexp 'README:1: --no-env -> .+'
  assert_line --regexp 'README:2: --no-env -> .+'
  assert_line --regexp 'README:3: --build-arg -> .*setup[.]toml.*\[\[build[.]args\]\]'
  assert_equal "${#lines[@]}" 8
}

@test "scan skips tracked docs missing from the working tree" {
  mkdir doc
  echo './run.sh' > README.md
  cp README.md README.gone
  cp README.md doc/gone.md
  git add -A
  rm README.gone doc/gone.md
  _scan
  _expect README.md 1 ./run.sh 'just docker run'
  assert_equal "${#lines[@]}" 2
}

@test "scan finds the last command on a long CSS line within 20 seconds" {
  mkdir doc
  {
    awk 'BEGIN { for (i=0; i<5500; i++) printf ".x{justify-content:center;color:red;}" }'
    echo '; just build'
  } > doc/site.css
  git add doc/site.css
  _scan en "$repo" timeout 20
  _expect doc/site.css 1 'just build' 'just docker build'
  assert_equal "${#lines[@]}" 2
}

@test "exec only reports wrapper options before the argument separator" {
  printf '%s\n' 'just docker exec -- printf "%s" --no-env' 'just docker exec --no-env -- printf "%s"' > README
  git add README
  _scan
  _expect README 2 --no-env 'Remove this option'
  assert_equal "${#lines[@]}" 2
}

@test "quiet recipes modules and aliases provide local commands unless commented out" {
  mkdir -p script/local build
  echo 'default:' > build/justfile.build
  printf '%s\n' 'just build' 'just stop' > README
  git add README
  local declaration
  for declaration in "#   mod? build 'build/justfile.build'" '@build:' "mod build 'build/justfile.build'" \
    "mod? build 'build/justfile.build'" 'alias build := compile'; do
    printf '%s\n' 'compile:' "$declaration" > script/local/justfile.local
    _scan
    _expect README 2 'just stop' 'just docker stop'
    if [[ "$declaration" == '#'* ]]; then
      _expect README 1 'just build' 'just docker build'
      assert_equal "${#lines[@]}" 3
    else
      assert_equal "${#lines[@]}" 2
    fi
  done
}

@test "git column and color preferences leave warnings unchanged" {
  printf '%s\n' 'just build-x' 'just build' > README
  git add README
  _scan
  _expect README 2 'just build' 'just docker build'
  assert_equal "${#lines[@]}" 2
  local baseline setting
  baseline="$(cut -d ' ' -f 2- <<< "$output")"
  for setting in grep.column=true color.ui=always; do
    git config "${setting%=*}" "${setting#*=}"
    _scan
    assert_equal "$(cut -d ' ' -f 2- <<< "$output")" "$baseline"
    git config --unset "${setting%=*}"
  done
}

@test "script names allow punctuation and bold markup but exclude backup files" {
  printf '%s\n' 'Run ./build.sh.' '執行 ./stop.sh。' '**./run.sh**' './exec.sh: enter' './build.sh.bak' > README
  git add README
  _scan
  _expect README 1 ./build.sh 'just docker build'
  _expect README 2 ./stop.sh 'just docker stop'
  _expect README 3 ./run.sh 'just docker run'
  _expect README 4 ./exec.sh 'just docker exec'
  assert_equal "${#lines[@]}" 5
}

@test "variable references preserve build options and only shell prompts start commands" {
  printf '%s\n' 'just docker build "$TARGET" --build-arg X=Y' '$ just build' 'Try `$ just run`' \
    'cost $ just stop' '$just exec' > README
  git add README
  _scan
  _expect README 1 --build-arg 'setup.toml [[build.args]]'
  _expect README 2 'just build' 'just docker build'
  _expect README 3 'just run' 'just docker run'
  assert_equal "${#lines[@]}" 4
}

@test "run and exec stop at operands but consume option values" {
  printf '%s\n' './run.sh --no-env -d' './run.sh -t runtime --no-env' './exec.sh printf --no-env' \
    './script/run.sh --target runtime --no-env' './script/exec.sh -C dir --no-env' \
    'just docker exec --chdir dir --no-env' 'just docker run --lang en --no-env' \
    './build.sh test --no-env' 'just docker exec printf "%s" --no-env' \
    './script/run.sh echo --no-env' './script/exec.sh -- --no-env' 'just docker run # --no-env' \
    './script/build.sh -- --no-env' 'just docker stop # --no-env' './run.sh echo --no-env' \
    './script/exec.sh echo --no-env' 'just docker run echo --no-env' > README
  git add README
  _scan
  local n
  for n in 1 2 15; do _expect README "$n" ./run.sh 'just docker run'; done
  _expect README 3 ./exec.sh 'just docker exec'
  _expect README 8 ./build.sh 'just docker build'
  for n in 1 2 4 5 6 7 8; do _expect README "$n" --no-env 'Remove this option'; done
  assert_equal "${#lines[@]}" 13
}

@test "only base scripts under script own wrapper options" {
  printf './script/%s.sh --no-env\n' build run exec stop prune setup setup_tui custom tui > README
  git add README
  _scan
  local n
  for n in {1..7}; do _expect README "$n" --no-env 'Remove this option'; done
  assert_equal "${#lines[@]}" 8
}

@test "CRLF and LF produce identical retired command warnings" {
  local ending baseline=''
  for ending in '' $'\r'; do
    printf '%s\n' "just build$ending" "./run.sh$ending" "just build-x$ending" > README
    git add README
    _scan
    _expect README 1 'just build' 'just docker build'
    _expect README 2 ./run.sh 'just docker run'
    assert_equal "${#lines[@]}" 3
    if [[ -z "$baseline" ]]; then
      baseline="$(cut -d ' ' -f 2- <<< "$output")"
    else
      assert_equal "$(cut -d ' ' -f 2- <<< "$output")" "$baseline"
    fi
  done
}

@test "links substitutions and comments preserve script references" {
  printf '%s\n' '[build](./build.sh)' '$(./run.sh)' './build.sh # then ./stop.sh --no-env' \
    '[backup](./build.sh.bak)' > README
  git add README
  _scan
  _expect README 1 ./build.sh 'just docker build'
  _expect README 2 ./run.sh 'just docker run'
  _expect README 3 ./build.sh 'just docker build'
  _expect README 3 ./stop.sh 'just docker stop'
  assert_equal "${#lines[@]}" 5
}

@test "default makefiles and explicit CI makefiles suppress commands independently" {
  printf '%s\n' 'make build' 'make -f Makefile.ci init' > README
  git add README
  local file
  for file in GNUmakefile makefile Makefile Makefile.ci; do
    touch "$file"
    _scan
    if [[ "$file" == Makefile.ci ]]; then
      _expect README 1 'make build' 'just docker build'
    else
      _expect README 2 'make -f Makefile.ci init' 'just base init'
    fi
    assert_equal "${#lines[@]}" 2
    rm "$file"
  done
}

_awk_engines() {
  command -v mawk >/dev/null || fail "missing mawk"
  echo mawk
  if command -v gawk >/dev/null; then echo gawk; fi
  if command -v busybox >/dev/null; then echo busybox; fi
}

_use_awk() {
  local dir="$BATS_TEST_TMPDIR/$1" cmd
  cmd="$(command -v "$1")"
  [[ "$1" == busybox ]] && cmd+=" awk"
  mkdir "$dir"
  printf '#!/bin/sh\nexec %s "$@"\n' "$cmd" > "$dir/awk"
  chmod +x "$dir/awk"
  PATH="$dir:$PATH"
}

@test "awk engines agree on wrapper arguments CRLF and embedded scripts" {
  local engines engine baseline original="$PATH"
  engines="$(_awk_engines)" || fail "$engines"
  printf '%s\n' 'just build' 'just build-x' 'just docker exec printf --no-env' \
    './run.sh -t runtime --no-env' $'just run\r' '[build](./build.sh)' '$(./run.sh)' \
    './build.sh # then ./stop.sh' > README
  git add README
  for engine in $engines; do
    PATH="$original"
    echo "engine=$engine"
    _use_awk "$engine"
    _scan
    _expect README 1 'just build' 'just docker build'
    refute_output --partial 'README:2:'
    if [[ "$engine" == mawk ]]; then
      baseline="$(cut -d ' ' -f 2- <<< "$output")"
    else
      assert_equal "$(cut -d ' ' -f 2- <<< "$output")" "$baseline"
    fi
  done
}

@test "retired just and make run commands stop reading options at operands" {
  printf '%s\n' 'just run echo --no-env' 'just exec printf --no-env' 'make exec printf --no-env' \
    'just run -t runtime --no-env' 'just build test --no-env' > README
  git add README
  _scan
  _expect README 1 'just run' 'just docker run'
  _expect README 2 'just exec' 'just docker exec'
  _expect README 3 'make exec' 'just docker exec'
  _expect README 4 'just run' 'just docker run'
  _expect README 5 'just build' 'just docker build'
  _expect README 4 --no-env 'Remove this option'
  _expect README 5 --no-env 'Remove this option'
  assert_equal "${#lines[@]}" 8
}

@test "run treats the gui mode as an option value" {
  printf '%s\n' './run.sh --gui off --no-env' './script/run.sh --gui=off --no-env' \
    'just docker run --gui off echo --no-env' > README
  git add README
  _scan
  _expect README 1 ./run.sh 'just docker run'
  _expect README 1 --no-env 'Remove this option'
  _expect README 2 --no-env 'Remove this option'
  assert_equal "${#lines[@]}" 4
}

@test "CRLF and LF report the same options at line ends" {
  local ending
  for ending in '' $'\r'; do
    printf '%s\n' "./build.sh --no-env$ending" "just docker run -t runtime --no-env$ending" \
      "just docker run --build-arg$ending" "just docker build --build-arg$ending" > README
    printf '%s\n' "# just docker stop --no-env$ending" "RUN ./run.sh$ending" > Dockerfile
    git add README Dockerfile
    _scan
    _expect README 1 ./build.sh 'just docker build'
    _expect README 1 --no-env 'Remove this option'
    _expect README 2 --no-env 'Remove this option'
    _expect README 4 --build-arg 'setup.toml [[build.args]]'
    _expect Dockerfile 1 --no-env 'Remove this option'
    assert_equal "${#lines[@]}" 6
  done
}

@test "assignments arrays and multiword links preserve script references" {
  printf '%s\n' 'OUT=$(./run.sh)' '[Quick build](./build.sh)' 'CMD ["./exec.sh", "bash"]' \
    'CMD ["./stop.sh"]' 'X="./prune.sh"' 'OUT=$(foo/run.sh)' '[Old build](./build.sh.bak)' \
    'CMD ["../exec.sh"]' 'X="./script/prune.sh"' > README
  git add README
  _scan
  _expect README 1 ./run.sh 'just docker run'
  _expect README 2 ./build.sh 'just docker build'
  _expect README 3 ./exec.sh 'just docker exec'
  _expect README 4 ./stop.sh 'just docker stop'
  _expect README 5 ./prune.sh 'just docker prune'
  assert_equal "${#lines[@]}" 6
}
