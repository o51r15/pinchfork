package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestSettings(t *testing.T) {
	folder := t.TempDir()
	settings, err := loadSettings(folder)
	if err != nil || settings.Port != defaultPort {
		t.Fatalf("without a file: %+v, %v", settings, err)
	}
	if settings.check() == nil {
		t.Error("a downloads folder is needed")
	}

	settings.Downloads, settings.DatabasePassword = filepath.Join(folder, "Vidéos 🎬"), newPassword()
	settings.Environment["LOG_LEVEL"] = "debug"
	if err := settings.check(); err != nil {
		t.Error(err)
	}
	if err := settings.save(folder); err != nil {
		t.Fatal(err)
	}
	if loaded, err := loadSettings(folder); err != nil || !reflect.DeepEqual(loaded, settings) {
		t.Errorf("saved %+v, loaded %+v, %v", settings, loaded, err)
	}

	os.WriteFile(filepath.Join(folder, settingsFile), []byte("{nonsense"), 0o600)
	if _, err := loadSettings(folder); err == nil || !strings.Contains(err.Error(), settingsFile) {
		t.Errorf("a broken file should name the file: %v", err)
	}
}

func TestEnvironment(t *testing.T) {
	got := forErlang(environment(
		[]string{`=C:=C:\x`, `Path=C:\old`, "NAME=🎬", "EMPTY="},
		map[string]string{"PATH": `C:\new`, "B": "日本=x"},
	))
	want := []string{"B=日本=x", "EMPTY=", "NAME=pinchfork-base64:8J+OrA==", `PATH=C:\new`}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("got %q", got)
	}
}

func TestExplanation(t *testing.T) {
	line := strings.Repeat("=", 78)
	output := "12:00 [info] things\r\n\r\n" + line + "\r\nPinchfork can't start.\r\n\r\nThe disk is full.\r\n" + line + "\r\n"
	if got := explanation(output); got != "The disk is full." {
		t.Errorf("got %q", got)
	}
	if got := explanation("a\nb\n"); got != "a\nb" {
		t.Errorf("got %q", got)
	}
}

func TestStatusPage(t *testing.T) {
	page := &statusPage{problem: "The folder <D:> is gone"}
	response := httptest.NewRecorder()
	page.ServeHTTP(response, httptest.NewRequest("GET", "/sources/1", nil))
	body, _ := io.ReadAll(response.Body)

	if response.Code != http.StatusServiceUnavailable || !strings.Contains(string(body), "The folder &lt;D:&gt; is gone") {
		t.Errorf("%d %s", response.Code, body)
	}
}
