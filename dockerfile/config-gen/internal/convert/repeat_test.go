package convert

import (
	"reflect"
	"testing"
)

// CollapseRepeats folds a repeated scalar key to its last value at the
// first position, except a numbered key whose previous value is
// non-empty (base#1767). The rows are the table in the issue, taken
// from the shell converter's _sc_at / _sc_ne block.
func TestCollapseRepeats(t *testing.T) {
	cases := []struct {
		name string
		in   []Entry
		want []Entry
	}{
		{"last value wins",
			[]Entry{{"mode", "off"}, {"mode", "auto"}},
			[]Entry{{"mode", "auto"}}},
		{"stays at first position",
			[]Entry{{"a", "1"}, {"b", "2"}, {"a", "3"}},
			[]Entry{{"a", "3"}, {"b", "2"}}},
		{"empty last value still wins",
			[]Entry{{"a", "1"}, {"a", ""}},
			[]Entry{{"a", ""}}},
		{"no repeat is unchanged",
			[]Entry{{"a", "1"}, {"b", "2"}},
			[]Entry{{"a", "1"}, {"b", "2"}}},
		{"numbered keys with values are kept",
			[]Entry{{"env_1", "A"}, {"env_1", "B"}},
			[]Entry{{"env_1", "A"}, {"env_1", "B"}}},
		{"numbered key collapses when previous is empty",
			[]Entry{{"env_1", ""}, {"env_1", "B"}},
			[]Entry{{"env_1", "B"}}},
		{"numbered key kept when second is empty",
			[]Entry{{"env_1", "A"}, {"env_1", ""}},
			[]Entry{{"env_1", "A"}, {"env_1", ""}}},
		{"numbered key third entry kept after collapse",
			[]Entry{{"env_1", ""}, {"env_1", "B"}, {"env_1", "C"}},
			[]Entry{{"env_1", "B"}, {"env_1", "C"}}},
		// The next two rows are the shell converter's actual output for
		// `[gui]` with env_1=A / env_1= / env_1=C and with _1=A / _1=B
		// (base#1767): A, "", C and a single B.
		{"numbered key empty middle value keeps all three",
			[]Entry{{"env_1", "A"}, {"env_1", ""}, {"env_1", "C"}},
			[]Entry{{"env_1", "A"}, {"env_1", ""}, {"env_1", "C"}}},
		{"bare _1 key is not numbered and collapses",
			[]Entry{{"_1", "A"}, {"_1", "B"}},
			[]Entry{{"_1", "B"}}},
		{"non-numeric suffix collapses",
			[]Entry{{"x_a", "1"}, {"x_a", "2"}},
			[]Entry{{"x_a", "2"}}},
		{"empty input",
			[]Entry{},
			[]Entry{}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got := CollapseRepeats(c.in)
			if len(got) == 0 && len(c.want) == 0 {
				return
			}
			if !reflect.DeepEqual(got, c.want) {
				t.Errorf("CollapseRepeats(%v) = %v, want %v", c.in, got, c.want)
			}
		})
	}
}
