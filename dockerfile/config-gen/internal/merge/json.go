package merge

import (
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/schema"
)

// JSON renders r as toml_bridge.py --merge prints it:
// json.dump(data, sys.stdout, ensure_ascii=False), so the separators are
// ", " and ": " and there is no trailing newline (base#2438). Tables keep
// the Tree's child order.
func JSON(r Result) []byte {
	var b strings.Builder
	if len(r.Tree.Nodes) == 0 {
		return []byte("{}")
	}
	writeNode(&b, r, 0)
	return []byte(b.String())
}

func writeNode(b *strings.Builder, r Result, n int) {
	b.WriteByte('{')
	for i, c := range r.Tree.Nodes[n].Children {
		writeKey(b, i, c.Key)
		switch c.Kind {
		case schema.ChildNode:
			writeNode(b, r, c.Node)
		case schema.ChildRow:
			writeScalar(b, c.Row.Value)
		case schema.ChildDeferred:
			writeValue(b, r.Deferred[c.Defer].Value)
		}
	}
	b.WriteByte('}')
}

// writeKey writes the separator before the i-th member, then its key.
func writeKey(b *strings.Builder, i int, key string) {
	if i > 0 {
		b.WriteString(", ")
	}
	writeString(b, key)
	b.WriteString(": ")
}

func writeValue(b *strings.Builder, v schema.Value) {
	switch v.Kind {
	case schema.VArray:
		b.WriteByte('[')
		for i, it := range v.Items {
			if i > 0 {
				b.WriteString(", ")
			}
			writeValue(b, it)
		}
		b.WriteByte(']')
	case schema.VTable:
		b.WriteByte('{')
		for i, m := range v.Members {
			writeKey(b, i, m.Key)
			writeValue(b, m.Value)
		}
		b.WriteByte('}')
	case schema.VScalar:
		writeScalar(b, v.Scalar)
	}
}

func writeScalar(b *strings.Builder, s schema.Scalar) {
	switch s.Kind {
	case schema.KindBool, schema.KindInt:
		b.WriteString(s.Text)
	case schema.KindFloat:
		switch s.Text {
		case "inf":
			b.WriteString("Infinity")
		case "-inf":
			b.WriteString("-Infinity")
		case "nan":
			b.WriteString("NaN")
		default:
			b.WriteString(s.Text)
		}
	case schema.KindString, schema.KindDatetime, schema.KindLocalDatetime,
		schema.KindLocalDate, schema.KindLocalTime:
		// Dates are out of scope (the bridge cannot dump them); a string
		// is the only kind the criteria cover (base#2438).
		writeString(b, s.Text)
	}
}

const hexDigits = "0123456789abcdef"

// writeString escapes as json.dump with ensure_ascii=False does: only
// the quote, the backslash and the characters below U+0020.
func writeString(b *strings.Builder, s string) {
	b.WriteByte('"')
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch c {
		case '"':
			b.WriteString(`\"`)
		case '\\':
			b.WriteString(`\\`)
		case '\n':
			b.WriteString(`\n`)
		case '\r':
			b.WriteString(`\r`)
		case '\t':
			b.WriteString(`\t`)
		case '\b':
			b.WriteString(`\b`)
		case '\f':
			b.WriteString(`\f`)
		default:
			if c < 0x20 {
				b.WriteString(`\u00`)
				b.WriteByte(hexDigits[c>>4])
				b.WriteByte(hexDigits[c&0xf])
			} else {
				b.WriteByte(c)
			}
		}
	}
	b.WriteByte('"')
}
