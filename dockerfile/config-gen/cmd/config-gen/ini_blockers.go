package main

import (
	"io"
	"os"
	"strings"
)

// iniBlockers is `config-gen ini blockers <legacy> <root> <template>`: the
// sections the legacy file cannot hand over to the root file, one name per
// line, as the shell's `_setup_conf_merge_blockers` lists them (base#1761).
// A section is a candidate when legacy or root defines it (>= 1 entry),
// legacy sections first, then root-only ones. It blocks when root defines it
// and root's entries (key, value, in file order, duplicates kept) differ from
// both legacy's and the template's. A file that cannot be read counts as
// empty, so the result is then empty with exit 0.
func iniBlockers(legacy, root, tmpl string, stdout io.Writer) error {
	l, r, t := iniReprs(legacy), iniReprs(root), iniReprs(tmpl)
	var out strings.Builder
	seen := map[string]bool{}
	for _, side := range [][]string{l.order, r.order} {
		for _, s := range side {
			if seen[s] {
				continue
			}
			seen[s] = true
			if r.repr[s] == "" || l.repr[s] == r.repr[s] || r.repr[s] == t.repr[s] {
				continue
			}
			out.WriteString(s + "\n")
		}
	}
	_, err := io.WriteString(stdout, out.String())
	return err
}

// iniRepr is one file's defined sections in first-appearance order, and each
// section's entries as a single comparable string.
type iniRepr struct {
	order []string
	repr  map[string]string
}

func iniReprs(path string) iniRepr {
	out := iniRepr{repr: map[string]string{}}
	src, err := os.ReadFile(path)
	if err != nil {
		return out
	}
	_, entries := iniParse(string(src))
	for _, e := range entries {
		if _, ok := out.repr[e.section]; !ok {
			out.order = append(out.order, e.section)
		}
		out.repr[e.section] += e.key + "\x1f" + e.value + "\x1e"
	}
	return out
}
