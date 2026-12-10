package main

import (
	"errors"
	"io"
	"os"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/drift"
)

func init() {
	Register("drift", driftCmd)
}

const driftUsage = "usage: config-gen drift stored <env-file> | conf-hash <layer>..."

func driftCmd(args []string, stdout, stderr io.Writer) error {
	if len(args) == 2 && args[0] == "stored" {
		return driftStored(args[1], stdout, stderr)
	}
	if len(args) > 1 && args[0] == "conf-hash" {
		return driftConfHash(args[1:], stdout, stderr)
	}
	return driftFail(stderr, exitUsage, "config_gen_usage_invalid", "", errors.New(driftUsage))
}

func driftStored(path string, stdout, stderr io.Writer) error {
	env, ok, err := readIfRegular(path)
	if err != nil {
		return driftFail(stderr, exitOutput, "config_gen_input_unreadable", path, err)
	}
	if !ok {
		return nil
	}
	return driftAnswer(stdout, stderr, path, drift.ReadStored(string(env)).Records())
}

func driftConfHash(paths []string, stdout, stderr io.Writer) error {
	var layers [][]byte
	for _, path := range paths {
		src, ok, err := readIfRegular(path)
		if err != nil {
			return driftFail(stderr, exitOutput, "config_gen_input_unreadable", path, err)
		}
		if ok {
			layers = append(layers, src)
		}
	}
	return driftAnswer(stdout, stderr, "", drift.ConfHash(layers)+"\n")
}

func readIfRegular(path string) ([]byte, bool, error) {
	if info, err := os.Stat(path); err != nil || !info.Mode().IsRegular() {
		return nil, false, nil
	}
	src, err := os.ReadFile(path)
	return src, err == nil, err
}

func driftAnswer(stdout, stderr io.Writer, path, answer string) error {
	if _, err := io.WriteString(stdout, answer); err != nil {
		return driftFail(stderr, exitOutput, "config_gen_output_failed", path, err)
	}
	return nil
}

func driftFail(stderr io.Writer, status int, event, path string, cause error) error {
	f := diag.Frame{Sev: "error", Event: event, File: path, Text: cause.Error()}
	if _, err := stderr.Write(diag.Encode(f)); err != nil {
		return reported(exitOutput, err)
	}
	return reported(status, cause)
}
