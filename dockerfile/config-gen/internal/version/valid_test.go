package version

import (
	"os"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func TestValidS72(t *testing.T) {
	lines := func(pattern string) []string {
		t.Helper()
		data, err := os.ReadFile(testcorpus.Glob(t, pattern)[0])
		if err != nil {
			t.Fatal(err)
		}
		return strings.Split(strings.TrimSuffix(string(data), "\n"), "\n")
	}
	values := lines("corpus/s72/s72_vm_versions.txt")
	golden := lines("golden/s72/s72_vm_versions.golden")
	if len(values) != 19 || len(golden) != len(values) {
		t.Fatalf("got %d inputs and %d golden rows, want 19 each", len(values), len(golden))
	}
	for i, value := range values {
		fields := strings.Split(golden[i], "\t")
		if len(fields) != 3 || fields[0] != value || (fields[1] != "0" && fields[1] != "1") {
			t.Fatalf("invalid golden for %q: %q", value, golden[i])
		}
		want := fields[1] == "0"
		if got := Valid(value); got != want {
			t.Errorf("Valid(%q) = %t, want %t", value, got, want)
		}
	}
}

func TestValidBoundaries(t *testing.T) {
	for _, value := range []string{"v1.2.3\n", "V1.2.3", "v1.2.3+b", "vv1.2.3", "v1.2.3 "} {
		if Valid(value) {
			t.Errorf("Valid(%q) = true, want false", value)
		}
	}
	if !Valid("v1.2.3-rc.1-x") {
		t.Error("expected v1.2.3-rc.1-x to be valid")
	}
}

func TestValidUppercasePrerelease(t *testing.T) {
	if !Valid("v1.2.3-RC1") {
		t.Error("expected v1.2.3-RC1 to be valid")
	}
}
