package main

import (
	"encoding/base64"
	"reflect"
	"strings"
	"testing"
)

func TestDecode(t *testing.T) {
	want := []string{"run", `C:\yt dlp.exe`, "", `a \" b\`, "🎬"}
	encoded := base64.StdEncoding.EncodeToString([]byte(strings.Join(want, "\x00")))

	for _, args := range [][]string{want, {"encoded", encoded}} {
		if got, err := decode(args); err != nil || !reflect.DeepEqual(got, want) {
			t.Errorf("decode(%q) = %q, %v", args, got, err)
		}
	}

	if _, err := decode([]string{"encoded", "not base64!"}); err == nil {
		t.Error("something that isn't base64 should be an error")
	}
}
