package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"os/signal"
	"syscall"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/dockerfile"
)

func init() {
	Register("dockerfile", dockerfileCmd)
}

func dockerfileCmd(args []string, stdout, stderr io.Writer) error {
	if len(args) != 2 || args[0] != "stages" {
		return reported(fail(stderr, exitUsage, diag.Frame{
			Event: "config_gen_usage_invalid",
			Text:  "usage: dockerfile stages <file>",
		}), nil)
	}
	path := args[1]
	src, err := readRegular(syscall.Open, path)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) || errors.Is(err, syscall.ENOTDIR) ||
			errors.Is(err, errNotRegular) || errors.Is(err, syscall.ENXIO) || errors.Is(err, syscall.ENODEV) {
			return nil
		}
		return reported(refuseInput(stderr, path, err), err)
	}
	var out bytes.Buffer
	for _, name := range dockerfile.Stages(src) {
		out.WriteString(name)
		out.WriteByte('\n')
	}
	pipe := make(chan os.Signal, 1)
	signal.Notify(pipe, syscall.SIGPIPE)
	defer signal.Stop(pipe)
	if _, err := out.WriteTo(stdout); err != nil {
		return reported(fail(stderr, exitOutput, diag.Frame{
			Event: "config_gen_output_failed",
			File:  path,
			Text:  err.Error(),
		}), err)
	}
	return nil
}
