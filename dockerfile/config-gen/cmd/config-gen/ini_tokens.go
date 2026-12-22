package main

import (
	"io"
	"os"
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
)

func init() {
	Register("ini", iniCmd)
}

// iniSpace is bash's [:space:], the set `_ini_tokenize` trims.
const iniSpace = " \t\n\v\f\r"

func iniCmd(args []string, stdout, stderr io.Writer) error {
	var render func(src string) string
	switch {
	case len(args) == 2 && args[0] == "tokens":
		render = iniTokens
	case len(args) == 3 && args[0] == "dump-section":
		render = func(src string) string { return iniDumpSection(src, args[2]) }
	default:
		return reported(fail(stderr, exitUsage, diag.Frame{
			Event: "config_gen_usage_invalid",
			Text:  "usage: ini tokens <file> | ini dump-section <file> <section>",
		}), nil)
	}
	src, err := os.ReadFile(args[1])
	if err != nil {
		return nil
	}
	_, err = io.WriteString(stdout, render(string(src)))
	return err
}

// iniTokens is the tokenizer: section lines first, entry lines after.
func iniTokens(src string) string {
	var sections, entries strings.Builder
	seen := map[string]bool{}
	current := ""
	for _, line := range strings.Split(src, "\n") {
		line = strings.Trim(line, iniSpace)
		if line == "" || line[0] == '#' {
			continue
		}
		if len(line) > 2 && line[0] == '[' && line[len(line)-1] == ']' {
			current = line[1 : len(line)-1]
			if !seen[current] {
				seen[current] = true
				sections.WriteString("section\t" + current + "\n")
			}
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if current == "" || !ok {
			continue
		}
		entries.WriteString("entry\t" + current + "\t" + strings.Trim(k, iniSpace) + "\t" + strings.Trim(v, iniSpace) + "\n")
	}
	return sections.String() + entries.String()
}
