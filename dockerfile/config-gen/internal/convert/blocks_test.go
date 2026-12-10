package convert

import "testing"

func TestBlocks(t *testing.T) {
	cases := []struct {
		name   string
		path   string
		values map[int]string
		want   string
	}{
		{"two positions", "network.ports", map[int]string{1: "8080:80", 2: "9090"},
			"[[network.ports]]\nhost = \"8080\"\ncontainer = \"80\"\n\n[[network.ports]]\nhost = \"9090\"\n\n"},
		{"missing position one keeps its slot", "network.ports", map[int]string{2: "9090"},
			"[[network.ports]]\n\n[[network.ports]]\nhost = \"9090\"\n\n"},
		{"trailing cleared position is dropped", "network.ports", map[int]string{1: "8080:80", 2: ""},
			"[[network.ports]]\nhost = \"8080\"\ncontainer = \"80\"\n\n"},
		{"cleared middle position keeps its slot", "network.ports", map[int]string{1: "8080:80", 2: "", 3: "7000:70"},
			"[[network.ports]]\nhost = \"8080\"\ncontainer = \"80\"\n\n[[network.ports]]\n\n[[network.ports]]\nhost = \"7000\"\ncontainer = \"70\"\n\n"},
		{"cgroup rule at two", "devices.cgroup_rules", map[int]string{2: "c 1:1 rwm"},
			"[[devices.cgroup_rules]]\n\n[[devices.cgroup_rules]]\nrule = \"c 1:1 rwm\"\n\n"},
		{"all cleared", "network.ports", map[int]string{1: "", 2: ""}, ""},
		{"no positions", "network.ports", nil, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := Blocks(c.path, c.values); got != c.want {
				t.Errorf("Blocks(%q, %v) = %q, want %q", c.path, c.values, got, c.want)
			}
		})
	}
}
