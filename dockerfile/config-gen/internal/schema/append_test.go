package schema

import (
	"fmt"
	"slices"
	"testing"
)

func TestDecodeAppendVolumes(t *testing.T) {
	cases := []struct {
		name string
		src  string
		want []string
	}{
		{"every field", "[[append.volumes]]\nsource = \"/a\"\ntarget = \"/b\"\nmode = \"ro\"\n", nil},
		{"inline", "append.volumes = [{source = \"/a\"}]\n", nil},
		{"empty list", "[append]\nvolumes = []\n", nil},
		{"empty table", "[append]\n", nil},
		{"beside the base list", "[[volumes]]\nsource = \"/a\"\n[[append.volumes]]\nsource = \"/b\"\n", nil},
		{"unknown scalar", "[append]\nbogus = 1\n", []string{"conf_unknown_key append.bogus 2"}},
		{"scalar in place of the list", "[append]\nvolumes = \"/a:/b\"\n", []string{"conf_unknown_key append.volumes 2"}},
		{"numbered scalar", "[append]\nmount_1 = \"/a:/b\"\n", []string{"conf_unknown_key append.mount_1 2"}},
		{"another family", "[[append.tmpfs]]\npath = \"/a\"\n", []string{"conf_unknown_key append.tmpfs 1"}},
		{"another table", "[append.build]\ntz = \"UTC\"\n", []string{"conf_unknown_table append.build 1"}},
		{"root array", "[[append]]\nsource = \"/a\"\n", []string{"conf_unknown_table append 1"}},
		{"root scalar", "append = 1\n", []string{"conf_top_level_key append 1"}},
		{"entry without source", "[[append.volumes]]\ntarget = \"/b\"\n", []string{"conf_entry_field_needs append.volumes[1].target 2"}},
		{"entry with an unread field", "[[append.volumes]]\nsource = \"/a\"\nfrom = \"/b\"\n", []string{"conf_entry_unknown_field append.volumes[1].from 3"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			_, refusals := Decode([]byte(c.src))
			var got []string
			for _, r := range refusals {
				got = append(got, fmt.Sprintf("%s %s %d", r.Event, r.Key(), r.Line))
			}
			if !slices.Equal(got, c.want) {
				t.Errorf("refusals = %q, want %q", got, c.want)
			}
		})
	}
}
