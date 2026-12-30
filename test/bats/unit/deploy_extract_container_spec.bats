#!/usr/bin/env bats
# why: Deploy extraction must isolate each invocation and recover only abandoned containers.

bats_require_minimum_version 1.5.0
load "${BATS_TEST_DIRNAME}/deploy_helper"

_fixture() {
  export STATE="$BATS_TEST_TMPDIR" SETUP_DETECT_DRI_GROUPS=""
  export PATH="$STATE:$PATH" TMPDIR="$STATE/tmp" REPO="$STATE/sample"
  mkdir -p "$REPO/config/camera" "$STATE/owners" "$TMPDIR"
  _write_conf "$REPO" '[deploy]' 'gpu_mode = "off"' 'dri_groups = "off"' '[gui]' 'mode = "off"'
  printf '%s\n' 'FROM scratch AS sys' 'FROM sys AS devel' 'FROM devel AS runtime' > "$REPO/Dockerfile"
  printf '%s\n' '[runtime]' '/etc/app.yaml' > "$REPO/config/camera/deploy.manifest"
  cat > "$STATE/deploy" <<'SH'
source /source/dist/script/docker/wrapper/setup.sh
_generate_deploy_bundle "$REPO" runtime "$REPO/out"
SH
  cat > "$STATE/docker" <<'SH'
#!/usr/bin/env bash
set -eu
cd "$STATE"
echo "$*" >> calls
interrupt() {
  if [[ ${AT:-} == "$1" ]]; then
    touch interrupted
    kill -s "$SIGNAL" 0
  fi
}
case "$1" in
  save) echo image > "$3"; dirname "$3" > work ;;
  create)
    shift
    name='' label=''
    while (( $# )); do
      case "$1" in
        --name) shift; name=$1 ;;
        --label) shift; [[ $1 == base.deploy.owner=* ]] && label=${1#base.deploy.owner=} ;;
        --label=*) label=${1#--label=base.deploy.owner=} ;;
      esac
      shift
    done
    [[ ! -e fail ]] || exit 42
    [[ -z $name || ! -e owners/$name ]] || exit 125
    id="abc$BASHPID"
    echo "$id" > last
    echo "$label" > "owners/$id"
    [[ -z $name ]] || ln -s "$id" "owners/$name"
    cp "owners/$id" recorded
    interrupt create
    case ${REPLY_MODE:-full} in
      empty) exit 0 ;;
      partial) printf %s "$id" ;;
      *) echo "$id" ;;
    esac ;;
  cp)
    [[ -f owners/${2%%:*} ]] || exit 1
    interrupt cp
    echo default > "$3" ;;
  rm)
    [[ ! -e stuck ]] || exit 1
    shift
    for id in "$@"; do
      [[ $id != -* ]] || continue
      if [[ -L owners/$id ]]; then rm -f "owners/$(readlink "owners/$id")"; fi
      rm -f "owners/$id"
    done ;;
  ps|container)
    [[ ! -e unavailable ]] || exit 1
    all='' filter='' format=''
    narrow() {
      case "$1" in
        status=*) all=1 ;;
        label=*) filter=$1 ;;
      esac
    }
    while (( $# )); do
      case "$1" in
        --filter|-f) shift; narrow "$1" ;;
        --filter=*) narrow "${1#*=}" ;;
        --format) shift; format=$1 ;;
        --format=*) format=${1#*=} ;;
        --all|-[!-]*a*|-a*) all=1 ;;
      esac
      shift
    done
    [[ -n $all ]] || exit 0
    for file in owners/*; do
      [[ -f $file && ! -L $file ]] || continue
      owner=$(cat "$file")
      [[ -z $filter || ( -n $owner && ( $filter == label=base.deploy.owner || $filter == "label=base.deploy.owner=$owner" ) ) ]] || continue
      id=${file##*/}
      case "$format" in
        *'|'*Label*) echo "$id|$owner" ;;
        *Label*)
          if [[ $format == *'\t'* || $format == *$'\t'* ]]; then printf '%s\t%s\n' "$id" "$owner"
          else echo "$id $owner"; fi ;;
        *) echo "$id" ;;
      esac
    done ;;
  inspect) cat "owners/${!#}" ;;
esac
SH
  chmod +x "$STATE/docker"
}

_deploy() {
  run env --default-signal=INT setsid -w bash "$STATE/deploy"
}

# why: Temporary extraction metadata must stay out of field bundles.
@test "deploy extraction ships only bundle files" {
  _fixture
  _deploy
  assert_success
  local files
  files=$(cd "$REPO/out" && find . -type f | sort)
  [ "$files" = "$(printf '%s\n' ./.env ./.env.local ./Dockerfile.deploy ./README ./compose.yaml ./config/app.yaml ./deploy.sh ./image.tar.xz | sort)" ]
  [ "$(cat "$REPO/out/config/app.yaml")" = default ]
  [ ! -e "$STATE/owners/$(cat "$STATE/last")" ]
}

# why: Planning extraction must leave the daemon untouched.
@test "dry run plans create and cp without docker calls" {
  _fixture
  DRY_RUN=true _deploy
  assert_success
  assert_output --partial 'docker create'
  assert_output --partial 'docker cp'
  [ ! -e "$STATE/calls" ]
}

_live_owner() {
  _generate_deploy_bundle "$REPO" runtime "$REPO/seed"
  cp "$STATE/recorded" "$STATE/owners/aaa111"
}

_other_uid() {
  sed -E "s/(^|[^[:alnum:]])$UID([^[:alnum:]]|\$)/\1$((UID+1))\2/" <<< "$1"
}

# why: cp interruption removes only the current container.
@test "cp interruption removes only the current container" {
  _fixture
  _live_owner
  local sig
  for sig in TERM INT HUP; do
    AT=cp SIGNAL="$sig" _deploy
    assert_failure
    [ -e "$STATE/interrupted" ]
    [ -f "$STATE/owners/aaa111" ]
    [ ! -e "$STATE/owners/$(cat "$STATE/last")" ]
    rm "$STATE/interrupted"
  done
}

# why: create interruption removes container and work directory.
@test "create interruption removes container and work directory" {
  _fixture
  local sig
  for sig in TERM HUP; do
    AT=create SIGNAL="$sig" _deploy
    assert_failure
    [ -e "$STATE/interrupted" ]
    [ ! -e "$(cat "$STATE/work")" ]
    [ ! -e "$STATE/owners/$(cat "$STATE/last")" ]
    rm "$STATE/interrupted"
  done
}

# why: legacy name survives a successful deploy.
@test "legacy name survives a successful deploy" {
  _fixture
  touch "$STATE/owners/sample-runtime-cfgextract"
  _deploy
  assert_success
  [ -f "$STATE/owners/sample-runtime-cfgextract" ]
  run grep -q -- '--name' "$STATE/calls"
  assert_failure 1
}

# why: create failure preserves status and existing containers.
@test "create failure preserves status and existing containers" {
  _fixture
  touch "$STATE/fail" "$STATE/owners/sample-runtime-cfgextract"
  _deploy
  assert_failure 42
  [ -f "$STATE/owners/sample-runtime-cfgextract" ]
  refute_output --partial 'bakes no file'
  [[ $output =~ create|container ]]
  run grep -Eq '^(cp|rm) ' "$STATE/calls"
  assert_failure 1
}

# why: next deploy reclaims SIGKILL residue.
@test "next deploy reclaims SIGKILL residue" {
  _fixture
  AT=cp SIGNAL=KILL _deploy
  assert_failure 137
  local stale
  stale=$(cat "$STATE/last")
  [ -f "$STATE/owners/$stale" ]
  _deploy
  assert_success
  [ ! -e "$STATE/owners/$stale" ]
}

# why: owner checks distinguish reused PID from unknown and live owners.
@test "owner checks distinguish reused PID from unknown and live owners" {
  _fixture
  _live_owner
  local owner start boot ns id
  owner=$(cat "$STATE/owners/aaa111")
  local pid=$BASHPID
  start=$(awk '{print $22}' "/proc/$pid/stat")
  boot=$(cat /proc/sys/kernel/random/boot_id)
  ns=$(stat -Lc %i "/proc/$pid/ns/pid")
  echo "${owner/$start/$((start+1))}" > "$STATE/owners/aaa222"
  _other_uid "$owner" > "$STATE/owners/aaa333"
  echo "${owner/$boot/$(cat /proc/sys/kernel/random/uuid)}" > "$STATE/owners/aaa444"
  echo "${owner/$ns/$((ns+1))}" > "$STATE/owners/aaa555"
  echo malformed > "$STATE/owners/aaa666"
  touch "$STATE/owners/aaa777"
  _deploy
  assert_success
  [ ! -e "$STATE/owners/aaa222" ]
  for id in aaa111 aaa777; do
    [ -f "$STATE/owners/$id" ]
    refute_output --partial "$id"
  done
  for id in aaa333 aaa444 aaa555 aaa666; do
    [ -f "$STATE/owners/$id" ]
    assert_output --partial "$id"
  done
  assert_output --partial 'docker rm'
}

# why: incomplete create output stops extraction and cleans up.
@test "incomplete create output stops extraction and cleans up" {
  _fixture
  local mode
  for mode in empty partial; do
    REPLY_MODE="$mode" _deploy
    assert_failure
    [[ $output =~ ID|[Ii]dentifier ]]
    refute_output --partial 'bakes no file'
    [ ! -e "$STATE/owners/$(cat "$STATE/last")" ]
    run grep -q '^cp ' "$STATE/calls"
    assert_failure 1
  done
}

# why: interrupted cleanup reports lookup and removal commands.
@test "interrupted cleanup reports lookup and removal commands" {
  _fixture
  touch "$STATE/unavailable"
  AT=cp SIGNAL=TERM _deploy
  assert_failure 143
  [ -e "$STATE/interrupted" ]
  [[ $output =~ docker\ (ps|container\ ls) ]]
  assert_output --partial 'base.deploy.owner='
  assert_output --partial 'docker rm'
}

# why: An ended PID proves nothing when the owner belongs to another user, boot or PID namespace.
@test "ended PID from another user, boot or namespace is kept and reported" {
  _fixture
  AT=cp SIGNAL=KILL _deploy
  assert_failure 137
  local owner boot ns id
  owner=$(cat "$STATE/recorded")
  boot=$(cat /proc/sys/kernel/random/boot_id)
  ns=$(stat -Lc %i /proc/self/ns/pid)
  rm -f "$STATE"/owners/*
  _other_uid "$owner" > "$STATE/owners/aaa333"
  echo "${owner/$boot/$(cat /proc/sys/kernel/random/uuid)}" > "$STATE/owners/aaa444"
  echo "${owner/$ns/$((ns+1))}" > "$STATE/owners/aaa555"
  _deploy
  assert_success
  for id in aaa333 aaa444 aaa555; do
    [ -f "$STATE/owners/$id" ]
    assert_output --partial "$id"
  done
  assert_output --partial 'docker rm'
}

# why: A daemon that cannot list containers must not fail an otherwise complete deploy.
@test "unavailable container list keeps deploy successful and reports commands" {
  _fixture
  touch "$STATE/unavailable"
  _deploy
  assert_success
  [ "$(cat "$REPO/out/config/app.yaml")" = default ]
  [[ $output =~ docker\ (ps|container\ ls) ]]
  assert_output --partial 'base.deploy.owner='
  assert_output --partial 'docker rm'
}

# why: A container that cannot be removed must be reported without changing the deploy status.
@test "failed removal keeps deploy status and reports commands" {
  _fixture
  touch "$STATE/stuck"
  _deploy
  assert_success
  [[ $output =~ docker\ (ps|container\ ls) ]]
  assert_output --partial 'base.deploy.owner='
  assert_output --partial 'docker rm'
  AT=cp SIGNAL=TERM _deploy
  assert_failure 143
  [ -e "$STATE/interrupted" ]
  [[ $output =~ docker\ (ps|container\ ls) ]]
  assert_output --partial 'base.deploy.owner='
  assert_output --partial 'docker rm'
}
