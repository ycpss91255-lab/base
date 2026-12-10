package convert

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/schema"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func TestArrays(t *testing.T) {
	cases := []struct {
		name, section string
		in            []Entry
		want          string
	}{
		{"families follow the schema order and entries their index", "security",
			[]Entry{{"security_opt_1", "o"}, {"cap_drop_1", "ALL"}, {"privileged", "false"}, {"cap_add_2", "B"}, {"cap_add_1", "A"}},
			"[[security.cap_add]]\ncap = \"A\"\n\n[[security.cap_add]]\ncap = \"B\"\n\n[[security.cap_drop]]\ncap = \"ALL\"\n\n[[security.security_opt]]\nopt = \"o\"\n\n"},
		{"gap keeps its slot", "network",
			[]Entry{{"port_2", "9090"}},
			"[[network.ports]]\n\n[[network.ports]]\nhost = \"9090\"\n\n"},
		{"trailing cleared entry is dropped", "network",
			[]Entry{{"port_1", "8080:80"}, {"port_2", ""}},
			"[[network.ports]]\nhost = \"8080\"\ncontainer = \"80\"\n\n"},
		{"cleared entry needs no index", "volumes",
			[]Entry{{"mount_01", ""}, {"mount_0", ""}, {"mount_18446744073709551617", ""}, {"mount_1", "/a:/b"}},
			"[[volumes]]\nsource = \"/a\"\ntarget = \"/b\"\n\n"},
		{"section without families", "environment", []Entry{{"env_1", "A=b"}}, ""},
		{"only cleared entries", "build", []Entry{{"arg_1", ""}}, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := Arrays(c.section, c.in)
			if err != nil || got != c.want {
				t.Errorf("Arrays(%q, %v) = (%q, %v), want (%q, nil)", c.section, c.in, got, err, c.want)
			}
		})
	}
}

func TestArraysUnreadableIndex(t *testing.T) {
	got, err := Arrays("volumes", []Entry{{"mount_1", "/a:/b"}, {"mount_9223372036854775808", "/c:/d"}})
	if err == nil || got != "" {
		t.Errorf("Arrays = (%q, %v), want no output and an error", got, err)
	}
}

func TestSlotCoversSchemaHomes(t *testing.T) {
	for _, h := range schema.Homes() {
		if h.Legacy {
			continue
		}
		want := strings.Join(h.Path, ".")
		path, index, ok := Slot(h.Path[0], h.Spec.Prefix+"_7")
		if !ok || path != want || index != "7" {
			t.Errorf("Slot(%q, %q) = (%q, %q, %v), want (%q, \"7\", true)", h.Path[0], h.Spec.Prefix+"_7", path, index, ok, want)
		}
	}
}

func readSection(t *testing.T, file string) (string, []Entry) {
	t.Helper()
	src, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	section := ""
	var entries []Entry
	for _, line := range strings.Split(strings.TrimSpace(string(src)), "\n") {
		if name, ok := strings.CutPrefix(line, "["); ok {
			if section != "" {
				t.Fatalf("%s holds a second section %q", file, line)
			}
			section = strings.TrimSuffix(name, "]")
			continue
		}
		k, v, _ := strings.Cut(line, "=")
		entries = append(entries, Entry{strings.TrimSpace(k), strings.TrimSpace(v)})
	}
	return section, entries
}

func TestArraysMatchesShellGolden(t *testing.T) {
	populated := 0
	for _, ini := range testcorpus.Glob(t, "corpus/s32/*.ini") {
		stem := strings.TrimSuffix(filepath.Base(ini), ".ini")
		golden := testcorpus.Glob(t, "golden/s32/"+stem+".*")[0]
		if filepath.Ext(golden) == ".declined" {
			continue
		}
		t.Run(stem, func(t *testing.T) {
			b, err := os.ReadFile(golden)
			if err != nil {
				t.Fatal(err)
			}
			want := ""
			if i := strings.Index(string(b), "[["); i >= 0 {
				want = string(b)[i:]
				populated++
			}
			section, entries := readSection(t, ini)
			got, err := Arrays(section, entries)
			if err != nil || got != want {
				t.Errorf("Arrays(%q, %v) = (%q, %v), want (%q, nil)", section, entries, got, err, want)
			}
		})
	}
	if populated < 11 {
		t.Errorf("compared %d goldens with blocks, want at least 11", populated)
	}
}
