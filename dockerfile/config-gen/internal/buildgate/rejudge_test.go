package buildgate

import (
	"fmt"
	"strings"
	"testing"
)

func TestReadVerdicts(t *testing.T) {
	v, err := ReadVerdicts([]byte(`{"files":[{"file_name":"a.go","mutations":[` +
		`{"type":"A","status":"KILLED","line":1,"column":2},{"type":"B","status":"LIVED","line":3,"column":4},` +
		`{"type":"C","status":"NOT COVERED","line":5,"column":6}]},` +
		`{"file_name":"b.go","mutations":[{"type":"D","status":"TIMED OUT","line":7,"column":8}]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	want := Verdicts{Killed: 1, Lived: 1, TimedOut: []Mutant{{File: "b.go", Type: "D", Line: 7, Column: 8}}}
	if fmt.Sprint(v) != fmt.Sprint(want) {
		t.Errorf("ReadVerdicts = %v, want %v", v, want)
	}
	if got := v.Efficacy(); got != 333 {
		t.Errorf("Efficacy = %d, want 333", got)
	}
	if got := want.TimedOut[0].String(); got != "D at b.go:7:8" {
		t.Errorf("String = %q", got)
	}
}

func TestReadVerdictsOrdersTimedOutMutantsByFile(t *testing.T) {
	v, err := ReadVerdicts([]byte(`{"files":[` +
		`{"file_name":"b.go","mutations":[{"type":"T","status":"TIMED OUT","line":1,"column":1}]},` +
		`{"file_name":"a.go","mutations":[{"type":"T","status":"TIMED OUT","line":9,"column":1},` +
		`{"type":"T","status":"TIMED OUT","line":2,"column":1}]}]}`))
	if err != nil {
		t.Fatal(err)
	}
	if got, want := fmt.Sprint(v.TimedOut), "[T at a.go:9:1 T at a.go:2:1 T at b.go:1:1]"; got != want {
		t.Errorf("TimedOut = %s, want %s", got, want)
	}
}

func timedOut(n int) []Mutant {
	out := make([]Mutant, n)
	for i := range out {
		out[i] = Mutant{File: "a.go", Type: "T", Line: i + 1, Column: 1}
	}
	return out
}

func TestRejudge(t *testing.T) {
	cases := []struct {
		name     string
		in       Verdicts
		statuses string
		calls    int
		want     string
	}{
		{"all killed alone", Verdicts{Killed: 109, TimedOut: timedOut(67)}, strings.Repeat("K", 67), 67, "176 0 []"},
		{"the mutants that survive alone are lived", Verdicts{Killed: 9, TimedOut: timedOut(2)}, "KL", 2, "10 1 []"},
		{"a hung mutant stays timed out", Verdicts{Killed: 9, TimedOut: timedOut(2)}, "TK", 2, "10 0 [T at a.go:1:1]"},
		{"an unknown status stays timed out", Verdicts{Killed: 9, TimedOut: timedOut(1)}, "?", 1, "9 0 [T at a.go:1:1]"},
		{"stops once the floor is out of reach", Verdicts{Killed: 5, TimedOut: timedOut(5)}, "TTKKK", 2,
			"5 0 [T at a.go:1:1 T at a.go:2:1 T at a.go:3:1 T at a.go:4:1 T at a.go:5:1]"},
		{"runs nothing when the survivors alone miss the floor", Verdicts{Killed: 5, Lived: 5, TimedOut: timedOut(1)}, "K", 0,
			"5 5 [T at a.go:1:1]"},
		{"goes on while the floor is exactly reachable", Verdicts{Killed: 8, Lived: 1, TimedOut: timedOut(1)}, "K", 1, "9 1 []"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			calls := 0
			got := c.in.Rejudge(func(m Mutant) string {
				if m.Line != calls+1 {
					t.Errorf("call %d judged %v", calls, m)
				}
				s := map[byte]string{'K': Killed, 'L': Lived, 'T': TimedOut, '?': "NOT VIABLE"}[c.statuses[calls]]
				calls++
				return s
			})
			if calls != c.calls {
				t.Errorf("%d mutants judged alone, want %d", calls, c.calls)
			}
			if s := fmt.Sprintf("%d %d %v", got.Killed, got.Lived, got.TimedOut); s != c.want {
				t.Errorf("Rejudge = %s, want %s", s, c.want)
			}
		})
	}
}

func TestMutate(t *testing.T) {
	cases := []struct{ kind, from, to string }{
		{"ARITHMETIC_BASE", "a + b", "a  -  b"},
		{"ARITHMETIC_BASE", "a - b", "a  +  b"},
		{"ARITHMETIC_BASE", "a*(*p)", "a / (*p)"},
		{"ARITHMETIC_BASE", "a/b", "a * b"},
		{"ARITHMETIC_BASE", "a%b", "a * b"},
		{"CONDITIONALS_BOUNDARY", "a>=b", "a > b"},
		{"CONDITIONALS_BOUNDARY", "a>b", "a >= b"},
		{"CONDITIONALS_BOUNDARY", "a<=b", "a < b"},
		{"CONDITIONALS_BOUNDARY", "a<b", "a <= b"},
		{"CONDITIONALS_NEGATION", "a==b", "a != b"},
		{"CONDITIONALS_NEGATION", "a>=b", "a < b"},
		{"CONDITIONALS_NEGATION", "a>b", "a <= b"},
		{"CONDITIONALS_NEGATION", "a<=b", "a > b"},
		{"CONDITIONALS_NEGATION", "a<b", "a >= b"},
		{"CONDITIONALS_NEGATION", "a!=b", "a == b"},
		{"INCREMENT_DECREMENT", "a++", "a -- "},
		{"INCREMENT_DECREMENT", "a--", "a ++ "},
		{"INVERT_NEGATIVES", "a-b", "a + b"},
	}
	const head = "package p\n\nvar s = \"é\"; "
	for _, c := range cases {
		t.Run(c.kind+" "+c.from, func(t *testing.T) {
			m := Mutant{File: "a.go", Type: c.kind, Line: 3, Column: len("var s = \"é\"; ") + strings.IndexAny(c.from, "+-*/%<>=!") + 1}
			got, ok := Mutate([]byte(head+c.from+"\nvar z = 1 + 1\n"), m)
			if want := head + c.to + "\nvar z = 1 + 1\n"; !ok || string(got) != want {
				t.Errorf("Mutate = %q, %v, want %q", got, ok, want)
			}
		})
	}
}

func TestMutateRefuses(t *testing.T) {
	const src = "package p\n\nvar s = a + b\n"
	for _, m := range []Mutant{
		{Type: "INVERT_LOGICAL", Line: 3, Column: 11},
		{Type: "CONDITIONALS_NEGATION", Line: 3, Column: 11},
		{Type: "ARITHMETIC_BASE", Line: 3, Column: 10},
		{Type: "ARITHMETIC_BASE", Line: 2, Column: 11},
		{Type: "ARITHMETIC_BASE", Line: 9, Column: 1},
	} {
		if got, ok := Mutate([]byte(src), m); ok {
			t.Errorf("Mutate(%v) = %q, want a refusal", m, got)
		}
	}
}
