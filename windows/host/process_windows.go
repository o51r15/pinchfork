package main

import (
	"errors"
	"io"
	"os/exec"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

var procNtResumeProcess = windows.NewLazySystemDLL("ntdll.dll").NewProc("NtResumeProcess")

// child is a program we started. It and everything it starts are in a job of their own, so
// nothing of it can stay behind.
type child struct {
	cmd   *exec.Cmd
	job   windows.Handle
	stdin io.Closer
	out   *tail

	// Closed when the program has ended
	done chan struct{}
}

type program struct {
	path string
	args []string
	env  []string
	dir  string
	// Gets the output too, next to what's remembered in child.out
	log io.Writer
}

func start(p program) (*child, error) {
	c := &child{cmd: exec.Command(p.path, p.args...), out: &tail{}, done: make(chan struct{})}

	var out io.Writer = c.out
	if p.log != nil {
		out = io.MultiWriter(c.out, p.log)
	}
	c.cmd.Env, c.cmd.Dir, c.cmd.Stdout, c.cmd.Stderr = p.env, p.dir, out, out
	c.cmd.WaitDelay = 5 * time.Second
	// It only starts running once it's in its job, so whatever it starts is in there too
	c.cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: windows.CREATE_NO_WINDOW | windows.CREATE_SUSPENDED,
	}

	stdin, err := c.cmd.StdinPipe()
	if err != nil {
		return nil, err
	}
	c.stdin = stdin

	if c.job, err = newJob(); err != nil {
		return nil, err
	}
	if err := c.cmd.Start(); err != nil {
		windows.CloseHandle(c.job)
		return nil, err
	}
	if err := c.release(); err != nil {
		c.cmd.Process.Kill()
		c.cmd.Wait()
		windows.CloseHandle(c.job)
		return nil, err
	}

	go func() {
		c.cmd.Wait()
		windows.TerminateJobObject(c.job, 1)
		windows.CloseHandle(c.job)
		close(c.done)
	}()
	return c, nil
}

func (c *child) release() error {
	const access = windows.PROCESS_SET_QUOTA | windows.PROCESS_TERMINATE | windows.PROCESS_SUSPEND_RESUME
	process, err := windows.OpenProcess(access, false, uint32(c.cmd.Process.Pid))
	if err != nil {
		return err
	}
	defer windows.CloseHandle(process)

	if err := windows.AssignProcessToJobObject(c.job, process); err != nil {
		return err
	}
	if status, _, _ := procNtResumeProcess.Call(uintptr(process)); status != 0 {
		return windows.NTStatus(status)
	}
	return nil
}

func (c *child) running() bool {
	select {
	case <-c.done:
		return false
	default:
		return true
	}
}

// exitCode is only there once it's done
func (c *child) exitCode() int {
	if c.cmd.ProcessState == nil {
		return -1
	}
	return c.cmd.ProcessState.ExitCode()
}

// stop closes its stdin, which asks the app to stop, and ends it when that takes too long
func (c *child) stop(patience time.Duration) {
	if !c.running() {
		return
	}
	c.stdin.Close()
	select {
	case <-c.done:
	case <-time.After(patience):
		windows.TerminateJobObject(c.job, 1)
		<-c.done
	}
}

// finish runs a program to its end. Its output comes with the error if it fails.
func finish(p program, limit time.Duration, stopping <-chan struct{}) (string, error) {
	c, err := start(p)
	if err != nil {
		return "", err
	}
	select {
	case <-c.done:
	case <-stopping:
		c.stop(0)
		return "", errStopping
	case <-time.After(limit):
		c.stop(0)
		return c.out.String(), errors.New("it took too long")
	}
	if code := c.exitCode(); code != 0 {
		return c.out.String(), &exitError{code}
	}
	return c.out.String(), nil
}

// newJob makes a job object. Windows ends everything in it when its last handle closes, which
// also happens when we crash or are killed.
func newJob() (windows.Handle, error) {
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return 0, err
	}

	info := windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION{}
	info.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE

	_, err = windows.SetInformationJobObject(
		job,
		windows.JobObjectExtendedLimitInformation,
		uintptr(unsafe.Pointer(&info)),
		uint32(unsafe.Sizeof(info)),
	)
	if err != nil {
		windows.CloseHandle(job)
		return 0, err
	}
	return job, nil
}
