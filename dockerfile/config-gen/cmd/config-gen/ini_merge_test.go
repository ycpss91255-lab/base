package main

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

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

func TestIniMergeHeaderOnlySectionTakesNoOwnership(t *testing.T) {
	p := layers(t, "[a]\nx = 1\n[b]\nz = 3\n", "[a]\n[c]\n")
	mergeWant(t, "section\ta\nsection\tb\nsection\tc\nentry\ta\tx\t1\nentry\tb\tz\t3\n", p...)

	single := layers(t, "[a]\n[c]\n")
	mergeWant(t, "section\ta\nsection\tc\n", single...)
}

func TestIniMergeKeepsRepeatsWithinALayer(t *testing.T) {
	p := layers(t,
		"[a]\nx = 1\nx = 2\n[b]\nk = 1\n[a]\ny = 3\n",
		"[b]\nk = 9\n[b]\nj = 8\n")
	mergeWant(t, "section\ta\nsection\tb\n"+
		"entry\ta\tx\t1\nentry\ta\tx\t2\nentry\ta\ty\t3\n"+
		"entry\tb\tk\t9\nentry\tb\tj\t8\n", p...)
}

func TestIniMergeDropsKeysBeforeTheFirstHeader(t *testing.T) {
	p := layers(t, "stray = 1\n[a]\nx = 1\n", "stray = 2\n[b]\n")
	mergeWant(t, "section\ta\nsection\tb\nentry\ta\tx\t1\n", p...)
}

func TestIniMergeAbsentLayersAndEmptyChain(t *testing.T) {
	p := layers(t, "[a]\nx = 1\n[b]\nz = 3\n", "[a]\n[c]\n")
	absent := filepath.Join(t.TempDir(), "absent.ini")
	mergeWant(t, "section\ta\nsection\tb\nsection\tc\nentry\ta\tx\t1\nentry\tb\tz\t3\n",
		p[0], absent, p[1])

	mergeWant(t, "", absent, filepath.Join(t.TempDir(), "absent2.ini"))
	mergeWant(t, "")
}

func TestIniMergeThreeLayersKeepTheBaseSectionOrder(t *testing.T) {
	p := layers(t,
		"[a]\nx = 1\n[b]\ny = 1\n",
		"[b]\ny = 2\n[a]\n",
		"[c]\nz = 3\n[a]\nx = 3\n")
	mergeWant(t, "section\ta\nsection\tb\nsection\tc\n"+
		"entry\ta\tx\t3\nentry\tb\ty\t2\nentry\tc\tz\t3\n", p...)
}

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
