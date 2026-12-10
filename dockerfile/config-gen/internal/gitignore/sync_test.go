package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func writeBody(t *testing.T, body string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), ".gitignore")
	if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	return path
}

func checkBody(t *testing.T, path, want string) {
	t.Helper()
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != want {
		t.Errorf("file = %q, want %q", got, want)
	}
}

func TestSyncMatchesShellGolden(t *testing.T) {
	cases := []struct{ golden, input string }{
		{"s82_sync_absent", ""},
		{"s82_sync_complete", "s82_sync_complete"},
		{"s82_sync_lone_newline", "s82_sync_lone_newline"},
		{"s82_sync_missing_one", "s82_sync_missing_one"},
		{"s82_sync_mode", "s82_sync_missing_one"},
		{"s82_sync_no_newline", "s82_sync_no_newline"},
	}
	old := syscall.Umask(0o022)
	defer syscall.Umask(old)
	for _, c := range cases {
		t.Run(c.golden, func(t *testing.T) {
			g := readPruneGolden(t, c.golden)
			path := filepath.Join(t.TempDir(), ".gitignore")
			if c.input != "" {
				path = stage(t, c.input, g.mode)
			}
			for _, round := range []string{"first", "second"} {
				if err := Sync(path, Canonical(), nil); err != nil {
					t.Fatalf("%s Sync = %v, want nil", round, err)
				}
				checkMode(t, path, g)
			}
		})
	}
}

func TestSyncBodies(t *testing.T) {
	const marker = "# managed by template (do not remove)\n"
	cases := []struct{ name, in, want string }{
		{"empty file gets no blank line", "", marker + "e1\ne2\n"},
		{"marker with other text is not repeated", "# managed by template: x\ne1\n", "# managed by template: x\ne1\ne2\n"},
		{"marker text inside a line is not a marker", "x # managed by template\ne1\n", "x # managed by template\ne1\n" + marker + "e2\n"},
		{"a match is the whole line", "e1/\n e2\n", "e1/\n e2\n" + marker + "e1\ne2\n"},
		{"an unterminated last line counts as present", "e1\ne2", "e1\ne2"},
		{"a retired entry is pruned although nothing is missing", marker + "gone\ne1\ne2\n", marker + "e1\ne2\n"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			path := writeBody(t, c.in)
			if err := Sync(path, []string{"e1", "e2"}, []string{"gone"}); err != nil {
				t.Fatalf("Sync = %v, want nil", err)
			}
			checkBody(t, path, c.want)
		})
	}
}

func TestSyncPruneFailureStopsTheSync(t *testing.T) {
	old := chmod
	chmod = func(string, os.FileMode) error { return errors.New("denied") }
	t.Cleanup(func() { chmod = old })
	const body = "# managed by template\ngone\n"
	path := writeBody(t, body)
	err := Sync(path, []string{"e1"}, []string{"gone"})
	var me *ModeError
	if !errors.As(err, &me) {
		t.Errorf("Sync = %v, want the *ModeError of Prune", err)
	}
	checkBody(t, path, body)
}

func TestSyncGoesOnWhenPruneIsSkipped(t *testing.T) {
	old := createTemp
	createTemp = func(string, string) (*os.File, error) { return nil, errors.New("denied") }
	t.Cleanup(func() { createTemp = old })
	for _, c := range []struct{ name, in, want string }{
		{"entry missing", "# managed by template\ngone\n", "# managed by template\ngone\ne1\n"},
		{"nothing missing", "# managed by template\ngone\ne1\n", "# managed by template\ngone\ne1\n"},
	} {
		t.Run(c.name, func(t *testing.T) {
			path := writeBody(t, c.in)
			if err := Sync(path, []string{"e1"}, []string{"gone"}); !errors.Is(err, ErrSkipped) {
				t.Errorf("Sync = %v, want ErrSkipped", err)
			}
			checkBody(t, path, c.want)
		})
	}
}

func TestSyncWriteErrorOutranksSkippedPrune(t *testing.T) {
	oldTemp, oldOpen := createTemp, openFile
	createTemp = func(string, string) (*os.File, error) { return nil, errors.New("denied") }
	openFile = func(name string, _ int, _ os.FileMode) (*os.File, error) { return os.Open(name) }
	t.Cleanup(func() { createTemp, openFile = oldTemp, oldOpen })
	path := writeBody(t, "# managed by template\ngone\n")
	if err := Sync(path, []string{"e1"}, []string{"gone"}); err == nil || errors.Is(err, ErrSkipped) {
		t.Errorf("Sync = %v, want the write error and not ErrSkipped", err)
	}
}

func TestSyncIgnoresEmptyEntries(t *testing.T) {
	path := writeBody(t, "# managed by template\na")
	if err := Sync(path, []string{"", "a"}, nil); err != nil {
		t.Fatalf("Sync = %v, want nil", err)
	}
	checkBody(t, path, "# managed by template\na")
}

func TestSyncReadErrorReturned(t *testing.T) {
	dir := t.TempDir()
	err := Sync(dir, []string{"e1"}, nil)
	if err == nil || !strings.Contains(err.Error(), "read ") {
		t.Errorf("Sync = %v, want the read error", err)
	}
}

func TestSyncOpenErrorReturned(t *testing.T) {
	path := filepath.Join(t.TempDir(), "nosuch", ".gitignore")
	if err := Sync(path, []string{"e1"}, nil); !errors.Is(err, os.ErrNotExist) {
		t.Errorf("Sync = %v, want a not-exist error", err)
	}
}

func TestSyncWriteErrorReturned(t *testing.T) {
	old := openFile
	openFile = func(name string, _ int, _ os.FileMode) (*os.File, error) { return os.Open(name) }
	t.Cleanup(func() { openFile = old })
	path := writeBody(t, "a\n")
	if err := Sync(path, []string{"e1"}, nil); err == nil {
		t.Error("Sync = nil, want the write error")
	}
	checkBody(t, path, "a\n")
}
