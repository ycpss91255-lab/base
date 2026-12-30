#!/usr/bin/env bash

_WORKFLOW_CONCURRENCY_SHARED=()

# shellcheck disable=SC2016
readonly _WORKFLOW_CONCURRENCY_AWK='
function fail(message) {
  print file ": " message
  bad = 1
}

function scalar(value,    quote) {
  quote = substr(value, 1, 1)
  if (quote == "\"" || quote == "\047") {
    if (quote == "\"") sub(/"[ \t]+#.*/, "\"", value)
    else sub(/\047[ \t]+#.*/, "\047", value)
    if (length(value) < 2 || substr(value, length(value)) != quote) {
      fail("unsupported quoted scalar")
      return ""
    }
    value = substr(value, 2, length(value) - 2)
    if (quote == "\047") gsub(/\047\047/, "\047", value)
    return value
  }
  sub(/[ \t]+#.*/, "", value)
  if (value ~ /^[{|>\[&*!]/) fail("unsupported scalar or mapping")
  return value
}

function compare(group,    prefix, i, other) {
  prefix = ""
  while ((i = index(group, "${{")) > 0) {
    prefix = prefix substr(group, 1, i - 1)
    group = substr(group, i)
    if (!match(group, /^[$][{][{][ \t]*github\.workflow[ \t]*[}][}]/)) {
      group = ""
      break
    }
    group = substr(group, RLENGTH + 1)
    prefix = prefix scalar(name)
  }
  prefix = tolower(prefix group)
  if (prefix !~ /[^[:space:]]/) {
    fail("empty concurrency prefix")
    return
  }
  if (seen[prefix, file]) return
  seen[prefix, file] = 1
  for (i = 1; i <= count[prefix]; i++) {
    other = owners[prefix, i]
    if (!shared[file, other]) fail("prefix " prefix " also used by " other)
  }
  count[prefix]++
  owners[prefix, count[prefix]] = file
}

function finish(    i) {
  if (pending) fail("missing concurrency group")
  for (i = 1; i <= groups; i++) compare(values[i])
  groups = pending = depth = 0
}

FILENAME == "-" {
  if (split($0, entry, /[|]/) != 3 || entry[3] !~ /[^[:space:]]/) {
    fail("shared workflows require a reason")
  } else {
    shared[entry[1], entry[2]] = shared[entry[2], entry[1]] = 1
  }
  next
}
FNR == 1 {
  finish()
  file = FILENAME
  sub(/^.*\//, "", file)
  name = ".github/workflows/" file
}
/^[[:space:]]*(#|$)/ { next }
{
  sub(/[[:space:]]+$/, "")
  indent = match($0, /[^ ]/) - 1
  while (depth && indent <= level[depth]) depth--
  if (pending && depth < pending) {
    fail("missing concurrency group")
    pending = 0
  }
  level[++depth] = indent
  key[depth] = $1
  value = $0
  sub(/^[^:]*:[ \t]*/, "", value)
  if (value ~ /^#/) value = ""
  if (depth == 1 && $1 == "name:") name = value
  if ($1 == "concurrency:" && (depth == 1 || (depth == 3 && key[1] == "jobs:"))) {
    if (value == "") pending = depth
    else values[++groups] = scalar(value)
  } else if (pending && depth == pending + 1 && $1 == "group:") {
    values[++groups] = scalar(value)
    pending = 0
  }
}
END {
  finish()
  if (bad) exit 1
}
'

_run_workflow_concurrency() {
  local dir="${REPO_ROOT}/.github/workflows" file entry
  local -a files=()
  for file in "$dir"/*.yaml "$dir"/*.yml; do
    [[ -f "$file" ]] && files+=("$file")
  done
  if (( ${#files[@]} == 0 )); then
    _die ci_workflow_concurrency "no workflow files under .github/workflows"
    return 1
  fi
  if ! for entry in ${_WORKFLOW_CONCURRENCY_SHARED[@]+"${_WORKFLOW_CONCURRENCY_SHARED[@]}"}; do
    printf "%s\n" "$entry"
  done | awk "$_WORKFLOW_CONCURRENCY_AWK" - "${files[@]}"; then
    _die ci_workflow_concurrency "workflow concurrency prefix check failed"
    return 1
  fi
  echo "workflow concurrency lint: clean (${#files[@]} workflows)"
}
