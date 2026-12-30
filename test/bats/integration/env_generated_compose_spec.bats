#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/../unit/test_helper"
  docker compose version >/dev/null 2>&1 \
    || skip "this test-tools image has no docker compose plugin"
  # shellcheck disable=SC1091
  source /source/dist/script/docker/wrapper/setup.sh
}

_compose_unescape_dollar() {
  printf '%s' "${1//\$\$/\$}"
}

_assert_env_and_compose_match() {
  local _env="$1"
  local _compose="$2"
  local _key="$3"
  local _want="$4"
  local _check_mount="${5:-0}"
  local _loaded _cfg _got_env _got_mount
  _loaded="$(bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s." "${!2}"' bash "${_env}" "${_key}")"
  assert_equal "${_loaded%.}" "${_want}"
  _cfg="$(docker compose --env-file "${_env}" -f "${_compose}" config --format json)"
  _got_env="$(printf '%s' "${_cfg}" | jq -r --arg k "${_key}" '.services.devel.environment[$k]')"
  _got_env="$(_compose_unescape_dollar "${_got_env}")"
  assert_equal "${_got_env}" "${_want}"
  if [[ "${_check_mount}" == "1" ]]; then
    _got_mount="$(printf '%s' "${_cfg}" | jq -r '.services.devel.volumes[0].source')"
    _got_mount="$(_compose_unescape_dollar "${_got_mount}")"
    assert_equal "${_got_mount}" "${_want}"
  fi
}

@test "docker compose --env-file and _load_env match on ordinary, spaced, backtick, command-sub and Chinese values (#2960)" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated"
  local _compose="${BATS_TEST_TMPDIR}/compose.yaml"
  local _marker="${BATS_TEST_TMPDIR}/ran-marker"
  cat > "${_compose}" <<'YAML'
services:
  devel:
    image: alpine:latest
    volumes:
      - ${WS_PATH}:/work
    environment:
      WS_PATH: ${WS_PATH}
YAML
  local _val
  for _val in \
    '/w/plain' \
    '/w/my work' \
    '/w/中文' \
    "/w/a\`touch ${_marker}\`b" \
    "/w/a\$(touch ${_marker})b"; do
    rm -f "${_marker}"
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    _assert_env_and_compose_match "${_env}" "${_compose}" WS_PATH "${_val}" 1
    assert [ ! -e "${_marker}" ]
  done
}

@test "docker compose --env-file and _load_env resolve identical WS_PATH and mount source for special characters (#2960)" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated"
  local _compose_mount="${BATS_TEST_TMPDIR}/compose-mount.yaml"
  local _compose_env="${BATS_TEST_TMPDIR}/compose-env.yaml"
  local _marker="${BATS_TEST_TMPDIR}/ran-marker"
  cat > "${_compose_mount}" <<'YAML'
services:
  devel:
    image: alpine:latest
    volumes:
      - ${WS_PATH}:/work
    environment:
      WS_PATH: ${WS_PATH}
YAML
  cat > "${_compose_env}" <<'YAML'
services:
  devel:
    image: alpine:latest
    environment:
      WS_PATH: ${WS_PATH}
YAML
  local _val
  local -a _mount_cases=(
    "/w/it's"
    '/w/say "hi"'
    '/w/a$HOME'
    '/w/a${HOME}b'
    '/w/a #b'
    '/w/a\b'
    '/w/a\\b'
    '/w/a\'
    '/w/a\nb'
    '/w/trail '
    "/w/it's \"a\" \$HOME \`touch ${_marker}\` \$(touch ${_marker}) \\ #b "
  )
  for _val in "${_mount_cases[@]}"; do
    rm -f "${_marker}"
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    _assert_env_and_compose_match "${_env}" "${_compose_mount}" WS_PATH "${_val}" 1
    assert [ ! -e "${_marker}" ]
  done
  for _val in '~/ws' 'a:~/ws'; do
    write_env "${_env}" \
      "alice" "alice" "1000" "1000" \
      "x86_64" "alicehub" "false" \
      "myrepo" "${_val}" \
      "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
      "host" "host" "private" "false" \
      "all" "gpu" \
      "false" "confhash" "dockerhash"
    _assert_env_and_compose_match "${_env}" "${_compose_env}" WS_PATH "${_val}" 0
  done
}

@test "docker compose --env-file and _load_env resolve identical build args and custom values (#2960)" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated"
  local _compose="${BATS_TEST_TMPDIR}/compose-args.yaml"
  local _img="img's \"v1\""
  local _ub='mirror.example/a"b"'
  local _deb='mirror.example/a #b'
  local _tz='UTC+0\b'
  local _net="net's \"one\""
  local _xauth="/w/it's/a\$HOME/.docker.xauth"
  local _arch="arch's \"one\""
  local _bnet='net$HOME'
  local _bargs
  printf -v _bargs '%s\n' \
    'ARG_SPACE=/w/my work' \
    "ARG_SQUOTE=it's" \
    'ARG_DQUOTE=say "hi"' \
    'ARG_DOLLAR=a$HOME' \
    'ARG_HASH=a #b' \
    'ARG_BSLASH=a\b\' \
    'ARG_TILDE=~/dir' \
    'ARG_COLON_TILDE=a:~/dir' \
    'ARG_TRAIL=val '
  write_env "${_env}" \
    "alice" "alice" "1000" "1000" \
    "x86_64" "alicehub" "false" \
    "${_img}" "/w/plain" \
    "${_ub}" "${_deb}" "${_tz}" \
    "bridge" "host" "private" "false" \
    "all" "gpu" \
    "true" "confhash" "dockerhash" \
    "${_net}" "${_bargs}" "${_arch}" "${_bnet}" "${_xauth}"
  cat > "${_compose}" <<'YAML'
services:
  devel:
    image: alpine:latest
    build:
      context: .
      args:
        ARG_SPACE: ${ARG_SPACE}
        ARG_SQUOTE: ${ARG_SQUOTE}
        ARG_DQUOTE: ${ARG_DQUOTE}
        ARG_DOLLAR: ${ARG_DOLLAR}
        ARG_HASH: ${ARG_HASH}
        ARG_BSLASH: ${ARG_BSLASH}
        ARG_TILDE: ${ARG_TILDE}
        ARG_COLON_TILDE: ${ARG_COLON_TILDE}
        ARG_TRAIL: ${ARG_TRAIL}
    environment:
      IMAGE_NAME: ${IMAGE_NAME}
      APT_MIRROR_UBUNTU: ${APT_MIRROR_UBUNTU}
      APT_MIRROR_DEBIAN: ${APT_MIRROR_DEBIAN}
      TZ: ${TZ}
      NETWORK_NAME: ${NETWORK_NAME}
      XAUTHORITY: ${XAUTHORITY}
      TARGET_ARCH: ${TARGET_ARCH}
      BUILD_NETWORK: ${BUILD_NETWORK}
      ARG_SPACE: ${ARG_SPACE}
      ARG_SQUOTE: ${ARG_SQUOTE}
      ARG_DQUOTE: ${ARG_DQUOTE}
      ARG_DOLLAR: ${ARG_DOLLAR}
      ARG_HASH: ${ARG_HASH}
      ARG_BSLASH: ${ARG_BSLASH}
      ARG_TILDE: ${ARG_TILDE}
      ARG_COLON_TILDE: ${ARG_COLON_TILDE}
      ARG_TRAIL: ${ARG_TRAIL}
YAML
  local _cfg _k _want _loaded _got
  _cfg="$(env -u TZ -u XAUTHORITY docker compose --env-file "${_env}" -f "${_compose}" config --format json)"
  local -a _pairs=(
    ARG_SPACE '/w/my work'
    IMAGE_NAME "${_img}"
    APT_MIRROR_UBUNTU "${_ub}"
    APT_MIRROR_DEBIAN "${_deb}"
    TZ "${_tz}"
    NETWORK_NAME "${_net}"
    XAUTHORITY "${_xauth}"
    TARGET_ARCH "${_arch}"
    BUILD_NETWORK "${_bnet}"
    ARG_SQUOTE "it's"
    ARG_DQUOTE 'say "hi"'
    ARG_DOLLAR 'a$HOME'
    ARG_HASH 'a #b'
    ARG_BSLASH 'a\b\'
    ARG_TILDE '~/dir'
    ARG_COLON_TILDE 'a:~/dir'
    ARG_TRAIL 'val '
  )
  local _i
  for (( _i = 0; _i < ${#_pairs[@]}; _i += 2 )); do
    _k="${_pairs[_i]}"
    _want="${_pairs[_i+1]}"
    _loaded="$(env HOME=/w/other-home bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s." "${!2}"' bash "${_env}" "${_k}")"
    assert_equal "${_loaded%.}" "${_want}"
    _got="$(printf '%s' "${_cfg}" | jq -r --arg k "${_k}" '.services.devel.environment[$k]')"
    _got="$(_compose_unescape_dollar "${_got}")"
    assert_equal "${_got}" "${_want}"
    if [[ "${_k}" == ARG_* ]]; then
      _got="$(printf '%s' "${_cfg}" | jq -r --arg k "${_k}" '.services.devel.build.args[$k]')"
      _got="$(_compose_unescape_dollar "${_got}")"
      assert_equal "${_got}" "${_want}"
    fi
  done
}

@test "docker compose --env-file and _load_env resolve identical account, network mode and GPU values (#2960)" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated"
  local _compose="${BATS_TEST_TMPDIR}/compose-account.yaml"
  local _group='CORP\domain users'
  local _hub='hub$HOME'
  local _netmode='container:it"db"'
  local _caps='gpu "x" $HOME'
  cat > "${_compose}" <<'YAML'
services:
  devel:
    image: alpine:latest
    environment:
      USER_GROUP: ${USER_GROUP}
      DOCKER_HUB_USER: ${DOCKER_HUB_USER}
      NETWORK_MODE: ${NETWORK_MODE}
      GPU_CAPABILITIES: ${GPU_CAPABILITIES}
YAML
  write_env "${_env}" \
    "alice" "${_group}" "1000" "1000" \
    "x86_64" "${_hub}" "false" \
    "myrepo" "/w/plain" \
    "tw.archive.ubuntu.com" "mirror.twds.com.tw" "Asia/Taipei" \
    "${_netmode}" "host" "private" "false" \
    "all" "${_caps}" \
    "false" "confhash" "dockerhash"
  _assert_env_and_compose_match "${_env}" "${_compose}" USER_GROUP "${_group}"
  _assert_env_and_compose_match "${_env}" "${_compose}" DOCKER_HUB_USER "${_hub}"
  _assert_env_and_compose_match "${_env}" "${_compose}" NETWORK_MODE "${_netmode}"
  _assert_env_and_compose_match "${_env}" "${_compose}" GPU_CAPABILITIES "${_caps}"
}

@test "write_env preserves TZ and APT expressions for both _load_env and compose" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated" _compose="${BATS_TEST_TMPDIR}/compose.yaml"
  export HOST_TZ=UTC REGION=Paris
  unset TZ APT_MIRROR_UBUNTU APT_MIRROR_DEBIAN OTHER
  cat > "${_compose}" <<'YAML'
services:
  devel:
    image: alpine:latest
    environment:
      TZ: ${TZ}
      APT_MIRROR_UBUNTU: ${APT_MIRROR_UBUNTU}
      APT_MIRROR_DEBIAN: ${APT_MIRROR_DEBIAN}
YAML
  local _tz _want _loaded _cfg _actual _raw
  for _tz in '$HOST_TZ' 'Europe/${REGION}' '${HOST_TZ:-${OTHER:-UTC}}'; do
    _want='UTC'
    if [[ "${_tz}" == Europe/* ]]; then _want='Europe/Paris'; fi
    write_env "${_env}" alice alice 1000 1000 x86_64 alice false myrepo /tmp/ws \
      'mirror/$REGION' '${OTHER:-${HOST_TZ:-GMT}}' "${_tz}" \
      bridge host private false all gpu false confhash dockerhash
    _loaded="$(bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s" "$TZ|$APT_MIRROR_UBUNTU|$APT_MIRROR_DEBIAN"' bash "${_env}")"
    _cfg="$(docker compose --env-file "${_env}" -f "${_compose}" config --format json)"
    _actual="$(jq -r '.services.devel.environment | [.TZ,.APT_MIRROR_UBUNTU,.APT_MIRROR_DEBIAN] | join("|")' <<< "${_cfg}")"
    _raw="$(grep -E '^(TZ|APT_MIRROR_UBUNTU|APT_MIRROR_DEBIAN)=' "${_env}" | sort)"
    assert_equal "${_loaded}" "${_want}|mirror/Paris|UTC"
    assert_equal "${_actual}" "${_want}|mirror/Paris|UTC"
    assert_equal "${_raw}" 'APT_MIRROR_DEBIAN=${OTHER:-${HOST_TZ:-GMT}}
APT_MIRROR_UBUNTU=mirror/$REGION
TZ='"${_tz}"
  done
}

@test "write_env preserves network, IPC and PID expressions for _load_env and compose" {
  local _env="${BATS_TEST_TMPDIR}/.env.generated" _compose="${BATS_TEST_TMPDIR}/compose.yaml"
  local _mode _loaded _cfg _actual _raw _want='container:db|container:db|container:db'
  unset NETWORK_MODE IPC_MODE PID_MODE
  cat > "${_compose}" <<'YAML'
services:
  devel:
    image: alpine:latest
    environment:
      NETWORK_MODE: ${NETWORK_MODE}
      IPC_MODE: ${IPC_MODE}
      PID_MODE: ${PID_MODE}
YAML
  export PEER=db
  for _mode in 'container:${PEER}' 'container:${PEER:-db}'; do
    write_env "${_env}" alice alice 1000 1000 x86_64 alice false myrepo /tmp/ws \
      mirror.example mirror.example UTC "${_mode}" "${_mode}" "${_mode}" false all gpu false confhash dockerhash
    _loaded="$(bash -e -c 'source /source/dist/script/docker/lib/_lib.sh; _load_env "$1"; printf "%s" "$NETWORK_MODE|$IPC_MODE|$PID_MODE"' bash "${_env}")"
    _cfg="$(docker compose --env-file "${_env}" -f "${_compose}" config --format json)"
    _actual="$(jq -r '.services.devel.environment | [.NETWORK_MODE,.IPC_MODE,.PID_MODE] | join("|")' <<< "${_cfg}")"
    _raw="$(grep -E '^(NETWORK_MODE|IPC_MODE|PID_MODE)=' "${_env}")"
    assert_equal "${_loaded}" "${_want}"
    assert_equal "${_actual}" "${_want}"
    assert_equal "${_raw}" "NETWORK_MODE=${_mode}
IPC_MODE=${_mode}
PID_MODE=${_mode}"
    unset PEER
  done
}
