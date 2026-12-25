package main

import (
	"unsafe"

	"golang.org/x/sys/windows"
)

// timeZone is this computer's time zone by the name the app wants, like America/New_York.
// Windows has names of its own, but the ICU library in it knows both.
func timeZone() string {
	icu := windows.NewLazySystemDLL("icu.dll")
	getDefault := icu.NewProc("ucal_getDefaultTimeZone")
	if getDefault.Find() != nil {
		return "UTC"
	}

	var name [128]uint16
	var status int32
	length, _, _ := getDefault.Call(
		uintptr(unsafe.Pointer(&name[0])), uintptr(len(name)), uintptr(unsafe.Pointer(&status)),
	)
	if status > 0 || length == 0 || int(length) > len(name) {
		return "UTC"
	}
	return windows.UTF16ToString(name[:length])
}
