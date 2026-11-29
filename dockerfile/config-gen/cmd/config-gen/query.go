package main

import (
	"errors"
	"fmt"
	"io"
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/load"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/merge"
)

func init() {
	Register("query", query)
}

const queryUsage = "usage: config-gen query [--layers <path>]... effective --format json"

// query is `config-gen query [--layers <path>]... effective --format json`
// (base#2439): it loads and merges the layers and writes merge.JSON to
// stdout, with no trailing newline.
//
//	0  the merge was written
//	1  a layer was refused, or no --layers was given (merge_no_files)
//	2  usage: an unknown query, an unknown or missing format, or an
//	   unknown flag; one config_gen_query_usage frame
//	4  a layer is not readable, or a write failed
func query(args []string, stdout, stderr io.Writer) error {
	paths, err := parseQueryArgs(args)
	if err != nil {
		return writeFrames(stderr, exitUsage, err, frame{event: "config_gen_query_usage", display: err.Error()})
	}
	layers, refusals := load.Load(paths)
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
	if _, err := stdout.Write(merge.JSON(merge.Merge(layers))); err != nil {
		return reported(exitPanic, fmt.Errorf("write output: %w", err))
	}
	return nil
}

// refusalDisplay is the display text of one load refusal.
func refusalDisplay(r load.Refusal) string {
	if r.Text != "" {
		return r.Text
	}
	if d, ok := displays[r.Event]; ok {
		if strings.Contains(d, "%s") {
			return fmt.Sprintf(d, r.Key)
		}
		return d
	}
	return r.Event
}

// parseQueryArgs is the layer list of query's arguments, after checking the
// query name and the format.
func parseQueryArgs(args []string) ([]string, error) {
	var paths []string
	var rest []string
	for i := 0; i < len(args); i++ {
		if args[i] == "--layers" {
			if i+1 >= len(args) {
				return nil, fmt.Errorf("query: --layers needs a path; %s", queryUsage)
			}
			paths = append(paths, args[i+1])
			i++
			continue
		}
		rest = append(rest, args[i])
	}
	if len(rest) == 0 || rest[0] != "effective" {
		name := ""
		if len(rest) > 0 {
			name = rest[0]
		}
		return nil, fmt.Errorf("query: unknown query %q; %s", name, queryUsage)
	}
	if len(rest) != 3 || rest[1] != "--format" {
		return nil, errors.New("query: no --format given; " + queryUsage)
	}
	if rest[2] != "json" {
		return nil, fmt.Errorf("query: unknown format %q; %s", rest[2], queryUsage)
	}
	return paths, nil
}
