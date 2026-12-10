package gitignore

func Canonical() []string {
	return []string{
		".env",
		".env.local",
		".env.local.toml",
		".env.generated",
		".env.bak",
		".env.generated.bak",
		".env.local.bak",
		"env.local.toml",
		"compose.yaml",
		".setup.conf.bak",
		"setup.toml.bak",
		".setup.conf.local",
		".setup.conf.local.bak",
		"setup.local.toml",
		"coverage/",
		".Dockerfile.generated",
		".docker.xauth",
		"log/",
		"/deploy/",
	}
}

func Retired() []string { return nil }
