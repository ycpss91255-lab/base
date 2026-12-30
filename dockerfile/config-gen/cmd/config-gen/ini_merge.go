package main

import "io"

func iniMergeFiles(files []string, stdout, stderr io.Writer) error {
	var layers []string
	var readErr error
	for _, f := range files {
		src, err := readINI(f, stderr)
		if err != nil {
			readErr = err
			continue
		}
		layers = append(layers, string(src))
	}
	if readErr != nil {
		return readErr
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
