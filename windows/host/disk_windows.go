package main

import (
	"fmt"
	"os"

	"golang.org/x/sys/windows"
)

// disk prints the total, used and free bytes of the disk the folder is on. Free is what this
// user may still use, like Explorer shows it.
func disk(folder string) int {
	path, err := windows.UTF16PtrFromString(folder)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return exitUsage
	}

	var free, total, totalFree uint64
	if err := windows.GetDiskFreeSpaceEx(path, &free, &total, &totalFree); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}

	fmt.Println(total, total-totalFree, free)
	return 0
}
