#!/usr/bin/env bash

if [[ -n "${_DOCKER_LIB_X11_ACCESS_SOURCED:-}" ]]; then
  return 0
fi
_DOCKER_LIB_X11_ACCESS_SOURCED=1

_x11_service_uses_display() {
  local _compose="${1:?"${FUNCNAME[0]}: missing compose file"}"
  local _service="${2:?"${FUNCNAME[0]}: missing service"}"
  [[ -r "${_compose}" ]] || return 0
  awk -v target="${_service}" '
    /^[^ #]/ { in_services = ($0 ~ /^services:/); svc = ""; next }
    !in_services { next }
    /^  [^ #]/ {
      svc = $1
      sub(/:$/, "", svc)
      gsub(/["\047]/, "", svc)
      seen[svc] = 1
      next
    }
    /^    [^ #]/ { in_extends = ($1 == "extends:") }
    in_extends && $1 == "service:" {
      parent[svc] = $2
      gsub(/["\047]/, "", parent[svc])
    }
    /^ *#/ { next }
    /\.X11-unix/ { uses[svc] = 1 }
    END {
      while (target != "" && !(target in walked)) {
        if (!(target in seen) || (target in uses)) exit 0
        walked[target] = 1
        target = parent[target]
      }
      exit 1
    }
  ' "${_compose}"
}
