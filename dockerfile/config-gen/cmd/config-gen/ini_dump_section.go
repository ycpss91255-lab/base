package main

import "strings"

func iniDumpSection(src, section string) string {
	var out strings.Builder
	in := false
	for _, line := range strings.Split(src, "\n") {
		if line == "["+section+"]" {
			in = true
			continue
		}
		if strings.HasPrefix(line, "[") {
			in = false
		}
		if !in {
			continue
		}
		trimmed := strings.TrimLeft(line, iniSpace)
		if trimmed == "" || trimmed[0] == '#' {
			continue
		}
		key, empty := strings.CutSuffix(strings.TrimRight(line, iniSpace), "=")
		if empty && key != "" && !strings.ContainsAny(key, "#=") {
			continue
		}
		out.WriteString(line + "\n")
	}
	return out.String()
}
