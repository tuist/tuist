//go:build !linux

package reapi

import (
	"errors"
	"os"
	"os/exec"
)

func intoCgroup(*exec.Cmd, *os.File) error {
	return errors.New("cgroups need Linux")
}

// DiskStat is empty: block device statistics need Linux.
func DiskStat(string) string { return "" }
