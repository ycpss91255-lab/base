// Package facts derives host facts from captured command output (base#1831).
package facts

import "strings"

// GPUToolkitPresent reports whether the nvidia-container-toolkit package is
// installed, from the output of
// `dpkg-query -W -f='${db:Status-Abbrev}\n' -- nvidia-container-toolkit`.
// Like the shell detect_gpu it scans every line and answers true when any
// line starts with "ii"; "rc", "un" and empty output are false (base#1831).
func GPUToolkitPresent(status string) bool {
	for _, line := range strings.Split(status, "\n") {
		if strings.HasPrefix(line, "ii") {
			return true
		}
	}
	return false
}
