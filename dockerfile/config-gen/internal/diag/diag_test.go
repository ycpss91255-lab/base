package diag

import (
	"bytes"
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

// A frame is eight NUL-terminated fields -- the tag `D`, severity, event,
// file, line, column, key and text -- each carried byte for byte: a tab,
// LF, CR, `"`, `\` or a multi-byte UTF-8 character in the label or the
// message is neither escaped nor quoted, and an empty field is an empty
// field (ADR-00000039 §3, base#1469). The want bytes are written out by
// hand from that frame layout, with the UTF-8 bytes of é (C3 A9) and the
// em dash (E2 80 94) spelled in hex.
func TestEncodeCarriesFieldsVerbatim(t *testing.T) {
	f := Frame{
		Sev:   "error",
		Event: "conf_toml_parse_failed",
		File:  "l\ta\"b\\é\nc\rd",
		Line:  "3",
		Col:   "14",
		Key:   "",
		Text:  "bad \"v\" — x\\y",
	}
	want := []byte("D\x00" +
		"error\x00" +
		"conf_toml_parse_failed\x00" +
		"l\x09a\x22b\x5c\xc3\xa9\x0ac\x0dd\x00" +
		"3\x00" +
		"14\x00" +
		"\x00" +
		"bad \x22v\x22 \xe2\x80\x94 x\x5cy\x00")

	got := Encode(f)
	if !bytes.Equal(got, want) {
		t.Fatalf("Encode = %q, want %q", got, want)
	}
}

// Every field, not only the label, carries the whole set of bytes an
// encoder might be tempted to escape -- tab, LF, CR, `"`, `\`, é and the em
// dash -- byte for byte (base#1469 Diagnostics: the `--name` label and
// library messages are carried verbatim). Each row puts that set into one
// field and plain words into the other six, so an encoder that escapes or
// quotes any single field, the message text included, fails the row for
// that field. The hostile value is spelled in hex in want.
func TestEncodeCarriesEachFieldVerbatim(t *testing.T) {
	const hostile = "a\tb\nc\rd\"e\\f é — g"
	const hostileHex = "a\x09b\x0ac\x0dd\x22e\x5cf \xc3\xa9 \xe2\x80\x94 g"
	plain := []string{"sev", "event", "file", "line", "col", "key", "text"}
	set := []func(*Frame, string){
		func(f *Frame, v string) { f.Sev = v },
		func(f *Frame, v string) { f.Event = v },
		func(f *Frame, v string) { f.File = v },
		func(f *Frame, v string) { f.Line = v },
		func(f *Frame, v string) { f.Col = v },
		func(f *Frame, v string) { f.Key = v },
		func(f *Frame, v string) { f.Text = v },
	}
	for i, name := range plain {
		t.Run(name, func(t *testing.T) {
			var f Frame
			want := []byte("D\x00")
			for j := range plain {
				v, w := plain[j], plain[j]
				if j == i {
					v, w = hostile, hostileHex
				}
				set[j](&f, v)
				want = append(want, w...)
				want = append(want, 0)
			}
			got := Encode(f)
			if !bytes.Equal(got, want) {
				t.Fatalf("Encode with %s = %q: got %q, want %q", name, hostile, got, want)
			}
		})
	}
}

var fieldNames = []string{"tag", "severity", "event", "file", "line", "col", "key", "text"}

func decodeNUL(t *testing.T, stream []byte) [][]string {
	t.Helper()
	tokens := strings.Split(string(stream), "\x00")
	if last := len(tokens) - 1; tokens[last] != "" || last%len(fieldNames) != 0 {
		t.Fatalf("%q is not whole frames of %d NUL-terminated fields", stream, len(fieldNames))
	}
	var frames [][]string
	for ; len(tokens) > 1; tokens = tokens[len(fieldNames):] {
		frames = append(frames, tokens[:len(fieldNames)])
	}
	return frames
}

func decodeJSON(t *testing.T, stream []byte) [][]string {
	t.Helper()
	lines := strings.Split(string(stream), "\n")
	if last := len(lines) - 1; lines[last] != "" {
		t.Fatalf("%q does not end its last line", stream)
	}
	var frames [][]string
	for _, line := range lines[:len(lines)-1] {
		var object map[string]string
		if err := json.Unmarshal([]byte(line), &object); err != nil {
			t.Fatalf("line %q: %v", line, err)
		}
		var values []string
		for _, name := range fieldNames {
			value, ok := object[name]
			if !ok {
				t.Fatalf("line %q has no field %q", line, name)
			}
			values = append(values, value)
		}
		if len(object) != len(fieldNames) {
			t.Fatalf("line %q has %d fields, want %d", line, len(object), len(fieldNames))
		}
		frames = append(frames, values)
	}
	return frames
}

func TestEncodeJSONWritesOneObjectPerLine(t *testing.T) {
	f := Frame{Sev: "error", Event: "conf_unknown_key", File: "/a b/<é>.toml", Line: "3", Col: "14", Key: "deploy.\"x\\y\"", Text: "a\tb\nc & d"}
	want := `{"tag":"D","severity":"error","event":"conf_unknown_key","file":"/a b/<é>.toml",` +
		`"line":"3","col":"14","key":"deploy.\"x\\y\"","text":"a\tb\nc & d"}` + "\n"
	if got := string(EncodeJSON(f)); got != want {
		t.Errorf("EncodeJSON = %q, want %q", got, want)
	}
}

func TestNULAndJSONCarryTheSameEightFields(t *testing.T) {
	var c0 strings.Builder
	for b := byte(1); b < 0x20; b++ {
		c0.WriteByte(b)
	}
	frames := []Frame{
		{},
		{Sev: "error", Event: "conf_unknown_key", File: "/a.toml", Line: "3", Col: "14", Key: "deploy.x", Text: "unknown key"},
	}
	for _, v := range []string{"a\nb", "a\r\nb\n", "\t", `"`, `\`, `\n`, "$HOME `id`", "<&>", "é — 設定", "\u2028", "\x7f", c0.String()} {
		frames = append(frames, Frame{Sev: v, Event: v, File: v, Line: v, Col: v, Key: v, Text: v})
	}
	var asNUL, asJSON []byte
	var want [][]string
	for _, f := range frames {
		asNUL = append(asNUL, Encode(f)...)
		asJSON = append(asJSON, EncodeJSON(f)...)
		want = append(want, []string{"D", f.Sev, f.Event, f.File, f.Line, f.Col, f.Key, f.Text})
	}
	if got := decodeNUL(t, asNUL); !reflect.DeepEqual(got, want) {
		t.Errorf("NUL form carries %q, want %q", got, want)
	}
	if got := decodeJSON(t, asJSON); !reflect.DeepEqual(got, want) {
		t.Errorf("JSON form carries %q, want %q", got, want)
	}
}

func TestANULInAFieldIsShownAsSixCharacters(t *testing.T) {
	const held, shown = "\x00a\x00\x00b", `\u0000a\u0000\u0000b`
	set := map[string]func(*Frame){
		"severity": func(f *Frame) { f.Sev = held },
		"event":    func(f *Frame) { f.Event = held },
		"file":     func(f *Frame) { f.File = held },
		"line":     func(f *Frame) { f.Line = held },
		"col":      func(f *Frame) { f.Col = held },
		"key":      func(f *Frame) { f.Key = held },
		"text":     func(f *Frame) { f.Text = held },
	}
	for i, name := range fieldNames[1:] {
		t.Run(name, func(t *testing.T) {
			var f Frame
			set[name](&f)
			fields := []string{"D", "", "", "", "", "", "", ""}
			fields[i+1] = shown
			want := [][]string{fields}
			if got := decodeNUL(t, Encode(f)); !reflect.DeepEqual(got, want) {
				t.Errorf("NUL form = %q, want %q", got, want)
			}
			if got := decodeJSON(t, EncodeJSON(f)); !reflect.DeepEqual(got, want) {
				t.Errorf("JSON form = %q, want %q", got, want)
			}
		})
	}
}
