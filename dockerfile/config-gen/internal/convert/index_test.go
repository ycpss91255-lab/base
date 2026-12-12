package convert

import (
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func TestArraysRefusesIndex(t *testing.T) {
	cases := []struct {
		name, section string
		in            []Entry
		key           string
	}{
		{"padded", "volumes", []Entry{{"mount_1", "/a:/b"}, {"mount_01", "/data:/data"}}, "volumes.mount_01"},
		{"padded to three digits", "volumes", []Entry{{"mount_001", "/data:/data"}}, "volumes.mount_001"},
		{"zero", "volumes", []Entry{{"mount_0", "/data:/data"}}, "volumes.mount_0"},
		{"past the int range", "volumes", []Entry{{"mount_9223372036854775808", "/data:/data"}}, "volumes.mount_9223372036854775808"},
		{"wraps to one", "volumes", []Entry{{"mount_18446744073709551617", "/data:/data"}}, "volumes.mount_18446744073709551617"},
		{"first refused key is named", "network", []Entry{{"port_00", "1"}, {"port_01", "2"}}, "network.port_00"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := Arrays(c.section, c.in)
			var refused *IndexError
			if !errors.As(err, &refused) {
				t.Fatalf("Arrays(%q, %v) = (%q, %v), want an *IndexError", c.section, c.in, got, err)
			}
			if got != "" {
				t.Errorf("Arrays(%q, %v) wrote %q beside its refusal", c.section, c.in, got)
			}
			if refused.Key != c.key || !strings.Contains(err.Error(), c.key) {
				t.Errorf("refusal names %q (%v), want %q", refused.Key, err, c.key)
			}
		})
	}
}

func TestIndexErrorFrame(t *testing.T) {
	want := diag.Frame{
		Sev:   "warn",
		Event: "ini_to_toml_index_unrepresentable",
		File:  "x/.setup.conf",
		Key:   "volumes.mount_01",
		Text:  "volumes.mount_01: the index is not the plain decimal spelling of a 1-based position",
	}
	if got := (&IndexError{Key: "volumes.mount_01"}).Frame("x/.setup.conf"); got != want {
		t.Errorf("Frame = %+v, want %+v", got, want)
	}
}

func TestArraysRefusalMatchesShellGolden(t *testing.T) {
	for stem, key := range map[string]string{
		"s32_padded_index": "network.port_01",
		"s32_zero_index":   "network.port_0",
	} {
		t.Run(stem, func(t *testing.T) {
			declined, err := os.ReadFile(testcorpus.Glob(t, "golden/s32/"+stem+".declined")[0])
			if err != nil {
				t.Fatal(err)
			}
			event, _, _ := strings.Cut(string(declined), "\n")
			section, entries := readSection(t, testcorpus.Glob(t, "corpus/s32/"+stem+".ini")[0])
			got, err := Arrays(section, entries)
			var refused *IndexError
			if !errors.As(err, &refused) {
				t.Fatalf("Arrays(%q, %v) = (%q, %v), want an *IndexError", section, entries, got, err)
			}
			f := refused.Frame("")
			if got != "" || f.Event != event || f.Key != key {
				t.Errorf("refusal = (%q, %q, %q), want (\"\", %q, %q)", got, f.Event, f.Key, event, key)
			}
		})
	}
}
