package gitignore

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

const markerPrefix = "# managed by template"

var (
	createTemp = os.CreateTemp
	chmod      = os.Chmod
	readFile   = os.ReadFile
	rename     = os.Rename
)

var ErrSkipped = errors.New("retired entries were not pruned and the file is unchanged")

var errNotRegular = errors.New("not a regular file")

func skipped(cause error) error { return fmt.Errorf("%w: %w", ErrSkipped, cause) }

type ModeError struct {
	Path string
	Err  error
}

func (e *ModeError) Error() string {
	return "could not give the rewrite the mode of " + e.Path +
		"; retired entries were not pruned and the file is unchanged"
}

func (e *ModeError) Unwrap() error { return e.Err }

func Prune(path string, retired []string) error {
	drop := make(map[string]struct{}, len(retired))
	for _, r := range retired {
		if r != "" {
			drop[r] = struct{}{}
		}
	}
	if len(drop) == 0 {
		return nil
	}
	st, err := os.Stat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return skipped(err)
	}
	if !st.Mode().IsRegular() {
		return skipped(errNotRegular)
	}
	raw, err := readFile(path)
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
	out := append([]string(nil), lines[:marker+1]...)
	for _, l := range lines[marker+1:] {
		if _, ok := drop[l]; !ok {
			out = append(out, l)
		}
	}
	tmp, err := createTemp(filepath.Dir(path), ".gitignore.prune.*")
	if err != nil {
		return skipped(err)
	}
	name := tmp.Name()
	if _, err := tmp.WriteString(strings.Join(out, "\n") + "\n"); err != nil {
		_ = tmp.Close()
		_ = os.Remove(name)
		return skipped(err)
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(name)
		return skipped(err)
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
