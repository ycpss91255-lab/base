package dockerfile

import (
	"slices"
	"testing"
)

func TestStages(t *testing.T) {
	for _, tc := range []struct {
		name string
		src  string
		want []string
	}{
		{"empty", "", nil},
		{"order", "FROM x AS z\nFROM x AS a\nFROM x AS z\n", []string{"z", "a"}},
		{"excluded", "FROM x AS sys\nFROM x AS devel-base\nFROM x AS devel\n" +
			"FROM x AS runtime-test\nFROM x AS base\nFROM x AS test\n", nil},
		{"retained", "FROM x AS devel-test\nFROM x AS app-test\nFROM x AS BASE\n",
			[]string{"devel-test", "app-test", "BASE"}},
		{"flags", "FROM --a --platform=$BUILDPLATFORM a-b:1 AS x.y_1\n", []string{"x.y_1"}},
		{"space", "FROM\timg\vAS\fapp\r\nFROM\rx AS y \t\n", []string{"app", "y"}},
		{"nonASCII", "FROM\u00a0x AS no\nFROM x AS a\u00a0b\n", []string{"a\u00a0b"}},
		{"unfinished", "FROM x AS first\nFROM y AS last", []string{"first"}},
		{"case", "from x AS a\nFROM x as b\n FROM x AS c\n\tFROM x AS d\n", nil},
		{"extra", "FROM x AS a b\nFROM x y AS b\nFROM x\nFROM x AS \n", nil},
		{"comments", "FROM x AS a # c\nFROM x AS b#c\nFROM x#y AS c\nFROM --a#b x AS d\n", nil},
		{"invalidImage", "FROM --flag AS a\nFROM -x AS b\nFROM -- x AS c\n", nil},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := Stages([]byte(tc.src)); !slices.Equal(got, tc.want) {
				t.Fatalf("Stages(%q) = %q, want %q", tc.src, got, tc.want)
			}
		})
	}
}

func TestStagesNeedsSpaceBetweenTokens(t *testing.T) {
	src := "FROMx AS a\nFROM xAS b\nFROM x ASc\nFROM x AS kept\n"
	if got, want := Stages([]byte(src)), []string{"kept"}; !slices.Equal(got, want) {
		t.Fatalf("Stages(%q) = %q, want %q", src, got, want)
	}
}

func TestStagesFiltersNamesOnCRLFLines(t *testing.T) {
	src := "FROM x AS test\r\nFROM x AS a\r\nFROM x AS a\n"
	if got, want := Stages([]byte(src)), []string{"a"}; !slices.Equal(got, want) {
		t.Fatalf("Stages(%q) = %q, want %q", src, got, want)
	}
}
