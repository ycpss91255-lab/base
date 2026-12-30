package main

import (
	"io"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
)

func iniWrite(stdout, stderr io.Writer, output string) error {
	if _, err := io.WriteString(stdout, output); err != nil {
		return reported(fail(stderr, exitOutput, diag.Frame{
			Event: "config_gen_output_failed",
			Text:  err.Error(),
		}), err)
	}
	return nil
}
