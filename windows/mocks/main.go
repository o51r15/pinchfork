// Command mocks stands in for the .sh scripts in test/support/scripts when the tests run on
// Windows. What it does depends on the name it's saved under.
package main

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

func main() {
	args := os.Args[1:]

	switch strings.TrimSuffix(filepath.Base(os.Args[0]), ".exe") {
	case "repeater":
		repeat(args)
	case "args":
		for _, arg := range args {
			fmt.Print(arg, "\x00")
		}
	case "cwd":
		dir, _ := os.Getwd()
		fmt.Println(dir)
	case "exit_code":
		var code int
		fmt.Sscan(args[0], &code)
		os.Exit(code)
	case "101_exit_code":
		os.Exit(101)
	case "1_exit_code":
		os.Exit(1)
	case "family":
		family(args)
	}
}

// repeat writes its arguments to the file after --print-to-file, or prints them
func repeat(args []string) {
	line := strings.Join(args, " ") + "\n"

	for i, arg := range args {
		if arg == "--print-to-file" {
			if err := os.WriteFile(args[i+2], []byte(line), 0o644); err != nil {
				panic(err)
			}
			return
		}
	}

	fmt.Print(line)
}

// family starts a child, which starts a grandchild. Each keeps writing to its own file in the
// folder it's given, for as long as it's alive.
func family(args []string) {
	generation := "1"
	if len(args) > 1 {
		generation = args[1]
	}

	if generation != "3" {
		next := map[string]string{"1": "2", "2": "3"}[generation]
		if err := exec.Command(os.Args[0], args[0], next).Start(); err != nil {
			panic(err)
		}
	}

	for {
		f, err := os.OpenFile(filepath.Join(args[0], generation), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
		if err == nil {
			f.WriteString(".")
			f.Close()
		}
		time.Sleep(50 * time.Millisecond)
	}
}
