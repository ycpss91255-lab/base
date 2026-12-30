#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  # shellcheck disable=SC2154
  TEMP_DIR="$(mktemp -d)"
  export LOG_FORMAT=text XDG_STATE_HOME="${TEMP_DIR}/state" DOCKER_LOG="${TEMP_DIR}/calls" DOCKER_FAIL_LOG="${TEMP_DIR}/fail.log"
  export FILE_PATH="${TEMP_DIR}/here" IMAGES="${TEMP_DIR}/images"
  mkdir -p "${FILE_PATH}" "${TEMP_DIR}/other" "${TEMP_DIR}/bin" "${IMAGES}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  cat > "${TEMP_DIR}/run_lib.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
"$@"
EOS
  cat > "${TEMP_DIR}/bin/docker" <<'EOS'
#!/usr/bin/env bash
case "$1 ${2-}" in
  "image ls")
    if [[ "${FAIL_LS:-0}" == "1" ]]; then
      printf '%s\n' "$*" >> "${DOCKER_FAIL_LOG}"
      printf 'Error response from daemon: temporary failure\n' >&2
      exit 1
    fi
    for f in "${IMAGES}"/*; do
      [[ -e "${f}" ]] || continue
      case "$*" in
        *CreatedAt*) printf '%s\t%s\n' "$(sed -n 3p "${f}")" "$(sed -n 4p "${f}")" ;;
        *) sed -n 3p "${f}" ;;
      esac
    done
    exit 0 ;;
  "image inspect")
    shift 2
    _fmt="" _ref=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --format|-f) _fmt="$2"; shift 2 ;;
        --format=*) _fmt="${1#--format=}"; shift ;;
        --type) shift 2 ;;
        -*) shift ;;
        *) _ref="$1"; shift ;;
      esac
    done
    if [[ -n "${INSPECT_STDERR_WARN:-}" ]]; then
      printf '%s\n' "${INSPECT_STDERR_WARN}" >&2
    fi
    if [[ -n "${FAIL_INSPECT_TARGET:-}" || -n "${FAIL_INSPECT_FMT:-}" ]]; then
      _lower="${_fmt,,}"
      if [[ ( -z "${FAIL_INSPECT_TARGET:-}" || " ${_ref} " == *"${FAIL_INSPECT_TARGET}"* ) \
          && ( -z "${FAIL_INSPECT_FMT:-}" || "${_lower}" == *"${FAIL_INSPECT_FMT,,}"* ) ]]; then
        printf 'inspect %s %s\n' "${_fmt}" "${_ref}" >> "${DOCKER_FAIL_LOG}"
        printf 'Error response from daemon: temporary failure\n' >&2
        exit 1
      fi
    fi
    key="${_ref//[\/:]/_}"
    [[ -f "${IMAGES}/${key}" ]] || key="$(cd "${IMAGES}" && grep -lxF -- "${_ref}" * 2>/dev/null | head -n 1 || true)"
    if [[ -z "${key}" || ! -f "${IMAGES}/${key}" ]]; then
      printf '\n'
      printf '%sNo such image: %s\n' "${INSPECT_ABSENT_PREFIX:-Error response from daemon: }" "${_ref}" >&2
      exit 1
    fi
    _id="$(sed -n 1p "${IMAGES}/${key}")"
    _lbl="$(sed -n 2p "${IMAGES}/${key}")"
    _cr="$(sed -n 4p "${IMAGES}/${key}")"
    case "${_fmt}" in
      *RepoTags*) printf '%s\n' "${OTHER_TAGS-}" ;;
      *)
        if [[ -z "${_fmt}" ]]; then
          printf '%s\n' "${_id}"
        else
          _out="${_fmt}"
          _out="${_out//'{{.Id}}'/${_id}}"
          _out="${_out//'{{.ID}}'/${_id}}"
          _out="${_out//'{{json .Created}}'/"\"${_cr}\""}"
          _out="${_out//'{{.Created}}'/${_cr}}"
          _out="${_out//'{{index .Config.Labels "base.image.checkout"}}'/${_lbl}}"
          _out="${_out//'{{"\t"}}'/$'\t'}"
          _out="${_out//'\t'/$'\t'}"
          printf '%s\n' "${_out}"
        fi ;;
    esac
    [[ "${INSPECT_STDOUT_EXTRA_BLANK:-0}" != "1" ]] || printf '\n'
    exit 0 ;;
esac
echo "$*" >> "${DOCKER_LOG}"
[[ "$1" != "${FAIL_VERB:-none}" ]] || exit 1
case "$1" in
  tag)
    _src_key="${2//[\/:]/_}"
    [[ -f "${IMAGES}/${_src_key}" ]] || _src_key="$(cd "${IMAGES}" && grep -lxF -- "$2" * | head -n 1)"
    if [[ -f "${IMAGES}/${_src_key}" ]]; then
      printf '%s\n' "$(sed -n 1p "${IMAGES}/${_src_key}")" "$(sed -n 2p "${IMAGES}/${_src_key}")" "$3" "$(sed -n 4p "${IMAGES}/${_src_key}")" > "${IMAGES}/${3//[\/:]/_}"
    fi ;;
  rmi)
    rm -f "${IMAGES}/${2//[\/:]/_}" ;;
esac
EOS
  chmod +x "${TEMP_DIR}/bin/docker"
  export PATH="${TEMP_DIR}/bin:${PATH}"
  HERE="$(_lib _checkout_id 2>/dev/null || true)"
  THERE="$(FILE_PATH="${TEMP_DIR}/other" _lib _checkout_id 2>/dev/null || true)"
  ID_A="sha256:aaaaaaaaaaaa0000000000000000000000000000000000000000000000000001"
  ID_B="sha256:bbbbbbbbbbbb0000000000000000000000000000000000000000000000000002"
  ID_C="sha256:cccccccccccc0000000000000000000000000000000000000000000000000003"
  ID_D="sha256:dddddddddddd0000000000000000000000000000000000000000000000000004"
  ID_E="sha256:eeeeeeeeeeee0000000000000000000000000000000000000000000000000005"
}

teardown() {
  rm -rf "${TEMP_DIR}"
}

_lib() {
  bash "${TEMP_DIR}/run_lib.sh" "$@"
}

_image() {
  local _cr="${4-2020-01-01T00:00:00Z}"
  printf '%s\n' "$2" "$3" "$1" "${_cr}" > "${IMAGES}/${1//[\/:]/_}"
}

_state() {
  mkdir -p "${XDG_STATE_HOME}/base-docker/${1%/*}"
  printf '%s\n' "$2" > "${XDG_STATE_HOME}/base-docker/$1"
}

_kept_record_files() {
  local _dir="${XDG_STATE_HOME}/base-docker/kept"
  [[ -d "${_dir}" ]] || return 0
  find "${_dir}" -maxdepth 1 -type f | LC_ALL=C sort
}

_seed_held() {
  local _keeper="$1" _tag="$2" _id="$3" _lbl="$4" _cr="${5-2020-01-01T00:00:00Z}"
  local _before _after
  _before="$(_kept_record_files)"
  _image "${_tag}" "${_id}" "${_lbl}" "${_cr}"
  FILE_PATH="${_keeper}" _lib _hold_image "${_tag}" "${_id}"
  rm -f "${IMAGES}/${_tag//[\/:]/_}"
  : > "${DOCKER_LOG}"
  _after="$(_kept_record_files)"
  comm -13 <(printf '%s\n' "${_before}") <(printf '%s\n' "${_after}") | sed '/^$/d' | head -n 1
}

@test "a checkout id is stable, differs per path, and follows a symlink (base#1551)" {
  ln -s "${FILE_PATH}" "${TEMP_DIR}/link"
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  assert_equal "$(FILE_PATH="${TEMP_DIR}/link" _lib _checkout_id)" "${HERE}"
  refute [ "${HERE}" = "${THERE}" ]
}

@test "a checkout id matches the first 32 SHA-256 digits of host and physical path (base#1551)" {
  local host="" digest
  [[ ! -r /etc/machine-id ]] || host="$(cat /etc/machine-id)"
  [[ -n "${host}" ]] || host="$(uname -n)"
  digest="$(printf '%s\n' "${host}" "$(realpath "${FILE_PATH}")" | sha256sum)"
  run _lib _checkout_id
  assert_success
  assert_output "${digest:0:32}"
}

@test "a checkout id differs per host (base#1551)" {
  local machine_id=""
  [[ ! -r /etc/machine-id ]] || machine_id="$(cat /etc/machine-id)"
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  printf '#!/usr/bin/env bash\necho %q\n' "$(uname -n)-elsewhere" > "${TEMP_DIR}/bin/uname"
  chmod +x "${TEMP_DIR}/bin/uname"
  run _lib _checkout_id
  assert_success
  assert_regex "${output}" '^[0-9a-f]{32}$'
  if [[ -n "${machine_id}" ]]; then
    assert_output "${HERE}"
  else
    refute_output "${HERE}"
  fi
}

@test "without a usable state directory nothing is written and nothing fails (base#1551)" {
  cd "${TEMP_DIR}"
  XDG_STATE_HOME=relative run _lib _write_checkout_state checkouts/x
  assert_success
  assert [ ! -e "${TEMP_DIR}/relative" ]
  HOME="${TEMP_DIR}/home" XDG_STATE_HOME="" run _lib _write_checkout_state checkouts/x
  assert_success
  assert_equal "$(cat "${TEMP_DIR}/home/.local/state/base-docker/checkouts/x")" "${FILE_PATH}"
  : > "${TEMP_DIR}/file"
  XDG_STATE_HOME="${TEMP_DIR}/file" run _lib _write_checkout_state checkouts/x
  assert_success
  refute_output
}

@test "only this checkout's label, or one whose directory is gone, counts as built here (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _label
  for _label in "" "<no value>" "${HERE}0" "${THERE}"; do
    _image t:own "${ID_A}" "${_label}"
    run _lib _built_here t:own
    assert_failure
  done
  _image t:own "${ID_A}" "${HERE}0"
  run _lib _owner_text t:own
  assert_output "does not record which directory built it"
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"
  _image t:own "${ID_A}" "${HERE}"
  _lib _built_here t:own
  _image t:own "${ID_A}" "${THERE}"
  run _lib _built_here t:own
  assert_failure
  _state "checkouts/${THERE}" "${TEMP_DIR}/gone"
  _lib _built_here t:own
}

@test "an image docker could not keep is reported, not listed as kept (base#1551)" {
  _image r:devel "${ID_A}" ""
  cat > "${TEMP_DIR}/run_both.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_foreign_images r:devel
_report_held_images
EOS
  FAIL_VERB=tag run bash "${TEMP_DIR}/run_both.sh"
  assert_success
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  refute_output --partial "docker rmi"
}

@test "an image that keeps another tag, or is absent, needs no kept tag (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _image r:devel "${ID_A}" ""
  OTHER_TAGS=r:v1 run _lib _hold_foreign_images r:devel
  assert_success
  run _lib _hold_foreign_images r:absent
  assert_success
  _image r:mine "${ID_B}" "${HERE}"
  run _lib _hold_foreign_images r:mine
  assert_success
  assert [ ! -s "${DOCKER_LOG}" ]
  run _lib _hold_foreign_images r:devel
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"
}

@test "a build releases kept tags of its own and of the current image only (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _rec_a _rec_b _rec_c
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}")"
  _rec_b="$(_seed_held "${FILE_PATH}" r:devel "${ID_B}" "${THERE}")"
  _rec_c="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_C}" "")"
  _image r:devel "${ID_C}" "${HERE}"
  run _lib _release_held_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-aaaaaaaaaaaa
rmi r:devel-kept-cccccccccccc"
  assert [ -n "${_rec_a}" ]
  assert [ -n "${_rec_b}" ]
  assert [ -n "${_rec_c}" ]
  assert [ ! -e "${_rec_a}" ]
  assert [ -e "${_rec_b}" ]
  assert [ ! -e "${_rec_c}" ]
}

@test "prune removes what this directory built or kept and lists the rest (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"
  local _rec_a _rec_c
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:a "${ID_A}" "${HERE}")"
  _seed_held "${FILE_PATH}" r:a "${ID_B}" "${THERE}" >/dev/null
  _rec_c="$(_seed_held "${FILE_PATH}" r:a "${ID_C}" "")"
  _seed_held "${TEMP_DIR}/other" r:a "${ID_D}" "" >/dev/null
  _image r:my-kept-copy "${ID_E}" "${HERE}"
  assert [ -f "${_rec_a}" ]
  assert [ -f "${_rec_c}" ]
  DRY_RUN=true run _lib _prune_held_images r
  assert_success
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ -e "${_rec_c}" ]
  FAIL_VERB=rmi run _lib _prune_held_images r
  assert_success
  assert [ -e "${_rec_c}" ]
  : > "${DOCKER_LOG}"
  run _lib _prune_held_images r
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:a-kept-aaaaaaaaaaaa
rmi r:a-kept-cccccccccccc"
  assert_output --partial "r:a-kept-bbbbbbbbbbbb (built by ${TEMP_DIR}/other)"
  assert_output --partial "r:a-kept-dddddddddddd (does not record which directory built it)"
  assert [ ! -e "${_rec_a}" ]
  assert [ ! -e "${_rec_c}" ]
  rm -f "${IMAGES}"/*
  run _lib _prune_held_images r
  refute_output
}

@test "prune applies the creation-time cutoff to kept images and only lists fresh or unreadable ones (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _now _rec_old _rec_fresh _rec_bad
  _now="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' -1)"
  _rec_old="$(_seed_held "${TEMP_DIR}/other" r:old "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
  _rec_fresh="$(_seed_held "${TEMP_DIR}/other" r:fresh "${ID_B}" "${HERE}" "${_now}")"
  _rec_bad="$(_seed_held "${TEMP_DIR}/other" r:bad "${ID_C}" "${HERE}" "not-a-timestamp")"
  run _lib _prune_held_images r 24h
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:old-kept-aaaaaaaaaaaa"
  assert_output --partial "r:fresh-kept-bbbbbbbbbbbb"
  assert_output --partial "r:bad-kept-cccccccccccc"
  assert [ ! -e "${_rec_old}" ]
  assert [ -e "${_rec_fresh}" ]
  assert [ -e "${_rec_bad}" ]
}

@test "holding writes a kept record with full tag, full id, and directory, and write failure does not fail or delete (base#1551)" {
  local _rec
  _rec="$(_seed_held "${FILE_PATH}" r:devel "${ID_A}" "")"
  assert [ -f "${_rec}" ]
  grep -qF "r:devel-kept-aaaaaaaaaaaa" "${_rec}"
  grep -qF "${ID_A}" "${_rec}"
  grep -qF "${FILE_PATH}" "${_rec}"

  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  mkdir -p "${XDG_STATE_HOME}/base-docker"
  : > "${XDG_STATE_HOME}/base-docker/kept"
  _image r:runtime "${ID_B}" ""
  : > "${DOCKER_LOG}"
  run _lib _hold_foreign_images r:runtime
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_B} r:runtime-kept-bbbbbbbbbbbb"
}

_seed_invalid_kept_matrix() {
  local _id1="sha256:1111111111110000000000000000000000000000000000000000000000000001"
  local _id2="sha256:2222222222220000000000000000000000000000000000000000000000000002"
  local _id3="sha256:3333333333330000000000000000000000000000000000000000000000000003"
  local _id4="sha256:4444444444440000000000000000000000000000000000000000000000000004"
  local _id5="sha256:5555555555550000000000000000000000000000000000000000000000000005"
  local _id6="sha256:6666666666660000000000000000000000000000000000000000000000000006"
  local _id7="sha256:7777777777770000000000000000000000000000000000000000000000000007"
  local _id7_alt="sha256:7777777777770000000000000000000000000000000000000000000000009999"
  local _id8="sha256:8888888888880000000000000000000000000000000000000000000000000008"
  local _id9="sha256:9999999999990000000000000000000000000000000000000000000000000009"
  local _id10="sha256:0000111122220000000000000000000000000000000000000000000000000010"
  local _rec4 _rec5 _rec6 _rec8 _content _key10

  _image r:devel-kept-123456789abc "${_id1}" "${HERE}" "2020-01-01T00:00:00Z"
  _image r:devel-kept-abcdef123456 "${_id10}" "${HERE}" "2020-01-01T00:00:00Z"
  _key10="$(printf '%s' "r:devel-kept-abcdef123456" | sha256sum | cut -d' ' -f1)"
  mkdir -p "${XDG_STATE_HOME}/base-docker/kept"
  printf '%s\n' "r:devel-kept-abcdef123456" "${_id10}" "${TEMP_DIR}/other" \
    > "${XDG_STATE_HOME}/base-docker/kept/${_key10}"
  MATRIX_SUFFIX_REC="${XDG_STATE_HOME}/base-docker/kept/${_key10}"
  _image r:devel-kept-222222222222 "${_id2}" "${HERE}" "2020-01-01T00:00:00Z"
  _image r:devel-kept-333333333333 "${_id3}" "${HERE}" "2020-01-01T00:00:00Z"
  _state kept/333333333333 "${TEMP_DIR}/other"

  _rec4="$(_seed_held "${TEMP_DIR}/other" r:devel "${_id4}" "${HERE}" "2020-01-01T00:00:00Z")"
  printf '%s\n' "${TEMP_DIR}/other" > "${_rec4}"

  _rec5="$(_seed_held "${TEMP_DIR}/other" r:devel "${_id5}" "${HERE}" "2020-01-01T00:00:00Z")"
  printf 'corrupt-record\n' > "${_rec5}"

  _rec6="$(_seed_held "${TEMP_DIR}/other" r:devel "${_id6}" "${HERE}" "2020-01-01T00:00:00Z")"
  rm -f "${_rec6}" && mkdir "${_rec6}"

  _seed_held "${TEMP_DIR}/other" r:devel "${_id7}" "${HERE}" "2020-01-01T00:00:00Z" >/dev/null
  _image r:devel-kept-777777777777 "${_id7_alt}" "${HERE}" "2020-01-01T00:00:00Z"

  _rec8="$(_seed_held "${TEMP_DIR}/other" r:devel "${_id8}" "${HERE}" "2020-01-01T00:00:00Z")"
  _content="$(< "${_rec8}")"
  printf '%s\n' "${_content//r:devel-kept-888888888888/r:other-kept-888888888888}" > "${_rec8}"

  MATRIX_OK_REC="$(_seed_held "${TEMP_DIR}/other" r:devel "${_id9}" "${HERE}" "2020-01-01T00:00:00Z")"
}

@test "release refuses kept-shaped tags with mismatched suffix or missing, legacy, corrupt, unreadable, or mismatched records (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _seed_invalid_kept_matrix
  _image r:devel "${ID_E}" "${HERE}"
  FAIL_VERB=rmi run _lib _release_held_images r:devel
  assert_success
  assert [ -f "${MATRIX_OK_REC}" ]
  : > "${DOCKER_LOG}"
  run _lib _release_held_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-999999999999"
  assert [ ! -e "${MATRIX_OK_REC}" ]
  assert [ -f "${MATRIX_SUFFIX_REC}" ]
}

@test "prune only lists kept-shaped tags with mismatched suffix or missing, legacy, corrupt, unreadable, or mismatched records (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _seed_invalid_kept_matrix
  run _lib _prune_held_images r 24h
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-999999999999"
  assert [ ! -e "${MATRIX_OK_REC}" ]
  assert [ -f "${MATRIX_SUFFIX_REC}" ]
  local _suf
  for _suf in 123456789abc abcdef123456 222222222222 333333333333 444444444444 555555555555 666666666666 777777777777 888888888888; do
    assert_output --partial "r:devel-kept-${_suf}"
  done
}

@test "holding falls back to full 64-hex id when short kept tag is occupied and warns without overwriting when both are occupied (base#1551)" {
  local _hex_a="${ID_A#sha256:}" _rec
  cat > "${TEMP_DIR}/run_hold_report.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_foreign_images r:devel
_report_held_images
EOS
  _image r:devel "${ID_A}" "${THERE}"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}"
  run bash "${TEMP_DIR}/run_hold_report.sh"
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-${_hex_a}"
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-aaaaaaaaaaaa")" "${ID_C}"
  assert_output --partial "r:devel-kept-${_hex_a}"
  _rec="$(_kept_record_files | head -n 1)"
  assert [ -f "${_rec}" ]
  grep -qF "r:devel-kept-${_hex_a}" "${_rec}"
  grep -qF "${ID_A}" "${_rec}"
  grep -qF "${FILE_PATH}" "${_rec}"

  rm -f "${IMAGES}"/*
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  : > "${DOCKER_LOG}"
  _image r:devel "${ID_A}" "${THERE}"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}"
  _image "r:devel-kept-${_hex_a}" "${ID_D}" "${THERE}"
  run bash "${TEMP_DIR}/run_hold_report.sh"
  assert_success
  assert [ ! -s "${DOCKER_LOG}" ]
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-aaaaaaaaaaaa")" "${ID_C}"
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-${_hex_a}")" "${ID_D}"
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  refute_output --partial "docker rmi"
}

@test "release and prune recognize both 12-hex and full 64-hex kept suffixes (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _hex_a="${ID_A#sha256:}" _rec_a _rec_b
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"

  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}" "2020-01-01T00:00:00Z"
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
  _rec_b="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_B}" "${HERE}" "2020-01-01T00:00:00Z")"
  _image r:devel "${ID_E}" "${HERE}" "2020-01-01T00:00:00Z"
  run _lib _release_held_images r:devel
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "rmi r:devel-kept-${_hex_a}"
  assert_output --partial "rmi r:devel-kept-bbbbbbbbbbbb"
  refute_line "rmi r:devel-kept-aaaaaaaaaaaa"
  assert [ -n "${_rec_a}" ]
  assert [ ! -e "${_rec_a}" ]
  assert [ -n "${_rec_b}" ]
  assert [ ! -e "${_rec_b}" ]

  rm -f "${IMAGES}"/*
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  : > "${DOCKER_LOG}"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}" "2020-01-01T00:00:00Z"
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
  _rec_b="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_B}" "${HERE}" "2020-01-01T00:00:00Z")"
  run _lib _prune_held_images r 24h
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "rmi r:devel-kept-${_hex_a}"
  assert_output --partial "rmi r:devel-kept-bbbbbbbbbbbb"
  refute_line "rmi r:devel-kept-aaaaaaaaaaaa"
  assert [ -n "${_rec_a}" ]
  assert [ ! -e "${_rec_a}" ]
  assert [ -n "${_rec_b}" ]
  assert [ ! -e "${_rec_b}" ]
}

_write_hold_report_script() {
  cat > "${TEMP_DIR}/run_hold_report.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
source /source/dist/script/docker/lib/_lib.sh
source /source/dist/script/docker/lib/wrapper.sh
_hold_foreign_images "$1"
_report_held_images
EOS
}

_seed_query_fail_fixture() {
  rm -f "${IMAGES}"/*
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  _state "checkouts/${THERE}" "${TEMP_DIR}/other"
  Q_REC_A="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
  Q_REC_B="$(_seed_held "${FILE_PATH}" r:devel "${ID_B}" "${THERE}" "2020-01-01T00:00:00Z")"
  Q_REC_C="$(_seed_held "${FILE_PATH}" r:devel "${ID_C}" "" "2020-01-01T00:00:00Z")"
}

_assert_query_fail_reason() {
  local _line
  _line="$(grep -F "$1" <<< "${output}" | head -n 1)"
  assert [ -n "${_line}" ]
  [[ "${_line}" != *"()"* ]]
  [[ "${_line}" != *"does not record which directory built it"* ]]
  [[ "${_line,,}" =~ (query|lookup|inspect|read|check|could\ not|failed|unable) ]]
}

@test "holding does not overwrite short or full kept tags when occupancy lookup fails and warns on stage lookup failure (base#1551)" {
  local _hex_a="${ID_A#sha256:}"
  _write_hold_report_script

  _image r:devel "${ID_A}" "${THERE}"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  FAIL_INSPECT_TARGET="devel-kept-aaaaaaaaaaaa" run bash "${TEMP_DIR}/run_hold_report.sh" r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-aaaaaaaaaaaa")" "${ID_C}"
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  run cat "${DOCKER_LOG}"
  assert_output ""

  _image "r:devel-kept-${_hex_a}" "${ID_D}" "${THERE}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  FAIL_INSPECT_TARGET="devel-kept-${_hex_a}" run bash "${TEMP_DIR}/run_hold_report.sh" r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-${_hex_a}")" "${ID_D}"
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  assert [ ! -s "${DOCKER_LOG}" ]

  rm -f "${IMAGES}"/*
  _image r:devel "${ID_A}" "${THERE}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  FAIL_INSPECT_TARGET="r:devel" run bash "${TEMP_DIR}/run_hold_report.sh" r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ ! -s "${DOCKER_LOG}" ]
  _assert_query_fail_reason "r:devel"
  run _lib _hold_foreign_images r:absent
  assert_success
  refute_output

  rm -f "${IMAGES}"/*
  _image r:devel "${ID_A}" "${HERE}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  FAIL_INSPECT_FMT="base.image.checkout" run bash "${TEMP_DIR}/run_hold_report.sh" r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"
  _assert_query_fail_reason "r:devel-kept-aaaaaaaaaaaa"

  rm -f "${IMAGES}"/*
  _image r:devel "${ID_A}" "${THERE}"
  : > "${DOCKER_LOG}"
  : > "${DOCKER_FAIL_LOG}"
  OTHER_TAGS=r:v1 FAIL_INSPECT_FMT="RepoTags" run _lib _hold_foreign_images r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"

  rm -f "${IMAGES}"/*
  _image r:devel "${ID_A}" "${THERE}"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}"
  : > "${DOCKER_LOG}"
  run bash "${TEMP_DIR}/run_hold_report.sh" r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-${_hex_a}"
}

@test "release and prune refuse to remove kept images when Docker lookups fail and clean up when lookups succeed (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  _seed_query_fail_fixture
  FAIL_INSPECT_FMT="base.image.checkout" FAIL_INSPECT_TARGET="bbbbbbbbbbbb" run _lib _prune_held_images r 24h
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ -f "${Q_REC_B}" ]
  _assert_query_fail_reason "r:devel-kept-bbbbbbbbbbbb"
  run cat "${DOCKER_LOG}"
  refute_output --partial "bbbbbbbbbbbb"

  _seed_query_fail_fixture
  FAIL_INSPECT_FMT=".Id" FAIL_INSPECT_TARGET="aaaaaaaaaaaa" run _lib _prune_held_images r 24h
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  _assert_query_fail_reason "r:devel-kept-aaaaaaaaaaaa"
  run cat "${DOCKER_LOG}"
  refute_output --partial "aaaaaaaaaaaa"

  _seed_query_fail_fixture
  FAIL_INSPECT_FMT="Created" FAIL_INSPECT_TARGET="aaaaaaaaaaaa" run _lib _prune_held_images r 24h
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  _assert_query_fail_reason "r:devel-kept-aaaaaaaaaaaa"
  run cat "${DOCKER_LOG}"
  refute_output --partial "aaaaaaaaaaaa"

  _seed_query_fail_fixture
  FAIL_LS=1 run _lib _prune_held_images r 24h
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  [[ "${output,,}" =~ (list|query|lookup|inspect|could\ not|failed|unable) ]]

  _seed_query_fail_fixture
  _image r:devel "${ID_C}" "${HERE}"
  FAIL_LS=1 run _lib _release_held_images r:devel
  assert_success
  _assert_query_fail_reason "r:devel"
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  : > "${DOCKER_FAIL_LOG}"
  FAIL_INSPECT_FMT="base.image.checkout" FAIL_INSPECT_TARGET="aaaaaaaaaaaa" run _lib _release_held_images r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  _assert_query_fail_reason "r:devel-kept-aaaaaaaaaaaa"
  run cat "${DOCKER_LOG}"
  refute_output --partial "aaaaaaaaaaaa"
  _seed_query_fail_fixture
  _image r:devel "${ID_C}" "${HERE}"
  FAIL_INSPECT_FMT=".Id" run _lib _release_held_images r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  _assert_query_fail_reason "r:devel"
  assert [ ! -s "${DOCKER_LOG}" ]
  assert [ -f "${Q_REC_A}" ]
  assert [ -f "${Q_REC_C}" ]

  _seed_query_fail_fixture
  run _lib _prune_held_images r 24h
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "rmi r:devel-kept-aaaaaaaaaaaa"
  assert_output --partial "rmi r:devel-kept-cccccccccccc"
  refute_output --partial "bbbbbbbbbbbb"
  assert [ ! -e "${Q_REC_A}" ]
  assert [ -f "${Q_REC_B}" ]
  assert [ ! -e "${Q_REC_C}" ]
}

@test "prune supports decimal and millisecond --until durations and explains when --until cannot be parsed (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _now _ago2h _ago75m _ago10s _rec_a _rec_b _rec_c _rec_d
  _now="$(date +%s)"
  _ago2h="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 7200 ))")"
  _ago75m="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 4500 ))")"
  _ago10s="$(TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T' "$(( _now - 10 ))")"
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:old "${ID_A}" "${HERE}" "${_ago2h}")"
  _rec_b="$(_seed_held "${TEMP_DIR}/other" r:mid "${ID_B}" "${HERE}" "${_ago75m}")"

  run _lib _prune_held_images r 1.5h
  assert_success
  refute_output --partial "()"
  assert_output --partial "r:mid-kept-bbbbbbbbbbbb"
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:old-kept-aaaaaaaaaaaa"
  assert [ ! -e "${_rec_a}" ]
  assert [ -f "${_rec_b}" ]

  _rec_c="$(_seed_held "${TEMP_DIR}/other" r:short "${ID_C}" "${HERE}" "${_ago10s}")"
  : > "${DOCKER_LOG}"
  run _lib _prune_held_images r 500ms
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "rmi r:short-kept-cccccccccccc"
  assert [ ! -e "${_rec_c}" ]

  rm -f "${IMAGES}"/*
  _rec_d="$(_seed_held "${TEMP_DIR}/other" r:keep "${ID_D}" "${HERE}" "2020-01-01T00:00:00Z")"
  local _pair _lang _rx
  for _pair in \
    'en:(parse|convert|invalid|unreadable|interpret|understand|recogni|cannot|could not|unable)' \
    'zh-TW:(換算|解析|辨識|無效|無法)' \
    'zh-CN:(换算|解析|识别|无效|无法)' \
    'ja:(換算|解釈|解析|無効|でき)'; do
    _lang="${_pair%%:*}"
    _rx="${_pair#*:}"
    : > "${DOCKER_LOG}"
    _LANG="${_lang}" run _lib _prune_held_images r someday
    assert_success
    assert [ ! -s "${DOCKER_LOG}" ]
    assert [ -f "${_rec_d}" ]
    refute_output --partial "()"
    assert_output --partial "--until"
    [[ "${output,,}" =~ ${_rx} ]]
  done
}

@test "release keeps an image without a recorded source when only the rebuilt tag cannot be looked up (base#1551)" {
  _seed_query_fail_fixture
  _image r:devel "${ID_C}" "${HERE}"
  FAIL_INSPECT_FMT=".Id" FAIL_INSPECT_TARGET=" r:devel " run _lib _release_held_images r:devel
  assert_success
  assert [ -s "${DOCKER_FAIL_LOG}" ]
  _assert_query_fail_reason "r:devel"
  run cat "${DOCKER_LOG}"
  refute_output --partial "cccccccccccc"
  assert [ -f "${Q_REC_C}" ]

  run _lib _release_held_images r:devel
  assert_success
  run cat "${DOCKER_LOG}"
  assert_output --partial "rmi r:devel-kept-cccccccccccc"
  assert [ ! -e "${Q_REC_C}" ]
}

@test "release keeps own kept tags with a reason when the built tag does not exist and releases them when it exists (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _rec_a
  _rec_a="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}")"
  run _lib _release_held_images r:devel
  assert_success
  assert_output --partial "r:devel"
  [[ "${output,,}" =~ (not\ found|no\ such|missing|absent|does\ not\ exist|not\ present|unconfirmed|cannot\ confirm|could\ not|skip|leave|keep|query|lookup|failed|unable) ]]
  run cat "${DOCKER_LOG}"
  assert_output ""
  assert [ -f "${_rec_a}" ]

  _image r:devel "${ID_C}" "${HERE}"
  : > "${DOCKER_LOG}"
  run _lib _release_held_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-aaaaaaaaaaaa"
  assert [ ! -e "${_rec_a}" ]
}

@test "unreadable checkout state record keeps the image during hold and lists it with a reason during prune (base#1551)" {
  local _foreign_id="0123456789abcdef0123456789abcdef" _rec_b _line
  _image r:devel "${ID_A}" "${_foreign_id}"
  run _lib _hold_foreign_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"

  rm -f "${IMAGES}"/*
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  : > "${DOCKER_LOG}"
  mkdir -p "${XDG_STATE_HOME}/base-docker/checkouts/${_foreign_id}"
  _image r:devel "${ID_A}" "${_foreign_id}"
  run _lib _hold_foreign_images r:devel
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"

  _rec_b="$(_seed_held "${FILE_PATH}" r:runtime "${ID_B}" "${_foreign_id}" "2020-01-01T00:00:00Z")"
  : > "${DOCKER_LOG}"
  run _lib _prune_held_images r 24h
  assert_success
  refute_output --partial "()"
  refute_output --partial "Is a directory"
  refute_output --partial "Docker query failed"
  _line="$(grep -F "r:runtime-kept-bbbbbbbbbbbb" <<< "${output}" | head -n 1)"
  assert [ -n "${_line}" ]
  [[ "${_line}" =~ \((.+)\)$ ]]
  run cat "${DOCKER_LOG}"
  refute_output --partial "bbbbbbbbbbbb"
  assert [ -f "${_rec_b}" ]
}

@test "compose tag extraction ignores invalid tags from variable expansions while keeping valid stage tags (base#1551)" {
  cat > "${FILE_PATH}/compose.yaml" <<'EOS'
services:
  tools:
    image: ${X_IMAGE:?set by one - or two}
  fallback:
    image: ${Y_IMAGE:-default_img}
  devel:
    image: ${DOCKER_HUB_USER}/${IMAGE_NAME}:devel
  runtime:
    image: ${DOCKER_HUB_USER}/${IMAGE_NAME}:runtime
  devel-base:
    image: ${DOCKER_HUB_USER}/${IMAGE_NAME}:devel-base
EOS
  run _lib _compose_image_tags r r:devel
  assert_success
  assert_output $'r:devel\nr:runtime\nr:devel-base'

  _image r:runtime "${ID_A}" "${THERE}"
  : > "${DOCKER_LOG}"
  run _lib _hold_foreign_images r:devel
  assert_success
  refute_output
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:runtime-kept-aaaaaaaaaaaa"
}

@test "image lookup separates stdout and stderr so warnings and both absent prefixes work while real failures still fail (base#1551)" {
  local _warn="WARNING: Error loading config file: /proc/version/config.json: not a directory"
  _image r:devel "${ID_A}" "${THERE}"

  INSPECT_STDERR_WARN="${_warn}" INSPECT_STDOUT_EXTRA_BLANK=1 run --separate-stderr _lib _image_id r:devel
  assert_success
  assert_output "${ID_A}"

  INSPECT_STDERR_WARN="${_warn}" run --separate-stderr _lib _image_id r:absent
  assert_success
  assert_output ""

  INSPECT_ABSENT_PREFIX="Error: " run --separate-stderr _lib _image_id r:absent
  assert_success
  assert_output ""

  INSPECT_ABSENT_PREFIX="Error: " INSPECT_STDERR_WARN="${_warn}" run --separate-stderr _lib _image_id r:absent
  assert_success
  assert_output ""

  FAIL_INSPECT_TARGET="r:devel" INSPECT_STDERR_WARN="${_warn}" run --separate-stderr _lib _image_id r:devel
  assert_failure

  : > "${DOCKER_LOG}"
  INSPECT_STDERR_WARN="${_warn}" INSPECT_STDOUT_EXTRA_BLANK=1 run _lib _hold_foreign_images r:devel
  assert_success
  refute_output
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"

  rm -f "${IMAGES}/r_devel-kept-aaaaaaaaaaaa"
  : > "${DOCKER_LOG}"
  INSPECT_ABSENT_PREFIX="Error: " INSPECT_STDERR_WARN="${_warn}" INSPECT_STDOUT_EXTRA_BLANK=1 \
    run _lib _hold_foreign_images r:devel
  assert_success
  refute_output
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"

  rm -f "${IMAGES}/r_devel-kept-aaaaaaaaaaaa"
  _image r:devel-kept-aaaaaaaaaaaa "${ID_C}" "${THERE}"
  : > "${DOCKER_LOG}"
  FAIL_INSPECT_TARGET="devel-kept-aaaaaaaaaaaa" INSPECT_STDERR_WARN="${_warn}" \
    run _lib _hold_foreign_images r:devel
  assert_success
  assert_output --partial "Could not keep image aaaaaaaaaaaa"
  assert_equal "$(sed -n 1p "${IMAGES}/r_devel-kept-aaaaaaaaaaaa")" "${ID_C}"
  run cat "${DOCKER_LOG}"
  assert_output ""

  rm -f "${IMAGES}/r_devel-kept-aaaaaaaaaaaa"
  : > "${DOCKER_LOG}"
  run _lib _hold_foreign_images r:devel
  assert_success
  refute_output
  assert_equal "$(cat "${DOCKER_LOG}")" "tag ${ID_A} r:devel-kept-aaaaaaaaaaaa"
}

@test "pre-removal recheck distinguishes a changed or vanished tag from a Docker query failure in all four languages (base#1551)" {
  assert_regex "${HERE}" '^[0-9a-f]{32}$'
  local _real="${TEMP_DIR}/bin/docker"
  mkdir -p "${TEMP_DIR}/recheck"
  cat > "${TEMP_DIR}/recheck/docker" <<EOS
#!/usr/bin/env bash
if [[ "\${1:-} \${2:-}" == "image inspect" && " \$* " == *" r:devel-kept-aaaaaaaaaaaa "* ]]; then
  if [[ -e "${TEMP_DIR}/recheck/fail_next" && ( " \$* " == *".Id"* || " \$* " == *".ID"* ) ]]; then
    rm -f "${TEMP_DIR}/recheck/fail_next"
    printf 'Error response from daemon: temporary failure\n' >&2
    exit 1
  fi
  if [[ " \$* " == *"Created"* ]]; then
    "${_real}" "\$@"
    _rc=\$?
    case "\${RECHECK_MODE:-}" in
      changed)
        printf '%s\n' "${ID_B}" "${HERE}" "r:devel-kept-aaaaaaaaaaaa" "2020-01-01T00:00:00Z" > "${IMAGES}/r_devel-kept-aaaaaaaaaaaa" ;;
      absent)
        rm -f "${IMAGES}/r_devel-kept-aaaaaaaaaaaa" ;;
      query_fail)
        : > "${TEMP_DIR}/recheck/fail_next" ;;
    esac
    exit "\${_rc}"
  fi
fi
exec "${_real}" "\$@"
EOS
  chmod +x "${TEMP_DIR}/recheck/docker"
  export PATH="${TEMP_DIR}/recheck:${PATH}"

  local _rec _entry _lang _qfail _rx
  : > "${TEMP_DIR}/recheck/changed_msgs"
  : > "${TEMP_DIR}/recheck/absent_msgs"
  for _entry in \
    'en|Docker query failed|(chang|mov|differ|mismatch|absent|gone|disappear|no longer|not found|missing|repoint)' \
    'zh-TW|Docker 查詢失敗|(改變|變更|異動|不同|不符|不存在|消失|已移|換)' \
    'zh-CN|Docker 查询失败|(改变|变更|变动|不同|不符|不存在|消失|已移|换)' \
    'ja|Docker への照会に失敗しました|(変わ|変更|異な|一致|存在し|消え|なくな|差し替)'; do
    IFS='|' read -r _lang _qfail _rx <<< "${_entry}"

    rm -f "${IMAGES}"/* "${TEMP_DIR}/recheck/fail_next"
    rm -rf "${XDG_STATE_HOME}/base-docker/kept"
    _rec="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
    : > "${DOCKER_LOG}"
    _LANG="${_lang}" RECHECK_MODE=changed run _lib _prune_held_images r 24h
    assert_success
    assert_output --partial "r:devel-kept-aaaaaaaaaaaa"
    refute_output --partial "${_qfail}"
    [[ "${output,,}" =~ ${_rx} ]]
    assert [ ! -s "${DOCKER_LOG}" ]
    assert [ -f "${_rec}" ]
    printf '%s\n' "$(sed -E 's/^[0-9T:.Z+-]+[[:space:]]+//' <<< "${output}")" >> "${TEMP_DIR}/recheck/changed_msgs"

    rm -f "${IMAGES}"/* "${TEMP_DIR}/recheck/fail_next"
    rm -rf "${XDG_STATE_HOME}/base-docker/kept"
    _rec="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
    : > "${DOCKER_LOG}"
    _LANG="${_lang}" RECHECK_MODE=absent run _lib _prune_held_images r 24h
    assert_success
    assert_output --partial "r:devel-kept-aaaaaaaaaaaa"
    refute_output --partial "${_qfail}"
    [[ "${output,,}" =~ ${_rx} ]]
    assert [ ! -s "${DOCKER_LOG}" ]
    assert [ -f "${_rec}" ]
    printf '%s\n' "$(sed -E 's/^[0-9T:.Z+-]+[[:space:]]+//' <<< "${output}")" >> "${TEMP_DIR}/recheck/absent_msgs"

    rm -f "${IMAGES}"/* "${TEMP_DIR}/recheck/fail_next"
    rm -rf "${XDG_STATE_HOME}/base-docker/kept"
    _rec="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
    : > "${DOCKER_LOG}"
    _LANG="${_lang}" RECHECK_MODE=query_fail run _lib _prune_held_images r 24h
    assert_success
    assert_output --partial "r:devel-kept-aaaaaaaaaaaa"
    assert_output --partial "${_qfail}"
    assert [ ! -s "${DOCKER_LOG}" ]
    assert [ -f "${_rec}" ]
  done

  assert_equal "$(sort -u "${TEMP_DIR}/recheck/changed_msgs" | wc -l)" 4
  assert_equal "$(sort -u "${TEMP_DIR}/recheck/absent_msgs" | wc -l)" 4

  rm -f "${IMAGES}"/* "${TEMP_DIR}/recheck/fail_next"
  rm -rf "${XDG_STATE_HOME}/base-docker/kept"
  _rec="$(_seed_held "${TEMP_DIR}/other" r:devel "${ID_A}" "${HERE}" "2020-01-01T00:00:00Z")"
  : > "${DOCKER_LOG}"
  RECHECK_MODE=unchanged run _lib _prune_held_images r 24h
  assert_success
  assert_equal "$(cat "${DOCKER_LOG}")" "rmi r:devel-kept-aaaaaaaaaaaa"
  assert [ ! -e "${_rec}" ]
}
