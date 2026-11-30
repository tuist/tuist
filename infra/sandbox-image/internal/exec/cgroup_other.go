//go:build !linux

package exec

import osexec "os/exec"

// intoCgroup does nothing: only Linux guests have cgroups.
func (r *Registry) intoCgroup(*osexec.Cmd) {}
