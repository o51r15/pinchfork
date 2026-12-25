package main

import (
	"bufio"
	"crypto/sha1"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

const (
	serviceAccount = `NT SERVICE\` + serviceName
	administrators = "*S-1-5-32-544"
	system         = "*S-1-5-18"
	firewallRule   = "Pinchfork"
)

func defaultDataDir() string {
	return filepath.Join(os.Getenv("ProgramData"), "Pinchfork")
}

// install sets up the Windows service, or changes the one that's there. The installer runs it
// after copying the files.
func install(args []string) error {
	flags := flag.NewFlagSet("install", flag.ContinueOnError)
	dataDir := flags.String("data", defaultDataDir(), "where Pinchfork keeps its database and settings")
	downloads := flags.String("downloads", "", "the folder for videos")
	port := flags.Int("port", 0, "the port for the browser")
	otherDevices := flags.Bool("other-devices", false, "let other devices on this network open Pinchfork")
	if err := flags.Parse(args); err != nil {
		return err
	}

	if err := os.MkdirAll(*dataDir, 0o700); err != nil {
		return err
	}
	settings, err := loadSettings(*dataDir)
	if err != nil {
		return err
	}
	if *downloads != "" {
		settings.Downloads = filepath.Clean(*downloads)
	}
	if *port != 0 {
		settings.Port = *port
	}
	settings.OtherDevices = *otherDevices
	if settings.DatabasePassword == "" {
		settings.DatabasePassword = newPassword()
	}
	if err := settings.check(); err != nil {
		return err
	}

	// The account only exists once the service does, and the folders need the account
	if err := createService(*dataDir); err != nil {
		return fmt.Errorf("the Windows service can't be set up: %w", err)
	}

	// The settings hold a password, and backups people's subscriptions: only for administrators
	if err := command("icacls", *dataDir, "/inheritance:r", "/grant:r",
		system+":(OI)(CI)F", administrators+":(OI)(CI)F", serviceSID()+":(OI)(CI)F"); err != nil {
		return err
	}
	if err := settings.save(*dataDir); err != nil {
		return err
	}

	if err := os.MkdirAll(settings.Downloads, 0o755); err != nil {
		return fmt.Errorf("the downloads folder can't be created: %w", err)
	}
	if err := command("icacls", settings.Downloads, "/grant", serviceSID()+":(OI)(CI)M"); err != nil {
		return err
	}

	return setFirewall(settings)
}

// serviceSID is the number behind the service's account. icacls understands it whatever language
// Windows is in. Windows makes it from the SHA-1 of the service's name.
func serviceSID() string {
	hash := sha1.New()
	binary.Write(hash, binary.LittleEndian, utf16.Encode([]rune(strings.ToUpper(serviceName))))
	sum := hash.Sum(nil)

	sid := "*S-1-5-80"
	for i := 0; i < len(sum); i += 4 {
		sid += fmt.Sprintf("-%d", binary.LittleEndian.Uint32(sum[i:]))
	}
	return sid
}

func createService(dataDir string) error {
	program, err := os.Executable()
	if err != nil {
		return err
	}
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()

	config := mgr.Config{
		DisplayName:      "Pinchfork",
		Description:      "Downloads videos from the YouTube channels and playlists you follow.",
		StartType:        mgr.StartAutomatic,
		DelayedAutoStart: true,
		// An account of its own with hardly any rights, that nobody can sign in with
		ServiceStartName: serviceAccount,
		ErrorControl:     mgr.ErrorNormal,
		ServiceType:      windows.SERVICE_WIN32_OWN_PROCESS,
		SidType:          windows.SERVICE_SID_TYPE_UNRESTRICTED,
	}

	service, err := manager.OpenService(serviceName)
	if err != nil {
		service, err = manager.CreateService(serviceName, program, config, "service", "--data", dataDir)
		if err != nil {
			return err
		}
	} else {
		config.BinaryPathName = windows.ComposeCommandLine([]string{program, "service", "--data", dataDir})
		if err := service.UpdateConfig(config); err != nil {
			service.Close()
			return err
		}
	}
	defer service.Close()

	restart := mgr.RecoveryAction{Type: mgr.ServiceRestart, Delay: 10 * time.Second}
	return service.SetRecoveryActions([]mgr.RecoveryAction{restart, restart, restart}, 24*60*60)
}

// Only for home networks: on public ones, Windows keeps blocking it
func setFirewall(settings Settings) error {
	removeFirewallRule()
	if !settings.OtherDevices {
		return nil
	}
	return command("netsh", "advfirewall", "firewall", "add", "rule", "name="+firewallRule, "dir=in",
		"action=allow", "protocol=TCP", "localport="+strconv.Itoa(settings.Port), "profile=private,domain")
}

func removeFirewallRule() {
	// Fails when there isn't one
	_ = command("netsh", "advfirewall", "firewall", "delete", "rule", "name="+firewallRule)
}

func uninstall() error {
	if err := stopService(); err != nil {
		return err
	}
	removeFirewallRule()

	return withService(func(service *mgr.Service) error { return service.Delete() })
}

func startService() error {
	return withService(func(service *mgr.Service) error {
		err := service.Start()
		if errors.Is(err, windows.ERROR_SERVICE_ALREADY_RUNNING) {
			return nil
		}
		return err
	})
}

// stopService waits until everything has ended, so files can be replaced
func stopService() error {
	return withService(func(service *mgr.Service) error {
		status, err := service.Query()
		if err != nil {
			return err
		}
		if status.State != svc.Stopped {
			if _, err := service.Control(svc.Stop); err != nil && !errors.Is(err, windows.ERROR_SERVICE_NOT_ACTIVE) {
				return err
			}
		}
		for range 240 {
			if status, err = service.Query(); err != nil {
				return err
			}
			if status.State == svc.Stopped {
				return nil
			}
			time.Sleep(500 * time.Millisecond)
		}
		return errors.New("Pinchfork doesn't stop")
	})
}

// withService does nothing when Pinchfork isn't installed
func withService(do func(*mgr.Service) error) error {
	manager, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer manager.Disconnect()

	service, err := manager.OpenService(serviceName)
	if errors.Is(err, windows.ERROR_SERVICE_DOES_NOT_EXIST) {
		return nil
	}
	if err != nil {
		return err
	}
	defer service.Close()
	return do(service)
}

func command(name string, args ...string) error {
	path := filepath.Join(os.Getenv("SystemRoot"), "System32", name+".exe")
	if output, err := finish(program{path: path, args: args}, 10*time.Minute, nil); err != nil {
		return fmt.Errorf("%s failed (%w): %s", name, err, output)
	}
	return nil
}

func printFreePort(first string) error {
	port, err := strconv.Atoi(first)
	if err != nil {
		return err
	}
	for ; port <= 65535; port++ {
		if portIsFree(port) {
			fmt.Println(port)
			return nil
		}
	}
	return errors.New("no port is free")
}

// Something can use it for this computer only, or for the whole network. Windows allows both at
// once, so both have to be free.
func portIsFree(port int) bool {
	for _, host := range []string{"127.0.0.1", "0.0.0.0", "::1", "::"} {
		listener, err := net.Listen("tcp", net.JoinHostPort(host, strconv.Itoa(port)))
		if err == nil {
			listener.Close()
		} else if errors.Is(err, windows.WSAEADDRINUSE) || errors.Is(err, windows.WSAEACCES) {
			return false
		}
	}
	return true
}

// resetPasswordInWindow is for the Start menu. Only administrators can read the settings, so it
// asks Windows for that, and the window stays open until the new password has been read.
func resetPasswordInWindow(args []string) {
	if len(args) > 0 {
		report(resetPassword(defaultDataDir(), args))
		return
	}

	if !windows.GetCurrentProcessToken().IsElevated() {
		program, err := os.Executable()
		report(err)
		verb, _ := windows.UTF16PtrFromString("runas")
		path, _ := windows.UTF16PtrFromString(program)
		parameters, _ := windows.UTF16PtrFromString("reset-password")
		report(windows.ShellExecute(0, verb, path, parameters, nil, windows.SW_SHOWNORMAL))
		return
	}

	if err := resetPassword(defaultDataDir(), nil); err != nil {
		fmt.Println(err)
	}
	fmt.Print("\nPress Enter to close this window.")
	bufio.NewReader(os.Stdin).ReadString('\n')
}

var usernamePattern = regexp.MustCompile(`^[^\x00-\x1f]+$`)

// resetPassword gives someone who forgot theirs a new one. It's in the Start menu.
func resetPassword(dataDir string, args []string) error {
	supervisor, err := newSupervisor(dataDir, nil, false)
	if err != nil {
		return err
	}
	if supervisor.settings, err = loadSettings(dataDir); err != nil {
		return err
	}
	var state struct {
		DatabasePort int `json:"database_port"`
	}
	contents, err := os.ReadFile(supervisor.path("temp", "state.json"))
	if err == nil {
		err = json.Unmarshal(contents, &state)
	}
	if err != nil {
		return fmt.Errorf("Pinchfork has to be running for this: %w", err)
	}
	supervisor.databasePort = state.DatabasePort

	username := strings.Join(args, " ")
	if username == "" {
		fmt.Print("The username you sign in to Pinchfork with: ")
		username, _ = bufio.NewReader(os.Stdin).ReadString('\n')
		username = strings.TrimSpace(username)
	}
	if !usernamePattern.MatchString(username) {
		return errors.New("that isn't a username")
	}

	// As a variable, so nothing in the name can be taken for code
	supervisor.settings.Environment["PINCHFORK_USERNAME"] = username
	output, err := supervisor.eval("Pinchflat.Release.reset_password", 5*time.Minute)
	if err != nil {
		return fmt.Errorf("%w\n%s", err, explanation(output))
	}
	fmt.Println(output)
	return nil
}
