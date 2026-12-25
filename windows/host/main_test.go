package main

import (
	"encoding/base64"
	"reflect"
	"testing"
)

func TestParse(t *testing.T) {
	want := []string{`C:\yt dlp.exe`, "", `a \" b\`, "🎬"}
	encoded := base64.StdEncoding.EncodeToString([]byte(want[0] + "\x00" + want[1] + "\x00" + want[2] + "\x00" + want[3]))

	for _, args := range [][]string{append([]string{"run"}, want...), {"run-encoded", encoded}} {
		if got, err := parse(args); err != nil || !reflect.DeepEqual(got, want) {
			t.Errorf("parse(%q) = %q, %v", args, got, err)
		}
	}

	for _, args := range [][]string{{}, {"run"}, {"run-encoded"}, {"run-encoded", "not base64!"}, {"stop", "x"}} {
		if _, err := parse(args); err == nil {
			t.Errorf("parse(%q) should be an error", args)
		}
	}
}
