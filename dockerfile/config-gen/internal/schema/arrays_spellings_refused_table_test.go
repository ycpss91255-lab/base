package schema

import (
	"reflect"
	"testing"
)

func TestDecodeTwoSpellingsUnderAnUnknownTable(t *testing.T) {
	for _, c := range []struct {
		name, src string
		want      []Refusal
	}{
		{
			"unknown table",
			"[bogus]\ncap_add_1 = \"x\"\n\n[[bogus.cap_add]]\ncap = \"A\"\n",
			[]Refusal{{Event: "conf_family_two_spellings", Path: []string{"bogus", "cap_add_1"}, Line: 2, Col: 1}},
		},
		{
			"nested unknown table",
			"[bogus.sub]\narg_1 = \"x\"\n\n[[bogus.sub.args]]\nkey = \"A\"\n",
			[]Refusal{{Event: "conf_family_two_spellings", Path: []string{"bogus", "sub", "arg_1"}, Line: 2, Col: 1}},
		},
		{
			"another unknown table keeps its refusal",
			"[bogus]\narg_1 = \"x\"\n\n[[bogus.args]]\nkey = \"A\"\n\n[other]\nk = \"v\"\n",
			[]Refusal{
				{Event: "conf_family_two_spellings", Path: []string{"bogus", "arg_1"}, Line: 2, Col: 1},
				{Event: "conf_unknown_table", Path: []string{"other"}, Line: 7, Col: 1},
			},
		},
		{
			"an unknown table below the collision keeps its refusal",
			"[bogus]\narg_1 = \"x\"\n\n[[bogus.args]]\nkey = \"A\"\n\n[bogus.x]\n[bogus.x.y]\nk = \"v\"\n",
			[]Refusal{
				{Event: "conf_family_two_spellings", Path: []string{"bogus", "arg_1"}, Line: 2, Col: 1},
				{Event: "conf_unknown_table", Path: []string{"bogus", "x"}, Line: 7, Col: 1},
				{Event: "conf_unknown_table", Path: []string{"bogus", "x", "y"}, Line: 8, Col: 1},
			},
		},
	} {
		t.Run(c.name, func(t *testing.T) {
			_, refusals := Decode([]byte(c.src))

			if !reflect.DeepEqual(refusals, c.want) {
				t.Errorf("Decode(%q) refusals = %+v, want %+v", c.src, refusals, c.want)
			}
		})
	}
}

func TestDecodeTwoSpellingsUnderATableNamedWithNULKeepsTheNULRefusal(t *testing.T) {
	src := "[\"a\\u0000b\"]\narg_1 = \"x\"\n\n[[\"a\\u0000b\".args]]\nkey = \"A\"\n"

	_, refusals := Decode([]byte(src))

	want := []Refusal{{Event: "conf_value_nul_refused", Path: []string{"a\x00b"}, Line: 1, Col: 1}}
	if !reflect.DeepEqual(refusals, want) {
		t.Errorf("Decode(%q) refusals = %+v, want %+v", src, refusals, want)
	}
}
