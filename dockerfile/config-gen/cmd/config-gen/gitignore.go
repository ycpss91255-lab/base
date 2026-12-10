package main

import (
	"errors"
	"io"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/gitignore"
)

func init() {
	Register("gitignore", gitignoreCmd)
}

const gitignoreUsage = "usage: config-gen gitignore prune|sync <path>"

var pruneGitignore = gitignore.Prune

func gitignoreCmd(args []string, _, stderr io.Writer) error {
	if len(args) != 2 || args[0] != "prune" && args[0] != "sync" {
		return gitignoreFail(stderr, exitUsage, "config_gen_usage_invalid", "", errors.New(gitignoreUsage))
	}
	path := args[1]
	var err error
	if args[0] == "sync" {
		err = gitignore.Sync(path, gitignore.Canonical(), gitignore.Retired())
	} else {
		err = pruneGitignore(path, gitignore.Retired())
	}
	if err == nil {
		return nil
	}
	var modeErr *gitignore.ModeError
	if errors.As(err, &modeErr) {
		return gitignoreFail(stderr, exitError, "gitignore_prune_mode_failed", path, err)
	}
	return gitignoreFail(stderr, exitOutput, "config_gen_output_failed", path, err)
}

func gitignoreFail(stderr io.Writer, status int, event, path string, cause error) error {
	f := diag.Frame{Sev: "error", Event: event, File: path, Text: cause.Error()}
	if _, err := stderr.Write(diag.Encode(f)); err != nil {
		return reported(exitOutput, err)
	}
	return reported(status, cause)
}
