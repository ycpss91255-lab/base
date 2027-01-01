#!/usr/bin/env bash

_leave_checkout_record() {
  local _bin="${BATS_TEST_TMPDIR}/record-bin"
  [[ "$1" == /* ]] || return 0
  if [[ ! -x "${_bin}/stat" ]]; then
    mkdir -p "${_bin}"
    cat > "${_bin}/stat" <<'EOS'
#!/usr/bin/env bash
_args=("$@")
_path="${!#}"
while [[ ! -e "${_path}" ]]; do
  _path="${_path%/*}"
  _path="${_path:-/}"
done
_args[$#-1]="${_path}"
exec "${REAL_STAT}" "${_args[@]}"
EOS
    chmod +x "${_bin}/stat"
  fi
  REAL_STAT="$(command -v stat)" PATH="${_bin}:${PATH}" PROJECT_NAME="${2%-smoke}" \
    env -u IMAGE_NAME bash -c '
      source /source/dist/script/docker/lib/project_reclaim.sh
      _record_checkout "$1"
    ' _ "$1"
}
