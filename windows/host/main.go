// Command pinchfork-host is the part of Pinchfork for Windows that starts other programs.
//
//	pinchfork-host.exe run <program> [arguments]
//	pinchfork-host.exe run-encoded <base64 of the program and its arguments, separated by NUL>
//
// "run" does what priv/cmd_wrapper.sh does in the Docker image: it runs a program, passes its
// output and exit code on, and stops it together with everything it started when stdin closes
// (when a job is cancelled, or Pinchfork itself stops).
//
// "run-encoded" does the same, and is what the app uses. On Windows, Erlang loses empty
// arguments and emoji, and changes backslashes in front of quotes (OTP 27).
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
	command, err := parse(os.Args[1:])
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		fmt.Fprintln(os.Stderr, "Usage: pinchfork-host.exe run <program> [arguments]")
		os.Exit(exitUsage)
	}

	os.Exit(run(command[0], command[1:]))
}

// parse returns the program to run, followed by its arguments
func parse(args []string) ([]string, error) {
	switch {
	case len(args) >= 2 && args[0] == "run":
		return args[1:], nil
	case len(args) == 2 && args[0] == "run-encoded":
		decoded, err := base64.StdEncoding.DecodeString(args[1])
		return strings.Split(string(decoded), "\x00"), err
	default:
		return nil, fmt.Errorf("Don't know what to do with %q", args)
	}
}
