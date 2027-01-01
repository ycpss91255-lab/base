#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  load "${BATS_TEST_DIRNAME}/test_helper"
  GEN=/source/script/release/changelog_generate.sh
  assert_spec_subject "${GEN}" "the changelog generator"
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
  export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  REPO="${BATS_TEST_TMPDIR}/repo"
  git init -q -b main "${REPO}"
  cd "${REPO}" || return 1
  mkdir -p doc/changelog
  _changelog v1.0 '## [Unreleased]' '' '## [v1.0.0-rc1] - 2026-01-01' '' \
    '### Fixed' '' '- shipped (#1)' '' \
    '[Unreleased]: https://example.invalid/a' \
    '[v1.0.0-rc1]: https://example.invalid/b'
  _pr 1 'chore: release v1.0.0-rc1' 'Relates to #1'
  git tag v1.0.0-rc1
  _fake_gh
}

_fake_gh() {
  mkdir -p "${BATS_TEST_TMPDIR}/gh"
  export MERGED="${BATS_TEST_TMPDIR}/merged" PATH="${BATS_TEST_TMPDIR}/gh:${PATH}"
  : > "${MERGED}"
  cat > "${BATS_TEST_TMPDIR}/gh/gh" <<'GH'
#!/usr/bin/env bash
[[ $# -eq 5 && "$1 $2 $3 $4" == 'api --paginate repos/{owner}/{repo}/pulls?state=closed&per_page=100 --jq' ]] \
  || { echo "unexpected gh $*" >&2; exit 9; }
[[ -n "${GH_ONLY_EXTRA:-}" ]] \
  || git log --all --format='%H %s' | sed -nE 's/^([0-9a-f]+) .* \(#([0-9]+)\)$/\2 \1 eA== eA==/p'
[[ -z "${GH_PAGES:-}" ]] || jq -r "$5" "${GH_PAGES}" || exit 8
cat "${MERGED}"
exit "${GH_EXIT:-0}"
GH
  chmod +x "${BATS_TEST_TMPDIR}/gh/gh"
}

_carry() {
  local _outer="${1}" _inner="${2}"
  git checkout -q -b "topic-${_inner}"
  git commit -q --allow-empty -m 'inner work'
  printf '%s %s %s %s\n' "${_inner}" "$(git rev-parse HEAD)" \
    "$(printf '%s' "${3}" | base64 -w0)" "$(printf '%s' "${4}" | base64 -w0)" >> "${MERGED}"
  git commit -q --allow-empty -m 'outer work'
  git checkout -q main
  printf '%s (#%s)\n\n%s\n' "${5}" "${_outer}" "${6}" > "${BATS_TEST_TMPDIR}/msg"
  git merge -q --no-ff -F "${BATS_TEST_TMPDIR}/msg" "topic-${_inner}"
}

_changelog() {
  local _name="${1}"
  shift
  printf '%s\n' "$@" > "doc/changelog/${_name}.md"
}

_pr() {
  printf '%s (#%s)\n\n%s\n' "${2}" "${1}" "${3}" > "${BATS_TEST_TMPDIR}/msg"
  git add -A
  git commit -q --allow-empty -F "${BATS_TEST_TMPDIR}/msg"
}

_section() {
  printf 'Closes #9\n\n## 變更\n\n- 內容\n\n## Changelog\n\n%s\n\n## Red 證據\n\n- 輸出\n' "${1}"
}

_release() {
  local _version="${1}"
  shift
  _changelog v1.0 '## [Unreleased]' '' "## [${_version}] - 2026-02-02" '' "$@" '' \
    '## [v1.0.0-rc1] - 2026-01-01' '' '### Fixed' '' '- shipped (#1)' '' \
    '[Unreleased]: https://example.invalid/a' \
    '[v1.0.0-rc1]: https://example.invalid/b'
}

_check() {
  printf '%s\n' "${2}" > "${BATS_TEST_TMPDIR}/body"
  run "${GEN}" check "${1}" "${BATS_TEST_TMPDIR}/body" "${@:3}"
}

@test "changelog_generate: a PR title type maps to one category (base#2206)" {
  local _row _title _want
  for _row in 'feat: x|Added' 'feat(ci): x|Added' 'fix(a/b): x|Fixed' \
      'perf: x|Changed' 'refactor: x|Changed' 'revert: x|Changed' \
      'docs: x|Changed' 'test: x|Changed' 'ci: x|Changed' 'build(deps): x|Changed' \
      'chore: x|Changed' 'style: x|Changed' 'feat!: x|BREAKING' \
      'fix(ci)!: x|BREAKING' 'chore!: x|BREAKING' \
      'perf!: x|BREAKING' 'refactor!: x|BREAKING' 'revert!: x|BREAKING' \
      'docs!: x|BREAKING' 'test!: x|BREAKING' 'ci!: x|BREAKING' \
      'build!: x|BREAKING' 'style!: x|BREAKING'; do
    _title="${_row%|*}"
    _want="${_row##*|}"
    _check "${_title}" "$(_section '文字。')"
    [[ "${status}" -eq 0 && "${output}" == "changelog: this PR adds one entry under ${_want}:"$'\n- 文字。' ]] \
      || fail "'${_title}' gave ${status} '${output}', want ${_want}"
  done
  for _title in '修正 x' 'setup: x' 'test harness: x' 'test：x' 'fix x' 'wip!: x' 'fix:x' ''; do
    _check "${_title}" "$(_section '文字。')"
    [[ "${status}" -eq 1 && "${output}" == *"the title '${_title}' maps to no category"* \
      && "${output}" != *'adds one entry under'* ]] \
      || fail "'${_title}' gave ${status} '${output}'"
  done
}

@test "changelog_generate print: one entry per PR, in category then merge order (base#2206)" {
  _pr 2 'fix(a): two' "$(_section '第二個修正。')"
  _pr 3 'feat: three' "$(_section '第三個功能。')"
  _pr 4 'fix: four' "$(_section '第四個修正。')"
  _pr 5 'feat!: five' "$(_section '第五個不相容。')"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### BREAKING

- 第五個不相容。 (#5)

### Added

- 第三個功能。 (#3)

### Fixed

- 第二個修正。 (#2)
- 第四個修正。 (#4)'
}

@test "changelog_generate print: only first-parent merges count, not branch commits (base#2206)" {
  git checkout -q -b topic
  _pr 77 'fix: branch commit' "$(_section '分支上的 commit。')"
  git checkout -q main
  printf 'fix: merged (#8)\n\n%s\n' "$(_section '合併的 PR。')" > "${BATS_TEST_TMPDIR}/m"
  git merge -q --no-ff -F "${BATS_TEST_TMPDIR}/m" topic
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output --partial '- 合併的 PR。 (#8)'
  refute_output --partial '分支上的 commit'
}

@test "changelog_generate print: a body GitHub re-wrapped gives the entry the raw body gives (base#2206)" {
  local _raw _folded
  _raw="$(_section 'release worker 的 `publish image` 現在會重試，見 docs 的 - 清單與 #2122 的說明，升級後 1. 不用改設定，也不用重新執行 setup apply 指令。')"
  _folded='Closes #9

## 變更

- b1c07892 test(config-gen): _ini_tokenize 對 s25 語料的 golden 比對 (red,
base#2053)
- 只影響下游呼叫的 matrix（見
#2122）。

## Changelog

release worker 的 `publish
image` 現在會重試，見 docs 的
- 清單與
#2122 的說明，升級後
1. 不用改設定，也不用重新執行 setup
apply 指令。

## Red 證據

- 輸出'
  _pr 2 'fix: a' "${_raw}"
  _pr 3 'fix: b' "${_folded}"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  local _flat="${output//$'\n' /}"
  [[ "${_flat}" == *'release worker 的 `publish image` 現在會重試，見 docs 的 - 清單與 #2122 的說明，升級後 1. 不用改設定，也不用重新執行 setup apply 指令。 (#2)'* ]] \
    || fail "raw body: ${output}"
  [[ "${_flat}" == *'release worker 的 `publish image` 現在會重試，見 docs 的 - 清單與 #2122 的說明，升級後 1. 不用改設定，也不用重新執行 setup apply 指令。 (#3)'* ]] \
    || fail "folded body: ${output}"
  ! grep -qE '^ +([-+*]|[0-9]+[.)]|#+) ' <<< "${output}" \
    || fail "a wrapped line opens a list or heading: ${output}"
}

@test "changelog_generate print: PRs without an entry are named on stderr (base#2206)" {
  _pr 2 'fix: no section' 'Closes #9'
  _pr 3 'fix: template left as is' "$(_section '<!-- 寫一段話
說明 -->')"
  _pr 4 'fix: kept' "$(_section '<!-- 說明 -->
有條目。')"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Fixed

- 有條目。 (#4)'
  [[ "${stderr}" == *'no changelog entry: 2'* ]] || fail "${stderr}"
  [[ "${stderr}" == *'#2 fix: no section'* ]] || fail "${stderr}"
  [[ "${stderr}" == *'#3 fix: template left as is'* ]] || fail "${stderr}"
  [[ "${stderr}" != *'#4 '* ]] || fail "${stderr}"
}

@test "changelog_generate print: a section it cannot use is reported, never dropped in silence (base#2206)" {
  _pr 2 '修正 x' "$(_section '沒有類型。')"
  _pr 3 'fix: a' "$(_section '一段
```
code
```')"
  _pr 4 'fix: b' "$(_section '文字 ### 標題')"
  _pr 5 'fix: c' '### changelog

寫錯層級。'
  _pr 6 'fix: d' '```
## Changelog

在 fence 裡。
```'
  _pr 7 'fix: e' "$(_section '一')
$(_section '二')"
  _pr 8 'fix: f' "$(_section '沒關的 <!-- 註解')"
  _pr 10 'fix: g' "$(_section 'Category: Nothing
文字')"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output ''
  [[ "${stderr}" == *'needs an entry written by hand: 8'* ]] || fail "${stderr}"
  [[ "${stderr}" == *'no changelog entry: 0'* ]] || fail "${stderr}"
}

@test "changelog_generate: Category: overrides the title and serves one without a type (base#2206)" {
  _pr 2 'fix: a' "$(_section 'Category: Removed
移除舊旗標。')"
  _pr 3 '修正 b' "$(_section 'Category: Security

補上檢查。')"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Removed

- 移除舊旗標。 (#2)

### Security

- 補上檢查。 (#3)'
}

@test "changelog_generate write: merges into the promoted section and keeps the handwritten entries (base#2206)" {
  _pr 2 'fix: two' "$(_section '產生的修正。')"
  _pr 3 'feat: three' "$(_section '產生的功能。')"
  _release v1.0.0-rc2 '開頭說明。' '' '### Fixed' '' \
    '- **手寫的條目 (#1234)** -- 第一行' '  第二行。'
  local _before
  _before="$(sed -n '/^## \[v1.0.0-rc1\]/,$p' doc/changelog/v1.0.md)"
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run cat doc/changelog/v1.0.md
  assert_output "## [Unreleased]

## [v1.0.0-rc2] - 2026-02-02

開頭說明。

### Added

- 產生的功能。 (#3)

### Fixed

- **手寫的條目 (#1234)** -- 第一行
  第二行。
- 產生的修正。 (#2)

${_before}"
}

@test "changelog_generate write: a second run adds only what merged since, and keeps edited text (base#2206)" {
  _pr 2 'fix: two' "$(_section '產生的修正。')"
  _release v1.0.0-rc2
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  sed -i 's/^- 產生的修正。/- 審查後改寫的文字，提到 #3。/' doc/changelog/v1.0.md
  cp doc/changelog/v1.0.md "${BATS_TEST_TMPDIR}/once"
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run diff "${BATS_TEST_TMPDIR}/once" doc/changelog/v1.0.md
  assert_success
  git stash -q
  _pr 3 'fix: three' "$(_section '晚到的修正。')"
  git stash pop -q
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run grep -c '(#[23])$' doc/changelog/v1.0.md
  assert_output 2
}

@test "changelog_generate write: refuses without the version's section, and a version with no entry (base#2206)" {
  _pr 2 'fix: two' 'Closes #9'
  run "${GEN}" write v1.0.0-rc2 main
  assert_failure
  assert_output --partial "no '## [v1.0.0-rc2]' section"
  _release v1.0.0-rc2
  cp doc/changelog/v1.0.md "${BATS_TEST_TMPDIR}/before"
  run "${GEN}" write v1.0.0-rc2 main
  assert_failure
  assert_output --partial 'would hold no entry'
  run diff "${BATS_TEST_TMPDIR}/before" doc/changelog/v1.0.md
  assert_success
}

@test "changelog_generate write: a final promoted from its RC unchanged says so (base#2206)" {
  _release v1.0.0
  run "${GEN}" write v1.0.0 main
  assert_success
  run sed -n '3,6p' doc/changelog/v1.0.md
  assert_output '## [v1.0.0] - 2026-02-02

`v1.0.0-rc1` 原樣升為正式版。'
}

@test "changelog_generate: refuses a range it cannot know (base#2206)" {
  run "${GEN}" print v1.0.0-rc1 main
  assert_failure
  assert_output --partial 'is not older than v1.0.0-rc1'
  run "${GEN}" print v0.9.0 main
  assert_failure
  run "${GEN}" print v1.0.0-rc10 main
  assert_success
  _pr 2 'fix: two' "$(_section '文字。')"
  git clone -q --depth 1 "file://${REPO}" "${BATS_TEST_TMPDIR}/shallow"
  cd "${BATS_TEST_TMPDIR}/shallow"
  run "${GEN}" print v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial 'the clone is shallow'
  cd "${REPO}"
  git tag -d v1.0.0-rc1
  run "${GEN}" print v1.0.0-rc2 main
  assert_failure
  assert_output --partial 'no version tag is reachable'
}

@test "changelog_generate verify: passes when every section has its entry (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _pr 3 'fix: three' "$(_section '二。')"
  _pr 4 'fix: four' 'Closes #9'
  _release v1.0.0-rc2 '### Fixed' '' '- 兩個合寫成一條，' '  換行後結束 (#2, #3)' '  - 子項目'
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
  git tag v1.0.0-rc2
  run "${GEN}" verify v1.0.0-rc2
  assert_success
  assert_output --partial 'every one of the 2 PRs'
}

@test "changelog_generate verify: refuses when a PR has no entry of its own (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _pr 3 'fix: three' "$(_section '二。')"
  _pr 4 '修正 four' "$(_section '無法分類。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一，順便提到 (#3) 的內容 (#2)'
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial '#3 fix: three'
  assert_output --partial '#4 修正 four'
  refute_output --partial '#2 fix: two'
}

@test "changelog_generate verify: refuses a PR merged after the section was written (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  git stash -q
  _pr 3 'fix: before the release merge' "$(_section '晚到。')"
  git stash pop -q
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial '#3 fix: before the release merge'
}

@test "changelog_generate verify: the tagged commit itself is in the range (base#2206)" {
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  _pr 6 'fix: tagged by mistake' "$(_section '漏掉。')"
  git tag v1.0.0-rc2
  run "${GEN}" verify v1.0.0-rc2
  assert_failure
  assert_output --partial '#6 fix: tagged by mistake'
}

@test "changelog_generate verify: an entry the generator lost refuses the release (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _pr 3 'feat: three' "$(_section '二。')"
  _release v1.0.0-rc2
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run grep -cxF -- '- 二。 (#3)' doc/changelog/v1.0.md
  assert_output 1
  sed -i '/(#3)$/d' doc/changelog/v1.0.md
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial '#3 feat: three'
  refute_output --partial '#2 fix: two'
}

@test "changelog_generate check: a good section passes and shows its entry (base#2206)" {
  _check 'fix: a' "$(_section $'修正 a\r\n的行為。\r')"
  assert_success
  assert_output 'changelog: this PR adds one entry under Fixed:
- 修正 a 的行為。'
  _check '修正 a' 'Closes #9'
  assert_success
  assert_output --partial 'adds no changelog entry'
  _check '修正 a' "$(_section '<!-- 說明 -->')"
  assert_success
  assert_output --partial 'adds no changelog entry'
}

@test "changelog_generate check: text that is not one plain paragraph fails (base#2206)" {
  local _text
  for _text in '- 清單' '* 清單' '+ 清單' '1. 清單' '1) 清單' '| a | b |' \
      '# 標題' '### 標題' '文字 ## 標題' '文字 ``` code' '~~~' \
      $'文字\n  - 子項目' 'Category: Nothing' 'Category: Removed 文字' \
      'category: Removed' 'Category: Removed' '文字 <!-- 沒關'; do
    _check 'fix: a' "$(_section "${_text}")"
    [[ "${status}" -eq 1 ]] || fail "'${_text}' exited ${status}: ${output}"
  done
}

@test "changelog_generate check: a heading that only looks like the section fails (base#2206)" {
  local _heading
  for _heading in '### Changelog' '## changelog' '## CHANGELOG' '# Changelog' \
      '## Changelog:' '## Changelog：' '##Changelog'; do
    _check 'fix: a' "${_heading}"$'\n\n文字。'
    [[ "${status}" -eq 1 && "${output}" == *"write '## Changelog'"* ]] \
      || fail "'${_heading}' exited ${status}: ${output}"
  done
  _check 'fix: a' $'```\n## Changelog\n```'
  assert_failure
  _check 'fix: a' "$(_section '一')"$'\n'"$(_section '二')"
  assert_failure
  assert_output --partial 'appears 2 times'
}

@test "changelog_generate check: the cap is 700 characters, not bytes (base#2206)" {
  local _text
  printf -v _text '%700s' ''
  _check 'fix: a' "$(_section "${_text// /字}")"
  assert_success
  _check 'fix: a' "$(_section "${_text// /字}字")"
  assert_failure
  assert_output --partial '701 characters'
}

@test "changelog_generate check: a title without a type needs a Category line (base#2206)" {
  _check '修正 a' "$(_section '文字。')"
  assert_failure
  assert_output --partial "the title '修正 a' maps to no category"
  _check '修正 a' "$(_section $'Category: Fixed\n文字。')"
  assert_success
}

@test "changelog_generate check: a section and a changelog edit together fail, either alone passes (base#2206)" {
  local _files="${BATS_TEST_TMPDIR}/files"
  printf 'script/a.sh\ndoc/changelog/v1.0.md\n' > "${_files}"
  _check 'fix: a' "$(_section '文字。')" "${_files}"
  assert_failure
  assert_output --partial 'doc/changelog/v1.0.md'
  _check '修正 a' 'Closes #9' "${_files}"
  assert_success
  printf 'doc/changelog/CONVENTIONS.md\n' > "${_files}"
  _check 'fix: a' "$(_section '文字。')" "${_files}"
  assert_success
}

@test "changelog_generate: a wrong call prints the usage and exits 2 (base#2206)" {
  run "${GEN}"
  [[ "${status}" -eq 2 ]]
  run "${GEN}" bogus v1.0.0
  [[ "${status}" -eq 2 ]]
  run "${GEN}" check 'fix: a'
  [[ "${status}" -eq 2 ]]
  run "${GEN}" print 1.0
  assert_failure
}

@test "just release: changelog-generate writes and changelog-verify verifies (base#2206)" {
  local _box="${BATS_TEST_TMPDIR}/box"
  mkdir -p "${_box}/script/release"
  cp /source/script/release/justfile.release "${_box}/script/release/justfile.release"
  printf '#!/usr/bin/env bash\nprintf "<%%s>" "$@"\n' > "${_box}/script/release/changelog_generate.sh"
  chmod +x "${_box}/script/release/changelog_generate.sh"
  run --separate-stderr just --justfile "${_box}/script/release/justfile.release" changelog-generate v1.0.0 'a b'
  assert_success
  assert_output '<write><v1.0.0><a b>'
  run --separate-stderr just --justfile "${_box}/script/release/justfile.release" changelog-verify v1.0.0 HEAD
  assert_success
  assert_output '<verify><v1.0.0><HEAD>'
}

@test "changelog_generate check: only a real code fence hides the section (base#2206)" {
  local _body
  for _body in $'  ```\n## Changelog\n\n文字。\n  ```' $'~~~\n## Changelog\n\n文字。\n~~~' \
      $'````\n```\n## Changelog\n\n文字。\n````' $'~~~\n```\n## Changelog\n\n文字。\n~~~' \
      $'```\n``` x\n## Changelog\n\n文字。\n```'; do
    _check 'fix: a' "${_body}"
    [[ "${status}" -eq 1 && "${output}" == *'inside a code fence'* ]] \
      || fail "'${_body}' exited ${status}: ${output}"
  done
  _check 'fix: a' $'```a``` 是行內程式碼\n\n## Changelog\n\n文字。'
  assert_success
  assert_output --partial '- 文字。'
}

@test "changelog_generate check: stray markers, a mis-cased Category and the index are refused, #N is not (base#2206)" {
  _check 'fix: a' "$(_section '文字 --> 後面')"
  assert_failure
  assert_output --partial 'unpaired HTML comment'
  _check 'fix: a' "$(_section $'category: Removed\n文字。')"
  assert_failure
  assert_output --partial 'is not a category line'
  _check 'fix: a' "$(_section $'修正\n#2122 的問題。')"
  assert_success
  assert_output --partial '- 修正 #2122 的問題。'
  printf 'doc/changelog/CHANGELOG.md\n' > "${BATS_TEST_TMPDIR}/files"
  _check 'fix: a' "$(_section '文字。')" "${BATS_TEST_TMPDIR}/files"
  assert_failure
  assert_output --partial 'doc/changelog/CHANGELOG.md'
}

@test "changelog_generate: the previous tag is the nearest version on the first-parent line (base#2206)" {
  export GIT_AUTHOR_DATE='2030-01-01T00:00:00Z' GIT_COMMITTER_DATE='2030-01-01T00:00:00Z'
  git checkout -q -b topic
  git commit -q --allow-empty -m topic-1
  git commit -q --allow-empty -m topic-2
  git commit -q --allow-empty -m topic-3
  git tag v1.0.0-rc5
  git checkout -q main
  git merge -q --no-ff -m 'fix: merged (#2)' topic
  run "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output --partial 'PRs in v1.0.0-rc1..main'
  git tag v1.0.0-rc9
  run "${GEN}" print v1.0.0-rc10 main
  assert_success
  git commit -q --allow-empty -m 'fix: later (#3)'
  git tag v1
  run "${GEN}" print v1.0.0-rc10 main
  assert_failure
  assert_output --partial 'the previous tag v1 is not older'
}

@test "changelog_generate: a git log that fails is refused, not read as an empty range (base#2206)" {
  local _git
  _git="$(command -v git)"
  mkdir -p "${BATS_TEST_TMPDIR}/bin"
  printf '#!/usr/bin/env bash\n[[ "$1" == log ]] && exit 128\nexec %s "$@"\n' "${_git}" \
    > "${BATS_TEST_TMPDIR}/bin/git"
  chmod +x "${BATS_TEST_TMPDIR}/bin/git"
  run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" "${GEN}" print v1.0.0-rc2 main
  assert_failure
  assert_output --partial 'git could not read v1.0.0-rc1..main'
}

@test "changelog_generate: wrapping stops at 79 characters and never opens a list, heading, quote or table (base#2206)" {
  local LC_ALL=C _n _word _pad _line _plain
  for _word in '-' '+' '*' '#' '1.' '2)' '> x' '| x'; do
    for _n in 70 74 75 76 77 78; do
      printf -v _pad '%*s' "${_n}" ''
      _check 'fix: a' "$(_section "${_pad// /a} ${_word} 尾")"
      assert_success
      assert_output --partial "- ${_pad// /a}"
      ! grep -qE '^ +([-+*]|#+|[0-9]+[.)]|[>|].*)( |$)' <<< "${output}" \
        || fail "'${_word}' after ${_n} characters opens a line: ${output}"
    done
  done
  printf -v _pad '%40s' ''
  _check 'fix: a' "$(_section "${_pad// /字字字 }")"
  assert_success
  (( ${#lines[@]} > 2 )) || fail "not wrapped: ${output}"
  for _line in "${lines[@]:1}"; do
    _plain="${_line//[$'\x80'-$'\xbf']/}"
    (( ${#_plain} <= 79 )) || fail "${#_plain} characters: ${_line}"
  done
}

@test "changelog_generate write: headings inside a code fence are text, not structure (base#2206)" {
  _pr 2 'fix: two' "$(_section '產生的修正。')"
  _changelog v1.0 '## [Unreleased]' '' '```' '## [v1.0.0-rc2]' '```' '' \
    '## [v1.0.0-rc2] - 2026-02-02' '' '### Changed' '' '- 手寫：' '  ```' \
    '### Fixed' '  ```' ''
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run cat doc/changelog/v1.0.md
  assert_output '## [Unreleased]

```
## [v1.0.0-rc2]
```

## [v1.0.0-rc2] - 2026-02-02

### Changed

- 手寫：
  ```
### Fixed
  ```

### Fixed

- 產生的修正。 (#2)'
}

@test "changelog_generate write: entries go above the link definitions that end the file (base#2206)" {
  _pr 2 'fix: two' "$(_section '產生的修正。')"
  _changelog v1.0 '## [Unreleased]' '' '## [v1.0.0-rc2] - 2026-02-02' '' \
    '### Fixed' '' '- 手寫。' '' '[Unreleased]: https://example.invalid/a'
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run tail -n 6 doc/changelog/v1.0.md
  assert_output '### Fixed

- 手寫。
- 產生的修正。 (#2)

[Unreleased]: https://example.invalid/a'
}

@test "changelog_generate: write and verify fail on a bad range, a missing section and a bad version name (base#2206)" {
  cp doc/changelog/v1.0.md "${BATS_TEST_TMPDIR}/before"
  run "${GEN}" write v1.0.0-rc1 main
  assert_failure
  assert_output --partial 'is not older than v1.0.0-rc1'
  run diff "${BATS_TEST_TMPDIR}/before" doc/changelog/v1.0.md
  assert_success
  _pr 2 'fix: two' 'Closes #9'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial "no '## [v1.0.0-rc2]' section at HEAD"
  run "${GEN}" print 1.0 main
  assert_failure
  assert_output --partial "'1.0' is not a version tag"
  refute_output --partial 'REFUSING'
}

@test "changelog_generate verify: takes a full tag ref and runs from a subdirectory (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  _pr 5 'chore: release v1.0.0-rc2' 'release'
  git tag v1.0.0-rc2
  cd doc
  run "${GEN}" verify refs/tags/v1.0.0-rc2
  assert_success
  assert_output --partial 'v1.0.0-rc2: every one of the 1 PRs'
}

@test "changelog_generate: a PR that entered main inside another PR gets its entry or refuses the release (base#2206)" {
  _carry 3 2 'fix: inner' "$(_section $'內層的修正。\r')" 'feat: outer' 'Closes #9'
  _carry 5 4 'docs: inner, silent' 'Closes #9' 'feat: outer two' 'Closes #9'
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Fixed

- 內層的修正。 (#2)'
  [[ "${stderr}" == *'no changelog entry: 3'* && "${stderr}" == *'#4 docs: inner, silent'* ]] \
    || fail "${stderr}"
  _release v1.0.0-rc2 '### Fixed' '' '- 別的。 (#3)'
  _pr 6 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial '#2 fix: inner'
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  _pr 7 'docs: fix the section' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
}

@test "changelog_generate: PRs that entered inside others are listed once each, by number (base#2206)" {
  _carry 11 10 'fix: ten' "$(_section '十。')" 'feat: outer' 'Closes #9'
  _carry 12 9 'fix: nine' "$(_section '九。')" 'feat: outer two' 'Closes #9'
  cat "${MERGED}" "${MERGED}" > "${BATS_TEST_TMPDIR}/twice"
  mv "${BATS_TEST_TMPDIR}/twice" "${MERGED}"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Fixed

- 九。 (#9)
- 十。 (#10)'
}

@test "changelog_generate: a PR merged into an earlier or a later version is not in the range (base#2206)" {
  _carry 3 2 'fix: inner' "$(_section '這一版。')" 'feat: outer' 'Closes #9'
  git branch cut
  _carry 5 4 'fix: later' "$(_section '下一版。')" 'feat: outer two' 'Closes #9'
  run --separate-stderr "${GEN}" print v1.0.0-rc2 cut
  assert_success
  assert_output '### Fixed

- 這一版。 (#2)'
  git tag v1.0.0-rc2 cut
  run --separate-stderr "${GEN}" print v1.0.0-rc3 main
  assert_success
  assert_output '### Fixed

- 下一版。 (#4)'
}

@test "changelog_generate: without GitHub's whole list of merged PRs it refuses (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  _pr 3 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
  export GH_EXIT=1
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial 'cannot list the merged PRs'
  run "${GEN}" print v1.0.0-rc2 main
  assert_failure
  export GH_EXIT=0 GH_ONLY_EXTRA=1
  printf '99 %040d eA== eA==\n' 0 > "${MERGED}"
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial 'holds none of the PRs'
}

@test "changelog_generate: every way the list of merged PRs can fail refuses print, write and verify (base#2206)" {
  local _row _case _exit _rows _mode
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  _pr 3 'chore: release v1.0.0-rc2' 'release'
  cp doc/changelog/v1.0.md "${BATS_TEST_TMPDIR}/before"
  for _row in 'not logged in|4|' 'network down|1|' 'rate limit|1|{"message":"API rate limit exceeded"}' \
      'a later page fails|1|2 aa eA== eA==' 'no gh|127|' 'empty list|0|'; do
    IFS='|' read -r _case _exit _rows <<< "${_row}"
    export GH_EXIT="${_exit}" GH_ONLY_EXTRA=1
    [[ "${_exit}" == 1 && "${_rows}" == 2* ]] && export GH_ONLY_EXTRA=
    printf '%s' "${_rows:+${_rows}$'\n'}" > "${MERGED}"
    for _mode in print write verify; do
      run "${GEN}" "${_mode}" v1.0.0-rc2 main
      [[ "${status}" -eq 1 && "${output}" == *REFUSING* ]] \
        || fail "${_mode}, ${_case}: exited ${status}: ${output}"
    done
  done
  run diff "${BATS_TEST_TMPDIR}/before" doc/changelog/v1.0.md
  assert_success
}

@test "changelog_generate: an empty list refuses a range of unnumbered commits too (base#2206)" {
  git commit -q --allow-empty -m 'fix: direct push'
  export GH_ONLY_EXTRA=1
  run "${GEN}" print v1.0.0-rc2 main
  assert_failure
  assert_output --partial 'is empty'
}

@test "changelog_generate check: reads no list from GitHub (base#2206)" {
  export GH_EXIT=1
  _check 'fix: a' "$(_section '文字。')"
  assert_success
  assert_output --partial '- 文字。'
}

@test "changelog_generate: reads every page of closed PRs and keeps the merged ones (base#2206)" {
  local _head
  git checkout -q -b topic
  git commit -q --allow-empty -m 'inner work'
  _head="$(git rev-parse HEAD)"
  git checkout -q main
  git merge -q --no-ff -m 'feat: outer (#20)' topic
  export GH_PAGES="${BATS_TEST_TMPDIR}/pulls"
  printf '%s\n' '[{"number":7,"merged_at":"2026-01-01T00:00:00Z","head":{"sha":"HEAD_SHA"},"title":"fix: \"a\" b","body":"## Changelog\r\n\r\n一\r\n二"},
    {"number":8,"merged_at":null,"head":{"sha":"HEAD_SHA"},"title":"fix: closed","body":"## Changelog\n\n沒有合併。"}]' \
    '[{"number":9,"merged_at":"2026-01-01T00:00:00Z","head":{"sha":"HEAD_SHA"},"title":"docs: \"c\" d","body":null}]' \
    | sed "s/HEAD_SHA/${_head}/" > "${GH_PAGES}"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Fixed

- 一 二 (#7)'
  [[ "${stderr}" == *'no changelog entry: 2'*'#20 feat: outer'*'#9 docs: "c" d'* ]] || fail "${stderr}"
  [[ "${stderr}" != *'#8 '* ]] || fail "${stderr}"
}

@test "changelog_generate: a commit that names no PR is identified by its hash (base#2206)" {
  local _hash
  printf 'fix: direct push\n\n%s\n' "$(_section '沒有編號。')" > "${BATS_TEST_TMPDIR}/m"
  git commit -q --allow-empty -F "${BATS_TEST_TMPDIR}/m"
  _hash="$(git rev-parse HEAD)"
  _hash="${_hash:0:10}"
  git commit -q --allow-empty -m 'fix: silent push'
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output "### Fixed

- 沒有編號。 (${_hash})"
  [[ "${stderr}" == *'no changelog entry: 1'*' fix: silent push'* ]] || fail "${stderr}"
  _release v1.0.0-rc2 '### Fixed' '' '- 別的。 (#8)'
  _pr 2 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial "${_hash} fix: direct push"
  _release v1.0.0-rc2 '### Fixed' '' "- 補上。 (#8, ${_hash})"
  _pr 3 'docs: fix the section' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
}

@test "changelog_generate: a heading GitHub shows as Changelog fails the check and the release (base#2206)" {
  local _heading _number=1
  local -a _headings=(' ## Changelog' '   ## Changelog' $'\t## Changelog' '## Changelog ##' '## **Changelog**'
    '## `Changelog`' $'## Changelog\xc2\xa0' $'##\xc2\xa0Changelog' $'## Changelog　' $'﻿## Changelog'
    $'## ​Changelog' $'Changelog\n---' $'Changelog\n===' '**Changelog**' '__Changelog__' '**Changelog**:')
  for _heading in "${_headings[@]}"; do
    _check 'fix: a' "${_heading}"$'\n\n文字。'
    [[ "${status}" -eq 1 && "${output}" == *"write '## Changelog'"* ]] \
      || fail "'${_heading}' exited ${status}: ${output}"
    _number=$(( _number + 1 ))
    _pr "${_number}" "fix: ${_number}" "${_heading}"$'\n\n文字。'
  done
  _release v1.0.0-rc2 '### Fixed' '' '- 別的。 (#99)'
  _pr 98 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial "for these PRs: ${#_headings[@]}"
  for _heading in '## Changelog 的寫法' '更新 changelog' 'Changelog' '- **Changelog**' $'Changelog\n- 一'; do
    _check 'fix: a' "${_heading}"$'\n\n文字。'
    [[ "${status}" -eq 0 && "${output}" == *'adds no changelog entry'* ]] \
      || fail "'${_heading}' exited ${status}: ${output}"
  done
}

@test "changelog_generate: a Category line written another way is refused, not printed as text (base#2206)" {
  local _line
  for _line in 'Category：Removed' '**Category: Removed**' '**Category**: Removed' 'category : Removed'; do
    _check 'fix: a' "$(_section "${_line}"$'\n文字。')"
    [[ "${status}" -eq 1 && "${output}" == *'is not a category line'* ]] \
      || fail "'${_line}' exited ${status}: ${output}"
  done
  _check 'fix: a' "$(_section $'文字。\nCategory: Removed')"
  assert_failure
  assert_output --partial 'is not the first line'
}

@test "changelog_generate verify: an entry that is only a number does not count (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- (#2)'
  _pr 3 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial '#2 fix: two'
}

@test "changelog_generate verify: reads the changelog of the commit, not of the working tree (base#2206)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 別的。 (#8)'
  _pr 3 'chore: release v1.0.0-rc2' 'release'
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  _pr 4 'docs: fix the section' 'release'
  _release v1.0.0-rc2 '### Fixed' '' '- 別的。 (#8)'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
}

@test "changelog_generate write: keeps handwritten entries under a category outside the roster (base#2206)" {
  _pr 2 'fix: two' "$(_section '產生的。')"
  _release v1.0.0-rc2 '### 其他' '' '- 手寫。'
  run "${GEN}" write v1.0.0-rc2 main
  assert_success
  run sed -n '/rc2\] - /,/^## \[v1.0.0-rc1\]/p' doc/changelog/v1.0.md
  assert_output --partial '### 其他

- 手寫。'
  assert_output --partial '- 產生的。 (#2)'
}

@test "changelog_generate check: refuses a missing file list, and no output line opens a log command (base#2206)" {
  local _n _pad
  _check 'fix: a' "$(_section '文字。')" "${BATS_TEST_TMPDIR}/absent"
  assert_failure
  assert_output --partial 'cannot read'
  for _n in 60 68 72 74 76; do
    printf -v _pad '%*s' "${_n}" ''
    _check 'fix: a' "$(_section "${_pad// /a} ::error::x")"
    assert_success
    ! grep -qE '^[[:space:]]*::' <<< "${output}" || fail "after ${_n}: ${output}"
  done
}

@test "just release: changelog-generate and changelog-verify return the exit status of the script (base#3279)" {
  local _box="${BATS_TEST_TMPDIR}/box" _row
  mkdir -p "${_box}/script/release"
  cp /source/justfile "${_box}/justfile"
  cp /source/script/release/justfile.release "${_box}/script/release/justfile.release"
  printf '#!/usr/bin/env bash\nprintf "<%%s>" "$@"\nexit 3\n' > "${_box}/script/release/changelog_generate.sh"
  chmod +x "${_box}/script/release/changelog_generate.sh"
  for _row in 'changelog-generate|write' 'changelog-verify|verify'; do
    run --separate-stderr just --justfile "${_box}/justfile" --working-directory "${_box}" \
      release "${_row%|*}" v1.0.0 'a b'
    [[ "${status}" -eq 3 && "${output}" == "<${_row#*|}><v1.0.0><a b>" ]] \
      || fail "${_row%|*} exited ${status}: ${output} ${stderr}"
  done
}

@test "changelog_generate verify: refuses a clone without the whole history or the previous tag (base#3279)" {
  _pr 2 'fix: two' "$(_section '一。')"
  _release v1.0.0-rc2 '### Fixed' '' '- 一。 (#2)'
  _pr 3 'chore: release v1.0.0-rc2' 'release'
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_success
  git clone -q --depth 2 "file://${REPO}" "${BATS_TEST_TMPDIR}/shallow"
  cd "${BATS_TEST_TMPDIR}/shallow"
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial 'the clone is shallow'
  git clone -q --no-tags "file://${REPO}" "${BATS_TEST_TMPDIR}/untagged"
  cd "${BATS_TEST_TMPDIR}/untagged"
  run "${GEN}" verify v1.0.0-rc2 HEAD
  assert_failure
  assert_output --partial 'no version tag is reachable'
}

@test "changelog_generate print: names each PR that needs an entry written by hand and says why (base#3279)" {
  local _text
  printf -v _text '%701s' ''
  _pr 2 '修正 x' "$(_section '沒有類型。')"
  _pr 3 'fix: long' "$(_section "${_text// /字}")"
  _pr 4 'fix: kept' "$(_section '有條目。')"
  run --separate-stderr "${GEN}" print v1.0.0-rc2 main
  assert_success
  assert_output '### Fixed

- 有條目。 (#4)'
  [[ "${stderr}" == *'needs an entry written by hand: 2'* ]] || fail "${stderr}"
  grep -qE '#2 修正 x .*maps to no category' <<< "${stderr}" || fail "${stderr}"
  grep -qE '#3 fix: long .*701 characters' <<< "${stderr}" || fail "${stderr}"
}
