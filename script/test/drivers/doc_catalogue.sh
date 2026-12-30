#!/usr/bin/env bash

_run_doc_catalogue() {
  echo "--- Running doc-catalogue lint ---"
  local _hits
  if ! _hits="$(
    cd -- "${REPO_ROOT}" || exit 1
    set -- doc/test/*.md
    [[ -f "${1:-}" ]] || exit 1
    LC_ALL=C awk '
      function test_row(line) {
        if (line !~ /^[|] *`[^`]+` *[|]/) return 0
        if (line ~ /^[|] *`[A-Z_][A-Z_0-9]*` *[|]/) return 0
        if (FILENAME != "doc/test/TEST.md") return 1
        gsub(/\\[|]/, "", line)
        return line ~ /^[|] *`[^`]+ [^`]+` *[|][^|]*[|] *$/
      }
      /<!-- \/?generated/ ||
      /^#+[[:space:]]+.*\.bats[[:space:]]+\([0-9]+( tests?)?\)/ ||
      /[|] *Test *[|] *Description *[|]/ ||
      /[|] *Count *[|]/ ||
      /(^|[^[:alnum:]_])[0-9]+ tests?([^[:alnum:]_]|$)/ ||
      /\*\*[0-9]+\*\*|grand total|in the [0-9N]+ figure|System \([0-9N]+\) and smoke/ ||
      test_row($0) {
        print FILENAME ":" FNR ":" $0
      }
    ' "$@"
  )"; then
    _die ci_doc_catalogue "Cannot read Markdown documents in doc/test/. Restore the level guides and check their permissions."
    return 1
  fi
  if [[ -n "${_hits}" ]]; then
    _die ci_doc_catalogue "${_hits}
Remove generated test lists and counts. Keep the hand-written guidance. See Listing the tests in doc/test/TEST.md."
    return 1
  fi
  echo "doc-catalogue lint: clean"
}
