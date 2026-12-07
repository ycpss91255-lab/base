package convert

import "regexp"

// numberedKey matches a key ending in _<digits>, e.g. env_1.
var numberedKey = regexp.MustCompile(`_[0-9]+$`)

// CollapseRepeats folds a repeated scalar key to its last value, kept at
// the key's first position. A numbered key (suffix _<digits>) whose
// previous value is non-empty is not folded: the new entry is appended
// (base#1767).
func CollapseRepeats(in []Entry) []Entry {
	out := make([]Entry, 0, len(in))
	last := make(map[string]int, len(in))
	for _, e := range in {
		i, seen := last[e.Key]
		if !seen || (numberedKey.MatchString(e.Key) && out[i].Value != "") {
			last[e.Key] = len(out)
			out = append(out, e)
			continue
		}
		out[i].Value = e.Value
	}
	return out
}
