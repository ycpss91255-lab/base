package convert

import (
	"regexp"
	"strings"
)

// family is one numbered key family: the key prefix and the
// array-of-tables path its entries live under.
type family struct{ prefix, path string }

// slotFamilies mirrors the shell _conf_toml_aot_section table, in the
// same order, keyed by INI section (base#2470).
var slotFamilies = map[string][]family{
	"image":   {{"rule", "image.rules"}},
	"build":   {{"arg", "build.args"}},
	"network": {{"port", "network.ports"}},
	"volumes": {{"mount", "volumes"}},
	"tmpfs":   {{"tmpfs", "tmpfs"}},
	"devices": {
		{"device", "devices.bindings"},
		{"cgroup_rule", "devices.cgroup_rules"},
	},
	"additional_contexts": {{"context", "additional_contexts"}},
	"security": {
		{"cap_add", "security.cap_add"},
		{"cap_drop", "security.cap_drop"},
		{"security_opt", "security.security_opt"},
	},
}

var slotIndex = regexp.MustCompile(`^([0-9]+)$`)

// Slot maps <section>.<key> to the array-of-tables path and the index
// as written, for a numbered list key. ok is false for any other key.
// The index is not normalised: refusing "01" or "0" is base#1769.
func Slot(section, key string) (path, index string, ok bool) {
	for _, f := range slotFamilies[section] {
		rest, found := strings.CutPrefix(key, f.prefix+"_")
		if found && slotIndex.MatchString(rest) {
			return f.path, rest, true
		}
	}
	return "", "", false
}
