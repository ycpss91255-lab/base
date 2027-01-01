package main

import (
	"errors"
	"io"
	"os"
	"strings"
	"syscall"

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
	case len(args) >= 1 && args[0] == "merge":
		return iniMergeFiles(args[1:], stdout, stderr)
	default:
		return reported(fail(stderr, exitUsage, diag.Frame{
			Event: "config_gen_usage_invalid",
			Text:  "usage: ini tokens <file> | ini dump-section <file> <section> | ini merge <file>...",
		}), nil)
	}
	src, err := readINI(args[1], stderr)
	if src == nil {
		return err
	}
	_, err = io.WriteString(stdout, render(string(src)))
	return err
}

func readINI(path string, stderr io.Writer) ([]byte, error) {
	src, err := os.ReadFile(path)
	if err == nil {
		return src, nil
	}
	if errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) || errors.Is(err, syscall.EISDIR) {
		return nil, nil
	}
	return nil, reported(fail(stderr, 4, diag.Frame{
		Event: "config_gen_input_unreadable",
		File:  path,
		Text:  err.Error(),
	}), err)
}

type iniEntry struct{ section, key, value string }

func iniParse(src string) (sections []string, entries []iniEntry) {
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
				sections = append(sections, current)
			}
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if current == "" || !ok {
			continue
		}
		entries = append(entries, iniEntry{current, strings.Trim(k, iniSpace), strings.Trim(v, iniSpace)})
	}
	return sections, entries
}

func iniRender(sections []string, entries []iniEntry) string {
	var out strings.Builder
	for _, s := range sections {
		out.WriteString("section\t" + s + "\n")
	}
	for _, e := range entries {
		out.WriteString("entry\t" + e.section + "\t" + e.key + "\t" + e.value + "\n")
	}
	return out.String()
}

// iniTokens is the tokenizer: section lines first, entry lines after.
func iniTokens(src string) string {
	return iniRender(iniParse(src))
}
