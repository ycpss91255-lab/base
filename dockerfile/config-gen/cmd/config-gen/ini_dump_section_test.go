package main

import (
	"bytes"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func TestIniDumpSectionPrintsTheShellGolden(t *testing.T) {
	goldens := testcorpus.Glob(t, "golden/s25/*.dump.*.golden")
	if len(goldens) != 11 {
		t.Fatalf("found %d dump goldens, want 11", len(goldens))
	}
	for _, golden := range goldens {
		name := strings.TrimSuffix(filepath.Base(golden), ".golden")
		stem, enc, _ := strings.Cut(name, ".dump.")
		section, err := url.PathUnescape(enc)
		if err != nil {
			t.Fatalf("decode section of %s: %v", golden, err)
		}
		t.Run(name, func(t *testing.T) {
			src := testcorpus.Glob(t, "corpus/s25/"+stem+".ini")[0]
			want, err := os.ReadFile(golden)
			if err != nil {
				t.Fatalf("read %s: %v", golden, err)
			}
			rc, stdout, stderr := cli(t, "ini", "dump-section", src, section)
			if rc != 0 {
				t.Fatalf("config-gen ini dump-section exited %d, want 0 (stderr %q)", rc, stderr)
			}
			if !bytes.Equal(stdout, want) {
				t.Fatalf("config-gen ini dump-section stdout = %q, want the shell golden %q", stdout, want)
			}
			if len(stderr) != 0 {
				t.Fatalf("config-gen ini dump-section stderr = %q, want empty", stderr)
			}
		})
	}
}

func TestIniDumpSectionWorkedLiterals(t *testing.T) {
	for _, tc := range []struct {
		stem, section, want string
	}{
		{"s25_comments", "image", "base = example:tag\n"},
		{"s25_empty_values", "deploy", "name = x\n"},
		{"s25_repeated_sections", "a", "x = 1\nz = 3\n"},
		{"s25_repeated_keys", "a", "k = 1\nk = 2\n"},
		{"s25_equals_in_value", "environment", "env_1 = TOKEN=abc=def\nenv_2 = a = b\n"},
		{"s25_no_trailing_newline", "build", "target = last\n"},
	} {
		t.Run(tc.stem, func(t *testing.T) {
			src := testcorpus.Glob(t, "corpus/s25/"+tc.stem+".ini")[0]
			rc, stdout, stderr := cli(t, "ini", "dump-section", src, tc.section)
			if rc != 0 {
				t.Fatalf("config-gen ini dump-section exited %d, want 0 (stderr %q)", rc, stderr)
			}
			if string(stdout) != tc.want {
				t.Fatalf("config-gen ini dump-section stdout = %q, want %q", stdout, tc.want)
			}
		})
	}
}

func TestIniDumpSectionLineRules(t *testing.T) {
	for _, tc := range []struct {
		name, body, section, want string
	}{
		{"exact_header_only", "[a ]\nx = 1\n[ a]\ny = 2\n[a]\nz = 3\n", "a", "z = 3\n"},
		{"padded_header_does_not_open", " [a]\nx = 1\n[a] \ny = 2\n[a]\nz = 3\n", "a", "z = 3\n"},
		{"indented_header_does_not_close", "[a]\nx = 1\n [b]\ny = 2\n", "a", "x = 1\n [b]\ny = 2\n"},
		{"incomplete_header_closes", "[a]\nx = 1\n[b\ny = 2\n[a]\nz = 3\n", "a", "x = 1\nz = 3\n"},
		{"comments_and_blanks", "[a]\n# c\n   # d\n\n   \nx = 1\n", "a", "x = 1\n"},
		{"empty_values", "[a]\nk =\nk2 =   \nk3 = v\n", "a", "k3 = v\n"},
		{"hash_in_key_is_kept", "[a]\nx#y =\n", "a", "x#y =\n"},
		{"bare_equals_is_hidden", "[a]\n =\n", "a", ""},
		{"indentation_kept", "[a]\n  v = 1\n", "a", "  v = 1\n"},
		{"lone_equals_is_kept", "[a]\n=\n", "a", "=\n"},
		{"equals_in_value_then_empty_is_kept", "[a]\nk=v=\n", "a", "k=v=\n"},
		{"crlf_empty_value_is_hidden", "[a]\nk =\r\nj = 1\r\n", "a", "j = 1\r\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			src := filepath.Join(t.TempDir(), "in.ini")
			if err := os.WriteFile(src, []byte(tc.body), 0o600); err != nil {
				t.Fatal(err)
			}
			rc, stdout, stderr := cli(t, "ini", "dump-section", src, tc.section)
			if rc != 0 {
				t.Fatalf("config-gen ini dump-section exited %d, want 0 (stderr %q)", rc, stderr)
			}
			if string(stdout) != tc.want {
				t.Fatalf("config-gen ini dump-section stdout = %q, want %q", stdout, tc.want)
			}
		})
	}
}

func TestIniDumpSectionMissingIsEmptySuccess(t *testing.T) {
	src := testcorpus.Glob(t, "corpus/s25/s25_comments.ini")[0]
	for _, tc := range []struct {
		name string
		args []string
	}{
		{"missing_file", []string{"ini", "dump-section", filepath.Join(t.TempDir(), "absent.ini"), "image"}},
		{"missing_section", []string{"ini", "dump-section", src, "no_such_section"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rc, stdout, stderr := cli(t, tc.args...)
			if rc != 0 {
				t.Fatalf("config-gen %q exited %d, want 0 (stderr %q)", tc.args, rc, stderr)
			}
			if len(stdout) != 0 {
				t.Fatalf("config-gen %q stdout = %q, want empty", tc.args, stdout)
			}
			if len(stderr) != 0 {
				t.Fatalf("config-gen %q stderr = %q, want empty", tc.args, stderr)
			}
		})
	}
}

func TestIniDumpSectionWrongArgvIsOneUsageFrame(t *testing.T) {
	src := testcorpus.Glob(t, "corpus/s25/s25_comments.ini")[0]
	for _, tc := range []struct {
		name string
		args []string
	}{
		{"no_section", []string{"ini", "dump-section", src}},
		{"extra_arg", []string{"ini", "dump-section", src, "image", "extra"}},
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
			for _, usage := range []string{"ini tokens <file>", "ini dump-section <file> <section>"} {
				if !bytes.Contains(stderr, []byte(usage)) {
					t.Fatalf("config-gen %q stderr = %q, want usage text containing %q", tc.args, stderr, usage)
				}
			}
		})
	}
}
