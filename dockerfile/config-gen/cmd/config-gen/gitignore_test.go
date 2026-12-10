package main

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/gitignore"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

type gitignoreGolden struct {
	rc     int
	absent bool
	mode   os.FileMode
	file   string
}

func readGitignoreGolden(t *testing.T, name string) gitignoreGolden {
	t.Helper()
	raw, err := os.ReadFile(testcorpus.Glob(t, "golden/s82/"+name+".golden")[0])
	if err != nil {
		t.Fatal(err)
	}
	head, rest, ok := strings.Cut(string(raw), "--- file\n")
	file, streams, ok2 := strings.Cut(rest, "--- stdout\n")
	if !ok || !ok2 || streams != "--- stderr\n" {
		t.Fatalf("golden %s = %q, want a file section and empty streams", name, raw)
	}
	var g gitignoreGolden
	var mode string
	if _, err := fmt.Sscanf(head, "rc=%d\nmode=%s\n", &g.rc, &mode); err != nil {
		t.Fatalf("golden %s head %q: %v", name, head, err)
	}
	g.file = file
	if mode == "absent" {
		g.absent = true
		return g
	}
	m, err := strconv.ParseUint(mode, 8, 32)
	if err != nil {
		t.Fatalf("golden %s mode %q: %v", name, mode, err)
	}
	g.mode = os.FileMode(m)
	return g
}

func stageGitignore(t *testing.T, body string, mode os.FileMode) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), ".gitignore")
	if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(path, mode); err != nil {
		t.Fatal(err)
	}
	return path
}

func stageGitignoreCorpus(t *testing.T, name string, mode os.FileMode) string {
	t.Helper()
	raw, err := os.ReadFile(testcorpus.Glob(t, "corpus/s82/"+name+".gitignore")[0])
	if err != nil {
		t.Fatal(err)
	}
	return stageGitignore(t, string(raw), mode)
}

func checkGitignoreFile(t *testing.T, path string, g gitignoreGolden) {
	t.Helper()
	got, err := os.ReadFile(path)
	if g.absent {
		if !errors.Is(err, os.ErrNotExist) {
			t.Errorf("ReadFile = %q, %v; want the file to stay absent", got, err)
		}
		return
	}
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != g.file {
		t.Errorf("file = %q, want %q", got, g.file)
	}
	st, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if st.Mode().Perm() != g.mode {
		t.Errorf("mode = %o, want %o", st.Mode().Perm(), g.mode)
	}
}

func stubPrune(t *testing.T, f func(string, []string) error) {
	t.Helper()
	old := pruneGitignore
	pruneGitignore = f
	t.Cleanup(func() { pruneGitignore = old })
}

func TestGitignorePruneMatchesShellGolden(t *testing.T) {
	for _, name := range []string{"s82_prune_absent", "s82_prune_no_marker", "s82_prune_empty_list"} {
		t.Run(name, func(t *testing.T) {
			g := readGitignoreGolden(t, name)
			path := filepath.Join(t.TempDir(), ".gitignore")
			if !g.absent {
				path = stageGitignoreCorpus(t, name, g.mode)
			}
			rc, stdout, stderr := cli(t, "gitignore", "prune", path)
			if rc != g.rc || len(stdout) != 0 || len(stderr) != 0 {
				t.Errorf("gitignore prune = %d, stdout %q, stderr %q; want %d and both empty", rc, stdout, stderr, g.rc)
			}
			checkGitignoreFile(t, path, g)
		})
	}
}

func TestGitignorePruneHandsOverPathAndRetired(t *testing.T) {
	g := readGitignoreGolden(t, "s82_prune_below")
	path := stageGitignoreCorpus(t, "s82_prune_below", g.mode)
	stubPrune(t, func(p string, retired []string) error {
		if !slices.Equal(retired, gitignore.Retired()) {
			t.Errorf("retired = %q, want the package's own %q", retired, gitignore.Retired())
		}
		return gitignore.Prune(p, []string{"old1", "old2"})
	})
	rc, stdout, stderr := cli(t, "gitignore", "prune", path)
	if rc != g.rc || len(stdout) != 0 || len(stderr) != 0 {
		t.Errorf("gitignore prune = %d, stdout %q, stderr %q; want %d and both empty", rc, stdout, stderr, g.rc)
	}
	checkGitignoreFile(t, path, g)
}

func TestGitignorePruneModeFailure(t *testing.T) {
	const body = "# managed by template\nold1\n"
	path := stageGitignore(t, body, 0o664)
	stubPrune(t, func(p string, _ []string) error {
		return &gitignore.ModeError{Path: p, Err: errors.New("denied")}
	})
	rc, stdout, stderr := cli(t, "gitignore", "prune", path)
	if rc != 1 || len(stdout) != 0 {
		t.Errorf("gitignore prune = %d, stdout %q; want 1 and empty", rc, stdout)
	}
	f := refusal(t, stderr, "gitignore_prune_mode_failed", path)
	want := "could not give the rewrite the mode of " + path +
		"; retired entries were not pruned and the file is unchanged: denied"
	if f[7] != want {
		t.Errorf("display = %q, want %q", f[7], want)
	}
	checkGitignoreFile(t, path, gitignoreGolden{mode: 0o664, file: body})
}

func TestGitignorePruneSkippedIsWarning(t *testing.T) {
	path := t.TempDir()
	stubPrune(t, func(p string, _ []string) error { return gitignore.Prune(p, []string{"old1"}) })
	rc, stdout, stderr := cli(t, "gitignore", "prune", path)
	want := "D\x00warn\x00gitignore_prune_skipped\x00" + path +
		"\x00\x00\x00\x00retired entries were not pruned: not a regular file\x00"
	if rc != 0 || len(stdout) != 0 || string(stderr) != want {
		t.Errorf("gitignore prune = %d, stdout %q, stderr %q; want 0, empty and %q", rc, stdout, stderr, want)
	}
}

func TestGitignorePruneOtherFailureIsIO(t *testing.T) {
	path := stageGitignore(t, "x\n", 0o644)
	stubPrune(t, func(string, []string) error { return errors.New("disk full") })
	rc, stdout, stderr := cli(t, "gitignore", "prune", path)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("gitignore prune = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	if f := refusal(t, stderr, "config_gen_output_failed", path); f[7] != "disk full" {
		t.Errorf("display = %q, want %q", f[7], "disk full")
	}
}

func TestGitignoreSyncMatchesShellGolden(t *testing.T) {
	old := syscall.Umask(0o022)
	defer syscall.Umask(old)
	for _, c := range []struct{ golden, input string }{
		{"s82_sync_absent", ""},
		{"s82_sync_complete", "s82_sync_complete"},
		{"s82_sync_lone_newline", "s82_sync_lone_newline"},
		{"s82_sync_missing_one", "s82_sync_missing_one"},
		{"s82_sync_mode", "s82_sync_missing_one"},
		{"s82_sync_no_newline", "s82_sync_no_newline"},
	} {
		t.Run(c.golden, func(t *testing.T) {
			g := readGitignoreGolden(t, c.golden)
			path := filepath.Join(t.TempDir(), ".gitignore")
			if c.input != "" {
				path = stageGitignoreCorpus(t, c.input, g.mode)
			}
			rc, stdout, stderr := cli(t, "gitignore", "sync", path)
			if rc != g.rc || len(stdout) != 0 || len(stderr) != 0 {
				t.Errorf("gitignore sync = %d, stdout %q, stderr %q; want %d and both empty", rc, stdout, stderr, g.rc)
			}
			checkGitignoreFile(t, path, g)
		})
	}
}

func TestGitignoreSyncFailureIsIO(t *testing.T) {
	path := t.TempDir()
	rc, stdout, stderr := cli(t, "gitignore", "sync", path)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("gitignore sync = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	refusal(t, stderr, "config_gen_output_failed", path)
}

func TestGitignoreUsage(t *testing.T) {
	for _, args := range [][]string{
		{"gitignore"},
		{"gitignore", "prune"},
		{"gitignore", "prune", "a", "b"},
		{"gitignore", "sync"},
		{"gitignore", "sync", "a", "b"},
		{"gitignore", "nosuch", "a"},
	} {
		t.Run(strings.Join(args, " "), func(t *testing.T) {
			rc, stdout, stderr := cli(t, args...)
			if rc != 2 || len(stdout) != 0 {
				t.Errorf("run(%q) = %d, stdout %q; want 2 and empty", args, rc, stdout)
			}
			refusal(t, stderr, "config_gen_usage_invalid", "")
		})
	}
}

func TestGitignoreFailedDiagnosticWriteIsIO(t *testing.T) {
	var stdout bytes.Buffer
	if rc := run([]string{"gitignore"}, &stdout, &failingWriter{n: 1}); rc != 4 {
		t.Errorf("gitignore = %d, want 4", rc)
	}
}
