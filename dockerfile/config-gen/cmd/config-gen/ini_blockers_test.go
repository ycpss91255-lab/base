package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

// `config-gen ini blockers <legacy> <root> <template>` over the s25_blockers_*
// corpus prints exactly the bytes the shell's `_setup_conf_merge_blockers`
// printed, captured into golden/s25/blockers.golden (`a\nd\n`: b is equal in
// root and legacy, c is equal in root and template), exit 0, stderr empty
// (base#1761).
//
// why: the golden is the shell oracle's own output, so a byte difference here
// means the Go port no longer matches the shell it replaces.
func TestIniBlockersPrintsTheShellGolden(t *testing.T) {
	legacy := testcorpus.Glob(t, "corpus/s25/s25_blockers_legacy.ini")[0]
	root := testcorpus.Glob(t, "corpus/s25/s25_blockers_root.ini")[0]
	tmpl := testcorpus.Glob(t, "corpus/s25/s25_blockers_tmpl.ini")[0]
	golden := testcorpus.Glob(t, "golden/s25/blockers.golden")[0]
	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatalf("read %s: %v", golden, err)
	}
	rc, stdout, stderr := cli(t, "ini", "blockers", legacy, root, tmpl)
	if rc != 0 {
		t.Fatalf("config-gen ini blockers exited %d, want 0 (stderr %q)", rc, stderr)
	}
	if !bytes.Equal(stdout, want) {
		t.Fatalf("config-gen ini blockers stdout = %q, want the shell golden %q", stdout, want)
	}
	if len(stderr) != 0 {
		t.Fatalf("config-gen ini blockers stderr = %q, want empty", stderr)
	}
}

// Worked literals from the issue (base#1761), each taken from running the
// shell `_conf_load_layers` + `_setup_conf_merge_blockers` on the same three
// files. An empty content string means an empty file; the sentinel `absent`
// means a path that does not exist.
//
// why: these pin the edge rules (header-only sections, entry order and
// duplicates, reopened sections, output order, partial template, trimming,
// missing files) that the single corpus golden does not reach.
func TestIniBlockersWorkedLiterals(t *testing.T) {
	const absent = "\x00absent"
	for _, tc := range []struct {
		name               string
		legacy, root, tmpl string
		want               string
	}{
		{"header_only_root_is_no_definition", "[a]\nx=1\n", "[a]\n[b]\n", "", ""},
		{"entry_order_differs", "[a]\nx=1\nx=2\n", "[a]\nx=2\nx=1\n", "", "a\n"},
		{"duplicate_entry_differs", "[a]\nx=1\nx=1\n", "[a]\nx=1\n", "", "a\n"},
		{"reopened_section_is_concatenated", "[a]\nx=1\n[b]\ny=1\n[a]\nz=1\n", "[a]\nx=1\nz=1\n[b]\ny=1\n", "", ""},
		{"legacy_sections_first_then_root_only", "[z]\nx=1\n", "[a]\nx=2\n[z]\nx=3\n", "", "z\na\n"},
		{"partial_template_still_blocks", "[a]\nx=1\n", "[a]\nx=2\n", "[a]\nx=2\ny=3\n", "a\n"},
		{"root_equals_template_is_not_blocker", "[a]\nx=1\n", "[a]\nx=2\n", "[a]\nx=2\n", ""},
		{"whitespace_is_trimmed", "[a]\nx = 1\n", "[a]\n x=1 \n", "", ""},
		{"keys_before_first_header_dropped", "", "k=1\n[a]\nx=1\n", "", "a\n"},
		{"missing_legacy_and_template_are_empty", absent, "[a]\nx=2\n", absent, "a\n"},
		{"all_missing_is_empty_success", absent, absent, absent, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			path := func(name, content string) string {
				p := filepath.Join(dir, name)
				if content == absent {
					return p
				}
				if err := os.WriteFile(p, []byte(content), 0o644); err != nil {
					t.Fatalf("write %s: %v", p, err)
				}
				return p
			}
			rc, stdout, stderr := cli(t, "ini", "blockers",
				path("legacy.ini", tc.legacy), path("root.ini", tc.root), path("tmpl.ini", tc.tmpl))
			if rc != 0 {
				t.Fatalf("config-gen ini blockers exited %d, want 0 (stderr %q)", rc, stderr)
			}
			if string(stdout) != tc.want {
				t.Fatalf("config-gen ini blockers stdout = %q, want %q", stdout, tc.want)
			}
			if len(stderr) != 0 {
				t.Fatalf("config-gen ini blockers stderr = %q, want empty", stderr)
			}
		})
	}
}

// A wrong argv for `ini blockers` -- fewer or more than three files -- exits
// 2 with nothing on stdout and exactly one config_gen_usage_invalid frame,
// and the usage text now lists `ini blockers <legacy> <root> <template>`
// (base#1761). The existing TestIniWrongArgvIsOneUsageFrame still covers the
// other wrong argvs.
//
// why: the usage text is what a caller sees on a typo, so the new
// subcommand has to be listed there and refuse a wrong file count the same
// way `ini tokens` does.
func TestIniBlockersWrongArgvIsOneUsageFrame(t *testing.T) {
	src := testcorpus.Glob(t, "corpus/s25/s25_comments.ini")[0]
	for _, tc := range []struct {
		name string
		args []string
	}{
		{"no_file", []string{"ini", "blockers"}},
		{"two_files", []string{"ini", "blockers", src, src}},
		{"four_files", []string{"ini", "blockers", src, src, src, src}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rc, stdout, stderr := cli(t, tc.args...)
			if rc != 2 {
				t.Fatalf("config-gen %q exited %d, want 2 (stderr %q)", tc.args, rc, stderr)
			}
			if len(stdout) != 0 {
				t.Fatalf("config-gen %q stdout = %q, want empty", tc.args, stdout)
			}
			refusal(t, stderr, "config_gen_usage_invalid", "")
			if !strings.Contains(string(stderr), "ini blockers <legacy> <root> <template>") {
				t.Fatalf("usage text lacks the blockers entry (stderr %q)", stderr)
			}
		})
	}
}
