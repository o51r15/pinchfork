package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// run starts the program and waits for it. It returns the program's exit code.
func run(program string, args []string) int {
	job, err := joinNewJob()
	if err != nil {
		// Without the job, a cancelled download could go on by itself. Better not to start it.
		fmt.Fprintln(os.Stderr, "Couldn't set up a Windows job:", err)
		return exitInternal
	}

	// No stdin: ours only says when to stop, and nothing we run should wait for an answer.
	cmd := exec.Command(program, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: windows.CREATE_NO_WINDOW}

	if err := cmd.Start(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		return exitNotFound
	}

	go func() {
		io.Copy(io.Discard, os.Stdin)
		// This ends us too, as we're in the job ourselves.
		windows.TerminateJobObject(job, 1)
	}()

	err = cmd.Wait()

	var exit *exec.ExitError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &exit):
		return exit.ExitCode()
	default:
		fmt.Fprintln(os.Stderr, err)
		return exitInternal
	}
}

// joinNewJob makes a job object and puts this process in it. Everything we start from then on
// is in it as well, from its first moment. That matters for yt-dlp.exe: it unpacks itself and
// starts the real yt-dlp, which starts ffmpeg, so stopping only what we started isn't enough.
//
// Windows ends whatever is still in the job when its last handle closes. We hold the only one,
// so that also happens when this process exits or is killed. The handle is never closed by hand.
func joinNewJob() (windows.Handle, error) {
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return 0, err
	}

	info := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
	info.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE

	if _, err := windows.SetInformationJobObject(
		job,
		windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&info)),
		uint32(unsafe.Sizeof(info)),
	); err != nil {
		return 0, err
	}

	return job, windows.AssignProcessToJobObject(job, windows.CurrentProcess())
}
