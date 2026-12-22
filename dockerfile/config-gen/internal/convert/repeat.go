package convert

import "regexp"

// numberedKey matches a key ending in _<digits> with a non-empty stem, e.g.
// env_1. A bare _1 is not numbered (base#1767).
var numberedKey = regexp.MustCompile(`.+_[0-9]+$`)

// CollapseRepeats folds a repeated scalar key to its last value, kept at
// the key's first position. A numbered key (suffix _<digits>) that has
// already carried a non-empty value is not folded: the new entry is
// appended, and the first position stays the fold target (base#1767).
func CollapseRepeats(in []Entry) []Entry {
	out := make([]Entry, 0, len(in))
	first := make(map[string]int, len(in))
	nonEmpty := make(map[string]bool, len(in))
	for _, e := range in {
		i, seen := first[e.Key]
		switch {
		case !seen:
			first[e.Key] = len(out)
			nonEmpty[e.Key] = e.Value != ""
			out = append(out, e)
		case numberedKey.MatchString(e.Key) && nonEmpty[e.Key]:
			out = append(out, e)
		default:
			out[i].Value = e.Value
			if e.Value != "" {
				nonEmpty[e.Key] = true
			}
		}
	}
	return out
}
