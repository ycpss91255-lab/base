package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func readCorpus(t *testing.T, pattern string) []byte {
	t.Helper()
	paths := testcorpus.Glob(t, pattern)
	if len(paths) != 1 {
		t.Fatalf("pattern %q matched %d files, want 1: %q", pattern, len(paths), paths)
	}
	b, err := os.ReadFile(paths[0])
	if err != nil {
		t.Fatalf("read %s: %v", paths[0], err)
	}
	return b
}

type pruneGolden struct {
	mode os.FileMode
	file string
}

func readPruneGolden(t *testing.T, name string) pruneGolden {
	t.Helper()
	raw := string(readCorpus(t, "golden/s82/"+name+".golden"))
	head, rest, ok := strings.Cut(raw, "--- file\n")
	if !ok {
		t.Fatalf("golden %s has no `--- file` line", name)
	}
	file, _, ok := strings.Cut(rest, "--- stdout\n")
	if !ok {
		t.Fatalf("golden %s has no `--- stdout` line", name)
	}
	var g pruneGolden
	g.file = file
	if first, _, _ := strings.Cut(head, "\n"); first != "rc=0" {
		t.Fatalf("golden %s first line = %q, want exactly `rc=0`", name, first)
	}
	for _, line := range strings.Split(head, "\n") {
		if v, ok := strings.CutPrefix(line, "mode="); ok && v != "absent" {
			m, err := strconv.ParseUint(v, 8, 32)
			if err != nil {
				t.Fatalf("golden %s mode %q: %v", name, v, err)
			}
			g.mode = os.FileMode(m)
		}
	}
	return g
}

func stage(t *testing.T, name string, mode os.FileMode) string {
	t.Helper()
	p := filepath.Join(t.TempDir(), ".gitignore")
	if err := os.WriteFile(p, readCorpus(t, "corpus/s82/"+name+".gitignore"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(p, mode); err != nil {
		t.Fatal(err)
	}
	return p
}

func checkMode(t *testing.T, path string, g pruneGolden) {
	t.Helper()
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != g.file {
		t.Errorf("file = %q, want the shell golden %q", got, g.file)
	}
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != g.mode {
		t.Errorf("mode = %o, want %o", st.Mode().Perm(), g.mode)
	}
}

func TestPruneBelowMarkerKeepsMode(t *testing.T) {
	g := readPruneGolden(t, "s82_prune_below")
	p := stage(t, "s82_prune_below", g.mode)
	old := syscall.Umask(0o077)
	defer syscall.Umask(old)
	if err := Prune(p, []string{"old1", "old2"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	checkMode(t, p, g)
	want := "old1\nkeep\n# managed by template (do not remove)\nx\n"
	if g.file != want {
		t.Fatalf("golden = %q, want the literal %q", g.file, want)
	}
}

func TestPruneNoMarkerUnchanged(t *testing.T) {
	g := readPruneGolden(t, "s82_prune_no_marker")
	p := stage(t, "s82_prune_no_marker", g.mode)
	if err := Prune(p, []string{"old1", "old2"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	checkMode(t, p, g)
	want := "old1\nx\nold2\ny\n"
	if g.file != want {
		t.Fatalf("golden = %q, want the literal %q", g.file, want)
	}
}

func TestPruneEmptyListUnchanged(t *testing.T) {
	g := readPruneGolden(t, "s82_prune_empty_list")
	p := stage(t, "s82_prune_empty_list", g.mode)
	if err := Prune(p, nil); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	checkMode(t, p, g)
}

func TestPruneAbsentFileNotCreated(t *testing.T) {
	_ = readPruneGolden(t, "s82_prune_absent")
	p := filepath.Join(t.TempDir(), ".gitignore")
	if err := Prune(p, []string{"old1", "old2"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	if _, err := os.Stat(p); !os.IsNotExist(err) {
		t.Errorf("Stat = %v, want not-exist: Prune must not create the file", err)
	}
}

func TestPruneMarkerIsLinePrefix(t *testing.T) {
	p := filepath.Join(t.TempDir(), ".gitignore")
	in := "old1\n# managed by template v2\nold1\nkeep\n"
	if err := os.WriteFile(p, []byte(in), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := Prune(p, []string{"old1"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	got, _ := os.ReadFile(p)
	if want := "old1\n# managed by template v2\nkeep\n"; string(got) != want {
		t.Errorf("file = %q, want %q", got, want)
	}
}

func TestPruneStatErrorReturned(t *testing.T) {
	dir := t.TempDir()
	f := filepath.Join(dir, "file")
	if err := os.WriteFile(f, []byte("x\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := Prune(filepath.Join(f, ".gitignore"), []string{"old1"}); err == nil {
		t.Error("Prune = nil, want the stat error")
	}
}

func TestPruneReadErrorReturned(t *testing.T) {
	if err := Prune(t.TempDir(), []string{"old1"}); err == nil {
		t.Error("Prune = nil, want the read error")
	}
}

func pruneInput(t *testing.T) (string, string) {
	t.Helper()
	p := filepath.Join(t.TempDir(), ".gitignore")
	in := "# managed by template\nold1\nkeep\n"
	if err := os.WriteFile(p, []byte(in), 0o644); err != nil {
		t.Fatal(err)
	}
	return p, in
}

func leftovers(t *testing.T, dir string) []string {
	t.Helper()
	ents, err := os.ReadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, e := range ents {
		if e.Name() != ".gitignore" {
			out = append(out, e.Name())
		}
	}
	return out
}

func TestPruneStepErrorsKeepFile(t *testing.T) {
	boom := errors.New("boom")
	cases := []struct {
		name string
		set  func() func()
	}{
		{"create", func() func() {
			old := createTemp
			createTemp = func(string, string) (*os.File, error) { return nil, boom }
			return func() { createTemp = old }
		}},
		{"write", func() func() {
			old := createTemp
			createTemp = func(d, p string) (*os.File, error) {
				f, err := os.CreateTemp(d, p)
				if err == nil {
					_ = f.Close()
				}
				return f, err
			}
			return func() { createTemp = old }
		}},
		{"chmod", func() func() {
			old := chmod
			chmod = func(string, os.FileMode) error { return boom }
			return func() { chmod = old }
		}},
		{"rename", func() func() {
			old := rename
			rename = func(string, string) error { return boom }
			return func() { rename = old }
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			p, in := pruneInput(t)
			defer c.set()()
			if err := Prune(p, []string{"old1"}); err == nil {
				t.Error("Prune = nil, want the step error")
			}
			if got, _ := os.ReadFile(p); string(got) != in {
				t.Errorf("file = %q, want unchanged %q", got, in)
			}
			if l := leftovers(t, filepath.Dir(p)); len(l) != 0 {
				t.Errorf("temp files left behind: %v", l)
			}
		})
	}
}
