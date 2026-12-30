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
        clash|taken|home|merge|rootowned|symlink)
          old=/home/oldapp
          if [[ "$1" == home ]]; then
            old=/home/app
          fi
          if [[ "$1" == taken ]]; then
            useradd -m -d /home/holder -u "$USER_UID" holder
            touch /home/holder/kept
          fi
          groupadd -g 22002 oldgroup
          useradd -m -d "$old" -u 22001 -g oldgroup app
          touch "$old/marker"
          chown app:oldgroup "$old/marker"
          case "$1" in
            merge)
              mkdir /home/app
              touch /home/app/kept
              ;;
            rootowned) chown -R root:root "$old" ;;
            symlink)
              mv "$old" /srv/data
              ln -s /srv/data "$old"
              chown -h app:oldgroup "$old"
              ;;
          esac
          ;;
      esac
      bash -euo pipefail -c "$2"
      [[ "$(id -un "$USER_UID")" == "$USER_NAME" ]]
      [[ "$(id -u app)" == "$USER_UID" ]]
      [[ "$(id -g app)" == "$USER_GID" ]]
      [[ "$(getent passwd app | cut -d: -f6)" == /home/app ]]
      [[ "$(stat -c %u /home/app)" == "$USER_UID" ]]
      if [[ "$1" == clash || "$1" == taken || "$1" == home || "$1" == merge ]]; then
        [[ -f /home/app/marker ]]
        [[ "$(stat -c %u:%g /home/app/marker)" == "$USER_UID:$USER_GID" ]]
        [[ "$(stat -c %g /home/app)" == "$USER_GID" ]]
      fi
      if [[ "$1" == clash || "$1" == taken || "$1" == merge ]]; then
        [[ ! -e /home/oldapp ]]
      fi
      case "$1" in
        taken) [[ -f /home/holder/kept ]] ;;
        merge) [[ -f /home/app/kept ]] ;;
        rootowned)
          [[ "$(stat -c %u /home/oldapp/marker)" == 0 ]]
          [[ ! -e /home/app/marker ]]
          [[ -f /home/app/.bashrc ]]
          ;;
        symlink)
          [[ -L /home/oldapp ]]
          [[ -f /srv/data/marker ]]
          [[ ! -e /home/app/marker ]]
          ;;
      esac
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

@test "test_sys_user keeps files when app with a different UID already lives in /home/app (#2987)" {
  check_user home
}

@test "test_sys_user merges the old home into an existing /home/app (#2987)" {
  check_user merge
}

@test "test_sys_user leaves an old home not owned by app in place (#2987)" {
  check_user rootowned
}

@test "test_sys_user leaves a symlinked old home alone (#2987)" {
  check_user symlink
}
