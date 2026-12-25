package main

import (
	"bytes"
	"fmt"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

const maxLogSize = 2_000_000

// logFile is logs\service.log: what the service did, and what its programs said when they
// failed. The app has a log of its own.
type logFile struct {
	path string
	echo bool

	mu sync.Mutex
}

func (l *logFile) printf(format string, args ...any) {
	l.mu.Lock()
	defer l.mu.Unlock()

	line := time.Now().Format("2006-01-02 15:04:05") + " " + fmt.Sprintf(format, args...) + "\n"
	if l.echo {
		fmt.Print(line)
	}

	if info, err := os.Stat(l.path); err == nil && info.Size() > maxLogSize {
		os.Rename(l.path, l.path+".old")
	}
	if file, err := os.OpenFile(l.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
		file.WriteString(line)
		file.Close()
	}
}

// tail remembers the last part of a program's output, for when it fails
type tail struct {
	mu  sync.Mutex
	buf []byte
}

const tailSize = 16_000

func (t *tail) Write(p []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()

	t.buf = append(t.buf, p...)
	if len(t.buf) > tailSize {
		t.buf = append([]byte(nil), t.buf[len(t.buf)-tailSize:]...)
	}
	return len(p), nil
}

func (t *tail) String() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	text := string(bytes.ToValidUTF8(t.buf, []byte("?")))
	return strings.TrimSpace(colors.ReplaceAllString(text, ""))
}

// What programs put in their output to color it in a terminal
var colors = regexp.MustCompile("\x1b\\[[0-9;]*m")

// explanation finds what the app wrote for people (Pinchflat.Env.stop/1 puts it between two
// lines of ====) in everything else it wrote. Without one, it's the last lines.
func explanation(output string) string {
	output = strings.ReplaceAll(output, "\r\n", "\n")
	if parts := strings.Split(output, strings.Repeat("=", 78)); len(parts) >= 3 {
		text := strings.TrimSpace(parts[len(parts)-2])
		return strings.TrimSpace(strings.TrimPrefix(text, "Pinchfork can't start."))
	}

	lines := strings.Split(strings.TrimSpace(output), "\n")
	return strings.Join(lines[max(0, len(lines)-12):], "\n")
}

// rawLog writes a program's output to a file as it is
type rawLog struct {
	path string
	mu   sync.Mutex
}

func (l *rawLog) Write(p []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()

	if info, err := os.Stat(l.path); err == nil && info.Size() > maxLogSize {
		os.Rename(l.path, l.path+".old")
	}
	// Losing a line of a log is no reason to stop the program that writes it
	if file, err := os.OpenFile(l.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); err == nil {
		file.Write(p)
		file.Close()
	}
	return len(p), nil
}
