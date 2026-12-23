package main

import "testing"

func TestCheckWrapperTranscriptDir(t *testing.T) {
	cases := []struct {
		name   string
		src    string
		status int
		want   [][]string
	}{
		{"absolute path", "[logging]\nwrapper_transcript_dir = \"/tmp/logs\"\n", 0, nil},
		{"tilde path", "[logging]\nwrapper_transcript_dir = \"~/logs\"\n", 0, nil},
		{"relative path with spaces", "[logging]\nwrapper_transcript_dir = \"../shared logs\"\n", 0, nil},
		{"empty string", "[logging]\nwrapper_transcript_dir = \"\"\n", 0, nil},
		{"int type refused", "[logging]\nwrapper_transcript_dir = 123\n", 1,
			[][]string{{"conf_value_type_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"bool type refused", "[logging]\nwrapper_transcript_dir = true\n", 1,
			[][]string{{"conf_value_type_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"float type refused", "[logging]\nwrapper_transcript_dir = 1.5\n", 1,
			[][]string{{"conf_value_type_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"date type refused", "[logging]\nwrapper_transcript_dir = 1979-05-27\n", 1,
			[][]string{{"conf_value_type_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"array type refused", "[logging]\nwrapper_transcript_dir = [\"/tmp/logs\"]\n", 1,
			[][]string{{"conf_value_type_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"blank value refused", "[logging]\nwrapper_transcript_dir = \"   \"\n", 1,
			[][]string{{"conf_value_invalid", "2", "1", "logging.wrapper_transcript_dir"}}},
		{"newline value refused", "[logging]\nwrapper_transcript_dir = \"a\\nb\"\n", 1,
			[][]string{{"conf_value_newline_refused", "2", "1", "logging.wrapper_transcript_dir"}}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			checkFrames(t, tc.src, tc.status, tc.want)
		})
	}
}
