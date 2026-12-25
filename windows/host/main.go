// Command pinchfork-host is what Pinchfork for Windows has around the app itself.
//
// As the Windows service "Pinchfork" it runs the database, the app and the token server
// (supervisor_windows.go):
//
//	pinchfork-host.exe service --data <folder>
//	pinchfork-host.exe console --data <folder>       the same in a window, for tests
//
// The installer and the Start menu use:
//
//	pinchfork-host.exe install [--downloads <folder>] [--port <port>] [--other-devices]
//	pinchfork-host.exe start | stop | uninstall
//	pinchfork-host.exe reset-password [username]
//	pinchfork-host.exe free-port <port>              prints it, or the next one that's free
//
// And the app uses it for what Erlang can't do on Windows:
//
//	pinchfork-host.exe run <program> [arguments]
//	pinchfork-host.exe disk <folder>
//	pinchfork-host.exe encoded <base64 of either of these, separated by NUL>
//
// "run" does what priv/cmd_wrapper.sh does in the Docker image: it runs a program, passes its
// output and exit code on, and stops it together with everything it started when stdin closes
// (when a job is cancelled, or Pinchfork itself stops).
//
// "disk" prints the total, used and free bytes of the disk a folder is on.
//
// "encoded" is how the app passes them. On Windows, Erlang loses empty arguments and
// emoji, and changes backslashes in front of quotes (OTP 27).
package main

import (
	"encoding/base64"
	"fmt"
	"os"
	"strings"
)

// The exit codes a shell uses for these. No program we run uses them for anything else.
const (
	exitUsage    = 64
	exitInternal = 125
	exitNotFound = 127
)

func main() {
	args, err := decode(os.Args[1:])
	if err != nil || len(args) == 0 {
		usage(args)
	}

	switch command, rest := args[0], args[1:]; {
	case command == "run" && len(rest) >= 1:
		os.Exit(run(rest[0], rest[1:]))
	case command == "disk" && len(rest) == 1:
		os.Exit(disk(rest[0]))
	case command == "service":
		os.Exit(serve(dataDir(rest)))
	case command == "console":
		os.Exit(console(dataDir(rest)))
	case command == "install":
		report(install(rest))
	case command == "uninstall":
		report(uninstall())
	case command == "start":
		report(startService())
	case command == "stop":
		report(stopService())
	case command == "reset-password":
		resetPasswordInWindow(rest)
	case command == "free-port" && len(rest) == 1:
		report(printFreePort(rest[0]))
	default:
		usage(args)
	}
}

func usage(args []string) {
	fmt.Fprintf(os.Stderr, "Don't know what to do with %q. pinchfork-host.exe can: install, start, stop, reset-password, uninstall\n", args)
	os.Exit(exitUsage)
}

func report(err error) {
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func dataDir(args []string) string {
	if len(args) == 2 && args[0] == "--data" {
		return args[1]
	}
	return defaultDataDir()
}

// decode returns the arguments as they are, or unpacks them if they're encoded
func decode(args []string) ([]string, error) {
	if len(args) != 2 || args[0] != "encoded" {
		return args, nil
	}

	decoded, err := base64.StdEncoding.DecodeString(args[1])
	return strings.Split(string(decoded), "\x00"), err
}
