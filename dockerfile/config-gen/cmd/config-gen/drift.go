package main

import (
	"errors"
	"flag"
	"io"
	"os"
	"strconv"

	"github.com/BurntSushi/toml"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"
	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/drift"
)

func init() {
	Register("drift", driftCmd)
}

const driftUsage = "usage: config-gen drift stored <env-file> | conf-hash <layer>... | repo-conf <setup.toml> |" +
	" compare --conf-hash <v> --dockerfile-hash <v> --gpu <v> --gui <v> --uid <v> <env-file>"

func driftCmd(args []string, stdout, stderr io.Writer) error {
	if len(args) == 2 && args[0] == "stored" {
		return driftStored(args[1], stdout, stderr)
	}
	if len(args) == 2 && args[0] == "repo-conf" {
		return driftRepoConf(args[1], stderr)
	}
	if len(args) > 1 && args[0] == "conf-hash" {
		return driftConfHash(args[1:], stdout, stderr)
	}
	if len(args) > 0 && args[0] == "compare" {
		return driftCompare(args[1:], stderr)
	}
	return driftUsageFail(stderr)
}

func driftUsageFail(stderr io.Writer) error {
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

func driftCompare(args []string, stderr io.Writer) error {
	var now drift.Values
	flags := flag.NewFlagSet("compare", flag.ContinueOnError)
	flags.SetOutput(io.Discard)
	flags.StringVar(&now.ConfHash, "conf-hash", "", "")
	flags.StringVar(&now.DockerfileHash, "dockerfile-hash", "", "")
	flags.StringVar(&now.GPU, "gpu", "", "")
	flags.StringVar(&now.GUI, "gui", "", "")
	flags.StringVar(&now.UID, "uid", "", "")
	if err := flags.Parse(args); err != nil || flags.NFlag() != 5 || flags.NArg() != 1 {
		return driftUsageFail(stderr)
	}
	path := flags.Arg(0)
	env, _, err := readIfRegular(path)
	if err != nil {
		return driftFail(stderr, exitOutput, "config_gen_input_unreadable", path, err)
	}
	details := drift.Compare(drift.ReadStored(string(env)), now)
	if len(details) == 0 {
		return nil
	}
	out := driftWarn("env_drift_detected", path, "drift detected since last setup.sh run:")
	for _, detail := range details {
		out = append(out, driftWarn("env_drift_detail", path, "  - "+detail)...)
	}
	return driftFrame(stderr, exitError, errors.New("drift detected"), out)
}

func driftRepoConf(path string, stderr io.Writer) error {
	src, present, err := readIfRegular(path)
	if err != nil {
		return driftFail(stderr, exitOutput, "config_gen_input_unreadable", path, err)
	}
	notice, err := drift.RepoConfNotice(src, present)
	if err != nil {
		var parse toml.ParseError
		errors.As(err, &parse)
		return driftFrame(stderr, exitError, err, diag.Encode(diag.Frame{
			Sev: "error", Event: "conf_toml_parse_failed", File: path,
			Line: strconv.Itoa(parse.Position.Line), Col: strconv.Itoa(parse.Position.Col),
			Text: err.Error(),
		}))
	}
	if notice.Event == "" {
		return nil
	}
	if _, err := stderr.Write(driftWarn(notice.Event, path, notice.Text)); err != nil {
		return reported(exitOutput, err)
	}
	return nil
}

func driftWarn(event, path, text string) []byte {
	return diag.Encode(diag.Frame{Sev: "warn", Event: event, File: path, Text: text})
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
	return driftFrame(stderr, status, cause, diag.Encode(diag.Frame{Sev: "error", Event: event, File: path, Text: cause.Error()}))
}

func driftFrame(stderr io.Writer, status int, cause error, frame []byte) error {
	if _, err := stderr.Write(frame); err != nil {
		return reported(exitOutput, err)
	}
	return reported(status, cause)
}
