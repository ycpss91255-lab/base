package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

// why: shell _prune_retired_entries refuses the replacement when the original
// mode cannot be restored (event gitignore_prune_mode_failed, base#1356);
// Prune must do the same and say so with the typed *ModeError, keeping the
// target file untouched and leaving no temp file behind (base#2436).
func TestPruneModeFailureReturnsModeError(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, ".gitignore")
	before := "node_modules/\n# managed by template (do not remove)\n.env\nlegacy.retired\n"
	if err := os.WriteFile(path, []byte(before), 0o664); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0o664); err != nil {
		t.Fatal(err)
	}

	injected := errors.New("injected chmod failure")
	orig := chmod
	chmod = func(string, os.FileMode) error { return injected }
	t.Cleanup(func() { chmod = orig })

	err := Prune(path, []string{"legacy.retired"})
	if err == nil {
		t.Fatal("Prune returned nil, want a *ModeError")
	}
	var me *ModeError
	if !errors.As(err, &me) {
		t.Fatalf("errors.As(%T, *ModeError) = false", err)
	}
	if me.Path != path {
		t.Errorf("ModeError.Path = %q, want %q", me.Path, path)
	}
	want := "could not give the rewrite the mode of " + path +
		"; retired entries were not pruned and the file is unchanged"
	if err.Error() != want {
		t.Errorf("Error() = %q, want %q", err.Error(), want)
	}
	if !errors.Is(err, injected) {
		t.Error("errors.Is(err, injected) = false, want true (Unwrap)")
	}

	got, rerr := os.ReadFile(path)
	if rerr != nil {
		t.Fatal(rerr)
	}
	if string(got) != before {
		t.Errorf("file changed: %q, want %q", got, before)
	}
	st, serr := os.Stat(path)
	if serr != nil {
		t.Fatal(serr)
	}
	if st.Mode().Perm() != 0o664 {
		t.Errorf("mode = %o, want 664", st.Mode().Perm())
	}
	ents, derr := os.ReadDir(dir)
	if derr != nil {
		t.Fatal(derr)
	}
	if len(ents) != 1 || ents[0].Name() != ".gitignore" {
		t.Errorf("dir entries = %v, want only .gitignore", ents)
	}
}
