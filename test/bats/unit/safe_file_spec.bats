#!/usr/bin/env bats
#
# why: the one place that decides whether a file is the tool's own and
# replaces it without losing a user's content (base#2843, base#2851,
# base#2852).

bats_require_minimum_version 1.5.0

_MARK="# made by tool"

setup() {
  export LOG_FORMAT=text
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/lib/_lib.sh
  cd "${BATS_TEST_TMPDIR}"
  printf '%s\nnew\n' "${_MARK}" > new
}

@test "_file_is_generated looks at the first line of a readable regular file only (base#2843)" {
  run _file_is_generated new "${_MARK}"
  assert_success
  printf 'x\n%s\n' "${_MARK}" > later
  run _file_is_generated later "${_MARK}"
  assert_failure
  run _file_is_generated missing "${_MARK}"
  assert_failure
  run _file_is_generated new ""
  assert_failure
  printf '%s' "${_MARK}" > no-newline
  run _file_is_generated no-newline "${_MARK}"
  assert_success
}

@test "_file_replace backs a user's file up, then replaces it (base#2843)" {
  echo mine > dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_output --partial "dst.bak"
  assert_equal "$(cat dst.bak)" "mine"
  run cmp new dst
  assert_success
  assert [ -f new ]
}

@test "_file_replace keeps every earlier backup (base#2843)" {
  echo mine > dst
  echo older > dst.bak
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_equal "$(cat dst.bak)" "older"
  assert_equal "$(cat dst.bak.1)" "mine"
}

@test "_file_replace takes no backup of a generated, empty or absent file (base#2843)" {
  printf '%s\nold\n' "${_MARK}" > dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  : > dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  rm dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  run cmp new dst
  assert_success
  assert [ ! -e dst.bak ]
}

@test "_file_replace without a marker backs up any content, also its own (base#2843)" {
  printf '%s\nold\n' "${_MARK}" > dst
  run _file_replace setup new dst
  assert_success
  assert [ -f dst.bak ]
}

@test "_file_replace does nothing when the content is already there (base#2843)" {
  cp new dst
  run _file_replace setup new dst
  assert_success
  assert_output ""
  assert [ ! -e dst.bak ]
}

@test "_file_replace replaces a link, not the file behind it (base#2843)" {
  echo mine > target
  ln -s target dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_equal "$(cat target)" "mine"
  assert_equal "$(cat dst.bak)" "mine"
  assert [ ! -L dst ]
}

@test "_file_replace leaves the other name of a hard link alone (base#2843)" {
  echo mine > other
  ln other dst
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_equal "$(cat other)" "mine"
  run cmp new dst
  assert_success
}

@test "_file_replace does not take a link to the file for its backup (base#2843)" {
  echo mine > dst
  ln -s dst dst.bak
  ln dst dst.bak.1
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_equal "$(cat dst.bak.2)" "mine"
}

@test "_file_replace writes nothing when the backup fails (base#2843)" {
  echo mine > dst
  mkdir dst.bak
  run _file_replace setup new dst "${_MARK}"
  assert_failure
  assert_equal "$(cat dst)" "mine"
  assert_equal "$(find . -name 'dst.tmp.*')" ""
}

@test "_file_replace refuses a directory and a dangling link (base#2843)" {
  mkdir dst
  run _file_replace setup new dst "${_MARK}"
  assert_failure
  assert_output --partial "could not replace"
  assert_equal "$(ls -A dst)" ""
  ln -s nowhere dst2
  run _file_replace setup new dst2 "${_MARK}"
  assert_failure
  assert [ -L dst2 ]
  assert [ ! -e nowhere ]
}

@test "_file_replace keeps the file when the write or the rename fails (base#2843)" {
  echo mine > dst
  mv() { return 1; }
  run _file_replace setup new dst "${_MARK}"
  assert_failure
  assert_output --partial "could not replace"
  assert_equal "$(cat dst)" "mine"
  assert_equal "$(find . -name 'dst.tmp.*')" ""
  unset -f mv
  run _file_replace setup missing dst "${_MARK}"
  assert_failure
  assert_equal "$(cat dst)" "mine"
  assert_equal "$(find . -name 'dst.tmp.*')" ""
}

@test "_file_replace keeps the mode of the file it replaces (base#2843)" {
  echo mine > dst
  chmod 0600 dst
  chmod 0644 new
  run _file_replace setup new dst "${_MARK}"
  assert_success
  assert_equal "$(stat -c %a dst)" "600"
  assert_equal "$(stat -c %a dst.bak)" "600"
}

@test "_file_preserve with quiet backs up and says nothing (base#2843)" {
  echo mine > dst
  run _file_preserve setup dst "${_MARK}" 1
  assert_success
  assert_output ""
  assert_equal "$(cat dst.bak)" "mine"
}
