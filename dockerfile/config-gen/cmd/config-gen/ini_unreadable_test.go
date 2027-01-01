package main

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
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
			_ = f.Close()
		}
		if !errors.Is(err, syscall.EACCES) {
			t.Fatalf("open %s: got %v, want EACCES", path, err)
		}
		return "D\x00error\x00config_gen_input_unreadable\x00" + path + "\x00\x00\x00\x00" + err.Error() + "\x00"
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
		{[]string{"ini", "merge", filepath.Join(readable, "child"), filepath.Dir(readable), first, readable}, one},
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
		rc, out, stderr := cli(t, "ini", "merge", path, file)
		if rc != 0 || string(out) != "section\ta\nentry\ta\tx\t1\n" || len(stderr) != 0 {
			t.Errorf("merge %s before %s: got (%d, %q, %q), want the readable layer", path, file, rc, out, stderr)
		}
	}
}
