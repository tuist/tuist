//go:build !linux

package main

import (
	"fmt"
	"os"
)

func main() {
	fmt.Fprintln(os.Stderr, "sbx-boot is the Linux guest's initramfs init and only runs there")
	os.Exit(1)
}
