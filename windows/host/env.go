package main

import (
	"encoding/base64"
	"sort"
	"strings"
)

// The app unwraps values that start with this (Pinchflat.Env.get/2)
const base64Prefix = "pinchfork-base64:"

// environment puts the changes on top of the variables we were started with. Names are the same
// in capitals and small letters on Windows, so "Path" is replaced by a change to "PATH".
func environment(current []string, changes map[string]string) []string {
	values := map[string]string{}
	names := map[string]string{}

	set := func(name, value string) {
		values[strings.ToUpper(name)] = value
		names[strings.ToUpper(name)] = name
	}

	for _, variable := range current {
		// Windows keeps the current folder of each drive in variables like "=C:"
		if name, value, found := strings.Cut(variable, "="); found && name != "" {
			set(name, value)
		}
	}
	for name, value := range changes {
		set(name, value)
	}

	result := make([]string, 0, len(values))
	for key, value := range values {
		result = append(result, names[key]+"="+value)
	}
	sort.Strings(result)
	return result
}

// forErlang wraps values that Erlang can't take. On Windows it crashes at startup when any
// variable, ours or not, has an emoji in it.
func forErlang(variables []string) []string {
	result := make([]string, 0, len(variables))
	for _, variable := range variables {
		name, value, _ := strings.Cut(variable, "=")
		if strings.ContainsFunc(value, func(r rune) bool { return r > 0xFFFF }) {
			value = base64Prefix + base64.StdEncoding.EncodeToString([]byte(value))
		}
		result = append(result, name+"="+value)
	}
	return result
}
