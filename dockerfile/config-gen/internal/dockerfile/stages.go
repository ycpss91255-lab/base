package dockerfile

import (
	"bytes"
	"regexp"
)

var stageFrom = regexp.MustCompile(`^FROM(?:[[:space:]]+--[^[:space:]#]+)*[[:space:]]+[^-[:space:]#][^[:space:]#]*[[:space:]]+AS[[:space:]]+([^[:space:]#]+)[[:space:]]*$`)

func Stages(src []byte) []string {
	var stages []string
	seen := map[string]bool{
		"sys": true, "devel-base": true, "devel": true,
		"runtime-test": true, "base": true, "test": true,
	}
	for {
		line, rest, ok := bytes.Cut(src, []byte("\n"))
		if !ok {
			return stages
		}
		src = rest
		match := stageFrom.FindSubmatch(line)
		if match == nil {
			continue
		}
		name := string(match[1])
		if !seen[name] {
			seen[name] = true
			stages = append(stages, name)
		}
	}
}
