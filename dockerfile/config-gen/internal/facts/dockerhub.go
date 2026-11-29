// Package facts holds host-fact derivations ported from the shell setup.
package facts

import "strings"

// DockerHubUser returns the Docker Hub user from `docker info` output: the
// second whitespace-separated field of the first line whose first
// non-blank text starts with "Username:", mirroring the awk in
// detect_docker_hub_user. When no such line yields a value it returns
// fallback (base#1830).
func DockerHubUser(info, fallback string) string {
	for _, line := range strings.Split(info, "\n") {
		fields := strings.Fields(line)
		if len(fields) == 0 || !strings.HasPrefix(fields[0], "Username:") {
			continue
		}
		if len(fields) > 1 {
			return fields[1]
		}
		break
	}
	return fallback
}
