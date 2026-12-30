package main

import (
	"fmt"
	"io"
	"os"
	"os/signal"
	"strings"
	"syscall"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/load"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/wire"
)

const exitAbsent = 3

const runUsage = "usage: config-gen run --layers <path>... --format nul [-- <query>...]"

type runState struct {
	Layers  []load.Layer
	Answers []wire.Answer
}

type runFailure struct {
	status int
	frames []frame
}

type runPhase func(*runState) *runFailure
type runQueryFunc func(*runState, []string) (wire.Answer, *runFailure)

type runQuerySpec struct {
	nargs int
	fn    runQueryFunc
}

var runPhases = map[string]runPhase{}
var runQueries = map[string]runQuerySpec{}

func init() {
	Register("run", runRequest)
}

func registerRunPhase(name string, fn runPhase) {
	if name != "check" && name != "render" && name != "commit" {
		panic("invalid run phase: " + name)
	}
	if _, exists := runPhases[name]; exists {
		panic("duplicate run phase: " + name)
	}
	runPhases[name] = fn
}

func registerRunQuery(name string, nargs int, fn runQueryFunc) {
	if _, exists := runQueries[name]; exists || nargs < 0 {
		panic("invalid run query registration: " + name)
	}
	runQueries[name] = runQuerySpec{nargs: nargs, fn: fn}
}

type runCall struct {
	fn   runQueryFunc
	args []string
}

type runPlan struct {
	paths []string
	calls []runCall
}

func (p *runPlan) parse(args []string) error {
	hasFormat := false
	for len(args) > 0 && args[0] != "--" {
		flag := args[0]
		args = args[1:]
		switch flag {
		case "--layers":
			start := len(p.paths)
			for len(args) > 0 && !strings.HasPrefix(args[0], "-") {
				p.paths = append(p.paths, args[0])
				args = args[1:]
			}
			if len(p.paths) == start {
				return fmt.Errorf("run: --layers needs a path")
			}
		case "--format":
			if hasFormat || len(args) == 0 {
				return fmt.Errorf("run: expected --format nul exactly once")
			}
			if args[0] != "nul" {
				return fmt.Errorf("run: unsupported --format %q", args[0])
			}
			hasFormat = true
			args = args[1:]
		default:
			return fmt.Errorf("run: unexpected argument %q", flag)
		}
	}
	if !hasFormat {
		return fmt.Errorf("run: missing --format nul")
	}
	if len(args) > 0 {
		args = args[1:]
	}
	for len(args) > 0 {
		spec, ok := runQueries[args[0]]
		if !ok || spec.nargs >= len(args) {
			return fmt.Errorf("run: unknown or incomplete query %q", args[0])
		}
		end := 1 + spec.nargs
		p.calls = append(p.calls, runCall{spec.fn, args[1:end:end]})
		args = args[end:]
	}
	return nil
}

func (p *runPlan) query(s *runState) *runFailure {
	for _, call := range p.calls {
		answer, failure := call.fn(s, call.args)
		if failure != nil {
			return failure
		}
		s.Answers = append(s.Answers, answer)
	}
	return nil
}

func runRequest(args []string, stdout, stderr io.Writer) error {
	pipe := make(chan os.Signal, 1)
	signal.Notify(pipe, syscall.SIGPIPE)
	defer signal.Stop(pipe)

	var plan runPlan
	if err := plan.parse(args); err != nil {
		return writeFrames(stderr, exitUsage, err, frame{event: "config_gen_run_usage", display: err.Error() + "; " + runUsage})
	}
	layers, refusals := load.Load(plan.paths)
	if len(refusals) > 0 {
		status := exitError
		frames := make([]frame, 0, len(refusals))
		for _, r := range refusals {
			if r.Event == "config_gen_check_input_failed" {
				status = exitPanic
			}
			frames = append(frames, frame{event: r.Event, file: r.Path, line: r.Line, col: r.Col, key: r.Key, display: refusalDisplay(r)})
		}
		return writeFrames(stderr, status, fmt.Errorf("%d diagnostic(s)", len(frames)), frames...)
	}
	state := &runState{Layers: layers}
	for _, phase := range []runPhase{runPhases["check"], plan.query, runPhases["render"], runPhases["commit"]} {
		if phase == nil {
			continue
		}
		if failure := phase(state); failure != nil {
			return writeFrames(stderr, failure.status, fmt.Errorf("run phase failed"), failure.frames...)
		}
	}
	stream, err := wire.Encode(state.Answers)
	if err == nil {
		err = wire.Publish(stdout, stream)
	}
	if err != nil {
		return writeFrames(stderr, exitPanic, err, frame{event: "config_gen_output_failed", display: err.Error()})
	}
	return nil
}
