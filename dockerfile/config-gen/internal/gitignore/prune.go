// Package gitignore edits the generated .gitignore the way the shell oracle
// does (base#2435).
package gitignore

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
)

// markerPrefix starts the line below which the template owns the file.
const markerPrefix = "# managed by template"

// The filesystem steps Prune writes through, replaceable so a test can fail
// each one (base#2435).
var (
	createTemp = os.CreateTemp
	chmod      = os.Chmod
	rename     = os.Rename
)

// ModeError reports that the rewrite could not be given the original file's
// mode, so Prune left the file unchanged (base#2436).
type ModeError struct {
	Path string
	Err  error
}

func (e *ModeError) Error() string {
	return "could not give the rewrite the mode of " + e.Path +
		"; retired entries were not pruned and the file is unchanged"
}

func (e *ModeError) Unwrap() error { return e.Err }

// Prune removes every line exactly equal to one of retired from below the
// first marker line of the file at path, and rewrites the file with a
// trailing newline and its original permission bits. An empty retired set,
// a missing file and a file without a marker are left untouched (base#2435).
func Prune(path string, retired []string) error {
	if len(retired) == 0 {
		return nil
	}
	st, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	lines := strings.Split(strings.TrimSuffix(string(raw), "\n"), "\n")
	marker := -1
	for i, l := range lines {
		if strings.HasPrefix(l, markerPrefix) {
			marker = i
			break
		}
	}
	if marker < 0 {
		return nil
	}
	drop := make(map[string]struct{}, len(retired))
	for _, r := range retired {
		drop[r] = struct{}{}
	}
	out := append([]string(nil), lines[:marker+1]...)
	for _, l := range lines[marker+1:] {
		if _, ok := drop[l]; !ok {
			out = append(out, l)
		}
	}
	tmp, err := createTemp(filepath.Dir(path), ".gitignore.prune.*")
	if err != nil {
		return err
	}
	name := tmp.Name()
	if _, err := tmp.WriteString(strings.Join(out, "\n") + "\n"); err != nil {
		_ = tmp.Close()
		_ = os.Remove(name)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(name)
		return err
	}
	if err := chmod(name, st.Mode().Perm()); err != nil {
		_ = os.Remove(name)
		return &ModeError{Path: path, Err: err}
	}
	if err := rename(name, path); err != nil {
		_ = os.Remove(name)
		return err
	}
	return nil
}
