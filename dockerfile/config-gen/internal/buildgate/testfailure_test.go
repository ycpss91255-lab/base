package buildgate

import (
	"fmt"
	"testing"
)

func TestTestFailureByMutant(t *testing.T) {
	const failed, unbuilt = `{"Action":"fail","Package":"m/a"}`, `{"Action":"fail","Package":"m/a","FailedBuild":"m/a"}`
	said := func(action, output string) string {
		return fmt.Sprintf(`{"Action":%q,"Package":"m/a","Output":%q}`, action, output)
	}
	cases := []struct {
		name   string
		events []string
		want   bool
	}{
		{"nothing said", nil, false},
		{"the test binary failed", []string{said("output", "FAIL\n"), failed}, true},
		{"the test binary passed", []string{said("output", "ok\n"), `{"Action":"pass","Package":"m/a"}`}, false},
		{"a line that is no event is skipped", []string{"go: downloading", failed}, true},
		{"the compiler names a line", []string{said("build-output", "a/a.go:5:36: invalid operation\n"), unbuilt}, true},
		{"the build fails without naming a line", []string{said("build-output", "open /tmp/alone.go: no such file or directory\n"), unbuilt}, false},
		{"a test names a line and the build fails", []string{said("output", "a/a.go:5:36: x\n"), unbuilt}, false},
		{"the package cannot be set up", []string{said("build-output", "a/a.go:3:8: package x is not in std\n"),
			said("output", "FAIL\tm/a [setup failed]\n"), unbuilt}, false},
		{"killed by the kernel", []string{said("output", "signal: killed\n"), failed}, false},
		{"out of memory", []string{said("output", "fatal error: runtime: out of memory\n"), failed}, false},
		{"no memory to map", []string{said("output", "runtime: cannot allocate memory\n"), failed}, false},
		{"the disk is full", []string{said("build-output", "a/a.go:1:1: write: no space left on device\n"), unbuilt}, false},
		{"the test binary cannot start", []string{said("output", "fork/exec /tmp/a.test: permission denied\n"), failed}, false},
		{"a test says its own command cannot start", []string{said("output", "    a_test.go:7: fork/exec x: no such file\n"), failed}, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var f TestFailure
			for _, e := range c.events {
				half := len(e) / 2
				for _, part := range []string{e[:half], e[half:] + "\n"} {
					if n, err := f.Write([]byte(part)); n != len(part) || err != nil {
						t.Fatalf("Write = %d, %v", n, err)
					}
				}
			}
			if got := f.ByMutant(); got != c.want {
				t.Errorf("ByMutant = %v, want %v", got, c.want)
			}
		})
	}
}
