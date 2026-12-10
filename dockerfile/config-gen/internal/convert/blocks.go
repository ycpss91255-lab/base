package convert

import "strings"

func Blocks(path string, values map[int]string) string {
	last := 0
	for n, v := range values {
		if v != "" {
			last = max(last, n)
		}
	}
	var out strings.Builder
	for n := 1; n <= last; n++ {
		out.WriteString("[[" + path + "]]\n")
		if v := values[n]; v != "" {
			out.WriteString(BlockFields(path, v) + "\n")
		}
		out.WriteString("\n")
	}
	return out.String()
}
