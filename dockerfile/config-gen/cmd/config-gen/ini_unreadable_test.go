package main

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
)

func TestIniUnreadable(t *testing.T) {
	body := []byte("[a]\nx = 1\n")
	first := modeFile(t, "z.ini", body, 0)
	second := modeFile(t, "a.ini", body, 0)
	readable := modeFile(t, "ok.ini", body, 0o644)

	defer asNonRoot()()
	frame := func(path string) string {
		t.Helper()
		f, err := os.Open(path)
		if err == nil {
			f.Close()
		}
		if !errors.Is(err, syscall.EACCES) {
			t.Fatalf("open %s: got %v, want EACCES", path, err)
		}
		return string(diag.Encode(diag.Frame{
			Sev:   "error",
			Event: "config_gen_input_unreadable",
			File:  path,
			Text:  err.Error(),
		}))
	}
	one := frame(first)
	both := one + frame(second)
	for _, tc := range []struct {
		args []string
		want string
	}{
		{[]string{"ini", "tokens", first}, one},
		{[]string{"ini", "dump-section", first, "a"}, one},
		{[]string{"ini", "merge", first}, one},
		{[]string{"ini", "merge", first, readable, second}, both},
	} {
		rc, out, stderr := cli(t, tc.args...)
		if rc != 4 || len(out) != 0 || string(stderr) != tc.want {
			t.Errorf("%v: got (%d, %q, %q), want (4, empty, %q)", tc.args, rc, out, stderr, tc.want)
		}
	}
}

func TestIniIgnoredPaths(t *testing.T) {
	file := modeFile(t, "ok.ini", []byte("[a]\nx = 1\n"), 0o644)
	dir := filepath.Dir(file)
	for _, path := range []string{filepath.Join(dir, "missing"), filepath.Join(file, "child"), dir} {
		for _, args := range [][]string{
			{"ini", "tokens", path},
			{"ini", "dump-section", path, "a"},
			{"ini", "merge", path},
		} {
			rc, out, stderr := cli(t, args...)
			if rc != 0 || len(out) != 0 || len(stderr) != 0 {
				t.Errorf("%v: got (%d, %q, %q), want silent success", args, rc, out, stderr)
			}
		}
	}
}
