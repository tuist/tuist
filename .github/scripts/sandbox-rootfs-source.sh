#!/usr/bin/env bash
set -euo pipefail

# Names what a template's rootfs is built from, recorded in its metadata.json
# as rootfs_source. sandboxd boots a repository disk snapshot of an older
# template tag with the node's current kernel, initramfs and tools drive when
# both name the same source, so only a change to the rootfs's own inputs makes
# those snapshots unusable. Left out: documentation, tests, the Go code of the
# binaries the tools drive binds over the rootfs (sbx-boot, sbx-init,
# sbx-agent, sbx-worker, sbx-executor) and of other images (the remote
# execution gateway, the macOS bridge), the remote execution benchmarks, which
# never enter the image, and the Tuist CLI pin the drive carries. Remote
# execution pins actions to this value too (`tuist-image`), so a change here
# makes every customer rerun `tuist bazel setup --remote-execution`. A guest
# binary that needs something new in the rootfs changes an input below with it
# (usually the Dockerfile).
source_sha=$(git log -1 --format=%H HEAD -- \
  infra/sandbox-image \
  .github/scripts/sandbox-rootfs-source.sh \
  ':(exclude,glob)**/AGENTS.md' \
  ':(exclude,glob)**/CLAUDE.md' \
  ':(exclude,glob)**/README.md' \
  ':(exclude,glob)**/*_test.go' \
  ':(exclude)infra/sandbox-image/remote-execution.md' \
  ':(exclude)infra/sandbox-image/tuist-cli.env' \
  ':(exclude)infra/sandbox-image/benchmarks' \
  ':(exclude)infra/sandbox-image/cmd/sbx-agent' \
  ':(exclude)infra/sandbox-image/cmd/sbx-boot' \
  ':(exclude)infra/sandbox-image/cmd/sbx-executor' \
  ':(exclude)infra/sandbox-image/cmd/sbx-init' \
  ':(exclude)infra/sandbox-image/cmd/sbx-initrd' \
  ':(exclude)infra/sandbox-image/cmd/sbx-macos' \
  ':(exclude)infra/sandbox-image/cmd/sbx-worker' \
  ':(exclude)infra/sandbox-image/cmd/reapi-gateway' \
  ':(exclude)infra/sandbox-image/internal/agent' \
  ':(exclude)infra/sandbox-image/internal/exec' \
  ':(exclude)infra/sandbox-image/internal/executiongateway' \
  ':(exclude)infra/sandbox-image/internal/executor' \
  ':(exclude)infra/sandbox-image/internal/guest' \
  ':(exclude)infra/sandbox-image/internal/protocol' \
  ':(exclude)infra/sandbox-image/internal/reapi' \
  ':(exclude)infra/sandbox-image/internal/sysconfig' \
  ':(exclude)infra/sandbox-image/internal/toolsdrive')
if [[ ! "$source_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "Cannot resolve sandbox rootfs source commit" >&2
  exit 1
fi
printf 'sha-%s\n' "${source_sha:0:12}"
