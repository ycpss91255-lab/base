package main

import (
	"bytes"
	"strings"
	"testing"
)

func runCheckRaw(t *testing.T, paths ...string) (int, [][]string) {
	t.Helper()
	var stdout, stderr bytes.Buffer
	args := append([]string{"check"}, paths...)
	status := run(args, &stdout, &stderr)
	if stdout.Len() != 0 {
		t.Errorf("check %v: stdout = %q, want empty", paths, stdout.String())
	}
	return status, frames(t, stderr.String())
}

func TestCheckReservedUserBuildArgs(t *testing.T) {
	cases := []struct {
		name string
		arg  string
		src  string
	}{
		{"USER_NAME value", "USER_NAME", "[[build.args]]\nkey = \"USER_NAME\"\nvalue = \"alice\"\n"},
		{"USER_NAME empty", "USER_NAME", "[[build.args]]\nkey = \"USER_NAME\"\nvalue = \"\"\n"},
		{"USER_GROUP spaces", "USER_GROUP", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"domain admins\"\n"},
		{"USER_GROUP valid", "USER_GROUP", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"staff\"\n"},
		{"USER_GROUP empty", "USER_GROUP", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"\"\n"},
		{"USER_UID value", "USER_UID", "[[build.args]]\nkey = \"USER_UID\"\nvalue = \"1000\"\n"},
		{"USER_UID empty", "USER_UID", "[[build.args]]\nkey = \"USER_UID\"\nvalue = \"\"\n"},
		{"USER_GID value", "USER_GID", "[[build.args]]\nkey = \"USER_GID\"\nvalue = \"1000\"\n"},
		{"USER_GID empty", "USER_GID", "[[build.args]]\nkey = \"USER_GID\"\nvalue = \"\"\n"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			path := writeLayer(t, tc.src)
			status, fr := runCheckRaw(t, path)
			if status != 1 || len(fr) == 0 {
				t.Fatalf("check = %d, frames = %q; want status 1 with frame(s)", status, fr)
			}
			if fr[0][3] != path {
				t.Errorf("frame file = %q, want %q", fr[0][3], path)
			}
			if !strings.Contains(fr[0][7], tc.arg) && !strings.Contains(fr[0][6], "build.args") {
				t.Errorf("frame key=%q display=%q, want reference to %s or build.args", fr[0][6], fr[0][7], tc.arg)
			}
		})
	}
}

func TestCheckTargetArchConflictAndAllowedBuildArgs(t *testing.T) {
	refused := []struct {
		name   string
		layers []string
	}{
		{
			"same layer",
			[]string{"[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"},
		},
		{
			"base target_arch and override TARGETARCH",
			[]string{
				"[build]\ntarget_arch = \"arm64\"\n",
				"[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n",
			},
		},
		{
			"base TARGETARCH and override target_arch",
			[]string{
				"[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n",
				"[build]\ntarget_arch = \"arm64\"\n",
			},
		},
	}
	for _, tc := range refused {
		t.Run("refuse/"+tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != 1 || len(fr) == 0 {
				t.Fatalf("check = %d, frames = %q; want status 1 with frame(s)", status, fr)
			}
		})
	}

	accepted := []struct {
		name   string
		layers []string
	}{
		{"TARGETARCH alone", []string{"[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"arm64\"\n"}},
		{
			"target_arch cleared by upper layer",
			[]string{
				"[build]\ntarget_arch = \"arm64\"\n",
				"[build]\ntarget_arch = \"\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n",
			},
		},
		{"APT_MIRROR_UBUNTU", []string{"[[build.args]]\nkey = \"APT_MIRROR_UBUNTU\"\nvalue = \"mirror.example.org\"\n"}},
		{"APT_MIRROR_DEBIAN", []string{"[[build.args]]\nkey = \"APT_MIRROR_DEBIAN\"\nvalue = \"deb.example.org\"\n"}},
		{"TZ", []string{"[[build.args]]\nkey = \"TZ\"\nvalue = \"Asia/Tokyo\"\n"}},
		{"custom and similar", []string{"[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n\n[[build.args]]\nkey = \"MY_USER_GROUP\"\nvalue = \"custom\"\n"}},
	}
	for _, tc := range accepted {
		t.Run("accept/"+tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != 0 || len(fr) != 0 {
				t.Fatalf("check = %d, frames = %q; want status 0 and no frame", status, fr)
			}
		})
	}
}

func TestCheckReservedBuildArgsMergedLayers(t *testing.T) {
	const both = "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
	cases := []struct {
		name   string
		layers []string
		want   int
	}{
		{"numbered USER_NAME", []string{"[build]\narg_1 = \"USER_NAME=alice\"\n"}, 1},
		{"empty TARGETARCH with target_arch", []string{"[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"\"\n"}, 1},
		{"upper layer clears target_arch", []string{both, "[build]\ntarget_arch = \"\"\n"}, 0},
		{"upper layer replaces the args", []string{both, "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"}, 0},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			if status, fr := runCheckRaw(t, paths...); status != tc.want {
				t.Fatalf("check = %d, frames = %q; want status %d", status, fr, tc.want)
			}
		})
	}
}

func TestQueryEffectiveResolvedTargetArchConflict(t *testing.T) {
	const both = "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
	cases := []struct {
		name  string
		upper string
	}{
		{"upper layer clears target_arch", "[build]\ntarget_arch = \"\"\n"},
		{"upper layer replaces args", "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			lower := writeLayer(t, both)
			upper := writeLayer(t, tc.upper)
			status, stdout, stderr := runQuery(queryArgs(lower, upper)...)
			if status != 0 || stderr != "" || stdout == "" {
				t.Fatalf("query = %d, stdout %q, stderr %q; want status 0 with non-empty JSON and empty stderr", status, stdout, stderr)
			}
		})
	}
}

func TestCheckReservedUserBuildArgsInAnyLayer(t *testing.T) {
	const custom = "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"
	for _, arg := range []string{"USER_NAME", "USER_GROUP", "USER_UID", "USER_GID"} {
		reserved := "[[build.args]]\nkey = \"" + arg + "\"\nvalue = \"val\"\n"
		t.Run("lower/"+arg, func(t *testing.T) {
			lower := writeLayer(t, reserved)
			upper := writeLayer(t, custom)
			status, fr := runCheckRaw(t, lower, upper)
			if status != 1 || len(fr) == 0 {
				t.Fatalf("check = %d, frames = %q; want status 1 with frame(s)", status, fr)
			}
			if fr[0][3] != lower {
				t.Errorf("frame file = %q, want lower layer %q", fr[0][3], lower)
			}
		})
		t.Run("upper/"+arg, func(t *testing.T) {
			lower := writeLayer(t, custom)
			upper := writeLayer(t, reserved)
			status, fr := runCheckRaw(t, lower, upper)
			if status != 1 || len(fr) == 0 {
				t.Fatalf("check = %d, frames = %q; want status 1 with frame(s)", status, fr)
			}
			if fr[0][3] != upper {
				t.Errorf("frame file = %q, want upper layer %q", fr[0][3], upper)
			}
		})
	}
}
