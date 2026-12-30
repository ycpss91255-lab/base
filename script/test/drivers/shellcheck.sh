#!/usr/bin/env bash

_shellcheck_files() {
  local file first
  local interpreter='(/[^[:space:]]*/|/)?(sh|bash|dash|ksh)([[:space:]]|$)'
  local env='(/usr/bin/env[[:blank:]]+(-S[[:blank:]]+)?)?'
  local shebang="^#![[:blank:]]*${env}${interpreter}"

  find "$1" -type f \( -name '*.sh' -o -name '*.bash' -o ! -name '*.*' \) -print0 |
    while IFS= read -r -d '' file; do
      if [[ ${file##*/} != *.* ]]; then
        { IFS= read -r first || :; } < "$file" || return 1
        [[ $first =~ $shebang ]] || continue
      fi
      printf '%s\0' "$file"
    done
}

_run_shellcheck() {
  echo "--- Running ShellCheck ---"
  _shellcheck_files "${REPO_ROOT}/dist" | xargs -0 shellcheck -x

  # local==CI parity: the consumer Dockerfile devel-test stage lints
  # the SHIPPED wrappers + libs with `shellcheck -S warning` and WITHOUT -x,
  # after COPYing them FLAT into /lint/{wrapper,lib} -- so cross-file
  # source-following is gone. The -x passes above hide cross-file-only
  # findings (e.g. SC2034 on a var set in a wrapper but read in
  # lib/wrapper.sh), and even a no-x pass in the real tree resolves source=
  # directives differently than the flat copy. Reproduce the EXACT consumer
  # invocation -- flat layout + no -x -- so `just test` catches this class
  # before the acceptance job / the downstream fanout does.
  local _lintdir
  _lintdir="$(mktemp -d)"
  mkdir -p "${_lintdir}/wrapper" "${_lintdir}/lib"
  cp "${REPO_ROOT}"/dist/script/docker/wrapper/*.sh "${_lintdir}/wrapper/"
  cp "${REPO_ROOT}"/dist/script/docker/lib/*.sh "${_lintdir}/lib/"
  shellcheck -S warning "${_lintdir}"/wrapper/*.sh "${_lintdir}"/lib/*.sh
  rm -rf "${_lintdir}"
  _shellcheck_files "${REPO_ROOT}/script" | xargs -0 shellcheck -x
  # The repo-root compatibility forwarders. The find roots above are all
  # subdirectories, so a script at the root would otherwise go unlinted --
  # and a hand-written pair of names is how the SECOND forwarder would
  # arrive unlinted, which is the same shape of omission the forwarder
  # itself exists to close. A glob is the derivation: whatever sits at the
  # top level is linted, this one and the next.
  shellcheck -x "${REPO_ROOT}"/*.sh
}
