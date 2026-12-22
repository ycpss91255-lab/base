package convert

import "strings"

type fieldSpec struct {
	sep   string
	names []string
}

var fieldSpecs = map[string]fieldSpec{
	"image.rules":           {":", []string{"rule"}},
	"build.args":            {"=", []string{"key", "value"}},
	"additional_contexts":   {"=", []string{"name", "source"}},
	"network.ports":         {":", []string{"host", "container"}},
	"volumes":               {":", []string{"source", "target", "mode"}},
	"tmpfs":                 {":", []string{"path"}},
	"devices.bindings":      {":", []string{"path"}},
	"devices.cgroup_rules":  {":", []string{"rule"}},
	"security.cap_add":      {":", []string{"cap"}},
	"security.cap_drop":     {":", []string{"cap"}},
	"security.security_opt": {":", []string{"opt"}},
}

var tomlEscaper = strings.NewReplacer(`\`, `\\`, `"`, `\"`, "\t", `\t`)

func BlockFields(path, value string) string {
	spec, ok := fieldSpecs[path]
	if !ok {
		return ""
	}
	parts := strings.SplitN(value, spec.sep, len(spec.names))
	lines := make([]string, len(parts))
	for i, part := range parts {
		lines[i] = spec.names[i] + ` = "` + tomlEscaper.Replace(part) + `"`
	}
	return strings.Join(lines, "\n")
}
