#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

load "${BATS_TEST_DIRNAME}/deploy_helper"

_gen_resolved() {
  local _d="${1}" _out="${2}"
  shift 2
  _write_conf "${_d}" "$@"
  local -A _binds=()
  SETUP_DETECT_DRI_GROUPS="" _generate_resolved_compose \
    "${_d}" runtime "img" "name" "${_out}" _binds
}

_assert_yq_str() {
  local _file="${1}" _expr="${2}" _want="${3}"
  run yq "${_expr} | tag" "${_file}"
  assert_success
  assert_output '!!str'
  run yq "${_expr}" "${_file}"
  assert_success
  assert_output "${_want}"
}

_assert_exact_line() {
  local _file="${1}" _want="${2}"
  run grep -Fx -- "${_want}" "${_file}"
  assert_success
  assert_output "${_want}"
}

@test "_generate_resolved_compose: normal bridge and device values keep byte-identical output (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/normal-bridge"
  local _out="${_d}/compose.yaml"
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "force"' "gpu_count = 1" \
    'gpu_capabilities = "gpu compute"' 'gpu_runtime = "nvidia"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "bridge"' 'ipc = "container:web"' \
    'pid = "container:web"' 'network_name = "fieldnet"' \
    "[resources]" 'shm_size = "256m"' \
    "[[network.ports]]" 'host = "8080"' 'container = "80"' \
    "[[devices.bindings]]" 'path = "/dev:/dev"' \
    "[[devices.bindings]]" 'path = "/dev:/dev:rslave"'

  _assert_exact_line "${_out}" '    ipc: container:web'
  _assert_exact_line "${_out}" '    pid: container:web'
  _assert_exact_line "${_out}" '    runtime: nvidia'
  _assert_exact_line "${_out}" '      - fieldnet'
  _assert_exact_line "${_out}" '      - "8080:80"'
  _assert_exact_line "${_out}" '      - /dev:/dev'
  _assert_exact_line "${_out}" '    shm_size: 256m'
  _assert_exact_line "${_out}" '              capabilities: [gpu, compute]'
  _assert_exact_line "${_out}" '  fieldnet:'
  _assert_exact_line "${_out}" '      - type: bind'
  _assert_exact_line "${_out}" '        source: /dev'
  _assert_exact_line "${_out}" '        target: /dev'
  _assert_exact_line "${_out}" '          propagation: rslave'

  _assert_yq_str "${_out}" '.services.runtime.ipc' 'container:web'
  _assert_yq_str "${_out}" '.services.runtime.pid' 'container:web'
  _assert_yq_str "${_out}" '.services.runtime.runtime' 'nvidia'
  _assert_yq_str "${_out}" '.services.runtime.networks[0]' 'fieldnet'
  _assert_yq_str "${_out}" '.networks | keys | .[0]' 'fieldnet'
  _assert_yq_str "${_out}" '.services.runtime.ports[0]' '8080:80'
  _assert_yq_str "${_out}" '.services.runtime.devices[0]' '/dev:/dev'
  _assert_yq_str "${_out}" '.services.runtime.shm_size' '256m'
  _assert_yq_str "${_out}" '.services.runtime.deploy.resources.reservations.devices[0].capabilities[0]' 'gpu'
  _assert_yq_str "${_out}" '.services.runtime.deploy.resources.reservations.devices[0].capabilities[1]' 'compute'
}

@test "_generate_resolved_compose: host modes, 16g shm_size, and empty shm_size keep byte-identical output (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/normal-host"
  local _out="${_d}/compose.yaml"
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "host"' 'ipc = "host"' 'pid = "host"'
  _assert_exact_line "${_out}" '    ipc: host'
  _assert_exact_line "${_out}" '    pid: host'
  _assert_exact_line "${_out}" '    network_mode: host'
  _assert_yq_str "${_out}" '.services.runtime.ipc' 'host'
  _assert_yq_str "${_out}" '.services.runtime.pid' 'host'
  _assert_yq_str "${_out}" '.services.runtime.network_mode' 'host'

  local _d16="${BATS_TEST_TMPDIR}/normal-16g"
  local _out16="${_d16}/compose.yaml"
  _gen_resolved "${_d16}" "${_out16}" \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "host"' 'ipc = "private"' \
    "[resources]" 'shm_size = "16g"'
  _assert_exact_line "${_out16}" '    shm_size: 16g'
  _assert_yq_str "${_out16}" '.services.runtime.shm_size' '16g'
  run yq '.services.runtime | has("ipc")' "${_out16}"
  assert_success
  assert_output 'false'

  local _dempty="${BATS_TEST_TMPDIR}/normal-empty"
  local _outempty="${_dempty}/compose.yaml"
  _gen_resolved "${_dempty}" "${_outempty}" \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "host"' 'ipc = "private"' \
    "[resources]" 'shm_size = ""'
  run yq '.services.runtime | has("shm_size")' "${_outempty}"
  assert_success
  assert_output 'false'
}

@test "_generate_resolved_compose: ipc quotes YAML-special values and reads back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('container:i #x' 'container:i: b' '"i\q"' 'container:a"b\c #d' 'true' '123')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/ipc-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "host"' "ipc = '${_v}'"
    _assert_yq_str "${_out}" '.services.runtime.ipc' "${_v}"
  done
}

@test "_generate_resolved_compose: pid quotes YAML-special values and reads back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('container:p #x' 'container:p: b' 'container:p"q\r #x' 'container:p"q\r: s' 'container:p"q\r')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/pid-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "host"' "pid = '${_v}'"
    _assert_yq_str "${_out}" '.services.runtime.pid' "${_v}"
  done
}

@test "_generate_resolved_compose: runtime quotes YAML-special values and reads back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('r #x' 'a: b #c' '"r\x"' 'r"q\s #x' 'true' '123')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/rt-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      '["stage:runtime"]' "\"deploy.gpu_runtime\" = '${_v}'"
    _assert_yq_str "${_out}" '.services.runtime.runtime' "${_v}"
  done
}

@test "_generate_resolved_compose: network_name with YAML syntax parses identically in service and top-level (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('n #x' 'n: b' '"n\x"' 'n"q\s #x')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/net-syn-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "bridge"' "network_name = '${_v}'"
    _assert_yq_str "${_out}" '.services.runtime.networks[0]' "${_v}"
    run yq '.networks | keys | length' "${_out}"
    assert_success
    assert_output '1'
    _assert_yq_str "${_out}" '.networks | keys | .[0]' "${_v}"
    _assert_yq_str "${_out}" '.networks | to_entries | .[0].value.driver' 'bridge'
  done
}

@test "_generate_resolved_compose: numeric and boolean network_name values are quoted and read back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('123' 'true' '1net')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/net-num-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "bridge"' "network_name = '${_v}'"
    _assert_exact_line "${_out}" "      - \"${_v}\""
    _assert_exact_line "${_out}" "  \"${_v}\":"
    _assert_yq_str "${_out}" '.services.runtime.networks[0]' "${_v}"
    _assert_yq_str "${_out}" '.networks | keys | .[0]' "${_v}"
  done
}

@test "_generate_resolved_compose: plain devices escape YAML-special values and read back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('/dev/a b #c:/dev/x' '/dev/a: b:/dev/x' '"/dev/q\r"' '/dev/a"b\c #d:/dev/x' 'true' '123')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/dev-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[[devices.bindings]]" "path = '${_v}'"
    run yq '.services.runtime.devices | length' "${_out}"
    assert_success
    assert_output '1'
    _assert_yq_str "${_out}" '.services.runtime.devices[0]' "${_v}"
  done
}

@test "_generate_resolved_compose: ports stay double-quoted and escape quotes and backslashes (#2971)" {
  local -a _hosts=('80"x' '80\x' '80 #x' '80' '80"a\b #c')
  local -a _ctrs=('80' '80' '80' ' 80' ' d')
  local _i _d _out _want _line
  for _i in "${!_hosts[@]}"; do
    _d="${BATS_TEST_TMPDIR}/port-${_i}"
    _out="${_d}/compose.yaml"
    _want="${_hosts[_i]}:${_ctrs[_i]}"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "bridge"' \
      "[[network.ports]]" "host = '${_hosts[_i]}'" "container = '${_ctrs[_i]}'"
    _line="$(awk '/^    ports:$/{getline; print; exit}' "${_out}")"
    [[ "${_line}" == '      - "'*'"' ]]
    run yq '.services.runtime.ports | length' "${_out}"
    assert_success
    assert_output '1'
    _assert_yq_str "${_out}" '.services.runtime.ports[0]' "${_want}"
  done
}

@test "_generate_resolved_compose: non-standard shm_size escapes YAML-special values and reads back as string (#2971)" {
  local _v _i=0 _d _out
  local -a _vals=('2g #x' '2g: x' '"2g\x"' '2g"a\b #c' 'true' '123')
  for _v in "${_vals[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/shm-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "host"' 'ipc = "private"' \
      "[resources]" "shm_size = '${_v}'"
    _assert_yq_str "${_out}" '.services.runtime.shm_size' "${_v}"
  done
}

@test "_generate_resolved_compose: values wrapped in single quotes keep the quotes when read back (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/single-quoted"
  local _out="${_d}/compose.yaml"
  local _caps='.services.runtime.deploy.resources.reservations.devices[0].capabilities'
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "force"' "gpu_count = 1" \
    "gpu_capabilities = \"gpu 'c'\"" 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "bridge"' "ipc = \"'i'\"" "network_name = \"'n'\"" \
    "[resources]" "shm_size = \"'2g'\"" \
    "[[devices.bindings]]" "path = \"'/dev/x'\"" \
    '["stage:runtime"]' "\"deploy.gpu_runtime\" = \"'r'\""
  _assert_yq_str "${_out}" '.services.runtime.ipc' "'i'"
  _assert_yq_str "${_out}" '.services.runtime.runtime' "'r'"
  _assert_yq_str "${_out}" '.services.runtime.networks[0]' "'n'"
  _assert_yq_str "${_out}" '.networks | keys | .[0]' "'n'"
  _assert_yq_str "${_out}" '.services.runtime.devices[0]' "'/dev/x'"
  _assert_yq_str "${_out}" '.services.runtime.shm_size' "'2g'"
  _assert_yq_str "${_out}" "${_caps}[1]" "'c'"
}

@test "_generate_resolved_compose: gpu_capabilities quotes unknown tokens with flow chars, quotes, and backslashes (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/gpu-caps-syn"
  local _out="${_d}/compose.yaml"
  local -a _want=('gpu' 'compute' 'a]b' 'c,d' 'e"f' 'g\h')
  local _i _expr='.services.runtime.deploy.resources.reservations.devices[0].capabilities'
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "force"' "gpu_count = 1" \
    "gpu_capabilities = 'gpu compute a]b c,d e\"f g\\h'" 'dri_groups = "off"' \
    "[gui]" 'mode = "off"'
  _assert_exact_line "${_out}" \
    '              capabilities: [gpu, compute, "a]b", "c,d", "e\"f", "g\\h"]'
  run yq "${_expr} | length" "${_out}"
  assert_success
  assert_output "${#_want[@]}"
  for _i in "${!_want[@]}"; do
    _assert_yq_str "${_out}" "${_expr}[${_i}]" "${_want[_i]}"
  done
}

@test "_generate_resolved_compose: gpu_capabilities quotes unknown boolean and numeric tokens as strings (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/gpu-caps-type"
  local _out="${_d}/compose.yaml"
  local -a _want=('gpu' 'true' '123')
  local _i _expr='.services.runtime.deploy.resources.reservations.devices[0].capabilities'
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "force"' "gpu_count = 1" \
    "gpu_capabilities = 'gpu true 123'" 'dri_groups = "off"' \
    "[gui]" 'mode = "off"'
  _assert_exact_line "${_out}" '              capabilities: [gpu, "true", "123"]'
  run yq "${_expr} | length" "${_out}"
  assert_success
  assert_output "${#_want[@]}"
  for _i in "${!_want[@]}"; do
    _assert_yq_str "${_out}" "${_expr}[${_i}]" "${_want[_i]}"
  done
}

@test "_generate_resolved_compose: every known gpu capability and valid shm_size unit keeps byte-identical output (#2971)" {
  local _v _i=0 _d _out
  local -a _sizes=('1024b' '64k' '512mb' '2G' '1GB')
  for _v in "${_sizes[@]}"; do
    _i=$(( _i + 1 ))
    _d="${BATS_TEST_TMPDIR}/known-${_i}"
    _out="${_d}/compose.yaml"
    _gen_resolved "${_d}" "${_out}" \
      "[deploy]" 'gpu_mode = "force"' "gpu_count = 1" \
      'gpu_capabilities = "gpu compute utility graphics all video display compat32 ngx"' \
      'dri_groups = "off"' \
      "[gui]" 'mode = "off"' \
      "[network]" 'mode = "host"' 'ipc = "private"' \
      "[resources]" "shm_size = \"${_v}\""
    _assert_exact_line "${_out}" "    shm_size: ${_v}"
    _assert_exact_line "${_out}" \
      '              capabilities: [gpu, compute, utility, graphics, all, video, display, compat32, ngx]'
    _assert_yq_str "${_out}" '.services.runtime.shm_size' "${_v}"
  done
}

@test "_generate_resolved_compose: empty network_name and private pid under bridge emit no networks or pid key (#2971)" {
  local _d="${BATS_TEST_TMPDIR}/empty-net"
  local _out="${_d}/compose.yaml"
  _gen_resolved "${_d}" "${_out}" \
    "[deploy]" 'gpu_mode = "off"' 'dri_groups = "off"' \
    "[gui]" 'mode = "off"' \
    "[network]" 'mode = "bridge"' 'pid = "private"' 'network_name = ""'
  _assert_yq_str "${_out}" '.services.runtime.image' 'img'
  run yq '.services.runtime | has("networks")' "${_out}"
  assert_success
  assert_output 'false'
  run yq 'has("networks")' "${_out}"
  assert_success
  assert_output 'false'
  run yq '.services.runtime | has("pid")' "${_out}"
  assert_success
  assert_output 'false'
}
