#!/usr/bin/env bash
set -euo pipefail

out="${1:?usage: large_tables.sh <testdata-dir>}"

{
  printf '# large_tables: base#1469 output-failure fixture, generated.\n'
  for ((g = 0; g < 200; g++)); do
    for ((m = 0; m < 10; m++)); do
      printf '[group_%04d.member_with_a_longer_name_%02d]\nvalue = %d\n' "${g}" "${m}" "$((g * 10 + m))"
    done
  done
} > "${out}/corpus/s1/large_tables.toml"

for ((g = 0; g < 200; g++)); do
  printf 'group_%04d\n' "${g}"
  for ((m = 0; m < 10; m++)); do
    printf 'group_%04d.member_with_a_longer_name_%02d\n' "${g}" "${m}"
  done
done > "${out}/golden/s1/large_tables.golden"
