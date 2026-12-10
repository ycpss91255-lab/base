package main

import (
	"io"
	"os"
)

// iniMergeFiles is `config-gen ini merge <file>...`: it reads the layers
// lowest priority first, skips any that cannot be read (as `[[ -f ]] ||
// continue` does) and prints iniMerge of the rest in one write (base#1760).
func iniMergeFiles(files []string, stdout io.Writer) error {
	var layers []string
	for _, f := range files {
		if src, err := os.ReadFile(f); err == nil {
			layers = append(layers, string(src))
		}
	}
	_, err := io.WriteString(stdout, iniMerge(layers))
	return err
}

// iniMerge is the shell's `_conf_load_layers` INI branch: sections keep the
// chain's first-appearance order, and a section's entries all come from the
// highest layer that has an entry in it (section-replace). A header with no
// entry creates the section but takes no ownership.
func iniMerge(layers []string) string {
	var sections []string
	seen := map[string]bool{}
	owned := map[string][]iniEntry{}
	for _, src := range layers {
		names, entries := iniParse(src)
		for _, s := range names {
			if !seen[s] {
				seen[s] = true
				sections = append(sections, s)
			}
		}
		fresh := map[string][]iniEntry{}
		for _, e := range entries {
			fresh[e.section] = append(fresh[e.section], e)
		}
		for s, es := range fresh {
			owned[s] = es
		}
	}
	var merged []iniEntry
	for _, s := range sections {
		merged = append(merged, owned[s]...)
	}
	return iniRender(sections, merged)
}
