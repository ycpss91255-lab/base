package facts

import "strings"

func DockerHubUser(info, fallback string) string {
	for _, line := range strings.Split(info, "\n") {
		if !strings.HasPrefix(strings.TrimLeft(line, " \t\v\f\r"), "Username:") {
			continue
		}
		fields := strings.FieldsFunc(line, func(r rune) bool { return r == ' ' || r == '\t' })
		if len(fields) > 1 {
			return fields[1]
		}
	}
	return fallback
}
