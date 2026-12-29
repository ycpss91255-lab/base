package main

import (
	"bytes"
	"fmt"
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
			if !strings.Contains(fr[0][6], "build.args") {
				t.Errorf("frame key = %q, want build.args path", fr[0][6])
			}
			if !strings.Contains(fr[0][7], tc.arg) {
				t.Errorf("frame key=%q display=%q, want display to contain %s", fr[0][6], fr[0][7], tc.arg)
			}
		})
	}
}

func TestCheckTargetArchConflictAndAllowedBuildArgs(t *testing.T) {
	refused := []struct {
		name      string
		layers    []string
		wantLayer int
		wantLine  string
	}{
		{
			"same layer",
			[]string{"[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"},
			0, "5",
		},
		{
			"base target_arch and override TARGETARCH",
			[]string{
				"[build]\ntarget_arch = \"arm64\"\n",
				"[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n",
			},
			1, "2",
		},
		{
			"base TARGETARCH and override target_arch",
			[]string{
				"[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n",
				"[build]\ntarget_arch = \"arm64\"\n",
			},
			0, "2",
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
			assertTargetArchFrame(t, fr, paths[tc.wantLayer], tc.wantLine)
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

func assertTargetArchFrame(t *testing.T, fr [][]string, wantFile, wantLine string) {
	t.Helper()
	if len(fr) != 1 {
		t.Fatalf("frames = %q, want 1 frame", fr)
	}
	f := fr[0]
	if f[2] != "conf_build_arg_targetarch_conflict" {
		t.Errorf("frame event = %q, want conf_build_arg_targetarch_conflict", f[2])
	}
	if f[3] != wantFile {
		t.Errorf("frame file = %q, want %q", f[3], wantFile)
	}
	if f[4] != wantLine {
		t.Errorf("frame line = %q, want %q", f[4], wantLine)
	}
	if !strings.Contains(f[7], "TARGETARCH") || !strings.Contains(f[7], "target_arch") {
		t.Errorf("frame display = %q, want TARGETARCH and target_arch", f[7])
	}
	tmpl, ok := wantDisplay[f[2]]
	if !ok {
		t.Fatalf("wantDisplay has no row for %s", f[2])
	}
	if want := fmt.Sprintf(tmpl, f[6]); f[7] != want {
		t.Errorf("frame display = %q, want %q", f[7], want)
	}
}

func TestCheckReservedBuildArgsMergedLayers(t *testing.T) {
	const both = "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
	cases := []struct {
		name     string
		layers   []string
		want     int
		wantLine string
	}{
		{"numbered USER_NAME", []string{"[build]\narg_1 = \"USER_NAME=alice\"\n"}, 1, ""},
		{"empty TARGETARCH with target_arch", []string{"[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"\"\n"}, 1, "5"},
		{"upper layer clears target_arch", []string{both, "[build]\ntarget_arch = \"\"\n"}, 0, ""},
		{"upper layer replaces the args", []string{both, "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"}, 0, ""},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != tc.want {
				t.Fatalf("check = %d, frames = %q; want status %d", status, fr, tc.want)
			}
			if tc.want == 0 {
				if len(fr) != 0 {
					t.Errorf("frames = %q, want none", fr)
				}
				return
			}
			if tc.wantLine != "" {
				assertTargetArchFrame(t, fr, paths[0], tc.wantLine)
				return
			}
			if len(fr) == 0 || fr[0][3] != paths[0] || !strings.Contains(fr[0][7], "build.arg_1") {
				t.Errorf("frames = %q, want file %q and display mentioning build.arg_1", fr, paths[0])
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

func TestCheckTargetArchConflictCrossLayerSource(t *testing.T) {
	const argsLayer = "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
	const archLayer = "[build]\ntarget_arch = \"arm64\"\n"
	cases := []struct {
		name      string
		layers    []string
		wantLayer int
		wantLine  string
	}{
		{"lower TARGETARCH upper target_arch", []string{argsLayer, archLayer}, 0, "6"},
		{"lower target_arch upper TARGETARCH", []string{archLayer, argsLayer}, 1, "6"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != 1 {
				t.Fatalf("check = %d, frames = %q; want status 1", status, fr)
			}
			assertTargetArchFrame(t, fr, paths[tc.wantLayer], tc.wantLine)
		})
	}
}

func TestCheckTargetArchConflictThreeLayerSource(t *testing.T) {
	const argsLayer = "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"
	const replacedLayer = "[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"386\"\n"
	const archLayer = "[build]\ntarget_arch = \"arm64\"\n"
	const unrelatedLayer = "[gui]\nmode = \"off\"\n"
	cases := []struct {
		name   string
		layers []string
	}{
		{"TARGETARCH in the middle layer", []string{archLayer, argsLayer, unrelatedLayer}},
		{"middle TARGETARCH replaces the lower one", []string{replacedLayer, argsLayer, archLayer}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != 1 {
				t.Fatalf("check = %d, frames = %q; want status 1", status, fr)
			}
			assertTargetArchFrame(t, fr, paths[1], "6")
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
			if !strings.Contains(fr[0][7], arg) {
				t.Errorf("frame display = %q, want %s", fr[0][7], arg)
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
			if !strings.Contains(fr[0][7], arg) {
				t.Errorf("frame display = %q, want %s", fr[0][7], arg)
			}
		})
	}
}

func TestCheckReservedBuildArgsKeyWithEquals(t *testing.T) {
	for _, arg := range []string{"USER_NAME", "USER_GROUP", "USER_UID", "USER_GID"} {
		t.Run(arg, func(t *testing.T) {
			path := writeLayer(t, "[[build.args]]\nkey = \""+arg+"=x\"\nvalue = \"y\"\n")
			status, fr := runCheckRaw(t, path)
			if status != 1 || len(fr) == 0 {
				t.Fatalf("check = %d, frames = %q; want status 1 with frame(s)", status, fr)
			}
			if fr[0][3] != path {
				t.Errorf("frame file = %q, want %q", fr[0][3], path)
			}
			if !strings.Contains(fr[0][7], arg) {
				t.Errorf("frame display = %q, want %s", fr[0][7], arg)
			}
		})
	}
	t.Run("TARGETARCH/same_layer", func(t *testing.T) {
		path := writeLayer(t, "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH=x\"\nvalue = \"y\"\n")
		status, fr := runCheckRaw(t, path)
		if status != 1 {
			t.Fatalf("check = %d, frames = %q; want status 1", status, fr)
		}
		assertTargetArchFrame(t, fr, path, "5")
	})
	t.Run("TARGETARCH/cross_layer", func(t *testing.T) {
		lower := writeLayer(t, "[[build.args]]\nkey = \"TARGETARCH=x\"\nvalue = \"y\"\n")
		upper := writeLayer(t, "[build]\ntarget_arch = \"arm64\"\n")
		status, fr := runCheckRaw(t, lower, upper)
		if status != 1 {
			t.Fatalf("check = %d, frames = %q; want status 1", status, fr)
		}
		assertTargetArchFrame(t, fr, lower, "2")
	})
}

func TestCheckNumberedTargetArchConflict(t *testing.T) {
	const arch = "[build]\ntarget_arch = \"arm64\"\n"
	const twoArgs = "[build]\narg_1 = \"PYTHON_VERSION=3.12\"\narg_2 = \"TARGETARCH=amd64\"\n"
	cases := []struct {
		name      string
		layers    []string
		wantLayer int
		wantLine  string
		wantKey   string
	}{
		{"same layer", []string{"[build]\ntarget_arch = \"arm64\"\narg_1 = \"TARGETARCH=amd64\"\n"}, 0, "3", "build.arg_1"},
		{"same layer empty value", []string{"[build]\ntarget_arch = \"arm64\"\narg_2 = \"TARGETARCH=\"\n"}, 0, "3", "build.arg_2"},
		{"lower target_arch upper arg_N", []string{arch, twoArgs}, 1, "3", "build.arg_2"},
		{"lower arg_N upper target_arch", []string{twoArgs, arch}, 0, "3", "build.arg_2"},
		{"three layers middle replaces lower arg_1", []string{"[build]\narg_1 = \"TARGETARCH=386\"\n", "[build]\narg_2 = \"PYTHON_VERSION=3.12\"\narg_1 = \"TARGETARCH=amd64\"\n", arch}, 1, "3", "build.arg_1"},
		{"three layers lower arg_1 kept while middle adds arg_2", []string{"[build]\narg_1 = \"TARGETARCH=amd64\"\n", "[build]\narg_2 = \"PYTHON_VERSION=3.12\"\n", arch}, 0, "2", "build.arg_1"},
		{"three layers middle arg_N with unrelated upper", []string{arch, twoArgs, "[gui]\nmode = \"off\"\n"}, 1, "3", "build.arg_2"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			paths := make([]string, len(tc.layers))
			for i, src := range tc.layers {
				paths[i] = writeLayer(t, src)
			}
			status, fr := runCheckRaw(t, paths...)
			if status != 1 {
				t.Fatalf("check = %d, frames = %q; want status 1", status, fr)
			}
			assertTargetArchFrame(t, fr, paths[tc.wantLayer], tc.wantLine)
			if fr[0][6] != tc.wantKey {
				t.Errorf("frame key = %q, want %q", fr[0][6], tc.wantKey)
			}
		})
	}
}

func TestCheckNumberedBuildArgsAccepted(t *testing.T) {
	const both = "[build]\ntarget_arch = \"arm64\"\narg_1 = \"TARGETARCH=amd64\"\n"
	cases := []struct {
		name   string
		layers []string
	}{
		{"TARGETARCH alone", []string{"[build]\narg_1 = \"TARGETARCH=arm64\"\n"}},
		{"upper layer clears target_arch", []string{both, "[build]\ntarget_arch = \"\"\n"}},
		{"override clears target_arch and sets arg_1", []string{"[build]\ntarget_arch = \"arm64\"\n", "[build]\ntarget_arch = \"\"\narg_1 = \"TARGETARCH=amd64\"\n"}},
		{"upper layer clears conflicting arg_1", []string{both, "[build]\narg_1 = \"\"\n"}},
		{"upper layer replaces conflicting arg_1", []string{both, "[build]\narg_1 = \"PYTHON_VERSION=3.12\"\n"}},
		{"other numbered args with target_arch", []string{"[build]\ntarget_arch = \"arm64\"\narg_1 = \"APT_MIRROR_UBUNTU=mirror.example.org\"\narg_2 = \"APT_MIRROR_DEBIAN=deb.example.org\"\narg_3 = \"TZ=Asia/Tokyo\"\narg_4 = \"PYTHON_VERSION=3.12\"\narg_5 = \"MYARG=TARGETARCH\"\n"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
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
