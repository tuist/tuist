//go:build linux

package exec

import (
	osexec "os/exec"
	"syscall"
)

// intoCgroup starts the command directly in the registry's cgroup
// (CLONE_INTO_CGROUP), so no process of it runs outside the cap even briefly.
func (r *Registry) intoCgroup(cmd *osexec.Cmd) {
	if r.Cgroup == nil {
		return
	}
	if cmd.SysProcAttr == nil {
		cmd.SysProcAttr = &syscall.SysProcAttr{}
	}
	cmd.SysProcAttr.UseCgroupFD = true
	cmd.SysProcAttr.CgroupFD = int(r.Cgroup.Fd())
}
