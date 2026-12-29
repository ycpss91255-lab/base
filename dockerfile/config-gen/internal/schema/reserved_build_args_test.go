package schema

import (
	"errors"
	"testing"
)

func TestValidateReservedBuildArgs(t *testing.T) {
	refused := []string{
		"USER_NAME=alice",
		"USER_NAME=",
		"USER_GROUP=devs",
		"USER_GROUP=domain admins",
		"USER_GROUP=",
		"USER_UID=1000",
		"USER_UID=",
		"USER_GID=1000",
		"USER_GID=",
	}
	for _, text := range refused {
		t.Run("refuse/"+text, func(t *testing.T) {
			err := Validate("build", "arg_1", text)
			var ve *ValueError
			if !errors.As(err, &ve) {
				t.Fatalf("Validate(build, arg_1, %q) = %v, want *ValueError", text, err)
			}
		})
	}

	accepted := []string{
		"TARGETARCH=arm64",
		"APT_MIRROR_UBUNTU=mirror.example.org",
		"APT_MIRROR_DEBIAN=deb.example.org",
		"TZ=Asia/Tokyo",
		"PYTHON_VERSION=3.12",
		"MY_USER_GROUP=devs",
		"USER_NAME_EXTRA=x",
	}
	for _, text := range accepted {
		t.Run("accept/"+text, func(t *testing.T) {
			if err := Validate("build", "arg_1", text); err != nil {
				t.Fatalf("Validate(build, arg_1, %q) = %v, want nil", text, err)
			}
		})
	}
}

func TestDecodeReservedBuildArgs(t *testing.T) {
	refused := []struct {
		name string
		src  string
	}{
		{"USER_NAME value", "[[build.args]]\nkey = \"USER_NAME\"\nvalue = \"alice\"\n"},
		{"USER_NAME empty", "[[build.args]]\nkey = \"USER_NAME\"\nvalue = \"\"\n"},
		{"USER_GROUP spaces", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"domain admins\"\n"},
		{"USER_GROUP valid", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"staff\"\n"},
		{"USER_GROUP empty", "[[build.args]]\nkey = \"USER_GROUP\"\nvalue = \"\"\n"},
		{"USER_UID value", "[[build.args]]\nkey = \"USER_UID\"\nvalue = \"1000\"\n"},
		{"USER_UID empty", "[[build.args]]\nkey = \"USER_UID\"\nvalue = \"\"\n"},
		{"USER_GID value", "[[build.args]]\nkey = \"USER_GID\"\nvalue = \"1000\"\n"},
		{"USER_GID empty", "[[build.args]]\nkey = \"USER_GID\"\nvalue = \"\"\n"},
	}
	for _, tc := range refused {
		t.Run("refuse/"+tc.name, func(t *testing.T) {
			_, refusals := decodeNoPanic(t, []byte(tc.src))
			if len(refusals) == 0 {
				t.Fatalf("Decode(%q) accepted, want refusal", tc.src)
			}
		})
	}

	accepted := []struct {
		name string
		src  string
	}{
		{"TARGETARCH with target_arch", "[build]\ntarget_arch = \"arm64\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"amd64\"\n"},
		{"TARGETARCH alone", "[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"arm64\"\n"},
		{"TARGETARCH with empty target_arch", "[build]\ntarget_arch = \"\"\n\n[[build.args]]\nkey = \"TARGETARCH\"\nvalue = \"arm64\"\n"},
		{"APT_MIRROR_UBUNTU", "[[build.args]]\nkey = \"APT_MIRROR_UBUNTU\"\nvalue = \"mirror.example.org\"\n"},
		{"APT_MIRROR_DEBIAN", "[[build.args]]\nkey = \"APT_MIRROR_DEBIAN\"\nvalue = \"deb.example.org\"\n"},
		{"TZ", "[[build.args]]\nkey = \"TZ\"\nvalue = \"Asia/Tokyo\"\n"},
		{"custom", "[[build.args]]\nkey = \"PYTHON_VERSION\"\nvalue = \"3.12\"\n"},
		{"similar name", "[[build.args]]\nkey = \"MY_USER_GROUP\"\nvalue = \"custom\"\n"},
	}
	for _, tc := range accepted {
		t.Run("accept/"+tc.name, func(t *testing.T) {
			_, refusals := decodeNoPanic(t, []byte(tc.src))
			if len(refusals) != 0 {
				t.Fatalf("Decode(%q) refusals = %+v, want none", tc.src, refusals)
			}
		})
	}
}

func TestDecodeReservedBuildArgsKeyWithEquals(t *testing.T) {
	for _, arg := range []string{"USER_NAME", "USER_GROUP", "USER_UID", "USER_GID"} {
		t.Run(arg+"/with_value", func(t *testing.T) {
			src := "[[build.args]]\nkey = \"" + arg + "=x\"\nvalue = \"y\"\n"
			if _, refusals := decodeNoPanic(t, []byte(src)); len(refusals) == 0 {
				t.Fatalf("Decode(%q) accepted, want refusal", src)
			}
		})
		t.Run(arg+"/without_value", func(t *testing.T) {
			src := "[[build.args]]\nkey = \"" + arg + "=x\"\n"
			if _, refusals := decodeNoPanic(t, []byte(src)); len(refusals) == 0 {
				t.Fatalf("Decode(%q) accepted, want refusal", src)
			}
		})
	}
}
