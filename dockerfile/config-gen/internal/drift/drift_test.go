package drift

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/testcorpus"
)

func TestReadStoredMatchesTheShellOnEveryS82Input(t *testing.T) {
	want := map[string]Values{
		"s82_drift_all":      {ConfHash: "old", DockerfileHash: "old", GUI: "true", GPU: "true", UID: "99999"},
		"s82_drift_dup_gpu":  {ConfHash: "HASHNOW", DockerfileHash: "DFNOW", GUI: "false", GPU: "false\ntrue", UID: "<UID>"},
		"s82_drift_dup_hash": {ConfHash: "HASHNOW\nHASHNOW", DockerfileHash: "DFNOW", GUI: "false", GPU: "false", UID: "<UID>"},
		"s82_drift_insync":   {ConfHash: "HASHNOW", DockerfileHash: "DFNOW", GUI: "false", GPU: "false", UID: "<UID>"},
		"s82_drift_nokeys":   {},
	}
	files := testcorpus.Glob(t, "corpus/s82/s82_drift_*.env")
	if len(files) != len(want) {
		t.Fatalf("corpus/s82/s82_drift_*.env matched %d files, want %d: %q", len(files), len(want), files)
	}
	for _, f := range files {
		stem := strings.TrimSuffix(filepath.Base(f), ".env")
		t.Run(stem, func(t *testing.T) {
			w, ok := want[stem]
			if !ok {
				t.Fatalf("no shell result recorded for %s", stem)
			}
			env, err := os.ReadFile(f)
			if err != nil {
				t.Fatal(err)
			}
			if got := ReadStored(string(env)); got != w {
				t.Errorf("ReadStored = %+v, want %+v", got, w)
			}
		})
	}
}

func TestReadStoredReadsLinesLikeTheShellGrep(t *testing.T) {
	for _, tc := range []struct {
		name, env string
		want      Values
	}{
		{"empty file", "", Values{}},
		{"empty value then a value", "SETUP_CONF_HASH=\nSETUP_CONF_HASH=a\n", Values{ConfHash: "a"}},
		{"empty value between two values", "SETUP_CONF_HASH=a\nSETUP_CONF_HASH=\nSETUP_CONF_HASH=b\n", Values{ConfHash: "a\nb"}},
		{"no final newline", "SETUP_CONF_HASH=a", Values{ConfHash: "a"}},
		{"key not at the line start", " SETUP_CONF_HASH=a\n#SETUP_CONF_HASH=b\nXSETUP_CONF_HASH=c\n", Values{}},
		{"longer or lower case key", "SETUP_CONF_HASH_X=d\nsetup_conf_hash=e\n", Values{}},
		{"space before the equals sign", "SETUP_CONF_HASH = a\n", Values{}},
		{"spaces and equals sign in the value", "SETUP_CONF_HASH= a b=c \n", Values{ConfHash: " a b=c "}},
		{"carriage return kept", "SETUP_CONF_HASH=\r\nUSER_UID=1\r\n", Values{ConfHash: "\r", UID: "1\r"}},
		{"quotes kept", "SETUP_CONF_HASH=\"q\"\n", Values{ConfHash: "\"q\""}},
		{"a NUL makes the whole file unreadable", "SETUP_CONF_HASH=a\x00b\nUSER_UID=1\n", Values{}},
		{"keys in any order", "USER_UID=1\nSETUP_CONF_HASH=é\nGPU_ENABLED=true\nSETUP_GUI_DETECTED=false\nSETUP_DOCKERFILE_HASH=d\n",
			Values{ConfHash: "é", DockerfileHash: "d", GUI: "false", GPU: "true", UID: "1"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := ReadStored(tc.env); got != tc.want {
				t.Errorf("ReadStored(%q) = %+v, want %+v", tc.env, got, tc.want)
			}
		})
	}
}

func TestRecordsAreFiveNULTerminatedPairsInAFixedOrder(t *testing.T) {
	v := Values{ConfHash: "c", DockerfileHash: "d", GUI: "u", GPU: "p\nq", UID: ""}
	want := "SETUP_CONF_HASH=c\x00SETUP_DOCKERFILE_HASH=d\x00SETUP_GUI_DETECTED=u\x00GPU_ENABLED=p\nq\x00USER_UID=\x00"
	if got := v.Records(); got != want {
		t.Errorf("Records = %q, want %q", got, want)
	}
}

func TestConfHashIsTheSha256OfTheLayersInOrder(t *testing.T) {
	for _, tc := range []struct {
		name   string
		layers []string
		want   string
	}{
		{"no layer", nil, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},
		{"one empty layer", []string{""}, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"},
		{"two layers", []string{"a", "b\n"}, "a63d8014dba891345b30174df2b2a57efbb65b4f9f09b98f245d1b3192277ece"},
		{"two layers swapped", []string{"b\n", "a"}, "c4a78e5bdf318c857b19a6ae4678d9fc8ab0d9bf2b7dd11b41a06c4c1047d943"},
		{"the same layer twice", []string{"a", "a"}, "961b6dd3ede3cb8ecbaacbd68de040cd78eb2ed5889130cceb4c49268ea4d506"},
		{"NUL, invalid UTF-8 and CRLF", []string{"x\x00\xff\r\n"}, "3e732065bda2de1566ebbd52a40bcabad467693e2d7c7a9e39380e4ac4f68b6e"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var layers [][]byte
			for _, l := range tc.layers {
				layers = append(layers, []byte(l))
			}
			if got := ConfHash(layers); got != tc.want {
				t.Errorf("ConfHash(%q) = %s, want %s", tc.layers, got, tc.want)
			}
		})
	}
}

func TestCompareListsEachDifferingValueInTheShellOrder(t *testing.T) {
	now := Values{ConfHash: "c", DockerfileHash: "d", GUI: "true", GPU: "false", UID: "1000"}
	for _, tc := range []struct {
		name        string
		stored, now Values
		want        []string
	}{
		{"nothing stored", Values{}, now, nil},
		{"in sync", now, now, nil},
		{"conf hash", Values{ConfHash: "old"}, now, []string{"setup.toml modified since last setup"}},
		{"Dockerfile hash", Values{DockerfileHash: "old"}, now,
			[]string{"Dockerfile stage list changed since last setup (added/removed FROM ... AS <stage>)"}},
		{"GPU", Values{GPU: "true"}, now, []string{"GPU detection changed: true → false"}},
		{"GUI", Values{GUI: "false"}, now, []string{"GUI detection changed: false → true"}},
		{"uid", Values{UID: "1"}, now, []string{"USER_UID changed: 1 → 1000"}},
		{"all against empty current values", Values{ConfHash: "a", DockerfileHash: "b", GUI: "g", GPU: "p", UID: "u"}, Values{},
			[]string{
				"setup.toml modified since last setup",
				"Dockerfile stage list changed since last setup (added/removed FROM ... AS <stage>)",
				"GPU detection changed: p → ",
				"GUI detection changed: g → ",
				"USER_UID changed: u → ",
			}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := Compare(tc.stored, tc.now); !slices.Equal(got, tc.want) {
				t.Errorf("Compare(%+v, %+v) = %q, want %q", tc.stored, tc.now, got, tc.want)
			}
		})
	}
}

func TestRepoConfNoticeFollowsTheTableList(t *testing.T) {
	empty := Notice{Event: "conf_empty_repo_conf", Text: "per-repo setup.toml has no section overrides — using template defaults for all sections"}
	for _, tc := range []struct {
		name, src string
		want      Notice
	}{
		{"empty", "", empty},
		{"only a comment", "# [a]\n", empty},
		{"only a top level key", "a = 1\n", empty},
		{"indented header", "\t[a]\n", Notice{}},
		{"array of tables", "[[a]]\n", Notice{}},
		{"quoted header", "[\"stage:x\"]\n", Notice{}},
		{"dotted key", "a.b = 1\n", Notice{}},
		{"inline table", "image = { x = 1 }\n", Notice{}},
		{"top level array", "x = [\n  [1, 2],\n]\n", Notice{}},
		{"header inside a multi-line string", "x = \"\"\"\n[a]\n\"\"\"\n", empty},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := RepoConfNotice([]byte(tc.src), true)
			if err != nil || got != tc.want {
				t.Errorf("RepoConfNotice(%q) = %+v, %v; want %+v", tc.src, got, err, tc.want)
			}
		})
	}
}

func TestRepoConfNoticeOfAnAbsentFile(t *testing.T) {
	want := Notice{Event: "conf_no_repo_conf", Text: "no per-repo setup.toml — using template defaults for all sections"}
	if got, err := RepoConfNotice(nil, false); err != nil || got != want {
		t.Errorf("RepoConfNotice absent = %+v, %v; want %+v", got, err, want)
	}
}

func TestRepoConfNoticeRefusesInvalidTOML(t *testing.T) {
	if got, err := RepoConfNotice([]byte("[a]\nbad bad\n"), true); err == nil || got != (Notice{}) {
		t.Errorf("RepoConfNotice = %+v, %v; want no notice and an error", got, err)
	}
}
