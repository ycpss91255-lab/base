package version

import "regexp"

var semver = regexp.MustCompile(`^v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$`)

func Valid(v string) bool {
	return semver.MatchString(v)
}
