package facts

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func requireS93Goldens(t *testing.T, pattern string, want int, result func(string) string) {
	t.Helper()
	files := testcorpus.Glob(t, "corpus/s93/"+pattern)
	if len(files) != want {
		t.Fatalf("corpus/s93/%s matched %d files, want %d: %q", pattern, len(files), want, files)
	}
	for _, f := range files {
		stem := strings.TrimSuffix(filepath.Base(f), filepath.Ext(f))
		t.Run(stem, func(t *testing.T) {
			in, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			golden := testcorpus.Glob(t, "golden/s93/"+stem+".golden")
			if len(golden) != 1 {
				t.Fatalf("golden for %s matched %d files, want 1", stem, len(golden))
			}
			want, err := os.ReadFile(golden[0])
			if err != nil {
				t.Fatal(err)
			}
			if got := result(string(in)) + "\n"; got != string(want) {
				t.Fatalf("%s: got %q, want golden %q", stem, got, want)
			}
		})
	}
}
