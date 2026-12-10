# Unit Tests

> Part of the `just test` self-test suite — in CI, the `coverage` matrix and
> the `bats-fragile` job run it. See [TEST.md](TEST.md) for the index across
> all test levels and types.

## The setup.sh-derived unit specs

The setup.sh decomposition (ADR-00000014) split one god-source into
subsystem libs; these specs mirror those libs per ADR-00000015 (test
files mirror source — one lib maps to one `<name>_spec.bats`, a lib with
multiple sub-unit specs gets a `<name>/` folder, source is never split
for tests). They share one `setup_spec_helper.bash` (common `setup()` /
`teardown()`); behaviour and total test count are unchanged across the
re-split. P1a (refs #758) relocated the compose / stage / setup_cmd
specs; P1b (closes #758) split the remaining `setup_spec.bats` /
`setup_emit_spec.bats` god-files into one spec per leaf lib (`resolve` /
`drift` / `setup_detect` / `setup_conf` / `env_emit`), slimming
`setup_spec.bats` to the orchestrator (`main` dispatch, `usage`,
`_setup_msg`, the `apply` pipeline integration tests) and retiring
`setup_emit_spec.bats`. P1b also returned the remaining isolated unit
tests to their owning lib's spec: the `_parse_ini_section` /
`_ini_tokenize` INI-parser tests to `conf_accessor_spec.bats`
(`lib/conf.sh`), `_setup_known_section` to `setup_cmd_spec.bats`
(`lib/setup_cmd.sh`), and the `_setup_ssh_x11_cookie` helper tests to
`setup_detect_spec.bats` (`lib/setup_detect.sh`).
