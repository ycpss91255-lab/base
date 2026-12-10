#!/usr/bin/env bash
#
# config_gen_parity.sh -- parity of `config-gen query effective --format json`
# against `toml_bridge.py --merge` over a corpus directory, driven by
# `.expect` sidecars (base#1857, task S8d of base#1395).
#
# usage: config_gen_parity.sh <corpus-dir>
# env:   CONFIG_GEN_BIN  the config-gen binary (required)
#
# Every <corpus-dir>/<name>.toml is one chain, with its upper layers in
# <name>.toml.upper1 to .upper9, and carries a one-line sidecar
# <name>.toml.expect:
#
#   accept                  both engines accept and print the same JSON
#   refuse                  both engines refuse
#   differs:<exception>     the bridge accepts, config-gen refuses; the
#                           exception is the first `conf_*` event config-gen
#                           reports, without `conf_`, `_` written as `-`
#
# The observed outcome is compared with the sidecar. One line per violation
# is printed, naming the fixture; the exit status is 1 on any violation and
# nothing is printed on success.

set -euo pipefail

_here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]:-$0}")" && pwd)"
# shellcheck source=dist/script/docker/lib/log.sh
source "${_here}/../../dist/script/docker/lib/log.sh"
_bridge="${_here}/../../dockerfile/toml_bridge.py"

_dir="${1:-}"
if [[ -z "${_dir}" || ! -d "${_dir}" ]]; then
  _log_err config-gen config_gen_usage_invalid 'arg=corpus-dir' "path=${_dir}" \
    'display=usage: config_gen_parity.sh <corpus-dir>'
  exit 2
fi
if [[ -z "${CONFIG_GEN_BIN:-}" || ! -x "${CONFIG_GEN_BIN}" ]]; then
  printf -v _bin_quoted '%q' "${CONFIG_GEN_BIN:-}"
  _log_err config-gen config_gen_usage_invalid 'arg=CONFIG_GEN_BIN' "path=${CONFIG_GEN_BIN:-}" \
    "display=config_gen_parity: CONFIG_GEN_BIN=${_bin_quoted} is not an executable config-gen binary"
  exit 2
fi

_scratch="$(mktemp -d)"
trap 'rm -rf -- "${_scratch}"' EXIT

_bad=0
_found=0
for _f in "${_dir}"/*.toml; do
  [[ -e "${_f}" ]] || continue
  _found=1
  _name="$(basename -- "${_f}")"
  if [[ ! -f "${_f}.expect" ]]; then
    printf '%s: no .expect sidecar\n' "${_name}"
    _bad=1
    continue
  fi
  IFS= read -r _declared < "${_f}.expect" || true

  _layers=("${_f}")
  _query_layers=(--layers "${_f}")
  for _upper in "${_f}".upper[1-9]; do
    [[ -e "${_upper}" ]] || continue
    _layers+=("${_upper}")
    _query_layers+=(--layers "${_upper}")
  done

  _brc=0
  python3 "${_bridge}" --merge "${_layers[@]}" > "${_scratch}/b.out" 2> /dev/null || _brc=$?
  _grc=0
  "${CONFIG_GEN_BIN}" query "${_query_layers[@]}" effective --format json \
    > "${_scratch}/g.out" 2> "${_scratch}/g.err" || _grc=$?

  if ((_brc == 0 && _grc == 0)); then
    if [[ "$(< "${_scratch}/b.out")" == "$(< "${_scratch}/g.out")" ]]; then
      _observed="accept"
    else
      _observed="mismatch"
    fi
  elif ((_brc != 0 && _grc != 0)); then
    _observed="refuse"
  elif ((_brc == 0)); then
    _event="$(tr '\0' '\n' < "${_scratch}/g.err" | grep -m1 -o '^conf_[a-z_]*' || true)"
    _event="${_event#conf_}"
    _observed="differs:${_event//_/-}"
  else
    _observed="config-gen-accepts-bridge-refuses"
  fi

  case "${_observed}" in
    mismatch | config-gen-accepts-bridge-refuses)
      printf '%s: observed %s (declared %s)\n' "${_name}" "${_observed}" "${_declared}"
      _bad=1
      ;;
    "${_declared}") ;;
    *)
      printf '%s: declared %s but observed %s\n' "${_name}" "${_declared}" "${_observed}"
      _bad=1
      ;;
  esac
done

if ((_found == 0)); then
  printf 'config_gen_parity: no .toml fixture under %s\n' "${_dir}"
  exit 1
fi
exit "${_bad}"
