package main

import (
	"bytes"
	"errors"
	"slices"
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
	for _, name := range []string{"load", "query", "other", "check", "first"} {
		t.Run(name, func(t *testing.T) {
			defer func() {
				if recover() == nil {
					t.Errorf("registration of %s succeeded", name)
				}
			}()
			if name == "first" {
				registerRunQuery(name, 1, nil)
			} else {
				registerRunPhase(name, nil)
			}
		})
	}
}
