// ktls-probe performs the step CVE-2026-145930 needs from an unprivileged
// process: setsockopt(SOL_TCP, TCP_ULP, "tls") on an established loopback
// socket, and reports the result. It has no dependencies so it also builds for
// GOARCH=386, whose setsockopt takes the compat path that a cgroup/setsockopt
// program never sees. Use it to verify a node: with ktls-guard running every
// variant must print EPERM.
//
//	ktls-probe [ulp-name]   default "tls"
package main

import (
	"fmt"
	"net"
	"os"
	"runtime"
	"syscall"
)

func main() {
	name := "tls"
	if len(os.Args) > 1 {
		name = os.Args[1]
	}
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		fail(err)
	}
	defer ln.Close()
	go func() {
		if c, err := ln.Accept(); err == nil {
			defer c.Close()
			select {}
		}
	}()
	c, err := net.Dial("tcp4", ln.Addr().String())
	if err != nil {
		fail(err)
	}
	raw, err := c.(*net.TCPConn).SyscallConn()
	if err != nil {
		fail(err)
	}
	var serr error
	if err := raw.Control(func(fd uintptr) {
		serr = syscall.SetsockoptString(int(fd), syscall.IPPROTO_TCP, 31 /* TCP_ULP */, name)
	}); err != nil {
		fail(err)
	}
	result := "accepted"
	if errno, ok := serr.(syscall.Errno); ok {
		result = errnoName(errno)
	} else if serr != nil {
		result = serr.Error()
	}
	fmt.Printf("uid=%d arch=%s ulp=%q result=%s\n", os.Getuid(), runtime.GOARCH, name, result)
}

func errnoName(e syscall.Errno) string {
	switch e {
	case syscall.EPERM:
		return "EPERM"
	case syscall.ENOENT:
		return "ENOENT"
	case syscall.EEXIST:
		return "EEXIST"
	case syscall.ENOTCONN:
		return "ENOTCONN"
	}
	return fmt.Sprintf("errno %d (%v)", int(e), e)
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "ktls-probe:", err)
	os.Exit(2)
}
