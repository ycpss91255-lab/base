package main

import (
	"bytes"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/load"
)

// A --layers with no path after it is a usage error (base#2439).
func TestQueryLayersWithoutPath(t *testing.T) {
	status, stdout, stderr := runQuery("query", "effective", "--format", "json", "--layers")
	if status != 2 || stdout != "" || !strings.Contains(stderr, "config_gen_query_usage") {
		t.Errorf("query = %d, stdout %q, stderr %q; want 2, empty, a config_gen_query_usage frame", status, stdout, stderr)
	}
}

// A merge that cannot be written is an I/O error, exit 4 (base#2439).
func TestQueryFailedOutputWriteIsIO(t *testing.T) {
	layer := writeLayer(t, "[deploy]\ngpu_runtime = \"nvidia\"\n")
	var stderr bytes.Buffer
	status := run(queryArgs(layer), &failingWriter{n: 1}, &stderr)
	if status != 4 {
		t.Errorf("query = %d, want 4", status)
	}
}

// A refusal that carries its own text shows that text (base#2439).
func TestQueryRefusalDisplayText(t *testing.T) {
	got := refusalDisplay(load.Refusal{Event: "config_gen_check_input_failed", Text: "denied"})
	if got != "denied" {
		t.Errorf("refusalDisplay = %q, want %q", got, "denied")
	}
}

// A layer path that cannot be opened for a reason other than absence is an
// I/O error, exit 4, whoever runs it (base#2439).
func TestQueryUnopenableLayer(t *testing.T) {
	path := "bad\x00path.toml"
	status, fr := queryRefused(t, path)
	if status != 4 || len(fr) != 1 || fr[0][2] != "config_gen_check_input_failed" {
		t.Errorf("query = %d, frames %q; want 4 and one config_gen_check_input_failed", status, fr)
	}
}
