BEGIN {
  split(categories, names)
  for (i in names) category["### " names[i]] = 1
  rc = "v[0-9]+[.][0-9]+[.][0-9]+-rc[0-9]+"
  intermediate = "中繼版本[[:space:]]+(" rc "|`" rc "`)"
  command = "(just[[:space:]]+base[[:space:]]+upgrade|upgrade[.]sh)[[:space:]]+"
  command = command "(--lang[[:space:]]+[^[:space:]]+[[:space:]]+)?"
  workflow = "/[.]github/workflows/[^[:space:]@]+@"
  image = "ghcr[.]io/[^[:space:]:]+:"
  target = "(" command "|" workflow "|" image ")[\"\047]?" rc
}

function refuse(message) {
  print "[release-notes] REFUSING: " FILENAME " under ## [" tag "]: " message > "/dev/stderr"
  bad = 1
}

function code_end(s, width,    pos) {
  pos = width
  while (match(substr(s, pos + 1), /`+/)) {
    pos += RSTART + RLENGTH - 1
    if (RLENGTH == width) return pos
  }
  return width
}

function visible(s,    result, opener, last) {
  while (comment || index(s, "<!--")) {
    if (!comment) {
      opener = index(s, "<!--")
      if (match(s, /`+/) && RSTART < opener) {
        result = result substr(s, 1, RSTART - 1)
        s = substr(s, RSTART)
        last = code_end(s, RLENGTH)
        result = result substr(s, 1, last)
        s = substr(s, last + 1)
        continue
      }
      result = result substr(s, 1, opener - 1)
      s = substr(s, opener + 4)
      comment = 1
    }
    if (!index(s, "-->")) return result
    s = substr(s, index(s, "-->") + 3)
    comment = 0
  }
  return result s
}

function check_targets(s, original, step,    hit) {
  while (match(s, target)) {
    hit = substr(s, RSTART, RLENGTH)
    s = substr(s, RSTART + RLENGTH)
    match(hit, rc "$")
    if (substr(hit, RSTART) != allowed[step]) {
      refuse("Replace the RC target with " tag " or declare the intermediate version in this step: " original)
      return
    }
  }
}

function record_step(line, heading,    version, joined) {
  if (NR > upgrade && !fence && heading ~ /^\*\*[^*]+\*\*$/) ended = 1
  if (NR > upgrade && !ended && line ~ /[^[:space:]]/) steps = 1
  if (!fence && line ~ /^[0-9]+[.)][[:space:]]/) step = NR
  else if (!fence && blank && line ~ /^[^[:space:]]/) step = 0
  blank = (line ~ /^[[:space:]]*$/)
  if (step && !fence && match(line, intermediate)) {
    version = substr(line, RSTART, RLENGTH)
    match(version, rc)
    allowed[step] = substr(version, RSTART, RLENGTH)
  }
  joined = prefix line
  if (line ~ /-rc[0-9]/) {
    raw[NR] = $0
    text[NR] = joined
    group[NR] = step
  }
  prefix = sub(/\\$/, "", joined) ? joined : ""
}

NR <= start { next }
{
  if ($0 ~ /^## \[/ || (!fence && $0 ~ /^## /)) exit
  line = fence ? $0 : visible($0)
  heading = comment ? $0 : line
  sub(/[[:space:]]+$/, "", heading)
  if (!fence && heading in category) exit
  print
  if (match(line, /^[[:space:]]*(~~~+|```+)/)) {
    mark = substr(line, 1, RLENGTH)
    sub(/^[[:space:]]+/, "", mark)
    if (!fence) fence = mark
    else if (index(mark, fence) == 1 && substr(line, RLENGTH + 1) ~ /^[[:space:]]*$/) fence = ""
    blank = 0
    prefix = ""
    next
  }
  if (!fence && !upgrade && line ~ /^\*\*下游升級步驟\*\*/) upgrade = NR
  if (!upgrade) {
    if (line ~ /[^[:space:]]/) summary = 1
    next
  }
  record_step(line, heading)
}

END {
  for (i = start + 1; i <= NR; i++) {
    if (!(i in text)) continue
    check_targets(text[i], raw[i], group[i])
  }
  if (comment) refuse("Close the HTML comment with --> before the end of the lead.")
  else if (fence) refuse("Close the code block with a matching fence before the next section.")
  else {
    if (!summary) refuse("Add a summary before **下游升級步驟**.")
    if (!steps) refuse("Add **下游升級步驟** followed by the upgrade steps before the first category.")
  }
  if (bad) exit 1
}
