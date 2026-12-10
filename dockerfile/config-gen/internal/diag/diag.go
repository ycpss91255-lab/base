// Package diag encodes the NUL-framed diagnostics config-gen writes to
// stderr (ADR-00000039 §3, base#1469).
package diag

import (
	"bytes"
	"encoding/json"
	"strings"
)

// Frame is one diagnostic: its severity, event id, the file label, line,
// column, key and message.
type Frame struct {
	Sev   string
	Event string
	File  string
	Line  string
	Col   string
	Key   string
	Text  string
}

// Encode returns f as eight NUL-terminated fields: the tag `D`, then Sev,
// Event, File, Line, Col, Key and Text.
func Encode(f Frame) []byte {
	var out []byte
	for _, field := range f.fields() {
		out = append(out, field...)
		out = append(out, 0)
	}
	return out
}

func EncodeJSON(f Frame) []byte {
	v := f.fields()
	var out bytes.Buffer
	enc := json.NewEncoder(&out)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(struct {
		Tag   string `json:"tag"`
		Sev   string `json:"severity"`
		Event string `json:"event"`
		File  string `json:"file"`
		Line  string `json:"line"`
		Col   string `json:"col"`
		Key   string `json:"key"`
		Text  string `json:"text"`
	}{v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]})
	return out.Bytes()
}

func (f Frame) fields() [8]string {
	v := [8]string{"D", f.Sev, f.Event, f.File, f.Line, f.Col, f.Key, f.Text}
	for i := range v {
		v[i] = strings.ReplaceAll(v[i], "\x00", `\u0000`)
	}
	return v
}
