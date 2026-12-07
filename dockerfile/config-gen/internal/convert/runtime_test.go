package convert

import (
	"reflect"
	"testing"
)

// ApplyRuntimeAlias renames the deprecated runtime key to gpu_runtime,
// or drops it when the section already names gpu_runtime (base#1766).
// The rows are the table in the issue, taken from the shell converter's
// _rt_old / _rt_new block.
func TestApplyRuntimeAlias(t *testing.T) {
	renamed := func(section, key, target string) *Event {
		return &Event{ID: "ini_to_toml_runtime_renamed", Section: section, Key: key, TargetKey: target}
	}
	dropped := func(section, key, target string) *Event {
		return &Event{ID: "ini_to_toml_runtime_dropped", Section: section, Key: key, TargetKey: target}
	}
	cases := []struct {
		name    string
		section string
		in      []Entry
		want    []Entry
		wantEv  *Event
	}{
		{"deploy renamed", "deploy",
			[]Entry{{"runtime", "nvidia"}},
			[]Entry{{"gpu_runtime", "nvidia"}},
			renamed("deploy", "runtime", "gpu_runtime")},
		{"stage renamed", "stage:dev",
			[]Entry{{"deploy.runtime", "nvidia"}},
			[]Entry{{"deploy.gpu_runtime", "nvidia"}},
			renamed("stage:dev", "deploy.runtime", "deploy.gpu_runtime")},
		{"dropped when canonical follows", "deploy",
			[]Entry{{"runtime", "nvidia"}, {"gpu_runtime", "all"}},
			[]Entry{{"gpu_runtime", "all"}},
			dropped("deploy", "runtime", "gpu_runtime")},
		{"dropped when canonical precedes", "deploy",
			[]Entry{{"gpu_runtime", "all"}, {"runtime", "nvidia"}},
			[]Entry{{"gpu_runtime", "all"}},
			dropped("deploy", "runtime", "gpu_runtime")},
		{"dropped when canonical value is empty", "deploy",
			[]Entry{{"gpu_runtime", ""}, {"runtime", "nvidia"}},
			[]Entry{{"gpu_runtime", ""}},
			dropped("deploy", "runtime", "gpu_runtime")},
		{"renamed in place", "deploy",
			[]Entry{{"a", "1"}, {"runtime", "x"}, {"b", "2"}},
			[]Entry{{"a", "1"}, {"gpu_runtime", "x"}, {"b", "2"}},
			renamed("deploy", "runtime", "gpu_runtime")},
		{"stage ignores bare runtime", "stage:dev",
			[]Entry{{"runtime", "nvidia"}},
			[]Entry{{"runtime", "nvidia"}},
			nil},
		{"other sections untouched", "build",
			[]Entry{{"runtime", "nvidia"}},
			[]Entry{{"runtime", "nvidia"}},
			nil},
		{"repeated runtime all renamed, one event", "deploy",
			[]Entry{{"runtime", "a"}, {"runtime", "b"}},
			[]Entry{{"gpu_runtime", "a"}, {"gpu_runtime", "b"}},
			renamed("deploy", "runtime", "gpu_runtime")},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, ev := ApplyRuntimeAlias(c.section, c.in)
			if !reflect.DeepEqual(got, c.want) {
				t.Errorf("out = %+v, want %+v", got, c.want)
			}
			if !reflect.DeepEqual(ev, c.wantEv) {
				t.Errorf("event = %+v, want %+v", ev, c.wantEv)
			}
		})
	}
}
