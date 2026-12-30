package main

import (
	"bytes"
	"testing"
)

func TestIniOutputFailed(t *testing.T) {
	src := modeFile(t, "input.conf", []byte("[a]\nx = 1\n"), 0o600)
	for _, args := range [][]string{
		{"ini", "tokens", src},
		{"ini", "dump-section", src, "a"},
		{"ini", "merge", src},
	} {
		t.Run(args[1], func(t *testing.T) {
			var stderr bytes.Buffer
			rc := run(args, &faultWriter{limit: 1}, &stderr)
			if rc != 4 {
				t.Errorf("exit code = %d, want 4 (stderr %q)", rc, stderr.Bytes())
			}
			frame := refusal(t, stderr.Bytes(), "config_gen_output_failed", "")
			if frame[7] != errFault.Error() {
				t.Errorf("frame text = %q, want %q", frame[7], errFault)
			}
		})
	}
}
