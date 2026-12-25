package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// What the app exits with to be started again right away, after a restore (Pinchflat.Platform.restart/0)
const exitRestart = 75

const databaseName = "pinchflat"

const detailsInLog = `The file logs\service.log in C:\ProgramData\Pinchfork says more.`

var errStopping = errors.New("stopping")

type exitError struct{ code int }

func (e *exitError) Error() string { return fmt.Sprintf("exit code %d", e.code) }

// supervisor runs everything Pinchfork consists of: its database, the app, and the server that
// makes YouTube's tokens.
type supervisor struct {
	// The program folder, with app, pgsql, tools and plugins
	install string
	// Everything that changes: settings, database, backups, logs
	data string

	log      *logFile
	page     *statusPage
	stopping <-chan struct{}

	settings     Settings
	databasePort int
	tokenPort    int
}

// run keeps Pinchfork running until it's told to stop. Whatever goes wrong, it says so on the
// status page and tries again.
func (s *supervisor) run() {
	failures := 0

	for {
		started := time.Now()
		err := s.runOnce()
		if errors.Is(err, errStopping) {
			break
		}

		if time.Since(started) > 10*time.Minute {
			failures = 0
		}
		failures++
		pause := time.Duration(min(5*failures, 60)) * time.Second
		s.log.printf("Pinchfork stopped working. Trying again in %s. %v", pause, err)
		s.showPage(err.Error())

		if s.pause(pause) != nil {
			break
		}
	}

	if s.page != nil {
		s.page.hide()
	}
	s.log.printf("Pinchfork has stopped")
}

func (s *supervisor) runOnce() error {
	settings, err := loadSettings(s.data)
	if err != nil {
		return err
	}
	if err := settings.check(); err != nil {
		return fmt.Errorf("Something is wrong in %s: %w. Installing Pinchfork again fixes that.", s.path(settingsFile), err)
	}
	s.settings = settings

	host := "127.0.0.1"
	if settings.OtherDevices {
		host = "0.0.0.0"
	}
	address := net.JoinHostPort(host, strconv.Itoa(settings.Port))
	if s.page == nil || s.page.address != address {
		if s.page != nil {
			s.page.hide()
		}
		s.page = &statusPage{address: address}
	}
	if err := s.showPage(""); err != nil {
		return err
	}

	for _, folder := range []string{"backups", "config", "logs", "staging", "temp", "tools"} {
		if err := os.MkdirAll(s.path(folder), 0o700); err != nil {
			return err
		}
	}
	if err := s.provideYtDlp(); err != nil {
		return err
	}

	if s.tokenPort, err = freePort(); err != nil {
		return err
	}
	database, err := s.startDatabase()
	if err != nil {
		return err
	}
	defer s.stopDatabase(database)

	// The same two steps as in the Docker image (rel/overlays/bin/docker_start)
	for _, step := range []string{"check_file_permissions", "migrate"} {
		if output, err := s.eval("Pinchflat.Release."+step, 2*time.Hour); err != nil {
			if errors.Is(err, errStopping) {
				return err
			}
			return s.failure(explanation(output), fmt.Sprintf("%s: %v\n%s", step, err, output))
		}
	}

	quit := make(chan struct{})
	tokensDone := make(chan struct{})
	go func() {
		defer close(tokensDone)
		s.runTokenServer(quit)
	}()
	defer func() {
		close(quit)
		<-tokensDone
	}()

	return s.runApp(database)
}

// runApp only returns when Pinchfork has to stop, or everything has to start over
func (s *supervisor) runApp(database *child) error {
	for {
		s.page.hide()
		app, err := start(s.app("start"))
		if err != nil {
			return err
		}
		s.log.printf("Pinchfork is running at http://localhost:%d", s.settings.Port)

		select {
		case <-s.stopping:
			app.stop(25 * time.Second)
			return errStopping
		case <-database.done:
			app.stop(5 * time.Second)
			return s.failure("The database stopped by itself. "+detailsInLog, database.out.String())
		case <-app.done:
		}

		if app.exitCode() != exitRestart {
			return s.failure(
				"Pinchfork stopped by itself. "+detailsInLog,
				fmt.Sprintf("Exit code %d\n%s", app.exitCode(), app.out.String()),
			)
		}
		s.log.printf("Pinchfork asked to be restarted")
		s.showPage("")
	}
}

func (s *supervisor) startDatabase() (*child, error) {
	folder := s.path("database")
	log := &rawLog{path: s.path("logs", "database.log")}

	if _, err := os.Stat(filepath.Join(folder, "PG_VERSION")); errors.Is(err, os.ErrNotExist) {
		if err := s.createDatabaseFolder(folder); err != nil {
			return nil, err
		}
	}

	port, err := freePort()
	if err != nil {
		return nil, err
	}
	s.databasePort = port

	database, err := start(program{
		path: s.pg("postgres"),
		// Forward slashes, because a backslash at the end of a folder would escape the quote
		args: []string{"-D", filepath.ToSlash(folder), "-p", strconv.Itoa(port), "-c", "listen_addresses=127.0.0.1"},
		env:  s.plainEnv(nil),
		log:  log,
	})
	if err != nil {
		return nil, fmt.Errorf("The database program doesn't start: %w", err)
	}

	if err := s.waitForDatabase(database); err != nil {
		s.stopDatabase(database)
		return nil, err
	}
	if err := s.createDatabase(); err != nil {
		s.stopDatabase(database)
		return nil, err
	}

	// For resetting a password while Pinchfork runs
	state, _ := json.Marshal(map[string]int{"database_port": port})
	return database, os.WriteFile(s.path("temp", "state.json"), state, 0o600)
}

// After a power cut the database repairs itself first, which can take a while
func (s *supervisor) waitForDatabase(database *child) error {
	for range 600 {
		_, err := finish(program{
			path: s.pg("pg_isready"),
			args: []string{"-h", "127.0.0.1", "-p", strconv.Itoa(s.databasePort), "-t", "2", "-q"},
			env:  s.plainEnv(nil),
		}, 10*time.Second, s.stopping)

		if err == nil || errors.Is(err, errStopping) {
			return err
		}
		if !database.running() {
			return s.failure("The database can't start. "+detailsInLog, database.out.String())
		}
		if err := s.pause(time.Second); err != nil {
			return err
		}
	}
	return errors.New("The database didn't start within 10 minutes. logs\\database.log may say why.")
}

// createDatabaseFolder works in another folder first, so stopping halfway leaves nothing that
// looks finished
func (s *supervisor) createDatabaseFolder(folder string) error {
	s.log.printf("Creating the database")
	unfinished := folder + ".new"
	if err := os.RemoveAll(unfinished); err != nil {
		return err
	}

	password := s.path("temp", "password")
	if err := os.WriteFile(password, []byte(s.settings.DatabasePassword), 0o600); err != nil {
		return err
	}
	defer os.Remove(password)

	output, err := finish(program{
		path: s.pg("initdb"),
		args: []string{
			"-D", filepath.ToSlash(unfinished), "-U", databaseName, "-A", "scram-sha-256",
			"--pwfile=" + filepath.ToSlash(password), "-E", "UTF8",
			// Sorts names like people do, the same on every computer
			"--locale=C", "--locale-provider=icu", "--icu-locale=und", "--no-instructions",
		},
		env: s.plainEnv(nil),
	}, 10*time.Minute, s.stopping)

	if errors.Is(err, errStopping) {
		return err
	}
	if err != nil {
		return s.failure("The database can't be created. "+detailsInLog, fmt.Sprintf("initdb: %v\n%s", err, output))
	}
	return os.Rename(unfinished, folder)
}

func (s *supervisor) createDatabase() error {
	psql := func(sql string) (string, error) {
		return finish(program{
			path: s.pg("psql"),
			args: []string{
				"-X", "-h", "127.0.0.1", "-p", strconv.Itoa(s.databasePort), "-U", databaseName,
				"-d", "postgres", "--no-password", "-Atc", sql,
			},
			env: s.plainEnv(map[string]string{"PGPASSWORD": s.settings.DatabasePassword}),
		}, time.Minute, s.stopping)
	}

	output, err := psql("SELECT 1 FROM pg_database WHERE datname = '" + databaseName + "'")
	if err == nil && output != "1" {
		output, err = psql("CREATE DATABASE " + databaseName)
	}
	if err != nil && !errors.Is(err, errStopping) {
		return s.failure("The database doesn't let Pinchfork in. "+detailsInLog, output)
	}
	return err
}

func (s *supervisor) stopDatabase(database *child) {
	if !database.running() {
		return
	}
	output, err := finish(program{
		path: s.pg("pg_ctl"),
		args: []string{"stop", "-D", filepath.ToSlash(s.path("database")), "-m", "fast", "-w", "-t", "60"},
		env:  s.plainEnv(nil),
	}, 70*time.Second, nil)
	if err != nil {
		s.log.printf("The database had to be ended the hard way (%v): %s", err, output)
	}
	// Nothing to wait for when that worked
	database.stop(2 * time.Second)
}

// Downloads work without it most of the time, so it never holds anything up
func (s *supervisor) runTokenServer(quit <-chan struct{}) {
	path := filepath.Join(s.install, "tools", "bgutil-pot.exe")
	if _, err := os.Stat(path); err != nil {
		s.log.printf("The token server isn't there: %v", err)
		return
	}

	for pause := time.Second; ; pause = min(pause*2, time.Minute) {
		started := time.Now()
		server, err := start(program{
			path: path,
			args: []string{"server", "--host", "127.0.0.1", "--port", strconv.Itoa(s.tokenPort)},
			env:  s.plainEnv(nil),
			dir:  s.path("temp"),
		})
		if err == nil {
			select {
			case <-quit:
				server.stop(0)
				return
			case <-server.done:
				err = fmt.Errorf("exit code %d: %s", server.exitCode(), explanation(server.out.String()))
			}
		}
		s.log.printf("The token server stopped by itself: %v", err)
		if time.Since(started) > 10*time.Minute {
			pause = time.Second
		}

		select {
		case <-quit:
			return
		case <-time.After(pause):
		}
	}
}

// provideYtDlp puts yt-dlp where Pinchfork may write, because it updates itself
func (s *supervisor) provideYtDlp() error {
	path := s.path("tools", "yt-dlp.exe")
	if info, err := os.Stat(path); err == nil && info.Size() > 0 {
		return nil
	}

	source, err := os.Open(filepath.Join(s.install, "tools", "yt-dlp.exe"))
	if err != nil {
		return err
	}
	defer source.Close()

	target, err := os.Create(path + ".new")
	if err != nil {
		return err
	}
	_, err = io.Copy(target, source)
	if err := errors.Join(err, target.Close()); err != nil {
		return err
	}
	return os.Rename(path+".new", path)
}

func (s *supervisor) eval(code string, limit time.Duration) (string, error) {
	return finish(s.app("eval", code), limit, s.stopping)
}

func (s *supervisor) app(args ...string) program {
	return program{
		path: filepath.Join(s.install, "app", "bin", "pinchflat.bat"),
		args: args,
		env:  forErlang(s.plainEnv(s.appEnv())),
		dir:  s.path("temp"),
	}
}

func (s *supervisor) appEnv() map[string]string {
	listen := "127.0.0.1"
	if s.settings.OtherDevices {
		listen = "0.0.0.0"
	}

	changes := map[string]string{
		"DATABASE_URL": fmt.Sprintf(
			"ecto://%s:%s@127.0.0.1:%d/%s", databaseName, s.settings.DatabasePassword, s.databasePort, databaseName,
		),
		"MEDIA_PATH":              s.settings.Downloads,
		"CONFIG_PATH":             s.path("config"),
		"BACKUP_PATH":             s.path("backups"),
		"STAGING_PATH":            s.path("staging"),
		"TMPFILE_PATH":            s.path("temp", "pinchfork"),
		"YT_DLP_PLUGIN_PATH":      filepath.Join(s.install, "plugins"),
		"POT_PROVIDER_URL":        fmt.Sprintf("http://127.0.0.1:%d", s.tokenPort),
		"PORT":                    strconv.Itoa(s.settings.Port),
		"LISTEN_ADDRESS":          listen,
		"PINCHFORK_SETTINGS_FILE": s.path(settingsFile),
		"PHX_SERVER":              "true",
		"RUN_CONTEXT":             "selfhosted",
		"TZ":                      timeZone(),
		"STOP_WHEN_STDIN_CLOSES":  "true",
		// Without this, Erlang opens a port to other computers, which Pinchfork has no use for
		"RELEASE_DISTRIBUTION": "none",
		// The program folder can't be written to
		"RELEASE_TMP":    s.path("temp", "release"),
		"ERL_CRASH_DUMP": s.path("logs", "erl_crash.dump"),
	}
	for name, value := range s.settings.Environment {
		changes[name] = value
	}
	return changes
}

// plainEnv is what all our programs get
func (s *supervisor) plainEnv(changes map[string]string) []string {
	temp := s.path("temp")
	all := map[string]string{
		"PATH": strings.Join([]string{
			s.path("tools"),
			filepath.Join(s.install, "tools"),
			filepath.Join(s.install, "tools", "apprise"),
			filepath.Join(s.install, "pgsql", "bin"),
			os.Getenv("PATH"),
		}, ";"),
		"TEMP": temp,
		"TMP":  temp,
	}
	for name, value := range changes {
		all[name] = value
	}
	return environment(os.Environ(), all)
}

// failure is an error with a message for the status page. The details go to the log.
func (s *supervisor) failure(message, details string) error {
	s.log.printf("%s", strings.TrimSpace(details))
	return errors.New(message)
}

func (s *supervisor) showPage(problem string) error {
	if s.page == nil {
		return nil
	}
	if err := s.page.show(problem); err != nil {
		return fmt.Errorf(
			"%w. Another program probably uses port %d. Installing Pinchfork again lets you pick another one",
			err, s.settings.Port,
		)
	}
	return nil
}

func (s *supervisor) pause(duration time.Duration) error {
	select {
	case <-s.stopping:
		return errStopping
	case <-time.After(duration):
		return nil
	}
}

func (s *supervisor) path(parts ...string) string {
	return filepath.Join(append([]string{s.data}, parts...)...)
}

func (s *supervisor) pg(name string) string {
	return filepath.Join(s.install, "pgsql", "bin", name+".exe")
}

func freePort() (int, error) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer listener.Close()
	return listener.Addr().(*net.TCPAddr).Port, nil
}
