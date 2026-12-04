// sbx-imagebuild turns a linux/amd64 OCI image layout into a sandbox template
// (rootfs.ext4 and metadata.json) without running anything from the image.
//
//	sbx-imagebuild -layout DIR -out DIR -template NAME -kernel 6.1.155 -guest-bin DIR
package main

import (
	"flag"
	"fmt"
	"os"
	"path/filepath"

	"github.com/tuist/tuist/infra/sandbox-image/internal/imagebuild"
)

func main() {
	var opts imagebuild.Options
	var guestBin, templatePrepare string
	var maxContentGiB int64
	flag.StringVar(&opts.Layout, "layout", "", "OCI image layout directory holding one linux/amd64 image")
	flag.StringVar(&opts.OutDir, "out", "", "directory for rootfs.ext4 and metadata.json")
	flag.StringVar(&opts.TemplateName, "template", "default", "template name recorded in metadata.json")
	flag.StringVar(&opts.Kernel, "kernel", "", "kernel version recorded in metadata.json")
	flag.StringVar(&opts.RootfsSource, "rootfs-source", "", "what the rootfs is built from apart from the tools drive's binaries, recorded in metadata.json")
	flag.StringVar(&guestBin, "guest-bin", "", "directory with sbx-init, sbx-agent, sbx-worker and sbx-executor")
	flag.StringVar(&templatePrepare, "template-prepare", "", "scripts/template-prepare.sh")
	flag.BoolVar(&opts.EmbeddedExecutor, "embedded-executor", false, "add /etc/tuist-embedded-executor")
	flag.StringVar(&opts.Mkfs, "mkfs", "mkfs.ext4", "mkfs.ext4 with tarball support (e2fsprogs 1.47.1+ built with libarchive)")
	flag.Int64Var(&maxContentGiB, "max-content-gib", 64, "largest flattened image accepted, in GiB of file content")
	flag.IntVar(&opts.Limits.Entries, "max-entries", 4_000_000, "most paths a flattened image may hold")
	flag.Parse()
	if opts.Layout == "" || opts.OutDir == "" || opts.Kernel == "" || guestBin == "" || templatePrepare == "" {
		flag.Usage()
		os.Exit(2)
	}
	opts.Limits.ContentBytes = maxContentGiB << 30
	opts.Log = os.Stderr
	opts.GuestFiles = []imagebuild.GuestFile{
		{Path: "/sbin/sbx-init", From: filepath.Join(guestBin, "sbx-init"), Mode: 0o755},
		{Path: "/usr/local/bin/sbx-agent", From: filepath.Join(guestBin, "sbx-agent"), Mode: 0o755},
		{Path: "/usr/local/bin/sbx-worker", From: filepath.Join(guestBin, "sbx-worker"), Mode: 0o755},
		{Path: "/usr/local/bin/sbx-executor", From: filepath.Join(guestBin, "sbx-executor"), Mode: 0o755},
		{Path: "/usr/local/bin/sbx-template-prepare", From: templatePrepare, Mode: 0o755},
	}
	meta, err := imagebuild.Build(opts)
	if err != nil {
		fmt.Fprintln(os.Stderr, "sbx-imagebuild:", err)
		os.Exit(1)
	}
	fmt.Printf("built template %s from %s\n", meta.Name, meta.ImageDigest)
}
