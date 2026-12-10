package drift

import (
	"crypto/sha256"
	"encoding/hex"
	"strings"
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
