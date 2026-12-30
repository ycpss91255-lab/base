package wire

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"strconv"
	"strings"
)

type Field struct {
	Name  string
	Value string
}

type Record []Field

type Answer struct {
	Present bool
	Records []Record
}

const (
	header  = "CG1"
	frame   = "A"
	trailer = "END"
	present = "present"
	absent  = "absent"
)

var (
	ErrTruncated = errors.New("answer stream is truncated")
	ErrMalformed = errors.New("answer stream is malformed")
)

func (a Answer) status() string {
	if a.Present {
		return present
	}
	return absent
}

func encodable(answers []Answer) error {
	for i, a := range answers {
		if !a.Present && len(a.Records) > 0 {
			return fmt.Errorf("answer %d: absent with %d record(s)", i, len(a.Records))
		}
		for _, r := range a.Records {
			for _, f := range r {
				if strings.Contains(f.Name+f.Value, "\x00") {
					return fmt.Errorf("answer %d: field %q holds U+0000", i, f.Name)
				}
			}
		}
	}
	return nil
}

func Encode(answers []Answer) ([]byte, error) {
	if err := encodable(answers); err != nil {
		return nil, err
	}
	var out bytes.Buffer
	put := func(tokens ...string) {
		for _, token := range tokens {
			out.WriteString(token)
			out.WriteByte(0)
		}
	}
	put(header)
	for i, a := range answers {
		put(frame, strconv.Itoa(i), a.status(), strconv.Itoa(len(a.Records)))
		for _, r := range a.Records {
			put(strconv.Itoa(len(r)))
			for _, f := range r {
				put(f.Name, f.Value)
			}
		}
	}
	put(trailer, strconv.Itoa(len(answers)))
	return out.Bytes(), nil
}

func Publish(w io.Writer, stream []byte) error {
	n, err := w.Write(stream)
	if err == nil && n != len(stream) {
		return io.ErrShortWrite
	}
	return err
}

func Decode(stream []byte) ([]Answer, error) {
	r := reader{rest: stream}
	r.expect(header)
	var answers []Answer
	for r.err == nil {
		switch r.next() {
		case frame:
			answers = append(answers, r.answer(len(answers)))
		case trailer:
			r.expect(strconv.Itoa(len(answers)))
			if len(r.rest) > 0 {
				r.fail(ErrMalformed)
			}
			if r.err == nil {
				return answers, nil
			}
		default:
			r.fail(ErrMalformed)
		}
	}
	return nil, r.err
}

type reader struct {
	rest []byte
	err  error
}

func (r *reader) fail(err error) {
	if r.err == nil {
		r.err = err
	}
}

func (r *reader) next() string {
	token, rest, ok := bytes.Cut(r.rest, []byte{0})
	if !ok {
		r.fail(ErrTruncated)
		return ""
	}
	r.rest = rest
	return string(token)
}

func (r *reader) expect(want string) {
	if r.next() != want {
		r.fail(ErrMalformed)
	}
}

func (r *reader) count() int {
	token := r.next()
	n, err := strconv.Atoi(token)
	if err != nil || n < 0 || strconv.Itoa(n) != token {
		r.fail(ErrMalformed)
	}
	return n
}

func (r *reader) answer(index int) Answer {
	r.expect(strconv.Itoa(index))
	var a Answer
	switch r.next() {
	case present:
		a.Present = true
	case absent:
	default:
		r.fail(ErrMalformed)
	}
	records := r.count()
	if !a.Present && records > 0 {
		r.fail(ErrMalformed)
	}
	for ; records > 0 && r.err == nil; records-- {
		var rec Record
		for fields := r.count(); fields > 0 && r.err == nil; fields-- {
			rec = append(rec, Field{Name: r.next(), Value: r.next()})
		}
		a.Records = append(a.Records, rec)
	}
	return a
}
