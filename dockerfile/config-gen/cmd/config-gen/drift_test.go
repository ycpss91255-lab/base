package main

import (
	"bytes"
	"encoding/json"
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
		{"drift", "repo-conf"},
		{"drift", "repo-conf", "a", "b"},
		{"drift", "compare"},
		{"drift", "compare", "env"},
		driftCompareArgs("a", "b"),
		driftCompareArgs(),
		{"drift", "compare", "--conf-hash=c", "--dockerfile-hash=d", "--gpu=g", "--gui=g", "env"},
		driftCompareArgs("--nosuch=x", "env"),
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

func driftCompareArgs(envFiles ...string) []string {
	return append([]string{"drift", "compare", "--conf-hash=HASHNOW", "--dockerfile-hash", "DFNOW",
		"--gpu=false", "--gui=false", "--uid=<UID>"}, envFiles...)
}

func driftEvents(t *testing.T, stderr []byte, file string) string {
	t.Helper()
	quote := func(s string) string {
		var b bytes.Buffer
		enc := json.NewEncoder(&b)
		enc.SetEscapeHTML(false)
		if err := enc.Encode(s); err != nil {
			t.Fatal(err)
		}
		return strings.TrimSuffix(b.String(), "\n")
	}
	fields := strings.Split(string(stderr), "\x00")
	if len(fields)%8 != 1 || fields[len(fields)-1] != "" {
		t.Fatalf("stderr %q is not whole 8-field frames", stderr)
	}
	var out strings.Builder
	for i := 0; i+8 <= len(fields); i += 8 {
		f := fields[i : i+8]
		if f[0] != "D" || f[3] != file || f[4] != "" || f[5] != "" || f[6] != "" {
			t.Fatalf("frame %q: want tag D, file %q and no position or key", f, file)
		}
		out.WriteString(strings.ToUpper(f[1]) + " " + f[2] + " display=" + quote(f[7]))
		if detail, ok := strings.CutPrefix(f[7], "  - "); ok {
			out.WriteString(" detail=" + quote(detail))
		}
		out.WriteString("\n")
	}
	return out.String()
}

func TestDriftCompareMatchesTheShellGolden(t *testing.T) {
	files := testcorpus.Glob(t, "corpus/s82/s82_drift_*.env")
	if len(files) != 5 {
		t.Fatalf("corpus/s82/s82_drift_*.env matched %d files, want 5: %q", len(files), files)
	}
	for _, env := range append(files, filepath.Join(t.TempDir(), "s82_drift_absent.env")) {
		stem := strings.TrimSuffix(filepath.Base(env), ".env")
		t.Run(stem, func(t *testing.T) {
			rc, stdout, stderr := cli(t, driftCompareArgs(env)...)
			requireDriftGolden(t, stem, driftGoldenText(rc, string(stdout), driftEvents(t, stderr, env)))
		})
	}
}

func TestDriftCompareTakesEachCurrentValueFromItsFlag(t *testing.T) {
	env := writeEnvGenerated(t, "SETUP_CONF_HASH=c\nSETUP_DOCKERFILE_HASH=d\nGPU_ENABLED=p\nSETUP_GUI_DETECTED=u\nUSER_UID=1\n")
	rc, stdout, stderr := cli(t, "drift", "compare", "--conf-hash=c", "--dockerfile-hash=d", "--gpu=p", "--gui=u", "--uid=1", env)
	if rc != 0 || len(stdout) != 0 || len(stderr) != 0 {
		t.Errorf("drift compare in sync = %d, stdout %q, stderr %q; want 0 and both empty", rc, stdout, stderr)
	}
	rc, _, stderr = cli(t, "drift", "compare", "--conf-hash=c", "--dockerfile-hash=d", "--gpu=", "--gui=u", "--uid=1", env)
	want := "WARN env_drift_detected display=\"drift detected since last setup.sh run:\"\n" +
		"WARN env_drift_detail display=\"  - GPU detection changed: p → \" detail=\"GPU detection changed: p → \"\n"
	if got := driftEvents(t, stderr, env); rc != 1 || got != want {
		t.Errorf("drift compare with an empty --gpu = %d, events %q; want 1, %q", rc, got, want)
	}
}

func TestDriftCompareUnreadableFileIsIO(t *testing.T) {
	path := modeFile(t, ".env.generated", []byte("USER_UID=1\n"), 0)
	defer asNonRoot()()
	rc, stdout, stderr := cli(t, driftCompareArgs(path)...)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("drift compare = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	refusal(t, stderr, "config_gen_input_unreadable", path)
}

func TestDriftCompareFailedEventWriteIsIO(t *testing.T) {
	env := writeEnvGenerated(t, "USER_UID=1\n")
	var stdout bytes.Buffer
	if rc := run(driftCompareArgs(env), &stdout, &failingWriter{n: 1}); rc != 4 || stdout.Len() != 0 {
		t.Errorf("drift compare = %d, stdout %q; want 4 and empty", rc, stdout.String())
	}
}

func TestDriftRepoConfMatchesTheShellGolden(t *testing.T) {
	files := testcorpus.Glob(t, "corpus/s82/s82_fallback_*.toml")
	if len(files) != 3 {
		t.Fatalf("corpus/s82/s82_fallback_*.toml matched %d files, want 3: %q", len(files), files)
	}
	for _, conf := range append(files, filepath.Join(t.TempDir(), "s82_fallback_absent.toml")) {
		stem := strings.TrimSuffix(filepath.Base(conf), ".toml")
		t.Run(stem, func(t *testing.T) {
			rc, stdout, stderr := cli(t, "drift", "repo-conf", conf)
			requireDriftGolden(t, stem, driftGoldenText(rc, string(stdout), driftEvents(t, stderr, conf)))
		})
	}
}

func TestDriftRepoConfInvalidTOMLIsRefused(t *testing.T) {
	path := writeLayer(t, "[a]\nbad bad\n")
	rc, stdout, stderr := cli(t, "drift", "repo-conf", path)
	if rc != 1 || len(stdout) != 0 {
		t.Errorf("drift repo-conf = %d, stdout %q; want 1 and empty", rc, stdout)
	}
	if f := refusal(t, stderr, "conf_toml_parse_failed", path); f[4] != "2" || f[5] == "" || f[5] == "0" {
		t.Errorf("position = %s:%s, want line 2 and a column", f[4], f[5])
	}
}

func TestDriftRepoConfUnreadableFileIsIO(t *testing.T) {
	path := modeFile(t, "setup.toml", []byte("[a]\n"), 0)
	defer asNonRoot()()
	rc, stdout, stderr := cli(t, "drift", "repo-conf", path)
	if rc != 4 || len(stdout) != 0 {
		t.Errorf("drift repo-conf = %d, stdout %q; want 4 and empty", rc, stdout)
	}
	refusal(t, stderr, "config_gen_input_unreadable", path)
}

func TestDriftRepoConfFailedEventWriteIsIO(t *testing.T) {
	var stdout bytes.Buffer
	if rc := run([]string{"drift", "repo-conf", writeLayer(t, "")}, &stdout, &failingWriter{n: 1}); rc != 4 {
		t.Errorf("drift repo-conf = %d, want 4", rc)
	}
}

func TestDriftRepoConfFailedRefusalWriteIsIO(t *testing.T) {
	var stdout bytes.Buffer
	if rc := run([]string{"drift", "repo-conf", writeLayer(t, "bad bad\n")}, &stdout, &failingWriter{n: 1}); rc != 4 {
		t.Errorf("drift repo-conf = %d, want 4", rc)
	}
}
