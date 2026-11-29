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

// iniCmd dispatches `config-gen ini`. `ini tokens <file>` prints the records the shell's
// `_ini_tokenize` collected from the INI file, in one write: a
// `section\t<name>` line per distinct section in first-appearance order,
// then an `entry\t<section>\t<key>\t<value>` line per key=value line in
// file order (base#1758). Comment and blank lines are skipped, key and
// value are trimmed, and a key=value before the first header is dropped. A
// file that cannot be read prints nothing and exits 0, as `[[ -f ]] ||
// return 0` does. `ini blockers <legacy> <root> <template>` is iniBlockers
// (base#1761). Any other argv exits 2 with one `config_gen_usage_invalid`
// frame and nothing on stdout.
func iniCmd(args []string, stdout, stderr io.Writer) error {
	if len(args) == 4 && args[0] == "blockers" {
		return iniBlockers(args[1], args[2], args[3], stdout)
	}
	if len(args) != 2 || args[0] != "tokens" {
		return reported(fail(stderr, exitUsage, diag.Frame{
			Event: "config_gen_usage_invalid",
			Text:  "usage: ini tokens <file> | ini blockers <legacy> <root> <template>",
		}), nil)
	}
	src, err := os.ReadFile(args[1])
	if err != nil {
		return nil
	}
	_, err = io.WriteString(stdout, iniTokens(string(src)))
	return err
}

// iniEntry is one key=value line with the section it sits in.
type iniEntry struct{ section, key, value string }

// iniParse is the tokenizer: the distinct sections in first-appearance order
// and the entries in file order.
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

// iniTokens prints section lines first, entry lines after.
func iniTokens(src string) string {
	var out strings.Builder
	sections, entries := iniParse(src)
	for _, s := range sections {
		out.WriteString("section\t" + s + "\n")
	}
	for _, e := range entries {
		out.WriteString("entry\t" + e.section + "\t" + e.key + "\t" + e.value + "\n")
	}
	return out.String()
}
