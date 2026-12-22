package gitignore

import (
	"os"
	"path/filepath"
	"testing"
)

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
