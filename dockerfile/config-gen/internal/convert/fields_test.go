package convert

import "testing"

func TestBlockFields(t *testing.T) {
	cases := []struct {
		name, path, value, want string
	}{
		{"args key only", "build.args", "HTTP_PROXY", `key = "HTTP_PROXY"`},
		{"args splits at first equals", "build.args", "A=b=c", "key = \"A\"\nvalue = \"b=c\""},
		{"args empty value", "build.args", "K=", "key = \"K\"\nvalue = \"\""},
		{"contexts", "additional_contexts", "ctx=../x", "name = \"ctx\"\nsource = \"../x\""},
		{"ports host and container", "network.ports", "8080:80", "host = \"8080\"\ncontainer = \"80\""},
		{"ports split once", "network.ports", "127.0.0.1:80:80", "host = \"127.0.0.1\"\ncontainer = \"80:80\""},
		{"ports host only", "network.ports", "80", `host = "80"`},
		{"volumes three parts", "volumes", "/a:/b:ro", "source = \"/a\"\ntarget = \"/b\"\nmode = \"ro\""},
		{"volumes mode keeps later colons", "volumes", "/a:/b:ro:z", "source = \"/a\"\ntarget = \"/b\"\nmode = \"ro:z\""},
		{"volumes empty target", "volumes", "/srv/data::ro", "source = \"/srv/data\"\ntarget = \"\"\nmode = \"ro\""},
		{"volumes source only", "volumes", "/a", `source = "/a"`},
		{"volumes numeric name stays string", "volumes", "123:/data", "source = \"123\"\ntarget = \"/data\""},
		{"cap_add", "security.cap_add", "NET_ADMIN", `cap = "NET_ADMIN"`},
		{"cap_drop", "security.cap_drop", "ALL", `cap = "ALL"`},
		{"security_opt", "security.security_opt", "seccomp=unconfined", `opt = "seccomp=unconfined"`},
		{"tmpfs", "tmpfs", "/run", `path = "/run"`},
		{"device binding", "devices.bindings", "/dev/x:/dev/y", `path = "/dev/x:/dev/y"`},
		{"cgroup rule", "devices.cgroup_rules", "c 189:* rmw", `rule = "c 189:* rmw"`},
		{"image rule", "image.rules", "prefix:foo", `rule = "prefix:foo"`},
		{"escapes backslash quote tab", "build.args", "P=a\\b\"c\td", "key = \"P\"\nvalue = \"a\\\\b\\\"c\\td\""},
		{"empty value keeps its field", "image.rules", "", `rule = ""`},
		{"unknown path has no fields", "gui", "x", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := BlockFields(c.path, c.value); got != c.want {
				t.Errorf("BlockFields(%q, %q) = %q, want %q", c.path, c.value, got, c.want)
			}
		})
	}
}
