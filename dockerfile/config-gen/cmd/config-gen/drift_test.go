package main

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func writeEnvGenerated(t *testing.T, src string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), ".env.generated")
	if err := os.WriteFile(path, []byte(src), 0o600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestDriftStoredPrintsFiveNULTerminatedRecords(t *testing.T) {
	for _, tc := range []struct{ name, env, want string }{
		{"all set, one repeated",
			"USER_UID=1000\nGPU_ENABLED=false\nGPU_ENABLED=true\nSETUP_GUI_DETECTED=true\nSETUP_DOCKERFILE_HASH=d\nSETUP_CONF_HASH=c\n",
			"SETUP_CONF_HASH=c\x00SETUP_DOCKERFILE_HASH=d\x00SETUP_GUI_DETECTED=true\x00GPU_ENABLED=false\ntrue\x00USER_UID=1000\x00"},
		{"none set", "A=1\n",
			"SETUP_CONF_HASH=\x00SETUP_DOCKERFILE_HASH=\x00SETUP_GUI_DETECTED=\x00GPU_ENABLED=\x00USER_UID=\x00"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			rc, stdout, stderr := cli(t, "drift", "stored", writeEnvGenerated(t, tc.env))
			if rc != 0 || string(stdout) != tc.want || len(stderr) != 0 {
				t.Errorf("drift stored = %d, stdout %q, stderr %q; want 0, %q and empty", rc, stdout, stderr, tc.want)
			}
		})
	}
}

func TestDriftStoredOfNoRegularFilePrintsNothing(t *testing.T) {
	dir := t.TempDir()
	fifo := filepath.Join(dir, "fifo")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	for name, path := range map[string]string{"absent": filepath.Join(dir, "absent"), "directory": dir, "fifo": fifo} {
		t.Run(name, func(t *testing.T) {
			rc, stdout, stderr := cli(t, "drift", "stored", path)
			if rc != 0 || len(stdout) != 0 || len(stderr) != 0 {
				t.Errorf("drift stored = %d, stdout %q, stderr %q; want 0 and both empty", rc, stdout, stderr)
			}
		})
	}
}

func TestDriftStoredUnreadableFileIsIO(t *testing.T) {
	path := modeFile(t, ".env.generated", []byte("USER_UID=1\n"), 0)
	defer asNonRoot()()
	_, openErr := os.ReadFile(path)
	if !errors.Is(openErr, syscall.EACCES) {
		t.Fatalf("read %s: err = %v, want EACCES", path, openErr)
	}
	rc, stdout, stderr := cli(t, "drift", "stored", path)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("drift stored = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	if f := refusal(t, stderr, "config_gen_input_unreadable", path); f[7] != openErr.Error() {
		t.Errorf("display = %q, want %q", f[7], openErr)
	}
}

func TestDriftStoredFailedOutputIsIO(t *testing.T) {
	path := writeEnvGenerated(t, "USER_UID=1\n")
	var stderr bytes.Buffer
	if rc := run([]string{"drift", "stored", path}, &faultWriter{limit: 3}, &stderr); rc != 4 {
		t.Errorf("drift stored = %d, want 4", rc)
	}
	if f := refusal(t, stderr.Bytes(), "config_gen_output_failed", path); f[7] != errFault.Error() {
		t.Errorf("display = %q, want %q", f[7], errFault)
	}
}

func TestDriftUsage(t *testing.T) {
	for _, args := range [][]string{
		{"drift"},
		{"drift", "nosuch", "a"},
		{"drift", "stored"},
		{"drift", "stored", "a", "b"},
		{"drift", "conf-hash"},
	} {
		t.Run(strings.Join(args, " "), func(t *testing.T) {
			rc, stdout, stderr := cli(t, args...)
			if rc != 2 || len(stdout) != 0 {
				t.Errorf("run(%q) = %d, stdout %q; want 2 and empty", args, rc, stdout)
			}
			if f := refusal(t, stderr, "config_gen_usage_invalid", ""); !strings.HasPrefix(f[7], "usage: config-gen drift ") {
				t.Errorf("display = %q, want the drift usage", f[7])
			}
		})
	}
}

func TestDriftFailedDiagnosticWriteIsIO(t *testing.T) {
	var stdout bytes.Buffer
	if rc := run([]string{"drift"}, &stdout, &failingWriter{n: 1}); rc != 4 {
		t.Errorf("drift = %d, want 4", rc)
	}
}

func driftGoldenText(rc int, stdout, stderr string) string {
	return "rc=" + strconv.Itoa(rc) + "\nmode=absent\n--- file\n--- stdout\n" + stdout + "--- stderr\n" + stderr
}

func requireDriftGolden(t *testing.T, name, got string) {
	t.Helper()
	want, err := os.ReadFile(testcorpus.Glob(t, "golden/s82/"+name+".golden")[0])
	if err != nil {
		t.Fatal(err)
	}
	if got != string(want) {
		t.Errorf("%s = %q, want golden %q", name, got, want)
	}
}

func TestDriftConfHashMatchesTheShellGolden(t *testing.T) {
	files := testcorpus.Glob(t, "corpus/s82/s82_hash_*.toml")
	if len(files) != 5 {
		t.Fatalf("corpus/s82/s82_hash_*.toml matched %d files, want 5: %q", len(files), files)
	}
	for _, repo := range append(files, filepath.Join(t.TempDir(), "s82_hash_absent.toml")) {
		stem := strings.TrimSuffix(filepath.Base(repo), ".toml")
		t.Run(stem, func(t *testing.T) {
			local := strings.TrimSuffix(repo, ".toml") + ".local"
			rc, stdout, stderr := cli(t, "drift", "conf-hash", repo, local)
			requireDriftGolden(t, stem, driftGoldenText(rc, string(stdout), string(stderr)))
		})
	}
}

func TestDriftConfHashSkipsLayersThatAreNotRegularFiles(t *testing.T) {
	dir := t.TempDir()
	path := func(name string) string { return filepath.Join(dir, name) }
	for name, body := range map[string]string{"a": "a", "b": "b\n"} {
		if err := os.WriteFile(path(name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := errors.Join(os.Mkdir(path("dir"), 0o700), syscall.Mkfifo(path("fifo"), 0o600),
		os.Symlink("a", path("link")), os.Symlink("none", path("dangling"))); err != nil {
		t.Fatal(err)
	}
	const ab = "a63d8014dba891345b30174df2b2a57efbb65b4f9f09b98f245d1b3192277ece\n"
	for _, layers := range [][]string{
		{"a", "b"}, {"a", "none", "b"}, {"a", "dir", "b"}, {"a", "fifo", "b"}, {"link", "dangling", "b"},
	} {
		t.Run(strings.Join(layers, " "), func(t *testing.T) {
			args := []string{"drift", "conf-hash"}
			for _, l := range layers {
				args = append(args, path(l))
			}
			rc, stdout, stderr := cli(t, args...)
			if rc != 0 || string(stdout) != ab || len(stderr) != 0 {
				t.Errorf("drift conf-hash = %d, stdout %q, stderr %q; want 0, %q and empty", rc, stdout, stderr, ab)
			}
		})
	}
}

func TestDriftConfHashUnreadableLayerIsIO(t *testing.T) {
	readable := writeLayer(t, "[a]\n")
	path := modeFile(t, "setup.toml", []byte("[a]\n"), 0)
	if err := errors.Join(os.Chmod(filepath.Dir(filepath.Dir(readable)), 0o755),
		os.Chmod(filepath.Dir(readable), 0o755), os.Chmod(readable, 0o644)); err != nil {
		t.Fatal(err)
	}
	defer asNonRoot()()
	rc, stdout, stderr := cli(t, "drift", "conf-hash", readable, path)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("drift conf-hash = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	refusal(t, stderr, "config_gen_input_unreadable", path)
}

func TestDriftConfHashFailedOutputIsIO(t *testing.T) {
	var stderr bytes.Buffer
	if rc := run([]string{"drift", "conf-hash", writeLayer(t, "[a]\n")}, &faultWriter{limit: 3}, &stderr); rc != 4 {
		t.Errorf("drift conf-hash = %d, want 4", rc)
	}
	refusal(t, stderr.Bytes(), "config_gen_output_failed", "")
}
