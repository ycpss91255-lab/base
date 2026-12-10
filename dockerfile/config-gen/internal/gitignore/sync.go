package gitignore

import (
	"errors"
	"os"
	"slices"
	"strings"
)

const markerLine = markerPrefix + " (do not remove)\n"

var openFile = os.OpenFile

func Sync(path string, entries, retired []string) error {
	pruned := Prune(path, retired)
	if pruned != nil && !errors.Is(pruned, ErrSkipped) {
		return pruned
	}
	raw, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	body := string(raw)
	lines := strings.Split(body, "\n")
	var missing strings.Builder
	for _, e := range entries {
		if e != "" && !slices.Contains(lines, e) {
			missing.WriteString(e + "\n")
		}
	}
	if missing.Len() == 0 {
		return pruned
	}
	var add strings.Builder
	if body != "" && !strings.HasSuffix(body, "\n") {
		add.WriteString("\n")
	}
	if !slices.ContainsFunc(lines, func(l string) bool { return strings.HasPrefix(l, markerPrefix) }) {
		add.WriteString(markerLine)
	}
	add.WriteString(missing.String())
	f, err := openFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o666)
	if err != nil {
		return err
	}
	_, werr := f.WriteString(add.String())
	if err := errors.Join(werr, f.Close()); err != nil {
		return err
	}
	return pruned
}
