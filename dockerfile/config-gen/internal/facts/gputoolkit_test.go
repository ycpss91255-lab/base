package facts

import (
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

// TestGPUToolkitPresentMatchesS93Goldens feeds every S93 dpkg corpus file to
// GPUToolkitPresent and requires the result plus a newline to equal the
// golden captured from the shell detect_gpu (base#1831).
func TestGPUToolkitPresentMatchesS93Goldens(t *testing.T) {
	files := testcorpus.Glob(t, "corpus/s93/s93_dpkg_*.txt")
	if len(files) != 5 {
		t.Fatalf("corpus/s93/s93_dpkg_*.txt matched %d files, want 5: %q", len(files), files)
	}
	for _, f := range files {
		stem := strings.TrimSuffix(filepath.Base(f), ".txt")
		t.Run(stem, func(t *testing.T) {
			status, err := os.ReadFile(f)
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
			got := strconv.FormatBool(GPUToolkitPresent(string(status))) + "\n"
			if got != string(want) {
				t.Fatalf("GPUToolkitPresent(%s) = %q, want golden %q", stem, got, want)
			}
		})
	}
}
