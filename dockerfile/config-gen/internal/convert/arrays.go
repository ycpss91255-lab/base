package convert

import (
	"strconv"
	"strings"
)

func Arrays(section string, in []Entry) (string, error) {
	values := map[string]map[int]string{}
	for _, e := range in {
		path, index, ok := Slot(section, e.Key)
		if !ok || e.Value == "" {
			continue
		}
		n, err := strconv.Atoi(index)
		if err != nil || n < 1 || strconv.Itoa(n) != index {
			return "", &IndexError{Key: section + "." + e.Key}
		}
		if values[path] == nil {
			values[path] = map[int]string{}
		}
		values[path][n] = e.Value
	}
	var out strings.Builder
	for _, f := range slotFamilies[section] {
		out.WriteString(Blocks(f.path, values[f.path]))
	}
	return out.String(), nil
}
