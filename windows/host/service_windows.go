package main

import (
	"fmt"
	"io"
	"os"
	"path/filepath"

	"golang.org/x/sys/windows/svc"
)

const serviceName = "Pinchfork"

// serve is what Windows runs in the background, and what "console" runs in a window
func newSupervisor(dataDir string, stopping <-chan struct{}, echo bool) (*supervisor, error) {
	program, err := os.Executable()
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(filepath.Join(dataDir, "logs"), 0o700); err != nil {
		return nil, err
	}
	return &supervisor{
		install:  filepath.Dir(program),
		data:     dataDir,
		log:      &logFile{path: filepath.Join(dataDir, "logs", "service.log"), echo: echo},
		stopping: stopping,
	}, nil
}

type service struct{ dataDir string }

func (s *service) Execute(_ []string, requests <-chan svc.ChangeRequest, status chan<- svc.Status) (bool, uint32) {
	stopping := make(chan struct{})
	supervisor, err := newSupervisor(s.dataDir, stopping, false)
	if err != nil {
		return false, 1
	}

	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		supervisor.run()
	}()

	// PreShutdown gives the database the time to close properly when the computer is turned off
	const accepts = svc.AcceptStop | svc.AcceptPreShutdown
	running := svc.Status{State: svc.Running, Accepts: accepts}
	status <- running

	for request := range requests {
		switch request.Cmd {
		case svc.Interrogate:
			status <- running
		case svc.Stop, svc.PreShutdown:
			status <- svc.Status{State: svc.StopPending, WaitHint: 120_000}
			close(stopping)
			<-stopped
			return false, 0
		}
	}
	return false, 0
}

func serve(dataDir string) int {
	if err := svc.Run(serviceName, &service{dataDir}); err != nil {
		fmt.Fprintln(os.Stderr, "This is for Windows' own use. To start Pinchfork: pinchfork-host.exe start.", err)
		return 1
	}
	return 0
}

// console runs everything in a window until its input ends, for tests
func console(dataDir string) int {
	stopping := make(chan struct{})
	supervisor, err := newSupervisor(dataDir, stopping, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	go func() {
		io.Copy(io.Discard, os.Stdin)
		close(stopping)
	}()
	supervisor.run()
	return 0
}
