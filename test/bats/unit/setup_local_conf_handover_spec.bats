#!/usr/bin/env bats
#
# why: the personal `.setup.conf.local` of v0.42.0 and earlier in a clone
# that only pulled somebody else's upgrade (base#2853). Only init.sh
# converted it, so build and run went on without it and said nothing.

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/setup_spec_helper"

_INI=$'[resources]\nshm_size = 777m\n'

_old_local() {
  cp /source/dist/setup.toml "${TEMP_DIR}/setup.toml"
  printf '%s' "${_INI}" > "${TEMP_DIR}/.setup.conf.local"
  printf '%s' "${_INI}" > "${BATS_TEST_TMPDIR}/ini"
}

_assert_ini_in() {
  run cmp "${BATS_TEST_TMPDIR}/ini" "${TEMP_DIR}/$1"
  assert_success
}

@test "apply converts .setup.conf.local and uses its settings (base#2853)" {
  _old_local
  main set network.ipc private --base-path "${TEMP_DIR}" > /dev/null 2>&1
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "MIGRATION: .setup.conf.local -> setup.local.toml"
  run grep -F 'shm_size = "777m"' "${TEMP_DIR}/setup.local.toml"
  assert_success
  run grep -F '777m' "${TEMP_DIR}/compose.yaml"
  assert_success
  _assert_ini_in .setup.conf.local.bak
  assert [ ! -e "${TEMP_DIR}/.setup.conf.local" ]
}

@test "apply --quiet still says the local settings were converted (base#2853)" {
  _old_local
  run main apply --quiet --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "MIGRATION: .setup.conf.local -> setup.local.toml"
}

@test "apply keeps an earlier .setup.conf.local.bak (base#2853)" {
  _old_local
  echo older > "${TEMP_DIR}/.setup.conf.local.bak"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/.setup.conf.local.bak")" "older"
  _assert_ini_in .setup.conf.local.bak.1
}

@test "apply with both local files changes neither and names the one in effect (base#2853)" {
  _old_local
  printf '[resources]\nshm_size = "555m"\n' > "${TEMP_DIR}/setup.local.toml"
  cp "${TEMP_DIR}/setup.local.toml" "${BATS_TEST_TMPDIR}/toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "setup.local.toml is in effect"
  assert_output --partial ".setup.conf.local is not read"
  _assert_ini_in .setup.conf.local
  run cmp "${BATS_TEST_TMPDIR}/toml" "${TEMP_DIR}/setup.local.toml"
  assert_success
  assert [ ! -e "${TEMP_DIR}/.setup.conf.local.bak" ]
}

@test "apply goes on and keeps .setup.conf.local when it cannot be converted (base#2853)" {
  _old_local
  _ini_to_toml_convert() { _ini_to_toml_commit "$1" /nonexistent "$2" "${3-}"; }
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "MIGRATION DECLINED"
  assert_output --partial "are not in effect"
  _assert_ini_in .setup.conf.local
  assert [ ! -e "${TEMP_DIR}/setup.local.toml" ]
  assert [ -f "${TEMP_DIR}/compose.yaml" ]
}

@test "apply --output does not change the repo but says the settings are not in effect (base#2853)" {
  _old_local
  run main apply --base-path "${TEMP_DIR}" --output "${BATS_TEST_TMPDIR}/out"
  assert_success
  assert_output --partial "are not in effect"
  _assert_ini_in .setup.conf.local
  assert [ ! -e "${TEMP_DIR}/setup.local.toml" ]
}

@test "apply --local-conf leaves .setup.conf.local alone (base#2853)" {
  _old_local
  printf '[resources]\nshm_size = "555m"\n' > "${BATS_TEST_TMPDIR}/mine.toml"
  run main apply --base-path "${TEMP_DIR}" --local-conf "${BATS_TEST_TMPDIR}/mine.toml"
  assert_success
  refute_output --partial ".setup.conf.local"
  _assert_ini_in .setup.conf.local
}

@test "apply says nothing without a .setup.conf.local (base#2853)" {
  _old_local
  rm "${TEMP_DIR}/.setup.conf.local"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  refute_output --partial ".setup.conf.local"
  assert [ ! -e "${TEMP_DIR}/setup.local.toml" ]
}

@test "set --local converts .setup.conf.local before it writes (base#2853)" {
  _old_local
  run main set --local network.ipc private --base-path "${TEMP_DIR}"
  assert_success
  run cat "${TEMP_DIR}/setup.local.toml"
  assert_output --partial 'shm_size = "777m"'
  assert_output --partial 'ipc = "private"'
  _assert_ini_in .setup.conf.local.bak
}

@test "remove --local finds a key that is still in .setup.conf.local (base#2853)" {
  _old_local
  run main remove --local resources.shm_size --base-path "${TEMP_DIR}"
  assert_success
  run grep -F '777m' "${TEMP_DIR}/setup.local.toml"
  assert_failure
  _assert_ini_in .setup.conf.local.bak
}

@test "check-drift reports a .setup.conf.local that was not converted yet (base#2853)" {
  _old_local
  rm "${TEMP_DIR}/.setup.conf.local"
  main apply --base-path "${TEMP_DIR}" > /dev/null 2>&1
  run main check-drift --base-path "${TEMP_DIR}"
  assert_success
  printf '%s' "${_INI}" > "${TEMP_DIR}/.setup.conf.local"
  run main check-drift --base-path "${TEMP_DIR}"
  assert_failure
  assert_output --partial ".setup.conf.local"
  echo > "${TEMP_DIR}/setup.local.toml"
  main apply --base-path "${TEMP_DIR}" > /dev/null 2>&1
  run main check-drift --base-path "${TEMP_DIR}"
  assert_success
}

@test "two applies at the same time convert .setup.conf.local once (base#2853)" {
  _old_local
  main apply --base-path "${TEMP_DIR}" > "${BATS_TEST_TMPDIR}/a" 2>&1 &
  local _pid=$!
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  wait "${_pid}"
  run grep -F '777m' "${TEMP_DIR}/setup.local.toml"
  assert_success
  _assert_ini_in .setup.conf.local.bak
  assert [ ! -e "${TEMP_DIR}/.setup.conf.local.bak.1" ]
}

@test "apply converts .setup.conf.local when setup.local.toml is a dangling link (base#2853)" {
  _old_local
  ln -s nowhere "${TEMP_DIR}/setup.local.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert [ ! -L "${TEMP_DIR}/setup.local.toml" ]
  run grep -F 'shm_size = "777m"' "${TEMP_DIR}/setup.local.toml"
  assert_success
}

@test "apply converts the personal file only, not the repo's .setup.conf (base#2853)" {
  _old_local
  rm "${TEMP_DIR}/setup.toml"
  printf '[network]\nipc = private\n' > "${TEMP_DIR}/.setup.conf"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/.setup.conf")" $'[network]\nipc = private'
  assert [ ! -e "${TEMP_DIR}/.setup.conf.bak" ]
  assert [ ! -e "${TEMP_DIR}/.setup.conf.local" ]
}

@test "a failed conversion names the settings that are not in effect and how to set them (base#2853)" {
  _old_local
  printf '[environment]\nenv_1 = MY_TOKEN=secret-value\n' >> "${TEMP_DIR}/.setup.conf.local"
  _ini_to_toml_convert() { return 1; }
  run main apply --quiet --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "resources.shm_size, environment.env_1"
  assert_output --partial "setup set --local"
  assert_output --partial "setup.local.toml"
  refute_output --partial "secret-value"
  refute_output --partial "777m"
}

@test "apply --output names the settings that are not in effect (base#2853)" {
  _old_local
  run main apply --base-path "${TEMP_DIR}" --output "${BATS_TEST_TMPDIR}/out"
  assert_success
  assert_output --partial "resources.shm_size"
}

@test "with both local files the settings only in the older one are named (base#2853)" {
  _old_local
  printf '[network]\nipc = private\n' >> "${TEMP_DIR}/.setup.conf.local"
  printf '[resources]\nshm_size = "555m"\n' > "${TEMP_DIR}/setup.local.toml"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  assert_output --partial "network.ipc"
  refute_output --partial "resources.shm_size"
}

@test "the steps in the failure message clear it (base#2853)" {
  _old_local
  _ini_to_toml_convert() { return 1; }
  run main set --local resources.shm_size 777m --base-path "${TEMP_DIR}"
  assert_success
  rm "${TEMP_DIR}/.setup.conf.local"
  run main apply --base-path "${TEMP_DIR}"
  assert_success
  refute_output --partial "not in effect"
  run grep -F 'shm_size = "777m"' "${TEMP_DIR}/setup.local.toml"
  assert_success
}
