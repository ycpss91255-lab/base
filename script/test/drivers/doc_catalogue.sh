#!/usr/bin/env bash

_run_doc_catalogue() {
  echo "--- Running doc-catalogue lint ---"
  local _hits
  set -- "${REPO_ROOT}"/doc/test/*.md
  if [[ ! -f "${1:-}" ]]; then
    _die ci_doc_catalogue "No Markdown documents in doc/test/. Restore the level guides."
    return 1
  fi
  _hits="$(
    cd -- "${REPO_ROOT}" || exit 1
    set -- doc/test/*.md
    LC_ALL=C awk '
      function test_row(line) {
        if (line !~ /^[|] *`[^`]+ [^`]+` *[|]/) return 0
        if (FILENAME != "doc/test/TEST.md") return 1
        gsub(/\\[|]/, "", line)
        return line ~ /^[|] *`[^`]+ [^`]+` *[|][^|]*[|] *$/
      }
      function test_count(line) {
        gsub(/ tests?-/, " testing", line)
        return line ~ /(^|[^[:alnum:]_])[0-9]+ tests?([[:punct:]]|[[:space:]]*[|])/ ||
               line ~ /(^|[^[:alnum:]_])[0-9]+ tests[[:space:]]*$/ ||
               line ~ /^[[:space:]]*[0-9]+ test[[:space:]]*$/
      }
      /<!-- \/?generated/ ||
      /^#+[[:space:]]+.*\.bats[[:space:]]+\([0-9]+( tests?)?\)/ ||
      /[|] *Test *[|] *Description *[|]/ ||
      /[|] *Count *[|]/ ||
      test_count($0) ||
      /(^|[|])[[:space:]]*\*\*[0-9]+\*\*[[:space:]]*([|]|$)/ ||
      (/\*\*[0-9]+\*\*/ &&
       tolower($0) ~ /(^|[^[:alnum:]_])(test|spec|suite|total|case)s?([^[:alnum:]_]|$)/) ||
      /grand total|in the [0-9N]+ figure|System \([0-9N]+\) and smoke/ ||
      test_row($0) {
        print FILENAME ":" FNR ":" $0
      }
    ' "$@"
  )" || {
    _die ci_doc_catalogue "awk scan of doc/test/ failed with exit code $?."
    return 1
  }
  if [[ -n "${_hits}" ]]; then
    _die ci_doc_catalogue "${_hits}
Remove generated test lists and counts. Keep the hand-written guidance. See Listing the tests in doc/test/TEST.md."
    return 1
  fi
  echo "doc-catalogue lint: clean"
}
