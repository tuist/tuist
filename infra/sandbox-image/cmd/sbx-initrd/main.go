// sbx-initrd writes the guest's initramfs: sbx-boot as /init and the
// directories and console it needs (internal/toolsdrive).
//
//	sbx-initrd -init sbx-boot -out initrd
package main

import (
	"bufio"
	"flag"
	"fmt"
	"os"

	"github.com/tuist/tuist/infra/sandbox-image/internal/toolsdrive"
)

func main() {
	initPath := flag.String("init", "", "sbx-boot binary")
	out := flag.String("out", "", "initramfs to write")
	flag.Parse()
	if *initPath == "" || *out == "" {
		flag.Usage()
		os.Exit(2)
	}
	if err := write(*initPath, *out); err != nil {
		fmt.Fprintln(os.Stderr, "sbx-initrd:", err)
		os.Exit(1)
	}
}

func write(initPath, out string) error {
	init, err := os.ReadFile(initPath)
	if err != nil {
		return err
	}
	f, err := os.Create(out)
	if err != nil {
		return err
	}
	w := bufio.NewWriter(f)
	if err := toolsdrive.WriteInitrd(w, init); err != nil {
		f.Close()
		return err
	}
	if err := w.Flush(); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}
