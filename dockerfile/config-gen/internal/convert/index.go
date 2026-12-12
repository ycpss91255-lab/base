package convert

import "github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/diag"

type IndexError struct {
	Key string
}

func (e *IndexError) Error() string {
	return e.Key + ": the index is not the plain decimal spelling of a 1-based position"
}

func (e *IndexError) Frame(file string) diag.Frame {
	return diag.Frame{
		Sev:   "warn",
		Event: "ini_to_toml_index_unrepresentable",
		File:  file,
		Key:   e.Key,
		Text:  e.Error(),
	}
}
