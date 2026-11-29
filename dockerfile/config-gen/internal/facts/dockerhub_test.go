package facts

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

// TestDockerHubUserMatchesS93Goldens feeds every S93 docker corpus file to
// DockerHubUser with fallback "envuser" and requires the result plus a
// newline to equal the golden captured from the shell
// detect_docker_hub_user (base#1830).
func TestDockerHubUserMatchesS93Goldens(t *testing.T) {
	files := testcorpus.Glob(t, "corpus/s93/s93_docker_*.txt")
	if len(files) != 4 {
		t.Fatalf("corpus/s93/s93_docker_*.txt matched %d files, want 4: %q", len(files), files)
	}
	for _, f := range files {
		stem := strings.TrimSuffix(filepath.Base(f), ".txt")
		t.Run(stem, func(t *testing.T) {
			info, err := os.ReadFile(f)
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
			got := DockerHubUser(string(info), "envuser") + "\n"
			if got != string(want) {
				t.Fatalf("DockerHubUser(%s) = %q, want golden %q", stem, got, want)
			}
		})
	}
}
