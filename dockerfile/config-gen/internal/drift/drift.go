package drift

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"

	"github.com/ycpss91255-lab/base/dockerfile/config-gen/internal/tables"
)

type Values struct {
	ConfHash, DockerfileHash, GUI, GPU, UID string
}

func ReadStored(env string) Values {
	if strings.Contains(env, "\x00") {
		return Values{}
	}
	return Values{
		ConfHash:       storedValue(env, "SETUP_CONF_HASH"),
		DockerfileHash: storedValue(env, "SETUP_DOCKERFILE_HASH"),
		GUI:            storedValue(env, "SETUP_GUI_DETECTED"),
		GPU:            storedValue(env, "GPU_ENABLED"),
		UID:            storedValue(env, "USER_UID"),
	}
}

func storedValue(env, key string) string {
	var values []string
	for _, line := range strings.Split(env, "\n") {
		if value, ok := strings.CutPrefix(line, key+"="); ok && value != "" {
			values = append(values, value)
		}
	}
	return strings.Join(values, "\n")
}

func (v Values) Records() string {
	return "SETUP_CONF_HASH=" + v.ConfHash +
		"\x00SETUP_DOCKERFILE_HASH=" + v.DockerfileHash +
		"\x00SETUP_GUI_DETECTED=" + v.GUI +
		"\x00GPU_ENABLED=" + v.GPU +
		"\x00USER_UID=" + v.UID + "\x00"
}

func ConfHash(layers [][]byte) string {
	h := sha256.New()
	for _, layer := range layers {
		h.Write(layer)
	}
	return hex.EncodeToString(h.Sum(nil))
}

func Compare(stored, now Values) []string {
	var details []string
	if differs(stored.ConfHash, now.ConfHash) {
		details = append(details, "setup.toml modified since last setup")
	}
	if differs(stored.DockerfileHash, now.DockerfileHash) {
		details = append(details, "Dockerfile stage list changed since last setup (added/removed FROM ... AS <stage>)")
	}
	if differs(stored.GPU, now.GPU) {
		details = append(details, "GPU detection changed: "+stored.GPU+" → "+now.GPU)
	}
	if differs(stored.GUI, now.GUI) {
		details = append(details, "GUI detection changed: "+stored.GUI+" → "+now.GUI)
	}
	if differs(stored.UID, now.UID) {
		details = append(details, "USER_UID changed: "+stored.UID+" → "+now.UID)
	}
	return details
}

func differs(stored, now string) bool {
	return stored != "" && stored != now
}

type Notice struct {
	Event, Text string
}

func RepoConfNotice(src []byte, present bool) (Notice, error) {
	if !present {
		return Notice{
			Event: "conf_no_repo_conf",
			Text:  "no per-repo setup.toml — using template defaults for all sections",
		}, nil
	}
	list, err := tables.Emit(src)
	if err != nil || len(list) > 0 {
		return Notice{}, err
	}
	return Notice{
		Event: "conf_empty_repo_conf",
		Text:  "per-repo setup.toml has no section overrides — using template defaults for all sections",
	}, nil
}
