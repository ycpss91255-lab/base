package buildgate

import (
	"bytes"
	"encoding/json"
	"regexp"
)

var (
	diagnostic = regexp.MustCompile(`\.go:[0-9]+:[0-9]+: `)
	unreliable = regexp.MustCompile(`^fork/exec |signal: killed|out of memory|cannot allocate memory|no space left on device|\[setup failed\]`)
)

type TestFailure struct {
	partial []byte
	failed  bool
	unsure  bool
}

func (f *TestFailure) Write(p []byte) (int, error) {
	f.partial = append(f.partial, p...)
	for {
		line, rest, ok := bytes.Cut(f.partial, []byte("\n"))
		if !ok {
			return len(p), nil
		}
		f.read(line)
		f.partial = rest
	}
}

func (f *TestFailure) read(line []byte) {
	var e struct{ Action, Output, FailedBuild string }
	if json.Unmarshal(line, &e) != nil {
		return
	}
	switch {
	case unreliable.MatchString(e.Output):
		f.unsure = true
	case e.Action == "fail" && e.FailedBuild == "",
		e.Action == "build-output" && diagnostic.MatchString(e.Output):
		f.failed = true
	}
}

func (f *TestFailure) ByMutant() bool {
	return f.failed && !f.unsure
}
