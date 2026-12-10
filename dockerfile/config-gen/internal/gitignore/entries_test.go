package gitignore

import "testing"

func TestRetiredIsEmpty(t *testing.T) {
	if got := Retired(); len(got) != 0 {
		t.Errorf("Retired() = %q, want none, as the shell's _retired_gitignore_entries", got)
	}
}
