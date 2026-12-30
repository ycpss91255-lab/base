package main

import (
	"bytes"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"testing"
)

func TestDockerfileStages(t *testing.T) {
	dir := t.TempDir()
	fifo := filepath.Join(dir, "fifo")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		path string
		want string
	}{
		{filepath.Join(dir, "missing"), ""},
		{dir, ""},
		{fifo, ""},
		{modeFile(t, "empty", []byte("FROM x\n"), 0o600), ""},
		{modeFile(t, "input", []byte("FROM x AS z\nFROM x AS a\n"), 0o600), "z\na\n"},
	} {
		rc, out, diag := cli(t, "dockerfile", "stages", tc.path)
		if rc != 0 || string(out) != tc.want || len(diag) != 0 {
			t.Errorf("%s: got (%d, %q, %q), want (0, %q, empty)", tc.path, rc, out, diag, tc.want)
		}
	}
}

func TestDockerfileStagesPathFailsToOpen(t *testing.T) {
	src := modeFile(t, "input", []byte("FROM x AS app\n"), 0o600)
	sockDir, err := os.MkdirTemp("", "s")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(sockDir) })
	sock := filepath.Join(sockDir, "s")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = ln.Close() })
	for _, path := range []string{filepath.Join(src, "child"), sock} {
		rc, out, diag := cli(t, "dockerfile", "stages", path)
		if rc != 0 || len(out) != 0 || len(diag) != 0 {
			t.Errorf("%s: got (%d, %q, %q), want (0, empty, empty)", path, rc, out, diag)
		}
	}
}

func TestDockerfileStagesUsage(t *testing.T) {
	src := modeFile(t, "input", []byte("FROM x AS app\n"), 0o600)
	for _, args := range [][]string{
		{"dockerfile"},
		{"dockerfile", "list", src},
		{"dockerfile", "stages"},
		{"dockerfile", "stages", src, src},
	} {
		rc, out, diag := cli(t, args...)
		if rc != 2 || len(out) != 0 {
			t.Fatalf("%q: exit %d, stdout %q, want 2 and empty", args, rc, out)
		}
		refusal(t, diag, "config_gen_usage_invalid", "")
	}
}

func TestDockerfileStagesUnreadable(t *testing.T) {
	src := modeFile(t, "locked", []byte("FROM x AS app\n"), 0)
	defer asNonRoot()()
	rc, out, diag := cli(t, "dockerfile", "stages", src)
	if rc != 1 || len(out) != 0 {
		t.Fatalf("exit %d, stdout %q, stderr %q, want 1 and empty stdout", rc, out, diag)
	}
	refusal(t, diag, "config_gen_input_unreadable", src)
}

func TestDockerfileStagesIncompleteOutput(t *testing.T) {
	src := modeFile(t, "input", []byte("FROM x AS one\nFROM x AS two\n"), 0o600)
	for _, short := range []bool{false, true} {
		var diag bytes.Buffer
		out := &faultWriter{limit: 5, shortNil: short}
		rc := run([]string{"dockerfile", "stages", src}, out, &diag)
		if rc != 4 {
			t.Fatalf("shortNil=%t: exit %d, want 4 (stderr %q)", short, rc, diag.String())
		}
		got := frames(t, diag.String())
		if len(got) != 1 || got[0][2] != "config_gen_output_failed" {
			t.Fatalf("want one output failure, got %q", got)
		}
	}
}
