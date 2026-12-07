// Package convert holds the INI to TOML conversion rules the shell
// converter (ini_to_toml_migrate.sh) applies (base#1766).
package convert

import "strings"

// Entry is one key and its value as read from an INI section.
type Entry struct {
	Key   string
	Value string
}

// Event is a migration notice the converter logs.
type Event struct {
	ID        string
	Section   string
	Key       string
	TargetKey string
}

// ApplyRuntimeAlias renames the deprecated runtime key to gpu_runtime
// (deploy.runtime to deploy.gpu_runtime in a stage section). When the
// section already names the canonical key, that one wins and every
// deprecated line is dropped instead. It returns the resulting entries
// and the single event for the section, or nil when the section has no
// deprecated key (base#1766).
func ApplyRuntimeAlias(section string, in []Entry) ([]Entry, *Event) {
	var oldKey, newKey string
	switch {
	case section == "deploy":
		oldKey, newKey = "runtime", "gpu_runtime"
	case strings.HasPrefix(section, "stage:"):
		oldKey, newKey = "deploy.runtime", "deploy.gpu_runtime"
	default:
		return in, nil
	}
	hasNew := false
	for _, e := range in {
		if e.Key == newKey {
			hasNew = true
			break
		}
	}
	out := make([]Entry, 0, len(in))
	id := ""
	for _, e := range in {
		if e.Key == oldKey {
			if hasNew {
				id = "ini_to_toml_runtime_dropped"
				continue
			}
			e.Key = newKey
			id = "ini_to_toml_runtime_renamed"
		}
		out = append(out, e)
	}
	if id == "" {
		return in, nil
	}
	return out, &Event{ID: id, Section: section, Key: oldKey, TargetKey: newKey}
}
