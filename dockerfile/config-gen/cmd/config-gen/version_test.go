package main

import (
	"bytes"
	"runtime"
	"strings"
	"testing"
)

// config-gen version prints the toolchain it was built with as its first
// line, "toolchain <x.y.z>" (base#2022), then "digest unstamped" when no
// content digest was stamped at build time (base#2033).
func TestVersionPrintsToolchainLine(t *testing.T) {
	var stdout, stderr bytes.Buffer
	got := run([]string{"version"}, &stdout, &stderr)
	if got != 0 {
		t.Fatalf("run(version) = %d, want 0 (stderr %q)", got, stderr.String())
	}
	want := "toolchain " + strings.TrimPrefix(runtime.Version(), "go") + "\ndigest unstamped\n"
	if stdout.String() != want {
		t.Fatalf("stdout = %q, want %q", stdout.String(), want)
	}
	if stderr.Len() != 0 {
		t.Fatalf("stderr = %q, want empty", stderr.String())
	}
}

// A build stamped with -X main.contentDigest=<digest> prints it on the second
// line (base#2033).
func TestVersionPrintsStampedDigest(t *testing.T) {
	old := contentDigest
	contentDigest = "0123456789ab"
	t.Cleanup(func() { contentDigest = old })
	var stdout, stderr bytes.Buffer
	got := run([]string{"version"}, &stdout, &stderr)
	if got != 0 {
		t.Fatalf("run(version) = %d, want 0 (stderr %q)", got, stderr.String())
	}
	want := "toolchain " + strings.TrimPrefix(runtime.Version(), "go") + "\ndigest 0123456789ab\n"
	if stdout.String() != want {
		t.Fatalf("stdout = %q, want %q", stdout.String(), want)
	}
	if stderr.Len() != 0 {
		t.Fatalf("stderr = %q, want empty", stderr.String())
	}
}

// A build whose -X main.contentDigest= value is empty (CONFIG_GEN_DIGEST
// unset, base#2034) overwrites the default with ""; version prints
// "digest unstamped" for it as for a plain go build.
func TestVersionEmptyDigestPrintsUnstamped(t *testing.T) {
	old := contentDigest
	contentDigest = ""
	t.Cleanup(func() { contentDigest = old })
	var stdout, stderr bytes.Buffer
	got := run([]string{"version"}, &stdout, &stderr)
	if got != 0 {
		t.Fatalf("run(version) = %d, want 0 (stderr %q)", got, stderr.String())
	}
	want := "toolchain " + strings.TrimPrefix(runtime.Version(), "go") + "\ndigest unstamped\n"
	if stdout.String() != want {
		t.Fatalf("stdout = %q, want %q", stdout.String(), want)
	}
}

func TestVersionOtherArgumentKeepsOutput(t *testing.T) {
	var stdout, stderr bytes.Buffer
	if got := run([]string{"version", "other"}, &stdout, &stderr); got != 0 {
		t.Fatalf("run(version other) = %d, want 0 (stderr %q)", got, stderr.String())
	}
	want := "toolchain " + strings.TrimPrefix(runtime.Version(), "go") + "\ndigest unstamped\n"
	if stdout.String() != want {
		t.Fatalf("stdout = %q, want %q", stdout.String(), want)
	}
	if stderr.Len() != 0 {
		t.Fatalf("stderr = %q, want empty", stderr.String())
	}
}

func TestVersionValid(t *testing.T) {
	for _, tc := range []struct {
		values []string
		code   int
	}{
		{[]string{"v1.2.3"}, 0},
		{[]string{""}, 1},
		{[]string{" v1.2.3"}, 1},
		{nil, 2},
		{[]string{"v1.2.3", "v2.3.4"}, 2},
	} {
		var stdout, stderr bytes.Buffer
		args := append([]string{"version", "valid"}, tc.values...)
		if got := run(args, &stdout, &stderr); got != tc.code || stdout.Len() != 0 {
			t.Errorf("run(%q) = %d, stdout %q, want %d and empty stdout", args, got, stdout.String(), tc.code)
		}
		if tc.code == 2 {
			frame := refusal(t, stderr.Bytes(), "config_gen_usage_invalid", "")
			if frame[7] != "usage: version valid <version>" {
				t.Errorf("run(%q) usage = %q", args, frame[7])
			}
		} else if stderr.Len() != 0 {
			t.Errorf("run(%q) stderr = %q, want empty", args, stderr.String())
		}
	}
}
