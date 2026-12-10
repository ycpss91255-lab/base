package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

// `config-gen ini merge <file>...` prints the section-replace merge of an
// INI layer chain (lowest priority first) in the `ini tokens` format, with
// exit 0 and nothing on stderr: the bytes the shell's `_conf_load_layers`
// INI branch leaves in its handle (base#1760).

// mergeWant runs `ini merge` and fails unless it exits 0 with want on
// stdout and nothing on stderr.
func mergeWant(t *testing.T, want string, files ...string) {
	t.Helper()
	rc, stdout, stderr := cli(t, append([]string{"ini", "merge"}, files...)...)
	if rc != 0 {
		t.Fatalf("config-gen ini merge exited %d, want 0 (stderr %q)", rc, stderr)
	}
	if string(stdout) != want {
		t.Fatalf("config-gen ini merge stdout = %q, want %q", stdout, want)
	}
	if len(stderr) != 0 {
		t.Fatalf("config-gen ini merge stderr = %q, want empty", stderr)
	}
}

// layers writes each body to its own file under one temp dir, in order, and
// returns the paths.
func layers(t *testing.T, bodies ...string) []string {
	t.Helper()
	dir := t.TempDir()
	var paths []string
	for i, body := range bodies {
		p := filepath.Join(dir, string(rune('a'+i))+".ini")
		if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		paths = append(paths, p)
	}
	return paths
}

// Acceptance 1 and 2: the owner of a section is the highest layer that has
// an entry in it, and sections keep the chain's first-appearance order.
// The want bytes are the golden captured from the shell.
func TestIniMergeOwnerRuleMatchesTheShellGolden(t *testing.T) {
	base := testcorpus.Glob(t, "corpus/s25/s25_layer_base.ini")[0]
	over := testcorpus.Glob(t, "corpus/s25/s25_layer_over.ini")[0]
	absent := filepath.Join(filepath.Dir(base), "s25_layer_absent.ini")
	golden := testcorpus.Glob(t, "golden/s25/layers.base_over.golden")[0]
	want, err := os.ReadFile(golden)
	if err != nil {
		t.Fatalf("read %s: %v", golden, err)
	}
	rc, stdout, stderr := cli(t, "ini", "merge", base, over, absent)
	if rc != 0 {
		t.Fatalf("config-gen ini merge exited %d, want 0 (stderr %q)", rc, stderr)
	}
	if !bytes.Equal(stdout, want) {
		t.Fatalf("config-gen ini merge stdout = %q, want the shell golden %q", stdout, want)
	}
	if len(stderr) != 0 {
		t.Fatalf("config-gen ini merge stderr = %q, want empty", stderr)
	}
}

// Acceptance 3: a header with no entry exists but neither contributes nor
// takes ownership from a lower layer.
func TestIniMergeHeaderOnlySectionTakesNoOwnership(t *testing.T) {
	p := layers(t, "[a]\nx = 1\n[b]\nz = 3\n", "[a]\n[c]\n")
	mergeWant(t, "section\ta\nsection\tb\nsection\tc\nentry\ta\tx\t1\nentry\tb\tz\t3\n", p...)

	single := layers(t, "[a]\n[c]\n")
	mergeWant(t, "section\ta\nsection\tc\n", single...)
}

// Acceptance 4: repeated keys and repeated headers inside one layer are
// all kept, in file order.
func TestIniMergeKeepsRepeatsWithinALayer(t *testing.T) {
	p := layers(t,
		"[a]\nx = 1\nx = 2\n[b]\nk = 1\n[a]\ny = 3\n",
		"[b]\nk = 9\n[b]\nj = 8\n")
	mergeWant(t, "section\ta\nsection\tb\n"+
		"entry\ta\tx\t1\nentry\ta\tx\t2\nentry\ta\ty\t3\n"+
		"entry\tb\tk\t9\nentry\tb\tj\t8\n", p...)
}

// Acceptance 5: key = value lines before the first header are dropped and
// neither create a section nor affect ownership.
func TestIniMergeDropsKeysBeforeTheFirstHeader(t *testing.T) {
	p := layers(t, "stray = 1\n[a]\nx = 1\n", "stray = 2\n[b]\n")
	mergeWant(t, "section\ta\nsection\tb\nentry\ta\tx\t1\n", p...)
}

// Acceptance 6: an absent path contributes nothing; a chain with no
// existing file, or no file argument at all, prints nothing and exits 0.
func TestIniMergeAbsentLayersAndEmptyChain(t *testing.T) {
	p := layers(t, "[a]\nx = 1\n[b]\nz = 3\n", "[a]\n[c]\n")
	absent := filepath.Join(t.TempDir(), "absent.ini")
	mergeWant(t, "section\ta\nsection\tb\nsection\tc\nentry\ta\tx\t1\nentry\tb\tz\t3\n",
		p[0], absent, p[1])

	mergeWant(t, "", absent, filepath.Join(t.TempDir(), "absent2.ini"))
	mergeWant(t, "")
}

// Acceptance 7: a misspelt subcommand is one usage frame, and the usage
// text now covers all three ini subcommands.
func TestIniMisspeltSubcommandUsageCoversMerge(t *testing.T) {
	rc, stdout, stderr := cli(t, "ini", "mrege", "a.ini")
	if rc != 2 {
		t.Fatalf("config-gen ini mrege exited %d, want 2 (stderr %q)", rc, stderr)
	}
	if len(stdout) != 0 {
		t.Fatalf("config-gen ini mrege stdout = %q, want empty", stdout)
	}
	refusal(t, stderr, "config_gen_usage_invalid", "")
	for _, usage := range []string{
		"ini tokens <file>",
		"ini dump-section <file> <section>",
		"ini merge <file>...",
	} {
		if !bytes.Contains(stderr, []byte(usage)) {
			t.Fatalf("config-gen ini mrege stderr = %q, want usage text containing %q", stderr, usage)
		}
	}
}
