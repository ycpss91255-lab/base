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
    if (quote == "\"" && index(value, "\\")) fail("unsupported escape in scalar")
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
    if (continuedName) fail("unsupported multiline workflow name")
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
  groups = pending = depth = scalarDepth = continuedName = 0
}

function mapping(line,    field) {
  sub(/^[ \t]*/, "", line)
  if (!match(line, /^("[^"]+"|\047[^\047]+\047|[A-Za-z0-9_.-]+)[ \t]*:/)) {
    fail("unsupported mapping or explicit key")
    return ""
  }
  field = substr(line, 1, RLENGTH)
  value = substr(line, RLENGTH + 1)
  sub(/^[ \t]*/, "", value)
  if (value ~ /^#/) value = ""
  sub(/[ \t]*:$/, "", field)
  return scalar(field)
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
  if (scalarDepth && depth > scalarDepth) {
    if (key[scalarDepth] == "name") continuedName = 1
    else fail("unsupported multiline group")
    next
  }
  scalarDepth = 0
  if (depth == 1 && $0 ~ /^[ \t]*(---|\.\.\.)$/) next
  if ($0 ~ /^[ \t]*-([ \t]|$)/) next
  inJobs = depth > 1 && key[1] == "jobs"
  groupField = pending && depth == pending + 1
  if (depth > 1 && !(inJobs && depth <= 3) && !groupField) next
  key[depth] = mapping($0)
  if ((depth == 1 && key[1] == "jobs") || (inJobs && depth == 2)) {
    if (value != "") fail("unsupported jobs or job mapping")
  } else if (depth == 1 && key[1] == "name") {
    name = value
    scalarDepth = depth
  } else if (key[depth] == "concurrency" && (depth == 1 || (inJobs && depth == 3))) {
    if (value == "") pending = depth
    else {
      values[++groups] = scalar(value)
      scalarDepth = depth
    }
  } else if (groupField && key[depth] == "group") {
    values[++groups] = scalar(value)
    scalarDepth = depth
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
