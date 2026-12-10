package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func checkNotModeError(t *testing.T, err error) {
	t.Helper()
	var me *ModeError
	if errors.As(err, &me) {
		t.Errorf("Prune = %v, want no *ModeError: the mode step did not fail", err)
	}
}

func TestPruneSkippedWhenNothingCanBeRewritten(t *testing.T) {
	boom := errors.New("boom")
	failCreate := func(string, string) (*os.File, error) { return nil, boom }
	closedTemp := func(d, p string) (*os.File, error) {
		f, err := os.CreateTemp(d, p)
		if err == nil {
			_ = f.Close()
		}
		return f, err
	}
	regular, _ := pruneInput(t)
	cases := []struct {
		name, path string
		create     func(string, string) (*os.File, error)
		cause      error
	}{
		{"directory", t.TempDir(), os.CreateTemp, errNotRegular},
		{"parent is a file", filepath.Join(regular, ".gitignore"), os.CreateTemp, nil},
		{"no temp file", regular, failCreate, boom},
		{"temp write", regular, closedTemp, os.ErrClosed},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			old := createTemp
			createTemp = c.create
			t.Cleanup(func() { createTemp = old })
			err := Prune(c.path, []string{"old1"})
			if !errors.Is(err, ErrSkipped) {
				t.Fatalf("Prune = %v, want ErrSkipped", err)
			}
			if c.cause != nil && !errors.Is(err, c.cause) {
				t.Errorf("Prune = %v, want the cause %v kept", err, c.cause)
			}
			checkNotModeError(t, err)
		})
	}
}

func TestPruneRenameFailureIsNotSkipped(t *testing.T) {
	boom := errors.New("boom")
	old := rename
	rename = func(string, string) error { return boom }
	t.Cleanup(func() { rename = old })
	path, _ := pruneInput(t)
	err := Prune(path, []string{"old1"})
	if !errors.Is(err, boom) || errors.Is(err, ErrSkipped) {
		t.Errorf("Prune = %v, want the rename error and not ErrSkipped", err)
	}
	checkNotModeError(t, err)
}

func TestPruneReadFailureIsNotSkipped(t *testing.T) {
	boom := errors.New("boom")
	old := readFile
	readFile = func(string) ([]byte, error) { return nil, boom }
	t.Cleanup(func() { readFile = old })
	path, body := pruneInput(t)
	err := Prune(path, []string{"old1"})
	if !errors.Is(err, boom) || errors.Is(err, ErrSkipped) {
		t.Errorf("Prune = %v, want the read error and not ErrSkipped", err)
	}
	checkMode(t, path, pruneGolden{mode: 0o644, file: body})
}

func TestPruneIgnoresEmptyRetiredEntries(t *testing.T) {
	const body = "# managed by template\n\nold1\n\nkeep"
	for _, c := range []struct {
		name, want string
		retired    []string
	}{
		{"only empty entries", body, []string{"", ""}},
		{"beside a real entry", "# managed by template\n\n\nkeep\n", []string{"", "old1"}},
	} {
		t.Run(c.name, func(t *testing.T) {
			path := filepath.Join(t.TempDir(), ".gitignore")
			if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
				t.Fatal(err)
			}
			if err := Prune(path, c.retired); err != nil {
				t.Fatalf("Prune = %v, want nil", err)
			}
			got, err := os.ReadFile(path)
			if err != nil {
				t.Fatal(err)
			}
			if string(got) != c.want {
				t.Errorf("file = %q, want %q", got, c.want)
			}
		})
	}
}

func TestPruneUsesTheFirstMarker(t *testing.T) {
	path := filepath.Join(t.TempDir(), ".gitignore")
	if err := os.WriteFile(path, []byte("old1\n# managed by template\nold1\n# managed by template: x\nold1\nkeep\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := Prune(path, []string{"old1"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	got, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if want := "old1\n# managed by template\n# managed by template: x\nkeep\n"; string(got) != want {
		t.Errorf("file = %q, want %q", got, want)
	}
}

func TestPruneEmptyRetiredListTouchesNothing(t *testing.T) {
	if err := Prune(t.TempDir(), nil); err != nil {
		t.Errorf("Prune = %v, want nil before the path is looked at", err)
	}
}

func TestPruneTempFileIsBesideTheTarget(t *testing.T) {
	path, _ := pruneInput(t)
	var dir string
	old := createTemp
	createTemp = func(d, p string) (*os.File, error) {
		dir = d
		return os.CreateTemp(d, p)
	}
	t.Cleanup(func() { createTemp = old })
	if err := Prune(path, []string{"old1"}); err != nil {
		t.Fatalf("Prune = %v, want nil", err)
	}
	if dir != filepath.Dir(path) {
		t.Errorf("temp dir = %q, want %q", dir, filepath.Dir(path))
	}
}
