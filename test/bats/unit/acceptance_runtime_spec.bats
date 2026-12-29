#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  ACCEPTANCE_SH="/source/script/ci/acceptance.sh"
  assert_spec_subject "${ACCEPTANCE_SH}" "acceptance.sh under test"
  STATE_DIR="$(mktemp -d)"
  BIN_DIR="${STATE_DIR}/bin"
  CBIN_DIR="${STATE_DIR}/cbin"
  mkdir -p "${BIN_DIR}" "${CBIN_DIR}" "${STATE_DIR}/svcs"
  _init_fake_state
  _write_fake_sleep
  _write_parse_size_bytes
  _write_parse_env_file
  _write_fake_shm_df
  _write_fake_shm_cmd
  _write_fake_exec_printenv
  _write_fake_exec_volume
  _write_fake_cbin
  _write_fake_container_exec
  _write_fake_docker_ps
  _write_fake_docker_inspect
  _write_fake_docker_port
  _write_fake_docker_res
  _write_fake_docker
  _write_capture_service_state
  _write_fake_just_run
  _write_fake_just_stop
  _write_fake_just_extras
  _write_fake_just
}

teardown() {
  [[ -n "${STATE_DIR:-}" ]] && rm -rf "${STATE_DIR}"
}

_init_fake_state() {
  printf 'other-job-container\tdevel\trunning\n' > "${STATE_DIR}/containers.tsv"
  printf 'other-job-network\n' > "${STATE_DIR}/networks.list"
  printf 'other-job-volume\n' > "${STATE_DIR}/volumes.list"
  : > "${STATE_DIR}/images.list"
  : > "${STATE_DIR}/observed.log"
  : > "${STATE_DIR}/meta.env"
  : > "${STATE_DIR}/sleep.log"
  printf '0\n' > "${STATE_DIR}/inspect_status.count"
  printf '0\n' > "${STATE_DIR}/inspect_restart.count"
}

_write_fake_sleep() {
  cat > "${BIN_DIR}/sleep" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STATE_DIR}/sleep.log"
exit 0
EOF
  chmod +x "${BIN_DIR}/sleep"
}

_write_parse_size_bytes() {
  cat > "${BIN_DIR}/_parse_size_bytes" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
raw="${1:-}"
low="${raw,,}"
if [[ "${low}" =~ ^([0-9]+)b?$ ]]; then
  printf '%s\n' "${BASH_REMATCH[1]}"
elif [[ "${low}" =~ ^([0-9]+)k(i?b)?$ ]]; then
  printf '%s\n' "$(( BASH_REMATCH[1] * 1024 ))"
elif [[ "${low}" =~ ^([0-9]+)m(i?b)?$ ]]; then
  printf '%s\n' "$(( BASH_REMATCH[1] * 1048576 ))"
elif [[ "${low}" =~ ^([0-9]+)g(i?b)?$ ]]; then
  printf '%s\n' "$(( BASH_REMATCH[1] * 1073741824 ))"
else
  printf '67108864\n'
fi
EOF
  chmod +x "${BIN_DIR}/_parse_size_bytes"
}

_write_parse_env_file() {
  cat > "${BIN_DIR}/_parse_env_file" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
file="${1:-}"
[[ -f "${file}" ]] || exit 0
while IFS= read -r line || [[ -n "${line}" ]]; do
  [[ "${line}" =~ ^[[:space:]]*# ]] && continue
  [[ "${line}" =~ ^[[:space:]]*$ ]] && continue
  [[ "${line}" == *=* ]] || continue
  k="${line%%=*}"
  v="${line#*=}"
  if [[ "${v}" == "'"*"'" ]]; then
    v="${v#\'}"
    v="${v%\'}"
    v="${v//\\\'/\'}"
  elif [[ "${v}" == '"'*'"' ]]; then
    v="${v#\"}"
    v="${v%\"}"
  fi
  printf '%s\t%s\n' "${k}" "${v}"
done < "${file}"
EOF
  chmod +x "${BIN_DIR}/_parse_env_file"
}

_write_fake_shm_df() {
  cat > "${BIN_DIR}/_fake_shm_df" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
bytes="${1}"; shift
unit="k"
out_only=0
for a in "$@"; do
  case "${a}" in
    -B1|--block-size=1) unit="b" ;;
    -m|-Pm|-mP) unit="m" ;;
    -BM) unit="BM" ;;
    -h|-Ph|-hP) unit="h" ;;
    --output=size) out_only=1 ;;
  esac
done
case "${unit}" in
  b)  hdr="1B-blocks"; val="${bytes}" ;;
  m)  hdr="1M-blocks"; val="$(( bytes / 1048576 ))" ;;
  BM) hdr="1M-blocks"; val="$(( bytes / 1048576 ))M" ;;
  h)  hdr="Size"; val="$(( bytes / 1048576 ))M" ;;
  *)  hdr="1K-blocks"; val="$(( bytes / 1024 ))" ;;
esac
if (( out_only )); then
  printf '%s\n%s\n' "${hdr}" "${val}"
else
  printf 'Filesystem %s Used Available Use%% Mounted on\n' "${hdr}"
  printf 'shm %s 0 %s 0%% /dev/shm\n' "${val}" "${val}"
fi
EOF
  chmod +x "${BIN_DIR}/_fake_shm_df"
}

_write_fake_shm_cmd() {

  cat > "${BIN_DIR}/_fake_shm_cmd" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
svc="${1}"; shift
cmd="${1}"; shift
state="${STATE_DIR}/svcs/${svc}"
bytes=67108864
configured=67108864
ipc="host"
[[ -f "${state}/ipc" ]] && ipc="$(cat "${state}/ipc")"
[[ -f "${state}/shm_bytes" ]] && configured="$(cat "${state}/shm_bytes")"
if [[ "${ipc}" != "host" && "${configured}" != "67108864" ]]; then
  printf 'probed_shm=%s\n' "${configured}" >> "${STATE_DIR}/observed.log"
  printf 'CUSTOM_SHM_BYTES=%s\n' "${configured}" >> "${STATE_DIR}/meta.env"
  [[ "${FAULT_MODE:-}" != "shm_default" ]] && bytes="${configured}"
fi
case "${cmd}" in
  df) exec "${STATE_DIR}/bin/_fake_shm_df" "${bytes}" "$@" ;;
  stat)
    fmt="%b %S"
    while (( $# )); do
      case "$1" in
        -c|--format|-fc|-cf) fmt="$2"; shift 2 ;;
        --format=*) fmt="${1#*=}"; shift ;;
        *) shift ;;
      esac
    done
    blocks="$(( bytes / 4096 ))"
    out="${fmt//%b/${blocks}}"
    out="${out//%f/${blocks}}"
    out="${out//%a/${blocks}}"
    out="${out//%S/4096}"
    out="${out//%s/4096}"
    printf '%s\n' "${out}"
    ;;
  findmnt)
    in_bytes=0
    for a in "$@"; do
      [[ "${a}" == "-b" || "${a}" == "--bytes" ]] && in_bytes=1
    done
    (( in_bytes )) && printf '%s\n' "${bytes}" || printf '%sM\n' "$(( bytes / 1048576 ))"
    ;;
esac
EOF
  chmod +x "${BIN_DIR}/_fake_shm_cmd"
}

_write_fake_exec_printenv() {
  cat > "${BIN_DIR}/_fake_exec_printenv" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
svc="${1}"; shift
state="${STATE_DIR}/svcs/${svc}"
key="${1:-}"
if [[ -n "${key}" ]]; then
  if [[ -f "${state}/env_local.tsv" ]] && grep -q "^${key}	" "${state}/env_local.tsv" 2>/dev/null; then
    val="$(awk -F'\t' -v k="${key}" '$1==k{print $2}' "${state}/env_local.tsv" | tail -n1)"
    printf 'probed_env_local=%s\n' "${key}" >> "${STATE_DIR}/observed.log"
    printf 'CUSTOM_LOCAL_KEY=%s\nCUSTOM_LOCAL_VAL=%s\n' "${key}" "${val}" >> "${STATE_DIR}/meta.env"
    [[ "${FAULT_MODE:-}" == "env_local_mismatch" ]] && { printf 'wrong-local-val-2706\n'; exit 0; }
    printf '%s\n' "${val}"
    exit 0
  fi
  if [[ -f "${state}/env.tsv" ]] && grep -q "^${key}	" "${state}/env.tsv" 2>/dev/null; then
    val="$(awk -F'\t' -v k="${key}" '$1==k{print $2}' "${state}/env.tsv" | tail -n1)"
    printf 'probed_env=%s\n' "${key}" >> "${STATE_DIR}/observed.log"
    printf 'CUSTOM_ENV_KEY=%s\nCUSTOM_ENV_VAL=%s\n' "${key}" "${val}" >> "${STATE_DIR}/meta.env"
    [[ "${FAULT_MODE:-}" == "env_mismatch" ]] && { printf 'wrong-env-val-2706\n'; exit 0; }
    printf '%s\n' "${val}"
    exit 0
  fi
  exit 1
fi
if [[ -f "${state}/env.tsv" && -s "${state}/env.tsv" ]]; then
  while IFS=$'\t' read -r k v; do
    printf 'probed_env=%s\n' "${k}" >> "${STATE_DIR}/observed.log"
    printf 'CUSTOM_ENV_KEY=%s\nCUSTOM_ENV_VAL=%s\n' "${k}" "${v}" >> "${STATE_DIR}/meta.env"
    [[ "${FAULT_MODE:-}" == "env_mismatch" ]] && v="wrong-env-val-2706"
    printf '%s=%s\n' "${k}" "${v}"
  done < "${state}/env.tsv"
fi
if [[ -f "${state}/env_local.tsv" && -s "${state}/env_local.tsv" ]]; then
  while IFS=$'\t' read -r k v; do
    printf 'probed_env_local=%s\n' "${k}" >> "${STATE_DIR}/observed.log"
    printf 'CUSTOM_LOCAL_KEY=%s\nCUSTOM_LOCAL_VAL=%s\n' "${k}" "${v}" >> "${STATE_DIR}/meta.env"
    [[ "${FAULT_MODE:-}" == "env_local_mismatch" ]] && v="wrong-local-val-2706"
    printf '%s=%s\n' "${k}" "${v}"
  done < "${state}/env_local.tsv"
fi
EOF
  chmod +x "${BIN_DIR}/_fake_exec_printenv"
}

_write_fake_exec_volume() {
  cat > "${BIN_DIR}/_fake_exec_volume" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
svc="${1}"
cpath="${2}"
state="${STATE_DIR}/svcs/${svc}"
[[ -f "${state}/volumes.tsv" ]] || exit 1
while IFS=$'\t' read -r src dst; do
  [[ -n "${dst}" ]] || continue
  target=""
  if [[ "${cpath}" == "${dst}" ]]; then
    target="${src}"
  elif [[ "${cpath}" == "${dst}/"* ]]; then
    target="${src}/${cpath#"${dst}/"}"
  fi
  [[ -n "${target}" && -f "${target}" ]] || continue
  real="$(cat "${target}")"
  printf 'probed_volume=%s\n' "${cpath}" >> "${STATE_DIR}/observed.log"
  printf 'CUSTOM_VOL_PATH=%s\nCUSTOM_VOL_VAL=%s\n' "${cpath}" "${real}" >> "${STATE_DIR}/meta.env"
  if [[ "${FAULT_MODE:-}" == "volume_mismatch" ]]; then
    printf 'wrong-volume-content-2706\n'
    exit 0
  fi
  cat "${target}"
  exit 0
done < "${state}/volumes.tsv"
exit 1
EOF
  chmod +x "${BIN_DIR}/_fake_exec_volume"
}

_write_fake_cbin() {
  local _tool
  for _tool in printenv cat df stat findmnt; do
    cat > "${CBIN_DIR}/${_tool}" <<EOF
#!/usr/bin/env bash
exec "${BIN_DIR}/_fake_container_exec" -t "\${EXEC_SVC:-devel}" ${_tool} "\$@"
EOF
    chmod +x "${CBIN_DIR}/${_tool}"
  done
}

_write_fake_container_exec() {
  cat > "${BIN_DIR}/_fake_container_exec" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
svc="devel"
while (( $# )); do
  case "$1" in
    -t|--target) svc="$2"; shift 2 ;;
    --target=*) svc="${1#*=}"; shift ;;
    -i|-T|-it|-ti) shift ;;
    --) shift; break ;;
    *) break ;;
  esac
done
cmd="${1:-}"; shift || true
user_name="testuser"
[[ -f ./.env.generated ]] && user_name="$(awk -F= '/^USER_NAME=/{print $2; exit}' ./.env.generated | tr -d "\"'")"
case "${cmd}" in
  echo) printf '%s\n' "$*" ;;
  id) printf '%s\n' "${user_name}" ;;
  test|touch|rm) exit 0 ;;
  printenv) exec "${STATE_DIR}/bin/_fake_exec_printenv" "${svc}" "$@" ;;
  cat)
    for a in "$@"; do
      [[ "${a}" == -* ]] && continue
      exec "${STATE_DIR}/bin/_fake_exec_volume" "${svc}" "${a}"
    done
    exit 1
    ;;
  df|stat|findmnt) exec "${STATE_DIR}/bin/_fake_shm_cmd" "${svc}" "${cmd}" "$@" ;;
  sh|bash)
    if [[ "${1:-}" == "-c" && -n "${2:-}" ]]; then
      tmp_s="$(mktemp "${STATE_DIR}/exec.XXXXXX")"
      printf '#!/usr/bin/env bash\n%s\n' "${2}" > "${tmp_s}"
      chmod +x "${tmp_s}"
      EXEC_SVC="${svc}" PATH="${STATE_DIR}/cbin:${PATH}" bash "${tmp_s}"
      rc=$?
      rm -f "${tmp_s}"
      exit "${rc}"
    fi
    exit 0
    ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "${BIN_DIR}/_fake_container_exec"
}

_write_fake_docker_ps() {
  cat > "${BIN_DIR}/_fake_docker_ps" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
all=0
filters=()
while (( $# )); do
  case "$1" in
    -a|--all) all=1; shift ;;
    -q|--quiet|-aq) [[ "$1" == "-aq" ]] && all=1; shift ;;
    --filter|-f) filters+=("$2"); shift 2 ;;
    --filter=*) filters+=("${1#*=}"); shift ;;
    --format) shift 2 ;;
    --format=*) shift ;;
    *) shift ;;
  esac
done
while IFS=$'\t' read -r name svc st; do
  [[ -n "${name}" ]] || continue
  (( all == 0 )) && [[ "${st}" != "running" ]] && continue
  ok=1
  for flt in "${filters[@]+"${filters[@]}"}"; do
    case "${flt}" in
      name=*) [[ "${name}" == *"${flt#name=}"* ]] || ok=0 ;;
      status=*) [[ "${st}" == "${flt#status=}" ]] || ok=0 ;;
      label=com.docker.compose.service=*) [[ "${svc}" == "${flt#label=com.docker.compose.service=}" ]] || ok=0 ;;
    esac
  done
  (( ok )) && printf '%s\n' "${name}"
done < "${STATE_DIR}/containers.tsv"
EOF
  chmod +x "${BIN_DIR}/_fake_docker_ps"
}

_write_fake_docker_inspect() {
  cat > "${BIN_DIR}/_fake_docker_inspect" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
fmt=""
targets=()
while (( $# )); do
  case "$1" in
    -f|--format) fmt="$2"; shift 2 ;;
    --format=*) fmt="${1#*=}"; shift ;;
    -*) shift ;;
    *) targets+=("$1"); shift ;;
  esac
done
cname="${targets[0]:-}"
row="$(awk -F'\t' -v c="${cname}" '$1==c{print; f=1; exit} END{exit !f}' "${STATE_DIR}/containers.tsv" 2>/dev/null || true)"
[[ -n "${row}" ]] || exit 1
svc="$(printf '%s' "${row}" | cut -f2)"
st="$(printf '%s' "${row}" | cut -f3)"
restarts="0"
if [[ "${svc}" != "devel" ]]; then
  sc="$(cat "${STATE_DIR}/inspect_status.count")"
  rc="$(cat "${STATE_DIR}/inspect_restart.count")"
  if [[ "${fmt}" == *State.Status* || "${fmt}" == *State.Running* ]]; then
    sc="$(( sc + 1 ))"
    printf '%s\n' "${sc}" > "${STATE_DIR}/inspect_status.count"
    printf 'probed_stage_status=%s\n' "${svc}" >> "${STATE_DIR}/observed.log"
  fi
  if [[ "${fmt}" == *RestartCount* ]]; then
    rc="$(( rc + 1 ))"
    printf '%s\n' "${rc}" > "${STATE_DIR}/inspect_restart.count"
    printf 'probed_stage_restart=%s\n' "${svc}" >> "${STATE_DIR}/observed.log"
  fi
  poll="${sc}"
  (( rc > poll )) && poll="${rc}"
  [[ "${FAULT_MODE:-}" == "stage_flapping" && "${poll}" -ge 2 ]] && restarts="2"
fi
running="false"
[[ "${st}" == "running" ]] && running="true"
out="${fmt}"
p='{{.Path}}'; out="${out//"${p}"//usr/local/lib/base/entrypoint.sh}"
p='{{.State.Status}}'; out="${out//"${p}"/${st}}"
p='{{.State.Running}}'; out="${out//"${p}"/${running}}"
p='{{.RestartCount}}'; out="${out//"${p}"/${restarts}}"
p='{{.Name}}'; out="${out//"${p}"//${cname}}"
printf '%s\n' "${out}"
EOF
  chmod +x "${BIN_DIR}/_fake_docker_inspect"
}

_write_fake_docker_port() {
  cat > "${BIN_DIR}/_fake_docker_port" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cname="${1:-}"
qport="${2:-}"
qport="${qport%%/*}"
row="$(awk -F'\t' -v c="${cname}" '$1==c{print; f=1; exit} END{exit !f}' "${STATE_DIR}/containers.tsv" 2>/dev/null || true)"
[[ -n "${row}" ]] || exit 1
svc="$(printf '%s' "${row}" | cut -f2)"
pfile="${STATE_DIR}/svcs/${svc}/ports.tsv"
if [[ ! -s "${pfile}" ]]; then
  if [[ -n "${qport}" ]]; then
    printf "Error: No public port '%s/tcp' published for %s\n" "${qport}" "${cname}" >&2
    exit 1
  fi
  exit 0
fi
printf 'probed_port_call=1\n' >> "${STATE_DIR}/observed.log"
if [[ "${FAULT_MODE:-}" == "port_missing" ]]; then
  if [[ -n "${qport}" ]]; then
    printf "Error: No public port '%s/tcp' published for %s\n" "${qport}" "${cname}" >&2
    exit 1
  fi
  exit 0
fi
matched=0
while IFS=$'\t' read -r hp cp; do
  [[ -n "${cp}" ]] || continue
  eff_hp="${hp}"
  [[ "${eff_hp}" == "0" || -z "${eff_hp}" ]] && eff_hp="43210"
  if [[ -z "${qport}" ]]; then
    printf 'probed_port=%s:%s\n' "${eff_hp}" "${cp}" >> "${STATE_DIR}/observed.log"
    printf '%s/tcp -> 0.0.0.0:%s\n' "${cp}" "${eff_hp}"
    matched=1
  elif [[ "${cp}" == "${qport}" ]]; then
    printf 'probed_port=%s:%s\n' "${eff_hp}" "${cp}" >> "${STATE_DIR}/observed.log"
    printf '0.0.0.0:%s\n' "${eff_hp}"
    matched=1
  fi
done < "${pfile}"
if [[ -n "${qport}" && "${matched}" -eq 0 ]]; then
  printf "Error: No public port '%s/tcp' published for %s\n" "${qport}" "${cname}" >&2
  exit 1
fi
EOF
  chmod +x "${BIN_DIR}/_fake_docker_port"
}

_write_fake_docker_res() {
  cat > "${BIN_DIR}/_fake_docker_res" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
kind="${1}"; act="${2:-}"; shift 2 || true
file="${STATE_DIR}/${kind}s.list"
case "${act}" in
  ls) cat "${file}" ;;
  create) printf '%s\n' "${*: -1}" >> "${file}" ;;
  rm)
    for item in "$@"; do
      [[ "${item}" == -* ]] && continue
      [[ "${kind}" == "volume" && "${FAULT_MODE:-}" == "leftover_volume" && "${item}" == *_custom_vol ]] && continue
      grep -Fxv -- "${item}" "${file}" > "${file}.tmp" || true
      mv "${file}.tmp" "${file}"
    done
    ;;
esac
EOF
  chmod +x "${BIN_DIR}/_fake_docker_res"
}

_write_fake_docker() {

  cat > "${BIN_DIR}/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
sub="${1:-}"; shift || true
case "${sub}" in
  build|info|image) exit 0 ;;
  run)
    for a in "$@"; do
      [[ "${a}" == "tables" ]] && exec /usr/local/bin/toml-bridge --tables
    done
    exec /usr/local/bin/toml-bridge
    ;;
  ps) exec "${STATE_DIR}/bin/_fake_docker_ps" "$@" ;;
  inspect) exec "${STATE_DIR}/bin/_fake_docker_inspect" "$@" ;;
  port) exec "${STATE_DIR}/bin/_fake_docker_port" "$@" ;;
  exec)
    while (( $# )); do
      case "$1" in
        -i|-t|-it|-ti|-d) shift ;;
        -e|-u|-w) shift 2 ;;
        *) break ;;
      esac
    done
    cname="${1:-}"; shift || true
    svc="$(awk -F'\t' -v c="${cname}" '$1==c{print $2; exit}' "${STATE_DIR}/containers.tsv" 2>/dev/null || echo devel)"
    exec "${STATE_DIR}/bin/_fake_container_exec" -t "${svc}" "$@"
    ;;
  images) cat "${STATE_DIR}/images.list" ;;
  network|volume) exec "${STATE_DIR}/bin/_fake_docker_res" "${sub}" "$@" ;;
  rm)
    for c in "$@"; do
      [[ "${c}" == -* ]] && continue
      awk -F'\t' -v t="${c}" '$1!=t' "${STATE_DIR}/containers.tsv" > "${STATE_DIR}/containers.tmp" || true
      mv "${STATE_DIR}/containers.tmp" "${STATE_DIR}/containers.tsv"
    done
    ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "${BIN_DIR}/docker"
}

_write_capture_service_state() {
  cat > "${BIN_DIR}/_capture_service_state" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
svc="${1}"
sdir="${STATE_DIR}/svcs/${svc}"
mkdir -p "${sdir}"
user_name="testuser"
ipc_mode="host"
ws_path="${PWD}"
if [[ -f ./.env.generated ]]; then
  user_name="$(awk -F= '/^USER_NAME=/{print $2; exit}' ./.env.generated | tr -d "\"'")"
  ipc_mode="$(awk -F= '/^IPC_MODE=/{print $2; exit}' ./.env.generated | tr -d "\"'")"
  ws_path="$(awk -F= '/^WS_PATH=/{print $2; exit}' ./.env.generated | tr -d "\"'")"
fi
"${STATE_DIR}/bin/_parse_env_file" ./.env > "${sdir}/env.tsv"
"${STATE_DIR}/bin/_parse_env_file" ./.env.local > "${sdir}/env_local.tsv"
raw_ipc="$(SVC="${svc}" yq -r '.services[strenv(SVC)].ipc // .services.devel.ipc // ""' compose.yaml 2>/dev/null || true)"
[[ "${raw_ipc}" == '${IPC_MODE}' || -z "${raw_ipc}" ]] && raw_ipc="${ipc_mode}"
printf '%s\n' "${raw_ipc}" > "${sdir}/ipc"
raw_shm="$(SVC="${svc}" yq -r '.services[strenv(SVC)].shm_size // .services.devel.shm_size // ""' compose.yaml 2>/dev/null || true)"
"${STATE_DIR}/bin/_parse_size_bytes" "${raw_shm}" > "${sdir}/shm_bytes"
: > "${sdir}/ports.tsv"
port_re='^\$\{PORT_[0-9]+:-(.+)\}$'
idx=1
while IFS= read -r p; do
  [[ -n "${p}" && "${p}" != "null" ]] || continue
  [[ "${p}" =~ ${port_re} ]] && p="${BASH_REMATCH[1]}"
  p="${p%%/*}"
  hp="${p%:*}"
  cp="${p##*:}"
  [[ "${hp}" == "${cp}" ]] && hp="0"
  printf '%s\t%s\n' "${hp}" "${cp}" >> "${sdir}/ports.tsv"
  printf 'CUSTOM_PORT_%s=%s:%s\n' "${idx}" "${hp}" "${cp}" >> "${STATE_DIR}/meta.env"
  idx="$(( idx + 1 ))"
done < <(SVC="${svc}" yq -r '(.services[strenv(SVC)].ports // .services.devel.ports // [])[]' compose.yaml 2>/dev/null || true)
: > "${sdir}/volumes.tsv"
while IFS= read -r v; do
  [[ -n "${v}" && "${v}" != "null" ]] || continue
  v="${v//\$\{WS_PATH\}/${ws_path}}"
  v="${v//\$\{USER_NAME\}/${user_name}}"
  src="${v%%:*}"; rest="${v#*:}"; dst="${rest%%:*}"
  [[ "${dst}" == "/home/${user_name}/work" || "${dst}" == "/tmp/.X11-unix" || "${dst}" == "/tmp/.docker.xauth" ]] && continue
  [[ "${src}" == ./* || "${src}" == ../* ]] && src="${PWD}/${src}"
  printf '%s\t%s\n' "${src}" "${dst}" >> "${sdir}/volumes.tsv"
done < <(SVC="${svc}" yq -r '(.services[strenv(SVC)].volumes // .services.devel.volumes // [])[]' compose.yaml 2>/dev/null || true)
EOF
  chmod +x "${BIN_DIR}/_capture_service_state"
}

_write_fake_just_run() {
  cat > "${BIN_DIR}/_fake_just_run" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
detach=0
svc="devel"
cmd=()
while (( $# )); do
  case "$1" in
    -d|--detach) detach=1; shift ;;
    -t|--target) svc="$2"; shift 2 ;;
    --target=*) svc="${1#*=}"; shift ;;
    --no-rm|-s|--setup|--build|--dry-run|-v|--verbose|-vv) shift ;;
    -C|--chdir|--lang) shift 2 ;;
    --) shift; cmd+=("$@"); break ;;
    *) cmd+=("$1"); shift ;;
  esac
done
repo_name="$(basename "${PWD}")"
user_name="$(awk -F= '/^USER_NAME=/{print $2; exit}' ./.env.generated 2>/dev/null | tr -d "\"'")"
[[ -n "${user_name}" ]] || user_name="testuser"
(( ! detach )) && exec "${STATE_DIR}/bin/_fake_container_exec" -t "${svc}" "${cmd[@]+"${cmd[@]}"}"
SVC="${svc}" yq -e '.services[strenv(SVC)]' compose.yaml >/dev/null 2>&1 || {
  printf 'no such service: %s\n' "${svc}" >&2
  exit 1
}
"${STATE_DIR}/bin/_capture_service_state" "${svc}"
st="running"
if [[ "${svc}" != "devel" ]]; then
  printf 'CUSTOM_STAGE=%s\n' "${svc}" >> "${STATE_DIR}/meta.env"
  [[ "${FAULT_MODE:-}" == "stage_exited" ]] && st="exited"
fi
cname="${user_name}-${repo_name}-${svc}-1"
awk -F'\t' -v t="${cname}" '$1!=t' "${STATE_DIR}/containers.tsv" > "${STATE_DIR}/containers.tmp" || true
mv "${STATE_DIR}/containers.tmp" "${STATE_DIR}/containers.tsv"
printf '%s\t%s\t%s\n' "${cname}" "${svc}" "${st}" >> "${STATE_DIR}/containers.tsv"
net="${user_name}-${repo_name}_default"
grep -Fxq -- "${net}" "${STATE_DIR}/networks.list" || printf '%s\n' "${net}" >> "${STATE_DIR}/networks.list"
sdir="${STATE_DIR}/svcs/${svc}"
if [[ "${FAULT_MODE:-}" == "leftover_volume" ]] && [[ "${svc}" != "devel" || -s "${sdir}/env.tsv" || -s "${sdir}/env_local.tsv" || -s "${sdir}/ports.tsv" || -s "${sdir}/volumes.tsv" ]]; then
  vol="${repo_name}_custom_vol"
  grep -Fxq -- "${vol}" "${STATE_DIR}/volumes.list" || printf '%s\n' "${vol}" >> "${STATE_DIR}/volumes.list"
fi
EOF
  chmod +x "${BIN_DIR}/_fake_just_run"
}

_write_fake_just_stop() {
  cat > "${BIN_DIR}/_fake_just_stop" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
drop_vols=0
for a in "$@"; do
  [[ "${a}" == "-v" || "${a}" == "--volumes" ]] && drop_vols=1
done
repo_name="$(basename "${PWD}")"
awk -F'\t' -v r="${repo_name}" 'index($1, r) == 0' "${STATE_DIR}/containers.tsv" > "${STATE_DIR}/containers.tmp" || true
mv "${STATE_DIR}/containers.tmp" "${STATE_DIR}/containers.tsv"
grep -Fv -- "${repo_name}" "${STATE_DIR}/networks.list" > "${STATE_DIR}/networks.tmp" || true
mv "${STATE_DIR}/networks.tmp" "${STATE_DIR}/networks.list"
if (( drop_vols )) && [[ "${FAULT_MODE:-}" != "leftover_volume" ]]; then
  grep -Fv -- "${repo_name}" "${STATE_DIR}/volumes.list" > "${STATE_DIR}/volumes.tmp" || true
  mv "${STATE_DIR}/volumes.tmp" "${STATE_DIR}/volumes.list"
fi
EOF
  chmod +x "${BIN_DIR}/_fake_just_stop"
}

_write_fake_just_extras() {
  cat > "${BIN_DIR}/_fake_just_extras" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case "${1:-}" in
  base)
    shift
    case "${1:-}" in
      update) printf 'Already up to date\n' ;;
      completions)
        shift
        target="${XDG_DATA_HOME}/bash-completion/completions/just"
        case "${1:-}" in
          install)
            mkdir -p "$(dirname "${target}")"
            printf 'JUST_COMPLETE=bash\n' > "${target}"
            ;;
          uninstall) rm -f "${target}" ;;
        esac
        ;;
    esac
    ;;
  template)
    shift
    if [[ "${1:-}" == "new" ]]; then
      name="${2}"
      mkdir -p "script/local/${name}"
      printf 'hello:\n    ./%s.sh\n' "${name}" > "script/local/${name}/justfile.${name}"
      printf '#!/usr/bin/env bash\necho "hello from the %s group"\n' "${name}" > "script/local/${name}/${name}.sh"
      chmod +x "script/local/${name}/${name}.sh"
      printf "mod? %s '%s/justfile.%s'\n" "${name}" "${name}" "${name}" >> script/local/justfile.local
    fi
    ;;
  *)
    [[ "${2:-}" == "hello" ]] && printf 'hello from the %s group\n' "${1}"
    ;;
esac
EOF
  chmod +x "${BIN_DIR}/_fake_just_extras"
}

_write_fake_just() {
  cat > "${BIN_DIR}/just" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${JUST_COMPLETE:-}" == "bash" && $# -eq 0 ]]; then
  printf 'docker\nbase\ntemplate\n'
  exit 0
fi
if [[ -f setup.toml && -f Dockerfile ]]; then
  if [[ ! -f "${STATE_DIR}/base_setup.toml" ]]; then
    cp setup.toml "${STATE_DIR}/base_setup.toml"
    cp Dockerfile "${STATE_DIR}/base_dockerfile"
    [[ -f .env.local ]] && cp .env.local "${STATE_DIR}/base_env_local" || : > "${STATE_DIR}/base_env_local"
  fi
  cp setup.toml "${STATE_DIR}/last_setup.toml"
  cp Dockerfile "${STATE_DIR}/last_dockerfile"
  [[ -f .env.local ]] && cp .env.local "${STATE_DIR}/last_env_local" || : > "${STATE_DIR}/last_env_local"
fi
case "${1:-}" in
  --list) printf '    hello\n'; exit 0 ;;
  docker)
    shift
    verb="${1:-}"; shift || true
    case "${verb}" in
      setup) exec bash ./script/setup.sh "$@" ;;
      build|start)
        repo_name="$(basename "${PWD}")"
        tag="devel"
        if [[ "${verb}" == "build" ]]; then
          for a in "$@"; do
            [[ "${a}" != -* ]] && tag="${a}"
          done
        fi
        img="local/${repo_name}:${tag}"
        grep -Fxq -- "${img}" "${STATE_DIR}/images.list" || printf '%s\n' "${img}" >> "${STATE_DIR}/images.list"
        ;;
      run) exec "${STATE_DIR}/bin/_fake_just_run" "$@" ;;
      exec) exec "${STATE_DIR}/bin/_fake_container_exec" "$@" ;;
      stop) exec "${STATE_DIR}/bin/_fake_just_stop" "$@" ;;
      prune)
        grep -Ev '^e2e_prune_probe-' "${STATE_DIR}/networks.list" > "${STATE_DIR}/networks.tmp" || true
        mv "${STATE_DIR}/networks.tmp" "${STATE_DIR}/networks.list"
        ;;
    esac
    ;;
  *) exec "${STATE_DIR}/bin/_fake_just_extras" "$@" ;;
esac
EOF
  chmod +x "${BIN_DIR}/just"
}

_run_acceptance() {
  local _fault="${1:-}"
  run env \
    CI_RUN_KEY="2706-1" \
    TEST_TOOLS_IMAGE="test-tools:acceptance-spec" \
    CONFIG_GEN_IMAGE="config-gen:acceptance-spec" \
    FAULT_MODE="${_fault}" \
    STATE_DIR="${STATE_DIR}" \
    PATH="${BIN_DIR}:${PATH}" \
    bash "${ACCEPTANCE_SH}"
}

_assert_clean_and_isolated() {
  local _repo="e2e_test-ci-2706-1"
  ! grep -qF "${_repo}" "${STATE_DIR}/containers.tsv" \
    || fail "leftover container for ${_repo}: $(cat "${STATE_DIR}/containers.tsv")"
  ! grep -qF "${_repo}" "${STATE_DIR}/networks.list" \
    || fail "leftover network for ${_repo}: $(cat "${STATE_DIR}/networks.list")"
  ! grep -qF "${_repo}" "${STATE_DIR}/volumes.list" \
    || fail "leftover volume for ${_repo}: $(cat "${STATE_DIR}/volumes.list")"
  grep -qF "other-job-container" "${STATE_DIR}/containers.tsv" \
    || fail "cleanup removed unrelated container"
  grep -qF "other-job-network" "${STATE_DIR}/networks.list" \
    || fail "cleanup removed unrelated network"
  grep -qF "other-job-volume" "${STATE_DIR}/volumes.list" \
    || fail "cleanup removed unrelated volume"
}

_assert_all_six_probed() {
  local _missing=""
  grep -q '^probed_env=' "${STATE_DIR}/observed.log" || _missing+=" environment"
  grep -q '^probed_env_local=' "${STATE_DIR}/observed.log" || _missing+=" .env.local"
  grep -q '^probed_volume=' "${STATE_DIR}/observed.log" || _missing+=" volumes"
  grep -q '^probed_port=' "${STATE_DIR}/observed.log" || _missing+=" network.port"
  grep -q '^probed_shm=' "${STATE_DIR}/observed.log" || _missing+=" resources.shm_size"
  grep -q '^probed_stage_status=' "${STATE_DIR}/observed.log" || _missing+=" custom_stage_status"
  grep -q '^probed_stage_restart=' "${STATE_DIR}/observed.log" || _missing+=" custom_stage_restart"
  [[ -z "${_missing}" ]] \
    || fail "acceptance.sh did not verify custom runtime settings:${_missing}"
  local _rc
  _rc="$(cat "${STATE_DIR}/inspect_restart.count")"
  (( _rc >= 2 )) \
    || fail "custom stage RestartCount was checked ${_rc} time(s); expected repeated observation (>= 2)"
}

_assert_config_restored() {
  diff -u "${STATE_DIR}/base_setup.toml" "${STATE_DIR}/last_setup.toml" \
    || fail "setup.toml was not restored for subsequent steps"
  diff -u "${STATE_DIR}/base_dockerfile" "${STATE_DIR}/last_dockerfile" \
    || fail "Dockerfile was not restored for subsequent steps"
  diff -u "${STATE_DIR}/base_env_local" "${STATE_DIR}/last_env_local" \
    || fail ".env.local was not restored for subsequent steps"
}

_meta_val() {
  awk -F= -v k="$1" '$1==k{val=substr($0, index($0,"=")+1)} END{print val}' "${STATE_DIR}/meta.env"
}

_assert_failed_for() {
  if (( status == 0 )); then
    fail "missing ${1} runtime check: acceptance.sh exited 0 without catching ineffective ${1}"
  fi
}

@test "acceptance custom runtime: applies non-default settings, verifies all six, cleans up and restores config (#2706)" {
  _run_acceptance ""
  assert_success
  _assert_all_six_probed
  _assert_clean_and_isolated
  _assert_config_restored
}

@test "acceptance custom runtime: fails with setting and values when environment does not take effect (#2706)" {
  _run_acceptance "env_mismatch"
  _assert_failed_for "environment"
  grep -q '^probed_env=' "${STATE_DIR}/observed.log" \
    || fail "missing environment runtime check: printenv was never queried for setup.toml environment"
  local _k _v
  _k="$(_meta_val CUSTOM_ENV_KEY)"
  _v="$(_meta_val CUSTOM_ENV_VAL)"
  grep -Eqi "(environment|${_k})" <<<"${output}" \
    || fail "failure output must name environment setting (${_k}): ${output}"
  assert_output --partial "${_v}"
  assert_output --partial "wrong-env-val-2706"
}

@test "acceptance custom runtime: fails with setting and values when .env.local does not take effect (#2706)" {
  _run_acceptance "env_local_mismatch"
  _assert_failed_for ".env.local"
  grep -q '^probed_env_local=' "${STATE_DIR}/observed.log" \
    || fail "missing .env.local runtime check: printenv was never queried for .env.local"
  local _k _v
  _k="$(_meta_val CUSTOM_LOCAL_KEY)"
  _v="$(_meta_val CUSTOM_LOCAL_VAL)"
  grep -Eqi "(env\.local|${_k})" <<<"${output}" \
    || fail "failure output must name .env.local setting (${_k}): ${output}"
  assert_output --partial "${_v}"
  assert_output --partial "wrong-local-val-2706"
}

@test "acceptance custom runtime: fails with setting and values when volumes mount content does not match (#2706)" {
  _run_acceptance "volume_mismatch"
  _assert_failed_for "volumes"
  grep -q '^probed_volume=' "${STATE_DIR}/observed.log" \
    || fail "missing volumes runtime check: mounted host file was never read inside container"
  local _p _v
  _p="$(_meta_val CUSTOM_VOL_PATH)"
  _v="$(_meta_val CUSTOM_VOL_VAL)"
  grep -Eqi "(volume|${_p})" <<<"${output}" \
    || fail "failure output must name volumes setting (${_p}): ${output}"
  assert_output --partial "${_v}"
  assert_output --partial "wrong-volume-content-2706"
}

@test "acceptance custom runtime: fails with setting and values when bridge port mapping does not take effect (#2706)" {
  _run_acceptance "port_missing"
  _assert_failed_for "network.ports"
  grep -q '^probed_port_call=1$' "${STATE_DIR}/observed.log" \
    || fail "missing network.ports runtime check: docker port was never queried under bridge mode"
  local _pair _hp _cp
  _pair="$(_meta_val CUSTOM_PORT_1)"
  _hp="${_pair%:*}"
  _cp="${_pair#*:}"
  grep -qi 'port' <<<"${output}" \
    || fail "failure output must name port setting: ${output}"
  grep -Eq "(${_hp}|${_cp})" <<<"${output}" \
    || fail "failure output must include expected port (${_pair}): ${output}"
}

@test "acceptance custom runtime: fails with setting and values when resources.shm_size does not take effect (#2706)" {
  _run_acceptance "shm_default"
  _assert_failed_for "resources.shm_size"
  grep -q '^probed_shm=' "${STATE_DIR}/observed.log" \
    || fail "missing resources.shm_size runtime check: /dev/shm was never inspected with ipc=private and non-default shm_size"
  local _bytes _kb _mb
  _bytes="$(_meta_val CUSTOM_SHM_BYTES)"
  _kb="$(( _bytes / 1024 ))"
  _mb="$(( _bytes / 1048576 ))"
  grep -qi 'shm' <<<"${output}" \
    || fail "failure output must name shm_size setting: ${output}"
  grep -Eq "(${_bytes}|${_kb}|${_mb})" <<<"${output}" \
    || fail "failure output must include expected shm_size (${_mb}m / ${_bytes}): ${output}"
  grep -Eq "(67108864|65536|64)" <<<"${output}" \
    || fail "failure output must include actual /dev/shm size (64m / 65536 / 67108864): ${output}"
}

@test "acceptance custom runtime: fails with setting and values when custom stage container is not running (#2706)" {
  _run_acceptance "stage_exited"
  _assert_failed_for "custom stage"
  local _st
  _st="$(_meta_val CUSTOM_STAGE)"
  [[ -n "${_st}" ]] \
    || fail "missing custom stage runtime check: no custom stage was started via just docker run -t <stage> -d"
  grep -Eqi "(stage|${_st})" <<<"${output}" \
    || fail "failure output must name custom stage (${_st}): ${output}"
  grep -Eqi "(exited|not running|running|status)" <<<"${output}" \
    || fail "failure output must include expected and actual status for custom stage: ${output}"
}

@test "acceptance custom runtime: catches flapping custom stage whose RestartCount rises after initial check (#2706)" {
  _run_acceptance "stage_flapping"
  _assert_failed_for "custom stage flapping"
  grep -q '^probed_stage_restart=' "${STATE_DIR}/observed.log" \
    || fail "missing RestartCount observation: docker inspect was never queried for RestartCount"
  grep -qi 'restart' <<<"${output}" \
    || fail "failure output must name RestartCount: ${output}"
  assert_output --partial "2"
}

@test "acceptance custom runtime: cleans up this run's containers, networks and volumes on failure without touching other runs (#2706)" {
  _run_acceptance "env_mismatch"
  _assert_failed_for "failure cleanup"
  grep -q '^probed_env=' "${STATE_DIR}/observed.log" \
    || fail "missing custom runtime check before failure cleanup"
  _assert_clean_and_isolated
}

@test "acceptance custom runtime: fails when a run-scoped volume remains after teardown (#2706)" {
  _run_acceptance "leftover_volume"
  _assert_failed_for "leftover volume"
  grep -qi 'volume' <<<"${output}" \
    || fail "failure output must name leftover volume: ${output}"
}

_wrap_double() {
  mv "${BIN_DIR}/${1}" "${BIN_DIR}/${1}.orig"
  cat > "${BIN_DIR}/${1}"
  chmod +x "${BIN_DIR}/${1}"
}

_drop_custom_setting() {
  export DROPPED_TSV="${1}"
  _wrap_double _capture_service_state <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"${STATE_DIR}/bin/_capture_service_state.orig" "$@"
tsv="${STATE_DIR}/svcs/${1}/${DROPPED_TSV}"
base="${STATE_DIR}/dropped_base.tsv"
[[ -f "${base}" ]] || cp "${tsv}" "${base}"
awk 'FILENAME==ARGV[1]{b[$0]=1; next} !($0 in b)' "${base}" "${tsv}" > "${STATE_DIR}/dropped_rows.tsv"
while IFS=$'\t' read -r left right; do
  if [[ "${DROPPED_TSV}" != "volumes.tsv" ]]; then
    printf '%s\t%s\n' "${left}" "${right}" >> "${STATE_DIR}/dropped.tsv"
    continue
  fi
  while IFS= read -r file; do
    printf '%s\t%s\n' "${right}" "$(head -n1 "${file}")" >> "${STATE_DIR}/dropped.tsv"
  done < <(find "${left}" -type f)
done < "${STATE_DIR}/dropped_rows.tsv"
cp "${base}" "${tsv}"
EOF
}

_error_line_has() {
  local _line _re _ok
  while IFS= read -r _line; do
    [[ "${_line}" == ERROR:* ]] || continue
    _ok=1
    for _re in "$@"; do
      grep -Eqi -- "${_re}" <<<"${_line}" || _ok=0
    done
    (( _ok )) && return 0
  done <<<"${output}"
  return 1
}

_assert_dropped_setting_reported() {
  local _name="${1}" _key _val
  _assert_failed_for "${_name}"
  [[ -s "${STATE_DIR}/dropped.tsv" ]] \
    || fail "missing ${_name} runtime check: no non-default ${_name} value was ever applied"
  while IFS=$'\t' read -r _key _val; do
    [[ -n "${_val}" ]] || continue
    _error_line_has "(${_name//./\\.}|${_key})" "${_val}" && return 0
  done < "${STATE_DIR}/dropped.tsv"
  fail "no ERROR line names ${_name} and its expected value when the setting is absent: ${output}"
}

@test "acceptance custom runtime: names environment and the expected value when the variable is absent from the container (#2706)" {
  _drop_custom_setting env.tsv
  _run_acceptance ""
  _assert_dropped_setting_reported "environment"
}

@test "acceptance custom runtime: names .env.local and the expected value when the variable is absent from the container (#2706)" {
  _drop_custom_setting env_local.tsv
  _run_acceptance ""
  _assert_dropped_setting_reported ".env.local"
}

@test "acceptance custom runtime: names volumes and the expected content when the mount is absent from the container (#2706)" {
  _drop_custom_setting volumes.tsv
  _run_acceptance ""
  _assert_dropped_setting_reported "volume"
}

_reset_fake_state() {
  rm -rf "${STATE_DIR}/svcs"
  mkdir -p "${STATE_DIR}/svcs"
  rm -f "${STATE_DIR}"/base_* "${STATE_DIR}"/last_*
  _init_fake_state
}

_assert_mismatch_line() {
  local _fault="${1}" _name="${2}"
  shift 2
  _error_line_has "${_name}" "$@" \
    || fail "${_fault}: no single ERROR line has setting, expected and actual (${_name} $*): ${output}"
}

_assert_mismatch_reported() {
  local _fault="${1}" _bytes _pair
  case "${_fault}" in
    env_mismatch)
      _assert_mismatch_line "${_fault}" "(environment|$(_meta_val CUSTOM_ENV_KEY))" \
        "$(_meta_val CUSTOM_ENV_VAL)" "wrong-env-val-2706" ;;
    env_local_mismatch)
      _assert_mismatch_line "${_fault}" "(env\.local|$(_meta_val CUSTOM_LOCAL_KEY))" \
        "$(_meta_val CUSTOM_LOCAL_VAL)" "wrong-local-val-2706" ;;
    volume_mismatch)
      _assert_mismatch_line "${_fault}" "(volume|$(_meta_val CUSTOM_VOL_PATH))" \
        "$(_meta_val CUSTOM_VOL_VAL)" "wrong-volume-content-2706" ;;
    port_missing)
      _pair="$(_meta_val CUSTOM_PORT_1)"
      _assert_mismatch_line "${_fault}" "port" "(^|[^0-9])${_pair##*:}([^0-9]|$)" ;;
    shm_default)
      _bytes="$(_meta_val CUSTOM_SHM_BYTES)"
      _assert_mismatch_line "${_fault}" "shm_size" \
        "(^|[^0-9])(${_bytes}|$(( _bytes / 1024 ))|$(( _bytes / 1048576 )))([^0-9]|$)" \
        "(^|[^0-9])(67108864|65536|64)([^0-9]|$)" ;;
    stage_exited)
      _assert_mismatch_line "${_fault}" "$(_meta_val CUSTOM_STAGE)" "running" "exited" ;;
    stage_flapping)
      _assert_mismatch_line "${_fault}" "$(_meta_val CUSTOM_STAGE)" "RestartCount" \
        "(^|[^0-9])0([^0-9]|$)" "(^|[^0-9])2([^0-9]|$)" ;;
  esac
}

@test "acceptance custom runtime: reports setting, expected and actual on one ERROR line for every mismatch (#2706)" {
  local _fault
  for _fault in env_mismatch env_local_mismatch volume_mismatch port_missing \
    shm_default stage_exited stage_flapping; do
    _reset_fake_state
    _run_acceptance "${_fault}"
    _assert_failed_for "${_fault}"
    _assert_mismatch_reported "${_fault}"
  done
}

_exit_stage_after_first_status() {
  _wrap_double _fake_docker_inspect <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"${STATE_DIR}/bin/_fake_docker_inspect.orig" "$@"
[[ "$*" == *State.Status* || "$*" == *State.Running* ]] || exit 0
awk -F'\t' -v OFS='\t' '$1 !~ /^other-job/ && $2!="devel" && $3=="running"{$3="exited"} {print}' \
  "${STATE_DIR}/containers.tsv" > "${STATE_DIR}/containers.later"
if ! cmp -s "${STATE_DIR}/containers.later" "${STATE_DIR}/containers.tsv"; then
  printf 'stage_exited_later=1\n' >> "${STATE_DIR}/observed.log"
fi
mv "${STATE_DIR}/containers.later" "${STATE_DIR}/containers.tsv"
EOF
}

@test "acceptance custom runtime: catches a custom stage that exits after the first check with RestartCount still 0 (#2706)" {
  _exit_stage_after_first_status
  _run_acceptance ""
  _assert_failed_for "repeated custom stage status"
  grep -q '^stage_exited_later=1$' "${STATE_DIR}/observed.log" \
    || fail "missing custom stage status check: a running custom stage was never inspected"
  _error_line_has "$(_meta_val CUSTOM_STAGE)" "running" "exited" \
    || fail "no ERROR line names the custom stage with expected and actual status: ${output}"
}

_give_stage_a_volume() {
  _wrap_double _fake_just_run <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"${STATE_DIR}/bin/_fake_just_run.orig" "$@"
repo_name="$(basename "${PWD}")"
awk -F'\t' -v r="${repo_name}" 'index($1, r) && $2!="devel"{f=1} END{exit !f}' \
  "${STATE_DIR}/containers.tsv" || exit 0
printf '%s_stage_vol\n' "${repo_name}" >> "${STATE_DIR}/volumes.list"
printf 'stage_volume_created=1\n' >> "${STATE_DIR}/observed.log"
EOF
  _wrap_double _fake_just_stop <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
args=()
for a in "$@"; do
  [[ "${a}" == "-v" ]] || args+=("${a}")
done
exec "${STATE_DIR}/bin/_fake_just_stop.orig" "${args[@]+"${args[@]}"}"
EOF
}

@test "acceptance custom runtime: removes the custom stage container, network and volume when the stage check fails (#2706)" {
  _give_stage_a_volume
  _run_acceptance "stage_exited"
  _assert_failed_for "custom stage failure cleanup"
  grep -q '^stage_volume_created=1$' "${STATE_DIR}/observed.log" \
    || fail "missing custom stage run: no container, network and volume existed to clean up"
  _assert_clean_and_isolated
}

_track_generated_and_probe() {
  _wrap_double just <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
rc=0
"${STATE_DIR}/bin/just.orig" "$@" || rc=$?
if [[ -f setup.toml && -f Dockerfile ]]; then
  if [[ -f "${STATE_DIR}/base_setup.toml" ]] && ! cmp -s "${STATE_DIR}/base_setup.toml" setup.toml; then
    printf '1\n' > "${STATE_DIR}/saw_custom"
  fi
  if [[ ! -f "${STATE_DIR}/saw_custom" && -f .env && -f .env.generated && -f compose.yaml ]]; then
    cp .env "${STATE_DIR}/base_env"
    cp .env.generated "${STATE_DIR}/base_env_generated"
    cp compose.yaml "${STATE_DIR}/base_compose.yaml"
  fi
  if [[ -e accept-probe ]]; then
    printf '1\n' > "${STATE_DIR}/saw_accept_probe"
  fi
  if [[ -f .env ]]; then cp .env "${STATE_DIR}/last_env"; else printf '__MISSING__\n' > "${STATE_DIR}/last_env"; fi
  if [[ -f .env.generated ]]; then cp .env.generated "${STATE_DIR}/last_env_generated"; else printf '__MISSING__\n' > "${STATE_DIR}/last_env_generated"; fi
  if [[ -f compose.yaml ]]; then cp compose.yaml "${STATE_DIR}/last_compose.yaml"; else printf '__MISSING__\n' > "${STATE_DIR}/last_compose.yaml"; fi
  if [[ -e accept-probe ]]; then printf '1\n' > "${STATE_DIR}/last_accept_probe"; else printf '0\n' > "${STATE_DIR}/last_accept_probe"; fi
fi
exit "${rc}"
EOF
}

@test "acceptance custom runtime: restores .env, .env.generated and compose.yaml and removes accept-probe after leaving (#2706)" {
  _track_generated_and_probe
  _run_acceptance ""
  assert_success
  _assert_all_six_probed
  [[ -f "${STATE_DIR}/base_compose.yaml" ]] \
    || fail "missing baseline .env/.env.generated/compose.yaml snapshot before custom runtime"
  [[ -f "${STATE_DIR}/saw_accept_probe" ]] \
    || fail "accept-probe was never created during custom runtime"
  diff -u "${STATE_DIR}/base_env" "${STATE_DIR}/last_env" \
    || fail ".env was not restored to its prior content after leaving custom runtime"
  diff -u "${STATE_DIR}/base_env_generated" "${STATE_DIR}/last_env_generated" \
    || fail ".env.generated was not restored to its prior content after leaving custom runtime"
  diff -u "${STATE_DIR}/base_compose.yaml" "${STATE_DIR}/last_compose.yaml" \
    || fail "compose.yaml was not restored to its prior content after leaving custom runtime"
  [[ "$(cat "${STATE_DIR}/last_accept_probe")" == "0" ]] \
    || fail "accept-probe still existed after leaving custom runtime"
}

_track_stage_waits() {
  _wrap_double sleep <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'sleep\t%s\n' "$*" >> "${STATE_DIR}/stage_wait.log"
exec "${STATE_DIR}/bin/sleep.orig" "$@"
EOF
  _wrap_double _fake_docker_inspect <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
before="$(cat "${STATE_DIR}/inspect_status.count"):$(cat "${STATE_DIR}/inspect_restart.count")"
"${STATE_DIR}/bin/_fake_docker_inspect.orig" "$@"
after="$(cat "${STATE_DIR}/inspect_status.count"):$(cat "${STATE_DIR}/inspect_restart.count")"
if [[ "${before}" != "${after}" ]]; then
  printf 'stage_inspect\n' >> "${STATE_DIR}/stage_wait.log"
fi
EOF
  _wrap_double _fake_just_stop <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if grep -q '^CUSTOM_STAGE=' "${STATE_DIR}/meta.env" 2>/dev/null; then
  printf 'stage_stop\n' >> "${STATE_DIR}/stage_wait.log"
fi
exec "${STATE_DIR}/bin/_fake_just_stop.orig" "$@"
EOF
  _wrap_double _fake_docker_res <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "network" && "${2:-}" == "create" ]]; then
  printf 'prune_create\n' >> "${STATE_DIR}/stage_wait.log"
fi
exec "${STATE_DIR}/bin/_fake_docker_res.orig" "$@"
EOF
}

_count_stage_waits() {
  awk -F'\t' '
    $1 == "stage_inspect" {
      if (in_stage && pending) { waits++; pending = 0 }
      in_stage = 1
      next
    }
    $1 == "sleep" {
      dur = $2
      sub(/s$/, "", dur)
      if (in_stage && dur ~ /^[0-9]+(\.[0-9]+)?$/ && (dur + 0) > 0) { pending = 1 }
      next
    }
    $1 == "stage_stop" || $1 == "prune_create" {
      in_stage = 0
      pending = 0
    }
    END { print waits + 0 }
  ' "${STATE_DIR}/stage_wait.log"
}

@test "acceptance custom runtime: waits between repeated custom stage checks separately from prune sleep (#2706)" {
  _track_stage_waits
  _run_acceptance ""
  assert_success
  _assert_all_six_probed
  local _waits
  _waits="$(_count_stage_waits)"
  (( _waits >= 1 )) \
    || fail "expected positive sleep between repeated custom stage checks (distinct from prune sleep), got ${_waits}: $(cat "${STATE_DIR}/stage_wait.log")"
}

_fail_cleanup_list() {
  export FAIL_LIST_KIND="${1}"
  _wrap_double _fake_just_stop <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
"${STATE_DIR}/bin/_fake_just_stop.orig" "$@"
if grep -q '^CUSTOM_STAGE=' "${STATE_DIR}/meta.env" 2>/dev/null; then
  printf '1\n' > "${STATE_DIR}/cleanup_list_armed"
fi
EOF
  if [[ "${1}" == "container" ]]; then
    _wrap_double _fake_docker_ps <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -f "${STATE_DIR}/cleanup_list_armed" ]]; then
  rm -f "${STATE_DIR}/cleanup_list_armed"
  printf 'failed_list=container\n' >> "${STATE_DIR}/observed.log"
  printf 'daemon query failed\n' >&2
  exit 1
fi
exec "${STATE_DIR}/bin/_fake_docker_ps.orig" "$@"
EOF
  else
    _wrap_double _fake_docker_res <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "${FAIL_LIST_KIND}" && "${2:-}" == "ls" && -f "${STATE_DIR}/cleanup_list_armed" ]]; then
  rm -f "${STATE_DIR}/cleanup_list_armed"
  printf 'failed_list=%s\n' "${FAIL_LIST_KIND}" >> "${STATE_DIR}/observed.log"
  printf 'daemon query failed\n' >&2
  exit 1
fi
exec "${STATE_DIR}/bin/_fake_docker_res.orig" "$@"
EOF
  fi
}

_assert_cleanup_list_failed() {
  local _kind="${1}"
  _assert_failed_for "cleanup ${_kind} list"
  grep -q "^failed_list=${_kind}$" "${STATE_DIR}/observed.log" \
    || fail "missing cleanup ${_kind} list call after custom runtime stop"
  refute_output --partial "Real prune via just docker prune"
  _error_line_has "${_kind}" \
    || fail "no ERROR line names ${_kind} when listing fails during cleanup: ${output}"
}

@test "acceptance custom runtime: fails and names container when listing containers fails during cleanup (#2706)" {
  _fail_cleanup_list container
  _run_acceptance ""
  _assert_cleanup_list_failed container
}

@test "acceptance custom runtime: fails and names network when listing networks fails during cleanup (#2706)" {
  _fail_cleanup_list network
  _run_acceptance ""
  _assert_cleanup_list_failed network
}

@test "acceptance custom runtime: fails and names volume when listing volumes fails during cleanup (#2706)" {
  _fail_cleanup_list volume
  _run_acceptance ""
  _assert_cleanup_list_failed volume
}

_track_setup_apply() {
  _wrap_double just <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "docker" && "${2:-}" == "setup" && " $* " == *" apply "* ]]; then
  s=0
  d=0
  l=0
  if [[ -f "${STATE_DIR}/base_setup.toml" ]] && ! cmp -s "${STATE_DIR}/base_setup.toml" setup.toml; then s=1; fi
  if [[ -f "${STATE_DIR}/base_dockerfile" ]] && ! cmp -s "${STATE_DIR}/base_dockerfile" Dockerfile; then d=1; fi
  if [[ -f .env.local && -f "${STATE_DIR}/base_env_local" ]] && ! cmp -s "${STATE_DIR}/base_env_local" .env.local; then l=1; fi
  printf 'apply\tsetup=%s\tdockerfile=%s\tlocal=%s\n' "${s}" "${d}" "${l}" >> "${STATE_DIR}/setup_apply.log"
fi
exec "${STATE_DIR}/bin/just.orig" "$@"
EOF
}

@test "acceptance custom runtime: runs setup apply only once and only after writing custom settings (#2706)" {
  _track_setup_apply
  _run_acceptance ""
  assert_success
  _assert_all_six_probed
  _assert_clean_and_isolated
  _assert_config_restored
  [[ -s "${STATE_DIR}/setup_apply.log" ]] \
    || fail "just docker setup apply was never invoked"
  local _count _line
  _count="$(wc -l < "${STATE_DIR}/setup_apply.log" | tr -d '[:space:]')"
  (( _count == 1 )) \
    || fail "expected 1 'just docker setup apply' call after writing custom settings, got ${_count}: $(cat "${STATE_DIR}/setup_apply.log")"
  _line="$(cat "${STATE_DIR}/setup_apply.log")"
  [[ "${_line}" == $'apply\tsetup=1\tdockerfile=1\tlocal=1' ]] \
    || fail "setup apply must run after writing custom setup.toml, Dockerfile and .env.local; got: ${_line}"
}

_track_custom_apply_artifacts() {
  _wrap_double just <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
custom=0
if [[ "${1:-}" == "docker" && "${2:-}" == "setup" && " $* " == *" apply "* ]]; then
  if [[ -f "${STATE_DIR}/base_setup.toml" ]] && ! cmp -s "${STATE_DIR}/base_setup.toml" setup.toml; then custom=1; fi
fi
if (( custom )); then
  for f in .env.generated compose.yaml; do
    if [[ -e "${f}" ]]; then printf '%s\n' "${f}" >> "${STATE_DIR}/stale_before_apply.log"; fi
  done
  printf '1\n' > "${STATE_DIR}/saw_custom_apply"
fi
exec "${STATE_DIR}/bin/just.orig" "$@"
EOF
}

@test "acceptance custom runtime: deletes .env.generated and compose.yaml before the setup apply that uses custom settings (#2706)" {
  _track_custom_apply_artifacts
  _run_acceptance ""
  assert_success
  _assert_all_six_probed
  [[ -f "${STATE_DIR}/saw_custom_apply" ]] \
    || fail "just docker setup apply was never invoked with custom settings"
  [[ ! -s "${STATE_DIR}/stale_before_apply.log" ]] \
    || fail "derived files still existed before the custom setup apply, so regeneration was not proven: $(paste -sd ' ' "${STATE_DIR}/stale_before_apply.log")"
}
