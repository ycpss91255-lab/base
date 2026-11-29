package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// TestPruneModeFailureReportsModeError pins base#2436: when the mode step
// fails, Prune gives up the rewrite and returns *ModeError carrying the
// target path; the file keeps its bytes and mode and no temp file is left.
// The shell oracle is `_prune_retired_entries` (gitignore_prune_mode_failed
// branch).
func TestPruneModeFailureReportsModeError(t *testing.T) {
	orig := chmod
	t.Cleanup(func() { chmod = orig })
	chmod = func(string, os.FileMode) error { return errors.New("injected chmod failure") }

	dir := t.TempDir()
	path := filepath.Join(dir, ".gitignore")
	const before = "keep\n# managed by template\nretired\nlive\n"
	if err := os.WriteFile(path, []byte(before), 0o640); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0o640); err != nil {
		t.Fatal(err)
	}

	err := Prune(path, []string{"retired"})

	var me *ModeError
	if !errors.As(err, &me) {
		t.Fatalf("Prune error = %v (%T), want *ModeError", err, err)
	}
	if me.Path != path {
		t.Errorf("ModeError.Path = %q, want %q", me.Path, path)
	}
	got, rerr := os.ReadFile(path)
	if rerr != nil {
		t.Fatal(rerr)
	}
	if string(got) != before {
		t.Errorf("file content changed:\n got %q\nwant %q", got, before)
	}
	st, serr := os.Stat(path)
	if serr != nil {
		t.Fatal(serr)
	}
	if st.Mode().Perm() != 0o640 {
		t.Errorf("file mode = %o, want 640", st.Mode().Perm())
	}
	entries, derr := os.ReadDir(dir)
	if derr != nil {
		t.Fatal(derr)
	}
	if len(entries) != 1 || entries[0].Name() != ".gitignore" {
		names := make([]string, 0, len(entries))
		for _, e := range entries {
			names = append(names, e.Name())
		}
		t.Errorf("dir entries = %q, want only .gitignore (no temp file)", names)
	}
}
