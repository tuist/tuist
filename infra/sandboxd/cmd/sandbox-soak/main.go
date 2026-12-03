// Command sandbox-soak runs Linux sandboxes on one staging node through many
// lifecycle cycles for hours and checks that their guests' memory survives
// every one of them. validation/soak.sh builds it, copies it into the
// sandboxd Pod's vmm container and starts `sandbox-soak run` there, against
// the daemon's admin API. The same binary is copied into every guest, where
// `hold`, `ctl` and `burst` keep, check and stress guest memory.
//
// Neither production bug it is after needed scale, both needed cycles: the
// balloon re-inflation that ran Firecracker out of VMAs took bursts that
// scatter a guest's free memory, and the lost-diff-snapshot corruption
// (10c254d2b5) took pauses cancelled mid-snapshot or VMs handed over.
package main

import (
	"fmt"
	"os"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: sandbox-soak run|hold|ctl|burst [flags]")
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "run":
		os.Exit(run(os.Args[2:]))
	case "hold":
		err = hold(os.Args[2:])
	case "ctl":
		err = ctl(os.Args[2:])
	case "burst":
		err = burst(os.Args[2:])
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
