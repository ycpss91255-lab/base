package convert

import (
	"regexp"
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/schema"
)

type family struct{ prefix, path string }

var slotFamilies = schemaFamilies()

func schemaFamilies() map[string][]family {
	out := map[string][]family{}
	for _, h := range schema.Homes() {
		if h.Legacy {
			continue
		}
		section := h.Path[0]
		out[section] = append(out[section], family{h.Spec.Prefix, strings.Join(h.Path, ".")})
	}
	return out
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
