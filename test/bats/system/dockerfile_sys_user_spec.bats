#!/usr/bin/env bats

setup() {
  load '../unit/test_helper'
  user_run="$(awk '
    /^FROM / { sys = ($NF == "sys") }
    sys && /^RUN / { cmd = substr($0, 5) }
    sys && !/^RUN / && cmd != "" { cmd = cmd "\n" $0 }
    sys && cmd != "" && !/\\$/ {
      if (cmd ~ /\/etc\/sudoers/) { print cmd; exit }
      cmd = ""
    }
  ' /source/dist/dockerfile/Dockerfile)"
  [[ -n "$user_run" ]]
}

check_user() {
  run docker run --rm --network none -e USER_NAME=app -e USER_GROUP=appgroup \
    -e USER_UID=21001 -e USER_GID=21002 ubuntu:24.04 bash -euo pipefail -c '
      groupadd -g "$USER_GID" "$USER_GROUP"
      case "$1" in
        same) useradd -m -u "$USER_UID" -g "$USER_GID" app ;;
        clash|taken)
          if [[ "$1" == taken ]]; then
            useradd -m -d /home/holder -u "$USER_UID" holder
          fi
          groupadd -g 22002 oldgroup
          useradd -m -d /home/oldapp -u 22001 -g oldgroup app
          touch /home/oldapp/marker
          chown app:oldgroup /home/oldapp/marker
          ;;
      esac
      bash -euo pipefail -c "$2"
      [[ "$(id -un "$USER_UID")" == "$USER_NAME" ]]
      [[ "$(id -u app)" == "$USER_UID" ]]
      [[ "$(id -g app)" == "$USER_GID" ]]
      [[ "$(getent passwd app | cut -d: -f6)" == /home/app ]]
      [[ "$(stat -c %u /home/app)" == "$USER_UID" ]]
      if [[ "$1" == clash || "$1" == taken ]]; then
        [[ -f /home/app/marker ]]
        [[ "$(stat -c %u:%g /home/app/marker)" == "$USER_UID:$USER_GID" ]]
        [[ "$(stat -c %g /home/app)" == "$USER_GID" ]]
      fi
    ' bash "$1" "$user_run"
  assert_success
}

@test "test_sys_user reuses app across UID changes and preserves matching and absent cases (#2987)" {
  check_user same
  check_user absent
  check_user clash
}

@test "test_sys_user takes the requested UID from another account when app holds a different UID (#2987)" {
  check_user taken
}
