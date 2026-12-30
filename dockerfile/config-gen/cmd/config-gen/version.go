package main

import (
	"errors"
	"fmt"
	"io"
	"runtime"
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/version"
)

func init() {
	Register("version", versionCmd)
}

// contentDigest is stamped at build time with -ldflags -X
// main.contentDigest=<digest>; "unstamped" means a plain go build, and an empty stamp prints the same (base#2034).
var contentDigest = "unstamped"

func versionCmd(args []string, stdout, stderr io.Writer) error {
	if len(args) > 0 && args[0] == "valid" {
		if len(args) != 2 {
			const usage = "usage: version valid <version>"
			return reported(fail(stderr, exitUsage, diag.Frame{
				Event: "config_gen_usage_invalid",
				Text:  usage,
			}), errors.New(usage))
		}
		if !version.Valid(args[1]) {
			return reported(exitError, errors.New("invalid version"))
		}
		return nil
	}

	digest := contentDigest
	if digest == "" {
		digest = "unstamped"
	}
	_, err := fmt.Fprintf(stdout, "toolchain %s\ndigest %s\n", strings.TrimPrefix(runtime.Version(), "go"), digest)
	return err
}
