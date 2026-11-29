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

// iniCmd is `config-gen ini tokens <file>`: it prints the records the shell's
// `_ini_tokenize` collected from the INI file, in one write: a
// `section\t<name>` line per distinct section in first-appearance order,
// then an `entry\t<section>\t<key>\t<value>` line per key=value line in
// file order (base#1758). Comment and blank lines are skipped, key and
// value are trimmed, and a key=value before the first header is dropped. A
// file that cannot be read prints nothing and exits 0, as `[[ -f ]] ||
// return 0` does. `ini dump-section <file> <section>` is documented on
// iniDumpSection and reads the file the same way. Any argv but those two
// exits 2 with one `config_gen_usage_invalid` frame and nothing on stdout.
func iniCmd(args []string, stdout, stderr io.Writer) error {
	var file string
	var render func(src string) string
	switch {
	case len(args) == 2 && args[0] == "tokens":
		file, render = args[1], iniTokens
	case len(args) == 3 && args[0] == "dump-section":
		file, render = args[1], func(src string) string { return iniDumpSection(src, args[2]) }
	default:
		return reported(fail(stderr, exitUsage, diag.Frame{
			Event: "config_gen_usage_invalid",
			Text:  "usage: ini tokens <file> | ini dump-section <file> <section>",
		}), nil)
	}
	src, err := os.ReadFile(file)
	if err != nil {
		return nil
	}
	_, err = io.WriteString(stdout, render(string(src)))
	return err
}

// iniDumpSection is the shell's `_dump_conf_section` awk: the raw lines of
// the section whose header line is exactly `[<section>]`, up to the next
// line starting with `[`, minus comment, blank and empty-value lines
// (base#1759). Repeated sections merge; each kept line ends with a newline.
func iniDumpSection(src, section string) string {
	var out strings.Builder
	in := false
	for _, line := range strings.Split(src, "\n") {
		if line == "["+section+"]" {
			in = true
			continue
		}
		if in && strings.HasPrefix(line, "[") {
			in = false
		}
		if !in {
			continue
		}
		trimmed := strings.TrimLeft(line, iniSpace)
		if trimmed == "" || trimmed[0] == '#' {
			continue
		}
		if key, ok := strings.CutSuffix(strings.TrimRight(line, iniSpace), "="); ok &&
			key != "" && !strings.ContainsAny(key, "#=") {
			continue
		}
		out.WriteString(line + "\n")
	}
	return out.String()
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
