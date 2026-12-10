package buildgate

import (
	"encoding/json"
	"errors"
	"fmt"
	"go/scanner"
	"go/token"
	"slices"
	"strings"
)

const (
	Killed   = "KILLED"
	Lived    = "LIVED"
	TimedOut = "TIMED OUT"
)

type Mutant struct {
	File   string
	Type   string
	Line   int
	Column int
}

func (m Mutant) String() string {
	return fmt.Sprintf("%s at %s:%d:%d", m.Type, m.File, m.Line, m.Column)
}

type Verdicts struct {
	Killed   int
	Lived    int
	TimedOut []Mutant
}

func ReadVerdicts(body []byte) (Verdicts, error) {
	var r struct {
		Files []struct {
			Name      string `json:"file_name"`
			Mutations []struct {
				Type   string `json:"type"`
				Status string `json:"status"`
				Line   int    `json:"line"`
				Column int    `json:"column"`
			} `json:"mutations"`
		} `json:"files"`
	}
	var v Verdicts
	if err := json.Unmarshal(body, &r); err != nil {
		return v, err
	}
	for _, f := range r.Files {
		for _, m := range f.Mutations {
			switch m.Status {
			case Killed:
				v.Killed++
			case Lived:
				v.Lived++
			case TimedOut:
				v.TimedOut = append(v.TimedOut, Mutant{f.Name, m.Type, m.Line, m.Column})
			}
		}
	}
	slices.SortStableFunc(v.TimedOut, func(a, b Mutant) int { return strings.Compare(a.File, b.File) })
	if v.judged() == 0 {
		return v, errors.New("report holds no KILLED, LIVED or TIMED OUT mutant")
	}
	return v, nil
}

func (v Verdicts) judged() int {
	return v.Killed + v.Lived + len(v.TimedOut)
}

func (v Verdicts) Efficacy() int {
	return v.Killed * 1000 / v.judged()
}

func (v Verdicts) Rejudge(alone func(Mutant) string) Verdicts {
	out := Verdicts{Killed: v.Killed, Lived: v.Lived}
	for i, m := range v.TimedOut {
		if (out.Killed+len(v.TimedOut)-i)*1000/v.judged() < MutationFloor {
			out.TimedOut = append(out.TimedOut, v.TimedOut[i:]...)
			break
		}
		switch alone(m) {
		case Killed:
			out.Killed++
		case Lived:
			out.Lived++
		default:
			out.TimedOut = append(out.TimedOut, m)
		}
	}
	return out
}

var mutations = map[string]map[token.Token]token.Token{
	"ARITHMETIC_BASE": {
		token.ADD: token.SUB, token.SUB: token.ADD, token.MUL: token.QUO, token.QUO: token.MUL, token.REM: token.MUL,
	},
	"CONDITIONALS_BOUNDARY": {
		token.GEQ: token.GTR, token.GTR: token.GEQ, token.LEQ: token.LSS, token.LSS: token.LEQ,
	},
	"CONDITIONALS_NEGATION": {
		token.EQL: token.NEQ, token.NEQ: token.EQL, token.GEQ: token.LSS, token.LSS: token.GEQ,
		token.GTR: token.LEQ, token.LEQ: token.GTR,
	},
	"INCREMENT_DECREMENT": {token.INC: token.DEC, token.DEC: token.INC},
	"INVERT_NEGATIVES":    {token.SUB: token.ADD},
}

func Mutate(src []byte, m Mutant) ([]byte, bool) {
	set := token.NewFileSet()
	file := set.AddFile(m.File, -1, len(src))
	var s scanner.Scanner
	s.Init(file, src, nil, 0)
	for {
		pos, tok, _ := s.Scan()
		if tok == token.EOF {
			return nil, false
		}
		if at := set.Position(pos); at.Line != m.Line || at.Column != m.Column {
			continue
		}
		to, ok := mutations[m.Type][tok]
		if !ok {
			return nil, false
		}
		i := file.Offset(pos)
		return slices.Concat(src[:i], []byte(" "+to.String()+" "), src[i+len(tok.String()):]), true
	}
}
