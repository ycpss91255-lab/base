#!/usr/bin/env bats
#
# System-level regression: the just-runner stage of Dockerfile.test-tools
# verifies the just release asset against a pinned sha256 before it
# extracts it (base#1673). Drives `docker buildx build --target just-runner`
# so the real RUN line is exercised, not a text scan of the Dockerfile.
#
# The behaviour of the helper itself is covered by verify_extract_spec.bats
# in the plain `ci` lane; this file only guards the wiring: that the
# Dockerfile feeds the pinned value to the helper for the host arch.
#
# Requires the ci-system compose service (docker socket + network).
# Skips explicitly when the socket or the docker CLI is absent.

setup_file() {
  if [[ ! -S /var/run/docker.sock ]]; then
    skip "system test: /var/run/docker.sock not mounted (run via 'just test system')"
  fi
  if ! command -v docker >/dev/null 2>&1; then
    skip "system test: docker CLI not present"
  fi
}

# why: a wrong pinned sha256 must fail the just-runner build (base#1673)
@test "just-runner build fails when the just sha256 pin is wrong" {
  local _arch
  case "$(uname -m)" in
    x86_64) _arch=AMD64 ;;
    aarch64 | arm64) _arch=ARM64 ;;
    *) skip "unsupported host arch $(uname -m)" ;;
  esac

  run docker buildx build \
    --builder "${BASE_SYSTEM_BUILDER}" \
    --target just-runner \
    --build-arg "JUST_SHA256_${_arch}=0000000000000000000000000000000000000000000000000000000000000000" \
    --progress=plain \
    --no-cache-filter just-runner \
    -f /source/dockerfile/Dockerfile.test-tools \
    /source 2>&1

  # A failing build alone could be a network flake; the mismatch message
  # from the helper proves the build failed at the checksum gate.
  [ "${status}" -ne 0 ]
  [[ "${output}" == *"sha256 mismatch"* ]]
}

@test "just-runner build fails when the other arch's just sha256 pin is wrong (base#1720)" {
  local _other
  case "$(uname -m)" in
    x86_64) _other=arm64 ;;
    aarch64 | arm64) _other=amd64 ;;
    *) skip "unsupported host arch $(uname -m)" ;;
  esac

  run docker buildx build \
    --builder "${BASE_SYSTEM_BUILDER}" \
    --target just-runner \
    --build-arg "TARGETARCH=${_other}" \
    --build-arg "JUST_SHA256_${_other^^}=0000000000000000000000000000000000000000000000000000000000000000" \
    --progress=plain \
    --no-cache-filter just-runner \
    -f /source/dockerfile/Dockerfile.test-tools \
    /source 2>&1

  [ "${status}" -ne 0 ]
  [[ "${output}" == *"sha256 mismatch for /tmp/just.tar.gz"* ]]
}

@test "the shipped just sha256 pins match upstream's SHA256SUMS for both arches (base#1720)" {
  local _file=/source/dockerfile/Dockerfile.test-tools _version _sums _arch _asset _pin _want
  _version="$(sed -n 's/^ARG JUST_VERSION=//p' "${_file}")"
  [ -n "${_version}" ]
  _sums="${BATS_TEST_TMPDIR}/SHA256SUMS"
  wget -q -T 30 -O "${_sums}" \
    "https://github.com/casey/just/releases/download/${_version}/SHA256SUMS"

  for _arch in AMD64:x86_64 ARM64:aarch64; do
    _asset="just-${_version}-${_arch#*:}-unknown-linux-musl.tar.gz"
    _pin="$(sed -n "s/^ARG JUST_SHA256_${_arch%:*}=//p" "${_file}")"
    _want="$(awk -v f="${_asset}" '$2 == f || $2 == "*" f { print $1 }' "${_sums}")"
    if [[ ! "${_want}" =~ ^[0-9a-f]{64}$ || "${_pin}" != "${_want}" ]]; then
      echo "JUST_SHA256_${_arch%:*} is '${_pin}', upstream lists '${_want}' for ${_asset}"
      return 1
    fi
  done
}

_assert_just_runner_verifies_shipped_pin() {
  run docker buildx build \
    --builder "${BASE_SYSTEM_BUILDER}" \
    --target just-runner \
    --build-arg "TARGETARCH=${1}" \
    --progress=plain \
    --no-cache-filter just-runner \
    -f /source/dockerfile/Dockerfile.test-tools \
    /source 2>&1

  [[ "${output}" != *"sha256 mismatch for /tmp/just.tar.gz"* ]]
  [[ "${status}" -eq 0 || "${output}" == *"/usr/local/bin/just: "* ]]
}

@test "just-runner verifies the amd64 asset with the shipped amd64 pin (base#1720)" {
  _assert_just_runner_verifies_shipped_pin amd64
}

@test "just-runner verifies the arm64 asset with the shipped arm64 pin (base#1720)" {
  _assert_just_runner_verifies_shipped_pin arm64
}
