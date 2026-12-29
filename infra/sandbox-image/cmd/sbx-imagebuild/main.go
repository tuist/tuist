// sbx-imagebuild turns a linux/amd64 OCI image layout into a sandbox template
// (rootfs.ext4 and metadata.json) without running anything from the image.
//
//	sbx-imagebuild -layout DIR -out DIR -template NAME -kernel 6.1.155 -guest-bin DIR
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"

	"github.com/tuist/tuist/infra/sandbox-image/internal/imagebuild"
)

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "sbx-imagebuild:", err)
		os.Exit(1)
	}
}

func run() (err error) {
	var opts imagebuild.Options
	var guestBin, templatePrepare, source, uploadURLFile, resultFile, registryHost, registryTokenFile string
	var maxContentGiB int64
	var timeout time.Duration
	flag.StringVar(&source, "source", "", "anonymous docker.io/ghcr.io source pinned by SHA-256 (instead of -layout)")
	flag.StringVar(&registryHost, "registry-host", "", "Tuist's account image registry; a -source there is pulled with -registry-token-file")
	flag.StringVar(&registryTokenFile, "registry-token-file", "", "file containing a pull token for the -source repository on -registry-host")
	flag.StringVar(&uploadURLFile, "upload-url-file", "", "file containing one presigned artifact PUT URL")
	flag.StringVar(&resultFile, "result-file", "", "write completed artifact metadata here after uploading")
	flag.DurationVar(&timeout, "timeout", 0, "whole build deadline (source builds default to and cannot exceed 20m)")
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
	if resultFile != "" {
		// The server shows this message to the image's owner, so a failed
		// build explains itself instead of reporting only a failure code.
		defer func() {
			if err != nil {
				encoded, _ := json.Marshal(map[string]string{"error": failureMessage(err)})
				_ = os.WriteFile(resultFile, encoded, 0o600)
			}
		}()
	}
	if (uploadURLFile == "") != (resultFile == "") {
		return fmt.Errorf("upload-url-file and result-file must be supplied together")
	}
	if (opts.Layout == "") == (source == "") || opts.OutDir == "" || opts.Kernel == "" || guestBin == "" || templatePrepare == "" || timeout < 0 || maxContentGiB <= 0 || maxContentGiB > 64 {
		flag.Usage()
		return fmt.Errorf("invalid build options")
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	if source != "" && (timeout == 0 || timeout > 20*time.Minute) {
		timeout = 20 * time.Minute
	}
	if timeout > 0 {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, timeout)
		defer cancel()
	}
	opts.Context = ctx
	if source != "" {
		work, err := os.MkdirTemp("", "imagebuild-")
		if err != nil {
			return err
		}
		defer os.RemoveAll(work)
		opts.Layout = filepath.Join(work, "layout")
		var private *imagebuild.Private
		if registryHost != "" {
			token, err := os.ReadFile(registryTokenFile)
			if err != nil {
				return fmt.Errorf("cannot read registry token")
			}
			private = &imagebuild.Private{Host: registryHost, Token: strings.TrimSpace(string(token))}
		}
		if err := imagebuild.Pull(ctx, source, opts.Layout, 4<<30, private); err != nil {
			return err
		}
		opts.RootfsSource = source
		// Customer builds have tighter bounds than trusted release builds.
		if maxContentGiB > 8 {
			maxContentGiB = 8
		}
		if opts.Limits.Entries > 1_000_000 {
			opts.Limits.Entries = 1_000_000
		}
		opts.Limits.ExpandedBytes = 12 << 30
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
		return err
	}
	if uploadURLFile != "" {
		url, err := os.ReadFile(uploadURLFile)
		if err != nil {
			return fmt.Errorf("cannot read upload URL")
		}
		result, err := imagebuild.Publish(ctx, opts.OutDir, strings.TrimSpace(string(url)), meta)
		if err != nil {
			return err
		}
		encoded, _ := json.Marshal(result)
		if err := os.WriteFile(resultFile, encoded, 0o600); err != nil {
			return err
		}
	}
	fmt.Printf("built template %s from %s\n", meta.Name, meta.ImageDigest)
	return nil
}

var urlPattern = regexp.MustCompile(`[a-zA-Z][a-zA-Z0-9+.-]*://\S+`)

// failureMessage bounds an error for the termination message, which
// Kubernetes caps at 4096 bytes, and drops any URL in case one ever
// carries a presigned signature.
func failureMessage(err error) string {
	message := strings.ToValidUTF8(urlPattern.ReplaceAllString(err.Error(), "<url>"), "")
	if len(message) > 1024 {
		message = strings.ToValidUTF8(message[:1024], "") + "…"
	}
	return message
}
