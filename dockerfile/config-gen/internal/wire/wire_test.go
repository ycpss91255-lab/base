package wire

import (
	"bytes"
	"errors"
	"io"
	"reflect"
	"strings"
	"testing"
)

func scalar(value string) Answer {
	return Answer{Present: true, Records: []Record{{{Name: "value", Value: value}}}}
}

func mixedBatch() []Answer {
	return []Answer{
		scalar("nvidia"),
		{},
		scalar(""),
		{Present: true},
		{},
		{Present: true, Records: []Record{
			{{Name: "source", Value: "/a"}, {Name: "target", Value: "/b"}},
			nil,
			{{Name: "source", Value: "/c"}},
		}},
	}
}

func mustEncode(t *testing.T, answers []Answer) []byte {
	t.Helper()
	stream, err := Encode(answers)
	if err != nil {
		t.Fatalf("Encode(%+v): %v", answers, err)
	}
	return stream
}

func TestEncodeWritesHeaderFramesAndTrailer(t *testing.T) {
	cases := []struct {
		name    string
		answers []Answer
		want    string
	}{
		{"no query", nil, "CG1\x00END\x000\x00"},
		{"mixed batch", mixedBatch(), "CG1\x00" +
			"A\x000\x00present\x001\x00" + "1\x00value\x00nvidia\x00" +
			"A\x001\x00absent\x000\x00" +
			"A\x002\x00present\x001\x00" + "1\x00value\x00\x00" +
			"A\x003\x00present\x000\x00" +
			"A\x004\x00absent\x000\x00" +
			"A\x005\x00present\x003\x00" +
			"2\x00source\x00/a\x00target\x00/b\x00" +
			"0\x00" +
			"1\x00source\x00/c\x00" +
			"END\x006\x00"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if got := string(mustEncode(t, c.answers)); got != c.want {
				t.Errorf("Encode = %q, want %q", got, c.want)
			}
		})
	}
}

func TestEncodeRefusesWhatTheStreamCannotCarry(t *testing.T) {
	cases := []struct {
		name    string
		answers []Answer
		want    string
	}{
		{"NUL in a value", []Answer{{}, scalar("a\x00b")}, "answer 1: field \"value\" holds U+0000"},
		{"NUL in a name", []Answer{{Present: true, Records: []Record{{{Name: "a\x00b"}}}}}, "answer 0: field \"a\\x00b\" holds U+0000"},
		{"records under an absent answer", []Answer{{Records: []Record{nil}}}, "answer 0: absent with 1 record(s)"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			stream, err := Encode(c.answers)
			if err == nil || err.Error() != c.want || stream != nil {
				t.Errorf("Encode = %q, %v; want no stream and %q", stream, err, c.want)
			}
		})
	}
}

func TestRoundTrip(t *testing.T) {
	batches := map[string][]Answer{
		"no query":    nil,
		"mixed batch": mixedBatch(),
	}
	values := map[string]string{
		"tab": "\t", "CR": "\r", "LF": "\n", "dollar": "$HOME", "backtick": "`id`",
		"quote": `"`, "backslash": `\`, "unicode": "é — 設定", "DEL": "\x7f",
		"empty": "", "a header": "CG1", "a trailer": "END", "a count": "1",
	}
	var c0 strings.Builder
	for b := byte(1); b < 0x20; b++ {
		c0.WriteByte(b)
	}
	values["C0 controls"] = c0.String()
	for name, v := range values {
		batches[name] = []Answer{
			{Present: true, Records: []Record{{{Name: v, Value: v}, {Name: "after", Value: "x"}}}},
			scalar("next"),
		}
	}
	for name, want := range batches {
		t.Run(name, func(t *testing.T) {
			got, err := Decode(mustEncode(t, want))
			if err != nil || !reflect.DeepEqual(got, want) {
				t.Errorf("Decode(Encode) = %+v, %v; want %+v", got, err, want)
			}
		})
	}
}

func TestEveryStrictPrefixIsTruncated(t *testing.T) {
	stream := mustEncode(t, append(mixedBatch(), scalar("END"), scalar("CG1")))
	for n := range stream {
		if got, err := Decode(stream[:n]); !errors.Is(err, ErrTruncated) || got != nil {
			t.Errorf("Decode of the first %d bytes = %+v, %v; want no answer and ErrTruncated", n, got, err)
		}
	}
}

func TestDecodeRefusesMalformedStreams(t *testing.T) {
	cases := map[string]string{
		"another header":             "CG2\x00END\x000\x00",
		"a missing header":           "END\x000\x00",
		"an unknown frame tag":       "CG1\x00B\x000\x00present\x000\x00END\x001\x00",
		"an index out of order":      "CG1\x00A\x001\x00present\x000\x00END\x001\x00",
		"a repeated index":           "CG1\x00A\x000\x00absent\x000\x00A\x000\x00absent\x000\x00END\x002\x00",
		"an unknown status":          "CG1\x00A\x000\x00empty\x000\x00END\x001\x00",
		"an absent answer with data": "CG1\x00A\x000\x00absent\x001\x000\x00END\x001\x00",
		"a record count not numeric": "CG1\x00A\x000\x00present\x00x\x00END\x001\x00",
		"a negative record count":    "CG1\x00A\x000\x00present\x00-1\x00END\x001\x00",
		"a padded field count":       "CG1\x00A\x000\x00present\x001\x0001\x00n\x00v\x00END\x001\x00",
		"a trailer count too low":    "CG1\x00A\x000\x00absent\x000\x00END\x000\x00",
		"a trailer count too high":   "CG1\x00A\x000\x00absent\x000\x00END\x002\x00",
		"a byte after the trailer":   "CG1\x00END\x000\x00x",
		"a NUL after the trailer":    "CG1\x00END\x000\x00\x00",
	}
	for name, stream := range cases {
		t.Run(name, func(t *testing.T) {
			if got, err := Decode([]byte(stream)); !errors.Is(err, ErrMalformed) || got != nil {
				t.Errorf("Decode(%q) = %+v, %v; want no answer and ErrMalformed", stream, got, err)
			}
		})
	}
}

type limitedWriter struct {
	limit  int
	err    error
	got    bytes.Buffer
	writes int
}

func (w *limitedWriter) Write(p []byte) (int, error) {
	w.writes++
	if n := w.limit - w.got.Len(); len(p) > n {
		w.got.Write(p[:n])
		return n, w.err
	}
	w.got.Write(p)
	return len(p), nil
}

func TestPublishWritesTheStreamOnce(t *testing.T) {
	stream := mustEncode(t, mixedBatch())
	w := &limitedWriter{limit: len(stream)}
	if err := Publish(w, stream); err != nil || w.writes != 1 || !bytes.Equal(w.got.Bytes(), stream) {
		t.Errorf("Publish = %v after %d write(s) of %q; want nil after one write of %q", err, w.writes, w.got.Bytes(), stream)
	}
}

func TestPublishFailureLeavesAPrefixWithNoTrailer(t *testing.T) {
	stream := mustEncode(t, mixedBatch())
	firstFrame := len("CG1\x00A\x000\x00present\x001\x001\x00value\x00nvidia\x00")
	full := errors.New("no space left on device")
	for name, c := range map[string]struct{ fails, want error }{
		"a failed write": {full, full},
		"a short write":  {nil, io.ErrShortWrite},
	} {
		t.Run(name, func(t *testing.T) {
			w := &limitedWriter{limit: firstFrame, err: c.fails}
			if err := Publish(w, stream); !errors.Is(err, c.want) {
				t.Errorf("Publish = %v, want %v", err, c.want)
			}
			got := w.got.Bytes()
			if len(got) != firstFrame || !bytes.HasPrefix(stream, got) || bytes.Contains(got, []byte("END\x00")) {
				t.Errorf("written %q; want the first %d bytes of %q, with no trailer", got, firstFrame, stream)
			}
			if _, err := Decode(got); !errors.Is(err, ErrTruncated) {
				t.Errorf("Decode of what was written = %v, want ErrTruncated", err)
			}
		})
	}
}
