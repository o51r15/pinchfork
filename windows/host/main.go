// Command pinchfork-host is the part of Pinchfork for Windows that starts other programs.
//
//	pinchfork-host.exe run <program> [arguments]
//	pinchfork-host.exe disk <folder>
//	pinchfork-host.exe encoded <base64 of any of the above, separated by NUL>
//
// "run" does what priv/cmd_wrapper.sh does in the Docker image: it runs a program, passes its
// output and exit code on, and stops it together with everything it started when stdin closes
// (when a job is cancelled, or Pinchfork itself stops).
//
// "disk" prints the total, used and free bytes of the disk a folder is on.
//
// "encoded" is how the app passes any of these. On Windows, Erlang loses empty arguments and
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

	switch {
	case err == nil && len(args) >= 2 && args[0] == "run":
		os.Exit(run(args[1], args[2:]))
	case err == nil && len(args) == 2 && args[0] == "disk":
		os.Exit(disk(args[1]))
	default:
		fmt.Fprintf(os.Stderr, "Don't know what to do with %q. Usage: pinchfork-host.exe run <program> [arguments]\n", args)
		os.Exit(exitUsage)
	}
}

// decode returns the arguments as they are, or unpacks them if they're encoded
func decode(args []string) ([]string, error) {
	if len(args) != 2 || args[0] != "encoded" {
		return args, nil
	}

	decoded, err := base64.StdEncoding.DecodeString(args[1])
	return strings.Split(string(decoded), "\x00"), err
}
