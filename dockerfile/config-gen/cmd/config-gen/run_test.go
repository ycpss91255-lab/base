package main

import (
	"bytes"
	"errors"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/wire"
)

func TestRunOrder(t *testing.T) {
	order := []string{"check", "second", "first", "render", "commit"}
	for i, stop := range append(slices.Clone(order), "success") {
		t.Run(stop, func(t *testing.T) {
			paths := []string{writeLayer(t, ""), writeLayer(t, ""), writeLayer(t, "")}
			var calls []string
			var out, diag bytes.Buffer
			status := 1
			if stop == "first" || stop == "second" {
				status = 3
			}
			f := frame{event: "merge_no_files", display: "stop"}
			visit := func(name string, s *runState) *runFailure {
				calls = append(calls, name)
				if out.Len() != 0 {
					t.Errorf("output before %s completed", name)
				}
				if name == "check" {
					assertRunLayers(t, s, paths)
				}
				if name == stop {
					return &runFailure{status: status, frames: []frame{f}}
				}
				return nil
			}
			installRunSteps(t, visit)
			args := []string{"run", "--layers", paths[0], paths[1], "--layers", paths[2], "--format", "nul", "--", "second", "x", "first"}
			rc := run(args, &out, &diag)
			if !slices.Equal(calls, order[:min(i+1, len(order))]) {
				t.Fatalf("calls = %v, stop = %s", calls, stop)
			}
			if stop == "success" {
				want, err := wire.Encode([]wire.Answer{{Present: true}, {}})
				if err != nil || rc != 0 || diag.Len() != 0 || !bytes.Equal(out.Bytes(), want) {
					t.Fatalf("rc %d stdout %q stderr %q encode %v", rc, out.Bytes(), diag.Bytes(), err)
				}
			} else if rc != status || out.Len() != 0 || diag.String() != f.encode() {
				t.Fatalf("rc %d stdout %q stderr %q", rc, out.Bytes(), diag.Bytes())
			}
		})
	}
}

type runBrokenWriter struct {
	bytes.Buffer
	calls int
}

func (w *runBrokenWriter) Write(p []byte) (int, error) {
	w.calls++
	n, _ := w.Buffer.Write(p[:min(4, len(p))])
	return n, errors.New("test write failure")
}

func (w *runBrokenWriter) WriteString(s string) (int, error) {
	return w.Write([]byte(s))
}

func TestRunWriteFailures(t *testing.T) {
	path := writeLayer(t, "")
	args := []string{"run", "--layers", path, "--format", "nul"}
	var out runBrokenWriter
	var diag bytes.Buffer
	rc := run(args, &out, &diag)
	full, err := wire.Encode(nil)
	if err != nil || rc != 4 || out.calls != 1 || !bytes.Equal(out.Bytes(), full[:4]) ||
		bytes.Contains(out.Bytes(), []byte("END")) {
		t.Fatalf("rc %d writes %d prefix %q encode %v", rc, out.calls, out.Bytes(), err)
	}
	assertRunOutputFailure(t, diag.Bytes(), "test write failure")
	var broken runBrokenWriter
	var stdout bytes.Buffer
	if rc := run([]string{"run"}, &stdout, &broken); rc != 4 || stdout.Len() != 0 || broken.calls == 0 {
		t.Fatalf("rc %d stdout %q diagnostics attempted %d", rc, stdout.Bytes(), broken.calls)
	}
}

func assertRunOutputFailure(t *testing.T, diag []byte, detail string) {
	fields := bytes.Split(diag, []byte{0})
	if len(fields) != 9 || string(fields[2]) != "config_gen_output_failed" ||
		!bytes.Contains(fields[7], []byte(detail)) {
		t.Fatalf("diagnostic %q, want output failure containing %q", diag, detail)
	}
}

func TestRunEncodeFailure(t *testing.T) {
	registerRunQuery("invalid", 0, func(s *runState, args []string) (wire.Answer, *runFailure) {
		return wire.Answer{Present: true, Records: []wire.Record{{{Name: "bad", Value: "\x00"}}}}, nil
	})
	t.Cleanup(func() { delete(runQueries, "invalid") })
	rc, out, diag := runQuery("run", "--layers", writeLayer(t, ""), "--format", "nul", "--", "invalid")
	if rc != 4 || out != "" {
		t.Fatalf("rc %d stdout %q", rc, out)
	}
	assertRunOutputFailure(t, []byte(diag), "")
}

func TestRunShortQuery(t *testing.T) {
	installRunSteps(t, func(name string, s *runState) *runFailure {
		t.Fatalf("ran %s before validating all queries", name)
		return nil
	})
	path := writeLayer(t, "[deploy]\nbogus = 1\n")
	rc, out, diag := runQuery("run", "--layers", path, "--format", "nul", "--", "first", "second")
	fields := bytes.Split([]byte(diag), []byte{0})
	if rc != 2 || out != "" || len(fields) != 9 || string(fields[2]) != "config_gen_run_usage" ||
		!bytes.Contains(fields[7], []byte("second")) {
		t.Fatalf("rc %d stdout %q stderr %q", rc, out, diag)
	}
}

func assertRunLayers(t *testing.T, s *runState, paths []string) {
	var got []string
	for _, layer := range s.Layers {
		got = append(got, layer.Path)
	}
	if !slices.Equal(got, paths) {
		t.Fatalf("layers %v, want %v", got, paths)
	}
}

func installRunSteps(t *testing.T, visit func(string, *runState) *runFailure) {
	for _, name := range []string{"commit", "render", "check"} {
		registerRunPhase(name, func(s *runState) *runFailure {
			return visit(name, s)
		})
		t.Cleanup(func() { delete(runPhases, name) })
	}
	registerRunQuery("first", 0, func(s *runState, args []string) (wire.Answer, *runFailure) {
		if len(args) != 0 {
			t.Fatalf("first args %q", args)
		}
		return wire.Answer{}, visit("first", s)
	})
	t.Cleanup(func() { delete(runQueries, "first") })
	registerRunQuery("second", 1, func(s *runState, args []string) (wire.Answer, *runFailure) {
		if !slices.Equal(args, []string{"x"}) {
			t.Fatalf("second args %q", args)
		}
		return wire.Answer{Present: true}, visit("second", s)
	})
	t.Cleanup(func() { delete(runQueries, "second") })
}

func TestRunRegistration(t *testing.T) {
	installRunSteps(t, func(string, *runState) *runFailure { return nil })
	for _, name := range []string{"load", "query", "other", "check", "first", "negative"} {
		t.Run(name, func(t *testing.T) {
			defer func() {
				if recover() == nil {
					t.Errorf("registration of %s succeeded", name)
				}
			}()
			switch name {
			case "negative":
				t.Cleanup(func() { delete(runQueries, name) })
				registerRunQuery(name, -1, nil)
			case "first":
				registerRunQuery(name, 1, nil)
			default:
				registerRunPhase(name, nil)
			}
		})
	}
}

func TestRunUsage(t *testing.T) {
	installRunSteps(t, func(name string, s *runState) *runFailure {
		t.Errorf("ran %s on a usage error", name)
		return nil
	})
	bad := writeLayer(t, "[deploy]\nbogus = 1\n")
	cases := []struct {
		name, token string
		args        []string
	}{
		{"no arguments", "--format", nil},
		{"no format", "--format", []string{"--layers", bad}},
		{"format without a value", "--format", []string{"--layers", bad, "--format"}},
		{"format twice", "--format", []string{"--format", "nul", "--layers", bad, "--format", "nul"}},
		{"json format", "json", []string{"--layers", bad, "--format", "json"}},
		{"layers without a path", "--layers", []string{"--layers", "--format", "nul"}},
		{"second layers without a path", "--layers", []string{"--layers", bad, "--format", "nul", "--layers"}},
		{"facts", "--facts", []string{"--layers", bad, "--format", "nul", "--facts", "x"}},
		{"out dir", "--out-dir", []string{"--layers", bad, "--format", "nul", "--out-dir", "x"}},
		{"render", "--render", []string{"--layers", bad, "--format", "nul", "--render", "x"}},
		{"unknown flag", "--unknown", []string{"--unknown", "--layers", bad, "--format", "nul"}},
		{"extra argument", "extra", []string{"--layers", bad, "--format", "nul", "extra"}},
		{"unknown query", "mystery", []string{"--layers", bad, "--format", "nul", "--", "mystery"}},
		{"unknown later query", "mystery", []string{"--layers", bad, "--format", "nul", "--", "first", "mystery"}},
		{"surplus query argument", "surplus", []string{"--layers", bad, "--format", "nul", "--", "second", "x", "surplus"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			rc, out, diag := runQuery(append([]string{"run"}, c.args...)...)
			fields := strings.Split(diag, "\x00")
			if rc != 2 || out != "" || len(fields) != 9 || fields[2] != "config_gen_run_usage" ||
				!strings.Contains(strings.SplitN(fields[7], "usage:", 2)[0], c.token) {
				t.Fatalf("rc %d stdout %q stderr %q, want usage naming %q", rc, out, diag, c.token)
			}
		})
	}
}

func TestRunLoadRefusals(t *testing.T) {
	installRunSteps(t, func(name string, s *runState) *runFailure {
		t.Errorf("ran %s after a refused load", name)
		return nil
	})
	bad := writeLayer(t, "[deploy]\nbogus = 1\n")
	unreadable := filepath.Join(writeLayer(t, ""), "child")
	cases := []struct {
		name   string
		layers []string
		status int
		want   [][]string
	}{
		{"no layers", nil, 1, [][]string{{"merge_no_files", "", "0", "0", ""}}},
		{"refused", []string{bad}, 1, [][]string{{"conf_unknown_key", bad, "2", "1", "deploy.bogus"}}},
		{"unreadable last", []string{bad, unreadable}, 4, [][]string{
			{"conf_unknown_key", bad, "2", "1", "deploy.bogus"},
			{"config_gen_check_input_failed", unreadable, "0", "0", ""},
		}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			args := []string{"run", "--format", "nul"}
			if len(c.layers) > 0 {
				args = append(append(args, "--layers"), c.layers...)
			}
			args = append(args, "--", "first")
			rc, out, diag := runQuery(args...)
			fields := strings.Split(diag, "\x00")
			if rc != c.status || out != "" || len(fields) != 8*len(c.want)+1 {
				t.Fatalf("rc %d stdout %q stderr %q", rc, out, diag)
			}
			for i, want := range c.want {
				if got := fields[8*i+2 : 8*i+7]; !slices.Equal(got, want) {
					t.Errorf("frame %d = %q, want %q", i, got, want)
				}
			}
			var stdout bytes.Buffer
			var broken runBrokenWriter
			if rc := run(args, &stdout, &broken); rc != 4 || stdout.Len() != 0 || broken.calls == 0 {
				t.Errorf("unwritable diagnostics: rc %d stdout %q calls %d", rc, stdout.Bytes(), broken.calls)
			}
		})
	}
}

func TestRunAnswersReachLaterPhases(t *testing.T) {
	seen := map[string][]wire.Answer{}
	installRunSteps(t, func(name string, s *runState) *runFailure {
		seen[name] = slices.Clone(s.Answers)
		return nil
	})
	rc, out, diag := runQuery("run", "--layers", writeLayer(t, ""), "--format", "nul", "--", "second", "x", "first")
	want := "CG1\x00A\x000\x00present\x000\x00A\x001\x00absent\x000\x00END\x002\x00"
	if rc != 0 || out != want || diag != "" {
		t.Fatalf("rc %d stdout %q stderr %q", rc, out, diag)
	}
	if len(seen["check"]) != 0 {
		t.Errorf("check saw answers %v before any query ran", seen["check"])
	}
	for _, name := range []string{"render", "commit"} {
		if got, err := wire.Encode(seen[name]); err != nil || string(got) != want {
			t.Errorf("%s saw answers %v, encode %v", name, seen[name], err)
		}
	}
}

func TestRunFailureFrames(t *testing.T) {
	if exitAbsent != 3 {
		t.Fatalf("exitAbsent = %d, want 3", exitAbsent)
	}
	installRunSteps(t, func(name string, s *runState) *runFailure {
		if name != "first" {
			return nil
		}
		return &runFailure{status: 3, frames: []frame{
			{event: "merge_no_files", key: "a", display: "one"},
			{event: "merge_no_files", key: "b", display: "two"},
		}}
	})
	args := []string{"run", "--layers", writeLayer(t, ""), "--format", "nul", "--", "first"}
	rc, out, diag := runQuery(args...)
	want := "D\x00error\x00merge_no_files\x00\x000\x000\x00a\x00one\x00" +
		"D\x00error\x00merge_no_files\x00\x000\x000\x00b\x00two\x00"
	if rc != 3 || out != "" || diag != want {
		t.Fatalf("rc %d stdout %q stderr %q", rc, out, diag)
	}
	var stdout bytes.Buffer
	var broken runBrokenWriter
	if rc := run(args, &stdout, &broken); rc != 4 || stdout.Len() != 0 || broken.calls == 0 {
		t.Fatalf("unwritable diagnostics: rc %d stdout %q calls %d", rc, stdout.Bytes(), broken.calls)
	}
}
