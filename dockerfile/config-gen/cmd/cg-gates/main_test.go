package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"io/fs"
	"maps"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

// cg-gates ratchet (base#1465): 0 and no output when every package holds
// its floor; 1 with one cg_event line per refusal on stdout and the
// coverage gate id on stderr; 1 on a measurement it cannot read; 2 on
// usage.

const mod = "example.com/m"

func tree(t *testing.T, floor, measured string) (dir string) {
	t.Helper()
	dir = t.TempDir()
	if err := os.Mkdir(filepath.Join(dir, "floors.d"), 0o755); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{
		"floors.d/s1e.txt": "a " + floor + "\n",
		"base":             "absent\n",
		"measured":         measured,
	} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	return dir
}

func args(dir string) []string {
	return []string{"ratchet", "--measured", filepath.Join(dir, "measured"), "--floors", filepath.Join(dir, "floors.d"),
		"--base", filepath.Join(dir, "base"), "--module", mod}
}

func TestRun(t *testing.T) {
	cases := []struct {
		name        string
		floor       string
		measured    string
		args        func(dir string) []string
		status      int
		out, errOut string
	}{
		{"green", "95.0", mod + "/a\t1000\t955\n", args, 0, "", ""},
		{"a refusal", "95.0", mod + "/a\t100\t90\n", args, 1,
			"cg_event config_gen_coverage_floor_below pkg=a measured=90.0 floor=95.0\n", "config_gen_gate_coverage_failed\n"},
		{"an unreadable measurement", "95.0", "x\n", args, 1, "", ""},
		{"no subcommand", "95.0", "", func(string) []string { return nil }, 2, "", ""},
		{"another subcommand", "95.0", "", func(string) []string { return []string{"admit"} }, 2, "", ""},
		{"a flag left out", "95.0", "", func(dir string) []string { return args(dir)[:7] }, 2, "", ""},
		{"an unknown flag", "95.0", "", func(dir string) []string { return append(args(dir), "--x") }, 2, "", ""},
		{"an extra argument", "95.0", "", func(dir string) []string { return append(args(dir), "x") }, 2, "", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			dir := tree(t, c.floor, c.measured)
			var out, errOut bytes.Buffer
			if got := run(c.args(dir), &out, &errOut); got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if out.String() != c.out {
				t.Errorf("stdout %q, want %q", out.String(), c.out)
			}
			if c.errOut != "" && errOut.String() != c.errOut {
				t.Errorf("stderr %q, want %q", errOut.String(), c.errOut)
			}
			if c.status == 1 && c.errOut == "" && !bytes.Contains(errOut.Bytes(), []byte("config_gen_gate_coverage_failed reason=unreadable")) {
				t.Errorf("stderr %q names no coverage gate refusal", errOut.String())
			}
		})
	}
}

func TestMain_ExitsWithRunStatus(t *testing.T) {
	var got int
	osExit = func(code int) { got = code }
	defer func() { osExit = os.Exit }()
	saved := os.Args
	os.Args = []string{"cg-gates"}
	defer func() { os.Args = saved }()
	main()
	if got != exitUsage {
		t.Errorf("main exited %d, want %d", got, exitUsage)
	}
}

// cg-gates mutation (base#1467), with a fake gremlins first on PATH that
// logs its argv and copies <reports>/../fake/<n>.json to its -o path,
// where <n> is the package argument with . and / as _. A fake/<n>.fail
// file makes it exit 3 instead. A fake/<n>.none file makes it do what
// gremlins was measured doing on a package with no mutants (design run2
// r1, ./internal/testcorpus): print `No results to report.`, write no
// report and exit 0. A fake/<n>.partial file makes it first print the
// bytes gremlins was seen leaving unfinished in the base#1443 step log,
// `Starting...` then `Gathering coverage... ` with no newline
// (base#1546), and then follow .fail / .json as above.

const fakeGremlins = `#!/bin/sh
printf '%s\n' "$*" >>"${0%/*}/argv"
printf '%s\n' "${GOFLAGS-}" >"${0%/*}/goflags"
n="$(printf '%s' "$8" | tr ./ __)"
[ -e "${0%/*}/${n}.none" ] && { echo 'No results to report.'; exit 0; }
p=
[ -e "${0%/*}/${n}.partial" ] && { printf 'Starting...\nGathering coverage... '; p=1; }
[ -e "${0%/*}/${n}.fail" ] && exit 3
[ -e "${0%/*}/${n}.json" ] && { [ -n "$p" ] || echo 'Starting...'; cp "${0%/*}/${n}.json" "$7"; }
exit 0
`

// fakeGo stands in for `go list -json -test -deps ./...` of a module
// holding the packages the manifests name: its root and internal/a.
const fakeGo = `#!/bin/sh
printf '%s\n' '{"ImportPath":"` + mod + `"}' '{"ImportPath":"` + mod + `/internal/a"}'
`

// killed is a gremlins report with k KILLED and l LIVED mutants.
func killed(k, l int) string {
	s := `{"files":[{"file_name":"a.go","mutations":[`
	for i := 0; i < k+l; i++ {
		if i > 0 {
			s += ","
		}
		st := "KILLED"
		if i >= k {
			st = "LIVED"
		}
		s += `{"status":"` + st + `"}`
	}
	return s + `]}],"test_efficacy":100}`
}

// fake writes the fake gremlins and its per-package files under
// dir/fake, puts it first on PATH, and returns dir/fake.
func fake(t *testing.T, dir string, files map[string]string) string {
	t.Helper()
	bin := filepath.Join(dir, "fake")
	if err := os.Mkdir(bin, 0o755); err != nil {
		t.Fatal(err)
	}
	files["gremlins"] = fakeGremlins
	if _, ok := files["go"]; !ok {
		files["go"] = fakeGo
	}
	for name, body := range files {
		if err := os.WriteFile(filepath.Join(bin, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	return bin
}

const mhead = "base=a head=b dirty=yes context=pr\n"

// pkgFailed starts the line the gate prints for each package it fails:
// an event the runner re-emits with the package as pkg= (base#1467).
const pkgFailed = "cg_event config_gen_mutation_package_failed pkg="

func TestMutation(t *testing.T) {
	// errOut is the whole stream gremlins shares: its own text, then
	// each package's verdict, in program order, then the gate id; stdout
	// stays empty, so no verdict lands inside an unfinished gremlins line
	// on a second pipe (base#1546).
	const start, gate = "Starting...\n", mutationFailed + "\n"
	cases := []struct {
		name     string
		manifest string
		files    map[string]string
		status   int
		errOut   string
		argv     string
	}{
		{"a package that kills every mutant", mhead + "M\tdockerfile/config-gen/internal/a/a_test.go\n",
			map[string]string{"__internal_a.json": killed(2, 0)}, 0,
			start + mod + "/internal/a ok efficacy=100.0\n",
			"unleash --workers 1 --timeout-coefficient 10 -o REPORTS/0.json ./internal/a\n"},
		{"exactly the floor", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.json": killed(9, 1)}, 0,
			start + mod + "/internal/a ok efficacy=90.0\n", ""},
		{"a surviving mutant, whatever efficacy gremlins writes", mhead + "M\tdockerfile/config-gen/internal/a/a_test.go\n",
			map[string]string{"__internal_a.json": killed(0, 2)}, 1,
			start + pkgFailed + mod + "/internal/a reason=below measured=0.0 lived=2 timed_out=0\n" + gate, ""},
		{"just under the floor", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.json": killed(8, 1)}, 1,
			start + pkgFailed + mod + "/internal/a reason=below measured=88.8 lived=1 timed_out=0\n" + gate, ""},
		{"one red package does not stop the next", mhead +
			"M\tdockerfile/config-gen/internal/a/a.go\nM\tdockerfile/config-gen/x.go\n",
			map[string]string{"___.json": killed(1, 2), "__internal_a.json": killed(3, 0)}, 1,
			start + pkgFailed + mod + " reason=below measured=33.3 lived=2 timed_out=0\n" +
				start + mod + "/internal/a ok efficacy=100.0\n" + gate,
			"unleash --workers 1 --timeout-coefficient 10 -o REPORTS/0.json ./.\n" +
				"unleash --workers 1 --timeout-coefficient 10 -o REPORTS/1.json ./internal/a\n"},
		{"gremlins exits non-zero", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.fail": "", "__internal_a.json": killed(1, 0)}, 1,
			pkgFailed + mod + "/internal/a reason=gremlins_failed\n" + gate, ""},
		{"no report written", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{}, 1, pkgFailed + mod + "/internal/a reason=report\n" + gate, ""},
		{"a package with no mutants passes as no-mutants", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.none": ""}, 0,
			"No results to report.\n" + mod + "/internal/a no-mutants\n", ""},
		{"a report it cannot read", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.json": "x"}, 1,
			start + pkgFailed + mod + "/internal/a reason=report\n" + gate, ""},
		{"no Go file", mhead + "none: no-go-change\n", map[string]string{}, 0, "mutation targets none\n", ""},
		// A package the head tree no longer holds is named as removed, by
		// its import path, before any package is judged (base#1467).
		{"a deleted package", mhead + "D\tdockerfile/config-gen/internal/gone/gone.go\n",
			map[string]string{}, 0, "removed " + mod + "/internal/gone\nmutation targets none\n", ""},
		// gremlins stops mid-line, as the base#1443 step log shows it did:
		// the verdict still starts its own line (base#1546).
		{"a verdict after gremlins text cut mid-line", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.partial": "", "__internal_a.json": killed(2, 0)}, 0,
			"Starting...\nGathering coverage... \n" + mod + "/internal/a ok efficacy=100.0\n", ""},
		// The package_failed event the runner reads (_CG_EVENT_RE, anchored
		// at line start) also starts its own line after a cut (base#1546).
		{"a package_failed event after gremlins text cut mid-line", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"__internal_a.partial": "", "__internal_a.fail": ""}, 1,
			"Starting...\nGathering coverage... \n" + pkgFailed + mod + "/internal/a reason=gremlins_failed\n" + gate, ""},
		{"a package move", mhead +
			"R100\tdockerfile/config-gen/internal/old/a.go\tdockerfile/config-gen/internal/a/a.go\n" +
			"R100\tdockerfile/config-gen/internal/old/a_test.go\tdockerfile/config-gen/internal/a/a_test.go\n",
			map[string]string{"__internal_a.json": killed(2, 0)}, 0,
			"removed " + mod + "/internal/old\n" + start + mod + "/internal/a ok efficacy=100.0\n",
			"unleash --workers 1 --timeout-coefficient 10 -o REPORTS/0.json ./internal/a\n"},
		{"a module file the mapping refuses", mhead + "A\tdockerfile/config-gen/notes.txt\n",
			map[string]string{}, 1,
			"cg_event config_gen_mutation_unmapped file=dockerfile/config-gen/notes.txt\n" + gate, ""},
		{"go list fails", mhead + "M\tdockerfile/config-gen/internal/a/a.go\n",
			map[string]string{"go": "#!/bin/sh\nexit 1\n"}, 1,
			"cg-gates: mutation: go list: exit status 1\n" + mutationFailed + " reason=unreadable\n", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			bin := fake(t, dir, c.files)
			reports := filepath.Join(dir, "reports")
			if err := os.Mkdir(reports, 0o755); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, "manifest"), []byte(c.manifest), 0o644); err != nil {
				t.Fatal(err)
			}
			var out, errOut bytes.Buffer
			got := run([]string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod,
				"--reports", reports}, &out, &errOut)
			if got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if out.Len() != 0 {
				t.Errorf("stdout %q, want none", out.String())
			}
			if errOut.String() != c.errOut {
				t.Errorf("stderr %q, want %q", errOut.String(), c.errOut)
			}
			if c.argv != "" {
				argv, _ := os.ReadFile(filepath.Join(bin, "argv"))
				if want := strings.ReplaceAll(c.argv, "REPORTS", reports); string(argv) != want {
					t.Errorf("gremlins argv %q, want %q", argv, want)
				}
			}
		})
	}
}

const aloneSource = `package a

func Pos(n int) bool {
	return n > 0
}

func Next(n int) int {
	n++
	return n
}
`

const aloneReport = `{"files":[{"file_name":"a.go","mutations":[` +
	`{"type":"CONDITIONALS_BOUNDARY","status":"TIMED OUT","line":4,"column":11},` +
	`{"type":"CONDITIONALS_NEGATION","status":"TIMED OUT","line":4,"column":11},` +
	`{"type":"INCREMENT_DECREMENT","status":"KILLED","line":8,"column":3}]}]}`

func atFloor(status string) string {
	return strings.Replace(killed(9, 1), "LIVED", status, 1)
}

const aloneGo = `#!/bin/sh
d="${0%/*}"
if [ "$1" = list ]; then
  printf '%s\n' '{"ImportPath":"` + mod + `"}' '{"ImportPath":"` + mod + `/internal/a"}'
  exit 0
fi
src=
while [ $# -gt 0 ]; do
  [ "$1" = -overlay ] && src="$(sed -n 's/.*:"\([^"]*\)".*/\1/p' "$2")"
  pkg="$1"
  shift
done
[ -n "$src" ] || { printf '%s\n' "$pkg" >>"$d/baseline"; exit "$(cat "$d/unmutated")"; }
printf '%s\n' "$pkg" >>"$d/tested"
op="$(sed -n 's/.*return n *\([<>=]*\) *0.*/\1/p' "$src")"
v="$(sed -n "s/^$op //p" "$d/verdicts")"
[ "$v" = hang ] && exec sleep 30
case "$v" in 1 | late) printf '%s\n' '{"Action":"fail","Package":"a","Test":"T"}' ;; esac
[ "$v" = late ] && exec sleep 30
exit "${v#silent }"
`

func TestMutationJudgesATimedOutMutantAlone(t *testing.T) {
	const pkg = mod + "/internal/a"
	nested := strings.Replace(aloneReport, "a.go", "sub/a.go", 1)
	cases := []struct {
		name, report, unmutated, verdicts string
		status                            int
		verdict, tested                   string
	}{
		{"killed alone", aloneReport, "0", ">= 1\n<= 1\n", 0,
			pkg + " ok efficacy=100.0\n", "./internal/a ./internal/a"},
		{"survives alone", aloneReport, "0", ">= 0\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=1 timed_out=1\n", "./internal/a"},
		{"hangs alone", aloneReport, "0", ">= hang\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", "./internal/a"},
		{"go neither passes nor fails the test", aloneReport, "0", ">= 2\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", "./internal/a"},
		{"go fails without running the test", aloneReport, "0", ">= silent 1\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", "./internal/a"},
		{"fails a test and then hangs alone", aloneReport, "0", ">= late\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", "./internal/a"},
		{"the unmutated package fails its own tests", aloneReport, "1", ">= 1\n<= 1\n", 1,
			pkgFailed + pkg + " reason=", ""},
		{"the source holds no such mutant", strings.Replace(aloneReport, "CONDITIONALS_BOUNDARY", "INVERT_LOGICAL", 1),
			"0", ">= 1\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", ""},
		{"the source cannot be read", strings.Replace(aloneReport, "a.go", "gone.go", 1), "0", ">= 1\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", ""},
		{"the mutated source cannot be written", aloneReport, "0", ">= 1\n<= 1\n", 1,
			pkgFailed + pkg + " reason=below measured=33.3 lived=0 timed_out=2\n", ""},
		{"the mutant's own package is tested", nested, "0", ">= 1\n<= 1\n", 0,
			pkg + " ok efficacy=100.0\n", "./internal/a/sub ./internal/a/sub"},
		{"nothing is judged alone at the floor", atFloor("TIMED OUT"), "0", "", 0,
			pkg + " ok efficacy=90.0\n", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			bin := fake(t, dir, map[string]string{"go": aloneGo, "__internal_a.json": c.report,
				"unmutated": c.unmutated, "verdicts": c.verdicts})
			module, reports := filepath.Join(dir, "module"), filepath.Join(dir, "reports")
			a := filepath.Join(module, "internal", "a")
			err := errors.Join(os.MkdirAll(filepath.Join(a, "sub"), 0o755), os.Mkdir(reports, 0o755),
				os.WriteFile(filepath.Join(a, "a.go"), []byte(aloneSource), 0o644),
				os.WriteFile(filepath.Join(a, "sub", "a.go"), []byte(aloneSource), 0o644),
				os.WriteFile(filepath.Join(dir, "manifest"), []byte(mhead+"M\tdockerfile/config-gen/internal/a/a.go\n"), 0o644))
			if err != nil {
				t.Fatal(err)
			}
			t.Chdir(module)
			args := []string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod, "--reports", reports}
			if strings.HasSuffix(c.name, "hangs alone") {
				args = append(args, "--alone-timeout", "2s")
			}
			if c.name == "the mutated source cannot be written" {
				if err := os.Mkdir(filepath.Join(reports, "alone.go"), 0o755); err != nil {
					t.Fatal(err)
				}
			}
			var out, errOut bytes.Buffer
			if got := run(args, &out, &errOut); got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if !strings.Contains(errOut.String(), c.verdict) {
				t.Errorf("stderr %q, want it to hold %q", errOut.String(), c.verdict)
			}
			tested, _ := os.ReadFile(filepath.Join(bin, "tested"))
			if got := strings.Join(strings.Fields(string(tested)), " "); got != c.tested {
				t.Errorf("go tested %q, want %q", got, c.tested)
			}
			baseline, _ := os.ReadFile(filepath.Join(bin, "baseline"))
			for _, p := range strings.Fields(c.tested) {
				if !slices.Contains(strings.Fields(string(baseline)), p) {
					t.Errorf("go tested %q unmutated, want %q among them", baseline, p)
				}
			}
			src, err := os.ReadFile(filepath.Join(a, "a.go"))
			if err != nil || string(src) != aloneSource {
				t.Errorf("the package source changed: %q, %v", src, err)
			}
		})
	}
}

const mainSource = `package main

func main() {}

func Pos(n int) bool {
	return n > 0
}
`

const resolvingGremlins = `#!/bin/sh
d="${0%/*}"
out= last=
for a; do
  [ "$last" = -o ] && out="$a"
  last="$a"
done
target="$(cd "$last" && pwd -P)"
module="$(cd "$d/../module" && pwd -P)"
rel="${target#"$module"/}"
name="$(sed -n 's/^package //p' "$target/main.go")"
pkg=` + mod + `
p="$rel"
while [ "$p" != . ]; do
  case "$p" in *"$name") pkg="` + mod + `/$p"; break ;; esac
  p="$(dirname "$p")"
done
rm -rf "$d/work"
cp -R "$module" "$d/work"
judge() {
  sed "s/n > 0/n $1 0/" "$target/main.go" >"$d/work/$rel/main.go"
  (cd "$d/work/$rel" && go test -timeout 12s -failfast "$pkg") >/dev/null 2>&1
  case $? in 1) echo KILLED ;; 2) echo 'NOT VIABLE' ;; *) echo LIVED ;; esac
}
printf '{"files":[{"file_name":"main.go","mutations":[%s,%s]}]}' \
  '{"type":"CONDITIONALS_BOUNDARY","status":"'"$(judge '>=')"'","line":6,"column":11}' \
  '{"type":"CONDITIONALS_NEGATION","status":"'"$(judge '<=')"'","line":6,"column":11}' >"$out"
`

const mainGo = `#!/bin/sh
d="${0%/*}"
if [ "$1" = list ]; then
  for f in "$d"/fails.*; do printf '{"ImportPath":"` + mod + `/cmd/%s","Name":"main"}\n' "${f##*.}"; done
  exit 0
fi
src= last=
for a; do
  [ "$last" = -overlay ] && src="$(sed -n 's/.*:"\([^"]*\)".*/\1/p' "$a")"
  last="$a"
done
root="$(pwd -P)"
while [ ! -e "$root/go.mod" ] && [ "$root" != / ]; do root="$(dirname "$root")"; done
case "$last" in
` + mod + `/*) at="$root${last#` + mod + `}" ;;
. | ./*) at="$(cd "$last" && pwd -P)" ;;
*) at= ;;
esac
name="${at##*/}"
if [ "$at" != "$root/cmd/$name" ] || [ ! -e "$d/fails.$name" ]; then
  printf '%s\n' '{"Action":"output","Output":"FAIL [setup failed]\n"}' '{"Action":"fail"}'
  exit 1
fi
op="$(sed -n 's/.*return n *\([<>=]*\) *0.*/\1/p' "${src:-$at/main.go}")"
grep -qxFe "$op" "$d/fails.$name" || exit 0
printf '{"Action":"fail","Package":"` + mod + `/cmd/%s","Test":"T"}\n' "$name"
exit 1
`

func mutateMain(t *testing.T, fails string) (int, string) {
	t.Helper()
	return mutateMains(t, map[string]string{"tool": fails})
}

func mutateMains(t *testing.T, fails map[string]string) (int, string) {
	t.Helper()
	dir := t.TempDir()
	bin := fake(t, dir, map[string]string{"go": mainGo})
	module, reports := filepath.Join(dir, "module"), filepath.Join(dir, "reports")
	manifest := mhead
	err := errors.Join(os.Mkdir(module, 0o755), os.Mkdir(reports, 0o755),
		os.WriteFile(filepath.Join(bin, "gremlins"), []byte(resolvingGremlins), 0o755),
		os.WriteFile(filepath.Join(module, "go.mod"), []byte("module "+mod+"\n\ngo 1.21\n"), 0o644))
	for _, name := range slices.Sorted(maps.Keys(fails)) {
		cmd := filepath.Join(module, "cmd", name)
		err = errors.Join(err, os.MkdirAll(cmd, 0o755),
			os.WriteFile(filepath.Join(cmd, "main.go"), []byte(mainSource), 0o644),
			os.WriteFile(filepath.Join(bin, "fails."+name), []byte(fails[name]), 0o644))
		manifest += "M\tdockerfile/config-gen/cmd/" + name + "/main.go\n"
	}
	err = errors.Join(err, os.WriteFile(filepath.Join(dir, "manifest"), []byte(manifest), 0o644))
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(module)
	var out, errOut bytes.Buffer
	status := run([]string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod, "--reports", reports}, &out, &errOut)
	return status, errOut.String()
}

func TestMutationJudgesAMainPackageByItsOwnTests(t *testing.T) {
	const pkg = mod + "/cmd/tool"
	cases := []struct {
		name, fails string
		status      int
		verdict     string
	}{
		{"tests that assert nothing", "", 1, pkgFailed + pkg + " reason=below measured=0.0 "},
		{"tests that catch one mutant of two", ">=\n", 1, pkgFailed + pkg + " reason=below measured=50.0 "},
		{"tests that catch every mutant", ">=\n<=\n", 0, pkg + " ok efficacy=100.0\n"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			status, errOut := mutateMain(t, c.fails)
			if status != c.status || !strings.Contains(errOut, c.verdict) {
				t.Errorf("status %d, stderr %q, want status %d and %q", status, errOut, c.status, c.verdict)
			}
		})
	}
}

func TestMutationJudgesEachMainPackageApart(t *testing.T) {
	const first, second = mod + "/cmd/first", mod + "/cmd/second"
	const all = ">=\n<=\n"
	cases := []struct {
		name, first, second string
		verdicts            []string
	}{
		{"the first asserts nothing", "", all,
			[]string{pkgFailed + first + " reason=below measured=0.0 ", second + " ok efficacy=100.0\n"}},
		{"the second asserts nothing", all, "",
			[]string{first + " ok efficacy=100.0\n", pkgFailed + second + " reason=below measured=0.0 "}},
		{"the first fails unmutated", ">\n" + all, all,
			[]string{pkgFailed + first + " reason=", second + " ok efficacy=100.0\n"}},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			status, errOut := mutateMains(t, map[string]string{"first": c.first, "second": c.second})
			if status != 1 {
				t.Errorf("status %d, want 1", status)
			}
			for _, v := range c.verdicts {
				if !strings.Contains(errOut, v) {
					t.Errorf("stderr %q, want it to hold %q", errOut, v)
				}
			}
		})
	}
}

func TestMutationRefusesAPackageThatFailsUnmutated(t *testing.T) {
	refused := func(t *testing.T, pkg string, status int, errOut string) {
		t.Helper()
		if status != 1 || !strings.Contains(errOut, pkgFailed+pkg+" reason=") || strings.Contains(errOut, pkg+" ok ") {
			t.Errorf("status %d, stderr %q, want status 1 and %s refused", status, errOut, pkg)
		}
	}
	t.Run("a main package", func(t *testing.T) {
		status, errOut := mutateMain(t, ">\n>=\n<=\n")
		refused(t, mod+"/cmd/tool", status, errOut)
	})
	t.Run("another package", func(t *testing.T) {
		dir := t.TempDir()
		fake(t, dir, map[string]string{"go": aloneGo, "__internal_a.json": killed(2, 0), "unmutated": "1", "verdicts": ""})
		if err := os.WriteFile(filepath.Join(dir, "manifest"), []byte(mhead+"M\tdockerfile/config-gen/internal/a/a.go\n"), 0o644); err != nil {
			t.Fatal(err)
		}
		var out, errOut bytes.Buffer
		status := run([]string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod, "--reports", dir}, &out, &errOut)
		refused(t, mod+"/internal/a", status, errOut.String())
	})
}

const toolchainSource = `package a

import "syscall"

var ready = 8 / (two() + 2)

func two() int { return 2 }

func Pos(n int) bool { return n > 0 }

func Word(s string) string { return s + "x" }

func Two(n int) bool { return n == 2 || n != 2 }

func Gone(n int) {
	if n > 5 {
		_ = syscall.Kill(syscall.Getpid(), syscall.SIGKILL)
	}
}

func Grow(n int) (kept [][]byte) {
	for n < 0 {
		_ = syscall.Setrlimit(syscall.RLIMIT_AS, &syscall.Rlimit{Cur: 1 << 32, Max: 1 << 32})
		kept = append(kept, make([]byte, 1<<28))
	}
	return kept
}
`

const toolchainTest = `package a

import "testing"

func TestAll(t *testing.T) {
	Gone(5)
	if !Pos(1) || Word("a") != "ax" || !Two(1) || ready != 2 || Grow(1) != nil {
		t.Fatal("wrong")
	}
}
`

const toolchainGo = `#!/bin/sh
d="${0%/*}"
PATH="${PATH#*:}"
mode="$(cat "$d/mode")"
case "$mode $*" in
*" list "*) printf '%s\n' '{"ImportPath":"` + mod + `/internal/a"}'; exit 0 ;;
"cache "*-overlay*) export GOCACHE=/proc/none ;;
"source "*-overlay*) rm "$d/../reports/alone.go" ;;
"overlay "*-overlay*) echo '{' >"$d/../reports/alone.json" ;;
"after "*-overlay*) : >"$d/spent" ;;
"after "*) [ -e "$d/spent" ] && exit 1 ;;
esac
exec go "$@"
`

func mutantAt(kind, line, op string) string {
	before, _, _ := strings.Cut(toolchainSource, line)
	at, _ := json.Marshal(map[string]any{"type": kind, "status": "TIMED OUT",
		"line": strings.Count(before, "\n") + 1, "column": strings.Index(line, op) + 1})
	return `{"files":[{"file_name":"a.go","mutations":[` + string(at) + `]}]}`
}

func TestMutationJudgesAloneWithTheGoToolchain(t *testing.T) {
	negated := mutantAt("CONDITIONALS_NEGATION", "func Pos(n int) bool { return n > 0 }", ">")
	const passed, refused = "/internal/a ok efficacy=100.0\n", "/internal/a reason=below measured=0.0 lived=0 timed_out=1\n"
	cases := []struct{ name, mode, report, verdict string }{
		{"the test fails", "", negated, passed},
		{"the package panics before its tests", "", mutantAt("ARITHMETIC_BASE", "var ready = 8 / (two() + 2)", "+"), passed},
		{"the mutant does not compile", "", mutantAt("ARITHMETIC_BASE", `func Word(s string) string { return s + "x" }`, "+"), passed},
		{"vet refuses the mutant", "", mutantAt("CONDITIONALS_NEGATION", "func Two(n int) bool { return n == 2 || n != 2 }", "=="), passed},
		{"the test is killed by a signal", "", mutantAt("CONDITIONALS_BOUNDARY", "	if n > 5 {", ">"), refused},
		{"the test runs out of memory", "", mutantAt("CONDITIONALS_NEGATION", "	for n < 0 {", "<"), refused},
		{"the build cache is unusable", "cache", negated, refused},
		{"the mutated source is gone", "source", negated, refused},
		{"the overlay is unreadable", "overlay", negated, refused},
		{"the unmutated package no longer passes afterwards", "after", negated, refused},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			fake(t, dir, map[string]string{"go": toolchainGo, "__internal_a.json": c.report, "mode": c.mode + "\n"})
			module, reports := filepath.Join(dir, "module"), filepath.Join(dir, "reports")
			a := filepath.Join(module, "internal", "a")
			err := errors.Join(os.MkdirAll(a, 0o755), os.Mkdir(reports, 0o755),
				os.WriteFile(filepath.Join(module, "go.mod"), []byte("module "+mod+"\n\ngo 1.21\n"), 0o644),
				os.WriteFile(filepath.Join(a, "a.go"), []byte(toolchainSource), 0o644),
				os.WriteFile(filepath.Join(a, "a_test.go"), []byte(toolchainTest), 0o644),
				os.WriteFile(filepath.Join(dir, "manifest"), []byte(mhead+"M\tdockerfile/config-gen/internal/a/a.go\n"), 0o644))
			if err != nil {
				t.Fatal(err)
			}
			t.Chdir(module)
			var out, errOut bytes.Buffer
			run([]string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod, "--reports", reports}, &out, &errOut)
			if !strings.Contains(errOut.String(), mod+c.verdict) {
				t.Errorf("stderr %q, want it to hold %q", errOut.String(), mod+c.verdict)
			}
		})
	}
}

func TestMutationMeasuresTheBaselineUncached(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("GOFLAGS", "-ldflags=-X=a.b=c")
	bin := fake(t, dir, map[string]string{"__internal_a.json": killed(2, 0)})
	if err := os.WriteFile(filepath.Join(dir, "manifest"), []byte(mhead+"M\tdockerfile/config-gen/internal/a/a.go\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	var out, errOut bytes.Buffer
	if got := run([]string{"mutation", "--manifest", filepath.Join(dir, "manifest"), "--module", mod,
		"--reports", dir}, &out, &errOut); got != 0 {
		t.Fatalf("status %d, want 0; stderr %q", got, errOut.String())
	}
	got, _ := os.ReadFile(filepath.Join(bin, "goflags"))
	if want := "-ldflags=-X=a.b=c -count=1\n"; string(got) != want {
		t.Errorf("gremlins ran with GOFLAGS %q, want %q", got, want)
	}
}

func TestMutationRefusesBeforeGremlins(t *testing.T) {
	dir := t.TempDir()
	cases := []struct {
		name   string
		args   []string
		status int
	}{
		{"no manifest", []string{"mutation", "--manifest", filepath.Join(dir, "absent"), "--module", mod, "--reports", dir}, 1},
		{"a flag left out", []string{"mutation", "--manifest", "m", "--module", mod}, 2},
		{"no module", []string{"mutation", "--manifest", "m", "--module", "", "--reports", dir}, 2},
		{"no manifest flag value", []string{"mutation", "--manifest", "", "--module", mod, "--reports", dir}, 2},
		{"an unknown flag", []string{"mutation", "--x"}, 2},
		{"an extra argument", []string{"mutation", "--manifest", "m", "--module", mod, "--reports", dir, "x"}, 2},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var out, errOut bytes.Buffer
			if got := run(c.args, &out, &errOut); got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if out.Len() != 0 {
				t.Errorf("stdout %q, want none", out.String())
			}
			if c.status == 1 && !bytes.Contains(errOut.Bytes(), []byte("config_gen_gate_mutation_failed reason=unreadable")) {
				t.Errorf("stderr %q names no mutation gate refusal", errOut.String())
			}
		})
	}
}

// cg-gates sensitivity (base#1467), with a fake go first on PATH. `go list`
// prints fake/list.json. `go test` logs its argv to fake/argv; with
// CG_TESTCORPUS_TRACE set (the traced baseline) it fails when
// fake/<n>.basefail exists and else appends fake/<n>.trace to the trace
// file, <n> being the package argument with . and / as _; without it (a
// flipped run) it fails only when the root-relative file fake/<n>.reads
// names differs in the root it was linked with from the same file under
// fake/orig's root, so a package with no .reads file passes whatever byte
// is flipped. fake/<n>.basehook runs (sh) in the traced baseline and
// fake/<n>.fliphook in each flipped run, before the rest.
const fakeSensitivityGo = `#!/bin/sh
d="${0%/*}"
if [ "$1" = list ]; then exec cat "$d/list.json"; fi
printf '%s\n' "$*" >>"$d/argv"
for a; do
  case "$a" in -ldflags=*) r="${a#*.root=}" ;; esac
  p="$a"
done
n="$(printf '%s' "$p" | tr ./ __)"
if [ -n "${CG_TESTCORPUS_TRACE:-}" ]; then
  [ -e "$d/$n.basefail" ] && exit 1
  [ -e "$d/$n.basehook" ] && sh "$d/$n.basehook"
  [ -e "$d/$n.trace" ] && cat "$d/$n.trace" >>"$CG_TESTCORPUS_TRACE"
  exit 0
fi
[ -e "$d/$n.fliphook" ] && sh "$d/$n.fliphook"
[ -e "$d/$n.reads" ] || exit 0
f="$(cat "$d/$n.reads")"
cmp -s "$r/$f" "$(cat "$d/orig")/$f" && exit 0
exit 1
`

// importers is a go list of three test binaries that depend on
// testcorpus (internal/a, internal/w, internal/testcorpus) and one that
// does not (internal/x).
const importers = `{"ImportPath":"` + mod + `/internal/testcorpus"}
{"ImportPath":"` + mod + `/internal/testcorpus.test","Deps":["` + mod + `/internal/testcorpus [` + mod + `/internal/testcorpus.test]"]}
{"ImportPath":"` + mod + `/internal/a.test","Deps":["` + mod + `/internal/testcorpus"]}
{"ImportPath":"` + mod + `/internal/w.test","Deps":["` + mod + `/internal/testcorpus"]}
{"ImportPath":"` + mod + `/internal/x.test","Deps":["fmt"]}
`

const globSrc = "package testcorpus\n\nfunc Glob() {}\n"

// sensTree writes files (paths relative to a new directory, every ROOT in
// a body replaced by that directory's root/) and the fake go, puts the
// fake first on PATH, makes mod/ the working directory, and returns the
// directory.
func sensTree(t *testing.T, files map[string]string) string {
	t.Helper()
	dir := t.TempDir()
	files["fake/go"] = fakeSensitivityGo
	files["fake/orig"] = filepath.Join(dir, "root")
	if err := os.MkdirAll(filepath.Join(dir, "work"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(dir, "mod"), 0o755); err != nil {
		t.Fatal(err)
	}
	for name, body := range files {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(strings.ReplaceAll(body, "ROOT", filepath.Join(dir, "root"))), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", filepath.Join(dir, "fake")+string(os.PathListSeparator)+os.Getenv("PATH"))
	t.Chdir(filepath.Join(dir, "mod"))
	return dir
}

// treeBytes returns every regular file under dir, by its path relative to
// dir, with its bytes.
func treeBytes(t *testing.T, dir string) map[string]string {
	t.Helper()
	out := map[string]string{}
	err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return err
		}
		b, err := os.ReadFile(p)
		rel, _ := filepath.Rel(dir, p)
		out[rel] = string(b)
		return err
	})
	if err != nil {
		t.Fatal(err)
	}
	return out
}

func sensArgs(dir string) []string {
	return []string{"sensitivity", "--module", mod, "--root", filepath.Join(dir, "root"),
		"--work", filepath.Join(dir, "work")}
}

// corpus is a root with two goldens and a corpus file, the testcorpus
// source and the go list above; extra adds the per-package fake files and
// replaces any of these, a "-" body leaving that file out.
func corpus(extra map[string]string) map[string]string {
	files := map[string]string{}
	files["root/golden/s1/a.golden"] = "a golden\n"
	files["root/golden/s1/b.golden"] = "b golden\n"
	files["root/corpus/s1/seed.toml"] = "x = 1\n"
	files["mod/internal/testcorpus/testcorpus.go"] = globSrc
	files["fake/list.json"] = importers
	for k, v := range extra {
		files[k] = v
		if v == "-" {
			delete(files, k)
		}
	}
	return files
}

// aGoldenDir is a fake hook that turns the flipped copy's a.golden into a
// directory, so a write to it fails.
const aGoldenDir = "rm -f ROOT/../work/corpus/golden/s1/a.golden && mkdir ROOT/../work/corpus/golden/s1/a.golden\n"

func TestSensitivity(t *testing.T) {
	const weak = "cg_event config_gen_corpus_sensitivity_weak pkg=" + mod
	const invalid = "cg_event config_gen_corpus_sensitivity_invalid reason=glob_not_found\n"
	strongA := map[string]string{"fake/__internal_a.trace": "ROOT/golden/s1/a.golden\n", "fake/__internal_a.reads": "golden/s1/a.golden"}
	with := func(base map[string]string, kv ...string) map[string]string {
		out := map[string]string{}
		for k, v := range base {
			out[k] = v
		}
		for i := 0; i+1 < len(kv); i += 2 {
			out[kv[i]] = kv[i+1]
		}
		return out
	}
	cases := []struct {
		name   string
		extra  map[string]string
		status int
		out    string
	}{
		{"a consumer that reads its golden, and a golden nobody is handed", strongA, 0,
			"golden=golden/s1/b.golden consumers none\n"},
		{"a consumer handed a golden it never reads", with(strongA, "fake/__internal_w.trace", "ROOT/golden/s1/a.golden\n"), 1,
			weak + "/internal/w file=golden/s1/a.golden\n" + "golden=golden/s1/b.golden consumers none\n"},
		{"each golden is flipped alone and put back before the next",
			with(strongA, "fake/__internal_w.trace", "ROOT/golden/s1/b.golden\nROOT/golden/s1/a.golden\n",
				"fake/__internal_w.reads", "golden/s1/a.golden"), 1,
			weak + "/internal/w file=golden/s1/b.golden\n"},
		// An empty golden is given one byte, so the consumer that reads it
		// fails and one that never does is weak; it is emptied again before
		// the next golden, or w, which reads only the empty a.golden, would
		// fail on b.golden's flip too (base#1469).
		{"an empty golden a consumer reads", with(strongA, "root/golden/s1/a.golden", ""), 0,
			"golden=golden/s1/b.golden consumers none\n"},
		{"an empty golden a consumer never reads", with(strongA, "root/golden/s1/a.golden", "",
			"fake/__internal_w.trace", "ROOT/golden/s1/a.golden\n"), 1,
			weak + "/internal/w file=golden/s1/a.golden\n" + "golden=golden/s1/b.golden consumers none\n"},
		{"an empty golden is emptied again before the next",
			with(strongA, "root/golden/s1/a.golden", "", "fake/__internal_w.trace", "ROOT/golden/s1/b.golden\nROOT/golden/s1/a.golden\n",
				"fake/__internal_w.reads", "golden/s1/a.golden"), 1,
			weak + "/internal/w file=golden/s1/b.golden\n"},
		{"a baseline that fails", with(strongA, "fake/__internal_a.basefail", ""), 1,
			mod + "/internal/a failed reason=baseline_failed\n"},
		// A golden the gate cannot write -- here the copy's a.golden made a
		// directory -- fails the gate at once: a consumer run on a golden
		// half-written, or never put back, says nothing about its
		// sensitivity to the golden flipped next (base#1469 review round 2).
		{"a golden the perturbing write cannot replace",
			with(strongA, "fake/__internal_a.basehook", aGoldenDir), 1, ""},
		{"a golden the restoring write cannot put back",
			with(strongA, "fake/__internal_a.fliphook", aGoldenDir,
				"fake/__internal_w.trace", "ROOT/golden/s1/b.golden\n"), 1, ""},
		{"a testcorpus with no top-level Glob", map[string]string{"mod/internal/testcorpus/testcorpus.go": "package testcorpus\n"}, 1,
			invalid},
		{"Glob only as a method", map[string]string{"mod/internal/testcorpus/testcorpus.go": "package testcorpus\n\ntype X int\n\nfunc (x X) Glob() {}\n"}, 1,
			invalid},
		// The one variant every caller still compiles against: Glob is
		// there, but as a var, so no func Glob can be traced (base#1467).
		{"var Glob = glob", map[string]string{"mod/internal/testcorpus/testcorpus.go": "package testcorpus\n\nvar Glob = glob\n\nfunc glob() {}\n"}, 1,
			invalid},
		{"unparseable testcorpus.go", map[string]string{"mod/internal/testcorpus/testcorpus.go": "package testcorpus\n\nfunc Glob( {\n"}, 1,
			invalid},
		{"go list fails", map[string]string{"fake/list.json": "-"}, 1, ""},
		{"go list prints what it cannot decode", map[string]string{"fake/list.json": "x"}, 1, ""},
		{"no testcorpus source", map[string]string{"mod/internal/testcorpus/testcorpus.go": "-"}, 1, ""},
		{"no corpus root", map[string]string{"root/golden/s1/a.golden": "-", "root/golden/s1/b.golden": "-", "root/corpus/s1/seed.toml": "-"}, 1, ""},
		{"a corpus root with no golden directory",
			map[string]string{"root/golden/s1/a.golden": "-", "root/golden/s1/b.golden": "-"}, 1, ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			dir := sensTree(t, corpus(c.extra))
			before := treeBytes(t, filepath.Join(dir, "mod"))
			var out, errOut bytes.Buffer
			if got := run(sensArgs(dir), &out, &errOut); got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if c.status == 1 {
				if after := treeBytes(t, filepath.Join(dir, "mod")); !maps.Equal(after, before) {
					t.Errorf("the module tree changed: %q, was %q", after, before)
				}
				if _, err := os.Lstat(filepath.Join(dir, "mod", "internal", "testcorpus", "zz_cgtrace.go")); !os.IsNotExist(err) {
					t.Errorf("zz_cgtrace.go was left in the module: %v", err)
				}
			}
			if out.String() != c.out {
				t.Errorf("stdout %q, want %q", out.String(), c.out)
			}
			if gate := bytes.Contains(errOut.Bytes(), []byte("config_gen_gate_corpus_sensitivity_failed")); gate != (c.status == 1) {
				t.Errorf("stderr %q: gate id present %v, want %v", errOut.String(), gate, c.status == 1)
			}
			reason := "unreadable"
			if strings.Contains(c.name, "cannot replace") || strings.Contains(c.name, "cannot put back") {
				reason = "unwritable"
			}
			if c.status == 1 && c.out == "" && !bytes.Contains(errOut.Bytes(), []byte("_failed reason="+reason+"\n")) {
				t.Errorf("stderr %q names no %s refusal", errOut.String(), reason)
			}
		})
	}
}

// realModule is a module the real go toolchain builds: an
// internal/testcorpus whose Glob resolves a pattern under its root through
// a helper, beside a method also named Glob; a strong consumer whose test
// compares a.golden's bytes; a weak one whose test only asserts Glob
// returned a.golden; and bweak, whose test only asserts Glob returned
// b.golden. c.golden is handed to no package.
var realModule = map[string]string{
	"go.mod": "module example.com/m\n\ngo 1.21\n",
	"internal/testcorpus/testcorpus.go": `// Package testcorpus resolves corpus paths.
package testcorpus

import (
	"path/filepath"
	"testing"
)

var root string

// Dir is a corpus directory.
type Dir string

// Glob is a method of the same name, which the gate must leave alone.
func (d Dir) Glob() string { return string(d) }

// Glob returns the corpus paths pattern matches.
func Glob(t testing.TB, pattern string) []string {
	t.Helper()
	return resolve(t, Dir(root), pattern)
}

func resolve(t testing.TB, d Dir, pattern string) []string {
	got, err := filepath.Glob(filepath.Join(d.Glob(), pattern))
	if err != nil {
		t.Fatal(err)
	}
	return got
}
`,
	"internal/strong/strong_test.go": `package strong

import (
	"os"
	"testing"

	"example.com/m/internal/testcorpus"
)

func TestA(t *testing.T) {
	for _, p := range testcorpus.Glob(t, "golden/s1/a.golden") {
		b, err := os.ReadFile(p)
		if err != nil || string(b) != "a golden\n" {
			t.Fatalf("%s = %q, %v", p, b, err)
		}
	}
}
`,
	"internal/weak/weak_test.go": `package weak

import (
	"testing"

	"example.com/m/internal/testcorpus"
)

func TestA(t *testing.T) {
	if got := testcorpus.Glob(t, "golden/s1/a.golden"); len(got) != 1 {
		t.Fatalf("Glob = %q", got)
	}
}
`,
	"internal/bweak/bweak_test.go": `package bweak

import (
	"testing"

	"example.com/m/internal/testcorpus"
)

func TestB(t *testing.T) {
	if got := testcorpus.Glob(t, "golden/s1/b.golden"); len(got) != 1 {
		t.Fatalf("Glob = %q", got)
	}
}
`,
	"root/golden/s1/a.golden": "a golden\n",
	"root/golden/s1/b.golden": "b golden\n",
	"root/golden/s1/c.golden": "c golden\n",
}

// The gate, run with the real go toolchain on realModule, finds each
// golden's consumers through the traced Glob, flips each golden for them,
// and reports exactly the consumers that still pass, each against the
// golden its own tests were handed: weak for a.golden, bweak for b.golden,
// and neither strong nor any package for c.golden, which is handed to
// nobody. This is the gate's whole contract with traceOverlay
// and traceSource: an overlay whose traced Glob did not reach
// the renamed one, did not compile beside the method, or recorded nothing
// would leave every golden with no consumer; one that attributed every
// golden to every importer would also name bweak for a.golden, strong
// and weak for b.golden, and all three for c.golden (base#1467). The corpus root and the
// module's own testcorpus source are left as they were.
func TestSensitivityWithTheGoToolchain(t *testing.T) {
	if _, err := exec.LookPath("go"); err != nil {
		t.Fatalf("this test runs the go toolchain: %v", err)
	}
	dir := t.TempDir()
	for name, body := range realModule {
		p := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	work := filepath.Join(dir, "work")
	if err := os.Mkdir(work, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Chdir(dir)
	var out, errOut bytes.Buffer
	got := run([]string{"sensitivity", "--module", "example.com/m", "--root", filepath.Join(dir, "root"),
		"--work", work}, &out, &errOut)
	if got != 1 {
		t.Fatalf("status %d, want 1; stderr %q", got, errOut.String())
	}
	want := "cg_event config_gen_corpus_sensitivity_weak pkg=example.com/m/internal/weak file=golden/s1/a.golden\n" +
		"cg_event config_gen_corpus_sensitivity_weak pkg=example.com/m/internal/bweak file=golden/s1/b.golden\n" +
		"golden=golden/s1/c.golden consumers none\n"
	if out.String() != want {
		t.Errorf("stdout %q, want %q", out.String(), want)
	}
	if !strings.HasSuffix(errOut.String(), "config_gen_gate_corpus_sensitivity_failed\n") {
		t.Errorf("stderr does not end with the gate id: %q", errOut.String())
	}
	for _, name := range []string{"root/golden/s1/a.golden", "root/golden/s1/b.golden", "root/golden/s1/c.golden",
		"internal/testcorpus/testcorpus.go"} {
		if b, _ := os.ReadFile(filepath.Join(dir, name)); string(b) != realModule[name] {
			t.Errorf("%s = %q after the gate, want it as it was", name, b)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "internal", "testcorpus", "zz_cgtrace.go")); !os.IsNotExist(err) {
		t.Errorf("the traced Glob was written into the module: %v", err)
	}
}

func TestSensitivityUsage(t *testing.T) {
	for _, args := range [][]string{
		{"sensitivity"},
		{"sensitivity", "--module", mod, "--root", "r"},
		{"sensitivity", "--module", "", "--root", "r", "--work", "w"},
		{"sensitivity", "--x"},
		{"sensitivity", "--module", mod, "--root", "r", "--work", "w", "x"},
	} {
		var out, errOut bytes.Buffer
		if got := run(args, &out, &errOut); got != exitUsage {
			t.Errorf("%q: status %d, want %d", args, got, exitUsage)
		}
		if out.Len() != 0 {
			t.Errorf("%q: stdout %q, want none", args, out.String())
		}
	}
}

// cg-gates ignored (base#1467): 0 and no output when the context holds no
// file ignored.sha256 lists; 1 with one cg_event line per listed file it
// holds on stdout and the gate id on stderr; 1 on a list it cannot read;
// 2 on usage.
func TestIgnored(t *testing.T) {
	const sha = "\t0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n"
	dir := t.TempDir()
	ctx := filepath.Join(dir, "ctx")
	if err := os.MkdirAll(filepath.Join(ctx, "cmd", "x"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(ctx, "cmd", "x", "zz.go"), []byte("package x\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	held := filepath.Join(dir, "held")
	gone := filepath.Join(dir, "gone")
	for name, body := range map[string]string{
		held: "dockerfile/config-gen/gone.go" + sha + "dockerfile/config-gen/cmd/x/zz.go" + sha,
		gone: "dockerfile/config-gen/gone.go" + sha,
	} {
		if err := os.WriteFile(name, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	cases := []struct {
		name        string
		args        []string
		status      int
		out, errOut string
	}{
		{"a listed file in the context", []string{"ignored", "--list", held, "--context", ctx}, 1,
			"cg_event config_gen_mutation_ignored_input file=dockerfile/config-gen/cmd/x/zz.go\n",
			"config_gen_gate_ignored_failed\n"},
		{"no listed file in the context", []string{"ignored", "--list", gone, "--context", ctx}, 0, "", ""},
		{"an unreadable list", []string{"ignored", "--list", filepath.Join(dir, "absent"), "--context", ctx}, 1, "", ""},
		{"a flag left out", []string{"ignored", "--list", held}, 2, "", ""},
		{"an empty list flag", []string{"ignored", "--list", "", "--context", ctx}, 2, "", ""},
		{"an unknown flag", []string{"ignored", "--x"}, 2, "", ""},
		{"an extra argument", []string{"ignored", "--list", held, "--context", ctx, "x"}, 2, "", ""},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			var out, errOut bytes.Buffer
			if got := run(c.args, &out, &errOut); got != c.status {
				t.Fatalf("status %d, want %d; stderr %q", got, c.status, errOut.String())
			}
			if out.String() != c.out {
				t.Errorf("stdout %q, want %q", out.String(), c.out)
			}
			switch {
			case c.status == 0 && errOut.Len() != 0:
				t.Errorf("stderr %q, want none", errOut.String())
			case c.status == 1 && c.errOut != "" && errOut.String() != c.errOut:
				t.Errorf("stderr %q, want %q", errOut.String(), c.errOut)
			case c.status == 1 && c.errOut == "" &&
				!strings.Contains(errOut.String(), "config_gen_gate_ignored_failed reason=unreadable"):
				t.Errorf("stderr %q names no ignored gate refusal", errOut.String())
			}
		})
	}
}
