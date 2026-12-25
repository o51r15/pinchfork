package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
)

const (
	settingsFile = "settings.json"
	defaultPort  = 8945
)

// Settings is what the installer asked for, and what Pinchfork made up for itself. It's in
// settings.json in the data folder.
type Settings struct {
	// The folder videos are saved in
	Downloads string `json:"downloads"`
	// Where the browser finds Pinchfork: http://localhost:<port>
	Port int `json:"port"`
	// Whether phones, TVs and other computers at home can open Pinchfork too
	OtherDevices bool `json:"other_devices"`
	// Pinchfork's own database, which only this computer can reach
	DatabasePassword string `json:"database_password"`
	// For the same variables the Docker version has, like {"YT_DLP_WORKER_CONCURRENCY": "1"}
	Environment map[string]string `json:"environment"`
}

func loadSettings(dataDir string) (Settings, error) {
	settings := Settings{Port: defaultPort, Environment: map[string]string{}}

	contents, err := os.ReadFile(filepath.Join(dataDir, settingsFile))
	if errors.Is(err, os.ErrNotExist) {
		return settings, nil
	}
	if err != nil {
		return settings, err
	}
	if err := json.Unmarshal(contents, &settings); err != nil {
		return settings, fmt.Errorf("%s isn't valid: %w", filepath.Join(dataDir, settingsFile), err)
	}
	return settings, nil
}

// save replaces the file in one go, so a power cut can't leave half of it
func (s Settings) save(dataDir string) error {
	contents, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	path := filepath.Join(dataDir, settingsFile)
	if err := os.WriteFile(path+".new", append(contents, '\n'), 0o600); err != nil {
		return err
	}
	return os.Rename(path+".new", path)
}

func (s Settings) check() error {
	switch {
	case s.Downloads == "":
		return errors.New("no downloads folder is set")
	case !filepath.IsAbs(s.Downloads):
		return fmt.Errorf("the downloads folder has to be a full path, not %q", s.Downloads)
	case s.Port < 1 || s.Port > 65535:
		return fmt.Errorf("the port has to be between 1 and 65535, not %d", s.Port)
	case s.DatabasePassword == "":
		return errors.New("the database password is missing")
	}
	return nil
}

func newPassword() string {
	bytes := make([]byte, 24)
	if _, err := rand.Read(bytes); err != nil {
		panic(err)
	}
	return hex.EncodeToString(bytes)
}
