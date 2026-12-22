package convert

import "testing"

// Slot maps an INI section and a numbered key to its array-of-tables
// TOML path and index (base#2470). The rows are the table in the issue,
// taken from running the shell _conf_toml_aot_slot.
func TestSlot(t *testing.T) {
	cases := []struct {
		section, key string
		ok           bool
		path, index  string
	}{
		{"network", "port_2", true, "network.ports", "2"},
		{"security", "cap_drop_3", true, "security.cap_drop", "3"},
		{"security", "security_opt_1", true, "security.security_opt", "1"},
		{"devices", "device_1", true, "devices.bindings", "1"},
		{"devices", "cgroup_rule_4", true, "devices.cgroup_rules", "4"},
		{"volumes", "mount_10", true, "volumes", "10"},
		{"image", "rule_1", true, "image.rules", "1"},
		{"build", "arg_1", true, "build.args", "1"},
		{"tmpfs", "tmpfs_2", true, "tmpfs", "2"},
		{"additional_contexts", "context_1", true, "additional_contexts", "1"},
		{"build", "env_1", false, "", ""},
		{"gui", "port_1", false, "", ""},
		{"network", "port_x", false, "", ""},
		// the index is returned as written; refusing it is base#1769
		{"security", "cap_add_01", true, "security.cap_add", "01"},
	}
	for _, c := range cases {
		t.Run(c.section+"/"+c.key, func(t *testing.T) {
			path, index, ok := Slot(c.section, c.key)
			if ok != c.ok || path != c.path || index != c.index {
				t.Errorf("Slot(%q, %q) = (%q, %q, %v), want (%q, %q, %v)",
					c.section, c.key, path, index, ok, c.path, c.index, c.ok)
			}
		})
	}
}
