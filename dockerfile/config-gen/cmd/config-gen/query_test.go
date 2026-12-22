package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

// `config-gen query --layers <path>... effective --format json` loads and
// merges the layers and writes the merge.JSON bytes to stdout, with no
// trailing newline (base#2439). The expected strings below are the
// literals the issue's acceptance criteria state.

// runQuery runs config-gen with args and returns the status and both
// streams.
func runQuery(args ...string) (int, string, string) {
	var stdout, stderr bytes.Buffer
	status := run(args, &stdout, &stderr)
	return status, stdout.String(), stderr.String()
}

// queryArgs is `query --layers p1 --layers p2 ... effective --format json`.
func queryArgs(paths ...string) []string {
	args := []string{"query"}
	for _, p := range paths {
		args = append(args, "--layers", p)
	}
	return append(args, "effective", "--format", "json")
}

func TestQueryEffectiveJSON(t *testing.T) {
	nvidia := writeLayer(t, "[deploy]\ngpu_runtime = \"nvidia\"\n")
	lowerMode := writeLayer(t, "[deploy]\ngpu_mode = \"auto\"\ngpu_runtime = \"nvidia\"\n")
	upperOff := writeLayer(t, "[deploy]\ngpu_runtime = \"off\"\n")
	upperAlias := writeLayer(t, "[deploy]\nruntime = \"off\"\n")
	absent := filepath.Join(t.TempDir(), "absent.toml")

	cases := []struct {
		name   string
		layers []string
		want   string
	}{
		{"one layer", []string{nvidia}, `{"deploy": {"gpu_runtime": "nvidia"}}`},
		{"an absent layer is skipped", []string{absent, nvidia}, `{"deploy": {"gpu_runtime": "nvidia"}}`},
		{"key-level merge", []string{lowerMode, upperOff}, `{"deploy": {"gpu_mode": "auto", "gpu_runtime": "off"}}`},
		{"alias un-inherit", []string{nvidia, upperAlias}, `{"deploy": {"runtime": "off"}}`},
		{"every layer absent", []string{absent}, `{}`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			status, stdout, stderr := runQuery(queryArgs(c.layers...)...)
			if status != 0 || stderr != "" || stdout != c.want {
				t.Errorf("query = %d, stdout %q, stderr %q; want 0, %q, empty", status, stdout, stderr, c.want)
			}
		})
	}
}

// The same layers give the same bytes on every run.
func TestQueryEffectiveJSONRepeats(t *testing.T) {
	lower := writeLayer(t, "[deploy]\ngpu_mode = \"auto\"\ngpu_runtime = \"nvidia\"\n")
	upper := writeLayer(t, "[deploy]\ngpu_runtime = \"off\"\n")
	_, first, _ := runQuery(queryArgs(lower, upper)...)
	if first == "" {
		t.Fatal("query wrote nothing")
	}
	for i := 0; i < 50; i++ {
		if _, got, _ := runQuery(queryArgs(lower, upper)...); got != first {
			t.Fatalf("run %d stdout = %q, want %q", i, got, first)
		}
	}
}

func TestQueryUsage(t *testing.T) {
	layer := writeLayer(t, "[deploy]\ngpu_runtime = \"nvidia\"\n")
	cases := []struct {
		name string
		args []string
		in   string
	}{
		{"unknown query", []string{"query", "--layers", layer, "other", "--format", "json"}, "other"},
		{"unknown format", []string{"query", "--layers", layer, "effective", "--format", "yaml"}, "yaml"},
		{"no format", []string{"query", "--layers", layer, "effective"}, "format"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			status, stdout, stderr := runQuery(c.args...)
			if status != 2 || stdout != "" || !strings.Contains(stderr, c.in) {
				t.Errorf("query = %d, stdout %q, stderr %q; want 2, empty, stderr naming %q", status, stdout, stderr, c.in)
			}
		})
	}
}

// queryRefused runs query over paths and returns the status and frames,
// with stdout required empty.
func queryRefused(t *testing.T, paths ...string) (int, [][]string) {
	t.Helper()
	status, stdout, stderr := runQuery(queryArgs(paths...)...)
	if stdout != "" {
		t.Errorf("query stdout = %q, want empty", stdout)
	}
	return status, frames(t, stderr)
}

func TestQueryNoLayers(t *testing.T) {
	status, stdout, stderr := runQuery("query", "effective", "--format", "json")
	fr := frames(t, stderr)
	if status != 1 || stdout != "" || len(fr) != 1 || fr[0][2] != "merge_no_files" || fr[0][3] != "" {
		t.Errorf("query = %d, stdout %q, frames %q; want 1, empty, one merge_no_files with no file", status, stdout, fr)
	}
}

// A refused layer is reported as `check` reports it, but with the layer's
// own path as the file.
func TestQueryRefusalMatchesCheck(t *testing.T) {
	bad := writeLayer(t, "[deploy]\nbogus = 1\n")
	good := writeLayer(t, "[deploy]\ngpu_runtime = \"nvidia\"\n")

	_, want := runCheck(t, bad)
	if len(want) == 0 {
		t.Fatal("check reported nothing for the bad layer")
	}
	status, got := queryRefused(t, good, bad)
	if status != 1 || len(got) != len(want) {
		t.Fatalf("query = %d, frames %q; want 1 and %d frames like check", status, got, len(want))
	}
	for i := range want {
		for _, col := range []int{2, 3, 4, 5, 6} {
			if got[i][col] != want[i][col] {
				t.Errorf("frame %d field %d = %q, want check's %q", i, col, got[i][col], want[i][col])
			}
		}
		if got[i][3] != bad {
			t.Errorf("frame %d file = %q, want the layer's path %q", i, got[i][3], bad)
		}
	}
}

func TestQueryLayerNotRegular(t *testing.T) {
	dir := t.TempDir()
	fifo := filepath.Join(t.TempDir(), "fifo.toml")
	if err := syscall.Mkfifo(fifo, 0o600); err != nil {
		t.Fatal(err)
	}
	for name, path := range map[string]string{"directory": dir, "FIFO": fifo} {
		t.Run(name, func(t *testing.T) {
			status, fr := queryRefused(t, path)
			if status != 1 || len(fr) != 1 || fr[0][2] != "merge_layer_not_regular" || fr[0][3] != path {
				t.Errorf("query = %d, frames %q; want 1 and one merge_layer_not_regular naming %q", status, fr, path)
			}
		})
	}
}

func TestQueryUnreadableLayer(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("root reads a mode 000 file")
	}
	path := writeLayer(t, "[deploy]\ngpu_runtime = \"nvidia\"\n")
	if err := os.Chmod(path, 0); err != nil {
		t.Fatal(err)
	}
	status, fr := queryRefused(t, path)
	if status != 4 || len(fr) != 1 || fr[0][2] != "config_gen_check_input_failed" || fr[0][3] != path {
		t.Errorf("query = %d, frames %q; want 4 and one config_gen_check_input_failed naming %q", status, fr, path)
	}
}

// Every refused layer is listed, in --layers order, not only the first.
func TestQueryRefusalsInLayerOrder(t *testing.T) {
	first := writeLayer(t, "[deploy]\nbogus = 1\n")
	second := writeLayer(t, "[deploy]\nbogus = 2\n")
	status, fr := queryRefused(t, first, second)
	if status != 1 || len(fr) != 2 || fr[0][3] != first || fr[1][3] != second {
		t.Errorf("query = %d, frames %q; want 1 and two frames naming %q then %q", status, fr, first, second)
	}
}
