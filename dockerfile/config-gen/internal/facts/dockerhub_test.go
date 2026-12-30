package facts

import "testing"

func TestDockerHubUserMatchesS93Goldens(t *testing.T) {
	requireS93Goldens(t, "s93_docker_*.txt", 4, func(info string) string {
		return DockerHubUser(info, "envuser")
	})
}

func TestDockerHubUserSplitsFieldsLikeTheShell(t *testing.T) {
	for _, tc := range []struct{ name, info, want string }{
		{"tab separated", "\tUsername:\tbob\tx\n", "bob"},
		{"no separator", "Username:carol\n", "envuser"},
		{"longer key", " MyUsername: dave\n", "envuser"},
		{"key without colon", "Username alice\n", "envuser"},
		{"key not first", " Registry Username: erin\n", "envuser"},
		{"lower case key", " username: frank\n", "envuser"},
		{"other blanks before the key", "\v\f\rUsername: gina\n", "gina"},
		{"carriage return kept", "Username: hal\r\n", "hal\r"},
		{"no final newline", "Username: ivy", "ivy"},
		{"no-break space kept", "Username: j k\n", "j k"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := DockerHubUser(tc.info, "envuser"); got != tc.want {
				t.Fatalf("DockerHubUser(%q) = %q, want %q", tc.info, got, tc.want)
			}
		})
	}
}
