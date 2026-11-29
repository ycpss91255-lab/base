package merge

import (
	"bytes"
	"testing"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/schema"
)

// Expected bytes below are worked literals of `toml_bridge.py --merge`'s
// json.dump(data, sys.stdout, ensure_ascii=False) (base#2438).

func str(s string) schema.Scalar { return schema.Scalar{Kind: schema.KindString, Text: s} }

func sc(k schema.Kind, text string) schema.Scalar { return schema.Scalar{Kind: k, Text: text} }

func vs(s schema.Scalar) schema.Value { return schema.Value{Kind: schema.VScalar, Scalar: s} }

func va(items ...schema.Value) schema.Value {
	return schema.Value{Kind: schema.VArray, Items: items}
}

func vt(m ...schema.Member) schema.Value { return schema.Value{Kind: schema.VTable, Members: m} }

func mem(k string, v schema.Value) schema.Member { return schema.Member{Key: k, Value: v} }

func rowChild(key string, s schema.Scalar) schema.Child {
	return schema.Child{Kind: schema.ChildRow, Key: key, Row: schema.Field{Value: s}}
}

// rootOf builds a Result whose root holds the given children.
func rootOf(children []schema.Child, deferred ...schema.Deferred) Result {
	return Result{
		Tree:     schema.Tree{Nodes: []schema.Node{{Children: children}}},
		Deferred: deferred,
	}
}

func TestJSONEmpty(t *testing.T) {
	if got := string(JSON(Merge(nil))); got != "{}" {
		t.Errorf("Merge(nil) = %q, want {}", got)
	}
	if got := string(JSON(Result{})); got != "{}" {
		t.Errorf("zero Result = %q, want {}", got)
	}
}

func TestJSONSingleLevelNoTrailingNewline(t *testing.T) {
	r := Merge(layers(t, "[deploy]\ngpu_runtime = \"nvidia\"\n"))
	want := `{"deploy": {"gpu_runtime": "nvidia"}}`
	if got := string(JSON(r)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestJSONEmptyVersusAbsent(t *testing.T) {
	cases := []struct{ src, want string }{
		{"[deploy]\nargs = []\n", `{"deploy": {"args": []}}`},
		{"[environment]\n", `{"environment": {}}`},
	}
	for _, c := range cases {
		if got := string(JSON(Merge(layers(t, c.src)))); got != c.want {
			t.Errorf("%q: got %q, want %q", c.src, got, c.want)
		}
	}
}

func TestJSONKeepsChildOrderAndIsStable(t *testing.T) {
	r := rootOf([]schema.Child{rowChild("z", str("1")), rowChild("a", str("2"))})
	want := `{"z": "1", "a": "2"}`
	first := JSON(r)
	if string(first) != want {
		t.Fatalf("got %q, want %q", first, want)
	}
	for i := 0; i < 50; i++ {
		if got := JSON(r); !bytes.Equal(got, first) {
			t.Fatalf("call %d differs: %q", i, got)
		}
	}
}

func TestJSONNestedTablesAndArrays(t *testing.T) {
	args := schema.Deferred{Value: va()}
	env := schema.Deferred{Value: va(vt(mem("k", vs(str("v")))))}
	inner := schema.Deferred{Value: vt(mem("list", va(
		va(vs(sc(schema.KindInt, "1"))),
		va(vs(sc(schema.KindInt, "2"))),
	)))}
	r := Result{
		Tree: schema.Tree{Nodes: []schema.Node{
			{Children: []schema.Child{{Kind: schema.ChildNode, Key: "deploy", Node: 1}}},
			{Children: []schema.Child{
				{Kind: schema.ChildDeferred, Key: "args", Defer: 0},
				{Kind: schema.ChildDeferred, Key: "env", Defer: 1},
				{Kind: schema.ChildDeferred, Key: "inner", Defer: 2},
			}},
		}},
		Deferred: []schema.Deferred{args, env, inner},
	}
	want := `{"deploy": {"args": [], "env": [{"k": "v"}], "inner": {"list": [[1], [2]]}}}`
	if got := string(JSON(r)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}

func TestJSONScalars(t *testing.T) {
	cases := []struct {
		name string
		s    schema.Scalar
		want string
	}{
		{"true", sc(schema.KindBool, "true"), `true`},
		{"false", sc(schema.KindBool, "false"), `false`},
		{"int", sc(schema.KindInt, "-42"), `-42`},
		{"float", sc(schema.KindFloat, "3.0"), `3.0`},
		{"exp", sc(schema.KindFloat, "1e+16"), `1e+16`},
		{"inf", sc(schema.KindFloat, "inf"), `Infinity`},
		{"-inf", sc(schema.KindFloat, "-inf"), `-Infinity`},
		{"nan", sc(schema.KindFloat, "nan"), `NaN`},
		{"plain", str("abc"), `"abc"`},
		{"escapes", str("a\"b\\c\n\r\t\b\f"), `"a\"b\\c\n\r\t\b\f"`},
		{"ctl", str("\x01\x1f"), `"\u0001\u001f"`},
		{"raw", str("\x7fé\U0001F600"), "\"\x7fé\U0001F600\""},
		{"mixed", str("a\"b\\c\n\x01é"), `"a\"b\\c\n\u0001é"`},
	}
	for _, c := range cases {
		r := rootOf([]schema.Child{rowChild("k", c.s)})
		want := `{"k": ` + c.want + `}`
		if got := string(JSON(r)); got != want {
			t.Errorf("%s: got %q, want %q", c.name, got, want)
		}
	}
}

func TestJSONKeyEscaping(t *testing.T) {
	r := rootOf([]schema.Child{rowChild("a\"b", str("x"))})
	want := `{"a\"b": "x"}`
	if got := string(JSON(r)); got != want {
		t.Errorf("got %q, want %q", got, want)
	}
}
