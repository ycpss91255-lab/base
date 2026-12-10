package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestPruneModeFailureReportsModeError(t *testing.T) {
	injected := errors.New("injected chmod failure")
	old := chmod
	chmod = func(string, os.FileMode) error { return injected }
	t.Cleanup(func() { chmod = old })

	const before = "node_modules/\n# managed by template (do not remove)\n.env\nlegacy.retired\n"
	path := filepath.Join(t.TempDir(), ".gitignore")
	if err := os.WriteFile(path, []byte(before), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, 0o664); err != nil {
		t.Fatal(err)
	}

	err := Prune(path, []string{"legacy.retired"})

	var me *ModeError
	if !errors.As(err, &me) {
		t.Fatalf("Prune = %v (%T), want a *ModeError", err, err)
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
		t.Errorf("errors.Is(%v, injected) = false, want true", err)
	}
	checkMode(t, path, pruneGolden{mode: 0o664, file: before})
	if l := leftovers(t, filepath.Dir(path)); len(l) != 0 {
		t.Errorf("temp files left behind: %v", l)
	}
}
