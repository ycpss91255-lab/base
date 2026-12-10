package merge

import (
	"strings"
	"testing"
)

func mountsAt(header, entries string) string {
	var b strings.Builder
	for _, name := range strings.Fields(entries) {
		b.WriteString("[[" + header + "]]\nsource = \"/" + name + "\"\ntarget = \"/m" + name + "\"\n")
	}
	return b.String()
}

func base(entries string) string { return mountsAt("volumes", entries) }

func appended(entries string) string { return mountsAt("append.volumes", entries) }

func mountsJSON(entries string) string {
	var parts []string
	for _, name := range strings.Fields(entries) {
		parts = append(parts, `{"source": "/`+name+`", "target": "/m`+name+`"}`)
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

func TestMergeAppendVolumes(t *testing.T) {
	const gui = "[gui]\nmode = \"auto\"\n"
	cases := []struct {
		name string
		in   []string
		want string
	}{
		{"an upper append follows the lower base",
			[]string{base("a"), appended("b")},
			`{"volumes": ` + mountsJSON("a b") + `}`},
		{"appends accumulate from the lowest layer to the highest",
			[]string{base("a"), appended("b"), appended("c")},
			`{"volumes": ` + mountsJSON("a b c") + `}`},
		{"a lower append survives an upper base",
			[]string{appended("b"), base("x")},
			`{"volumes": ` + mountsJSON("x b") + `}`},
		{"an upper base replaces only the base",
			[]string{base("a") + appended("b"), base("x") + appended("c")},
			`{"volumes": ` + mountsJSON("x b c") + `}`},
		{"an emptied base still takes the appends",
			[]string{base("a"), "volumes = []\n" + appended("b")},
			`{"volumes": ` + mountsJSON("b") + `}`},
		{"an emptied base with no append stays empty",
			[]string{base("a"), "volumes = []\n"},
			`{"volumes": []}`},
		{"one layer keeps the written order of its appends",
			[]string{appended("c b") + base("a")},
			`{"volumes": ` + mountsJSON("a c b") + `}`},
		{"the base keeps its place among the other tables",
			[]string{base("a") + gui, appended("b")},
			`{"volumes": ` + mountsJSON("a b") + `, "gui": {"mode": "auto"}}`},
		{"an append with no base is the whole list, last",
			[]string{appended("b") + gui},
			`{"gui": {"mode": "auto"}, "volumes": ` + mountsJSON("b") + `}`},
		{"an empty append changes nothing",
			[]string{base("a"), "[append]\nvolumes = []\n"},
			`{"volumes": ` + mountsJSON("a") + `}`},
		{"an empty append does not define the list",
			[]string{"[append]\nvolumes = []\n" + gui},
			`{"gui": {"mode": "auto"}}`},
		{"a table written without an append stays",
			[]string{"[append]\n"},
			`{"append": {}}`},
		{"a base that is no list keeps the appends beside it",
			[]string{"[volumes]\nmount_1 = \"/a:/ma\"\n", appended("b"), appended("c")},
			`{"volumes": {"mount_1": "/a:/ma"}, "append": {"volumes": ` + mountsJSON("b c") + `}}`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			in := layers(t, c.in...)
			for run := 1; run <= 2; run++ {
				if got := string(JSON(Merge(in))); got != c.want {
					t.Errorf("run %d\ngot  %s\nwant %s", run, got, c.want)
				}
			}
		})
	}
}
