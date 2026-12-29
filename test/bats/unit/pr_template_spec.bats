#!/usr/bin/env bats
#
# pr_template_spec.bats - the PR checklist template exists and carries its
# section headings (base#1641). GitHub auto-loads
# `.github/pull_request_template.md` for every PR opened in the web UI, so a
# missing file or a missing section means authors lose part of the checklist.

setup() {
  TEMPLATE="${BATS_TEST_DIRNAME}/../../../.github/pull_request_template.md"
}

# why: Without the file GitHub has nothing to auto-load, so authors lose
# the whole checklist
@test "the PR template file exists" {
  [[ -f "${TEMPLATE}" ]]
}

# why: A heading that is gone drops its checklist items from every new PR
@test "the PR template has every section heading" {
  [[ -f "${TEMPLATE}" ]]
  local heading line prev_line=0
  for heading in \
    "## 關聯 issue" \
    "## 變更" \
    "## 紅燈證據" \
    "## 綠燈與整套測試結果" \
    "## 下游測試" \
    "## 沒有驗證的部分" \
    "## 安全邊界"; do
    line="$(awk -v target="${heading}" '$0 == target { print NR; exit }' "${TEMPLATE}")"
    if [[ -z "${line}" ]]; then
      echo "missing heading: ${heading}" >&2
      return 1
    fi
    if (( line <= prev_line )); then
      echo "heading out of order: ${heading}" >&2
      return 1
    fi
    prev_line="${line}"
  done
  for heading in \
    "## Linked issue" \
    "## Single concern and atomic commits" \
    "## Control flow" \
    "## Test and build" \
    "## Security and boundaries"; do
    if grep -qxF "${heading}" "${TEMPLATE}"; then
      echo "unexpected legacy heading: ${heading}" >&2
      return 1
    fi
  done
  grep -qxF "Closes #" "${TEMPLATE}" || {
    echo "missing Closes # line" >&2
    return 1
  }
  grep -qxF -- "- [ ] 容器維持非特權使用者的邊界，且沒有寫死主機專屬的絕對路徑。" "${TEMPLATE}" || {
    echo "missing security checklist item" >&2
    return 1
  }
}
