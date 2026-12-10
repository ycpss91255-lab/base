package main

import (
	"io"
	"os"
)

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
