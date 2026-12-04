# Patched Firecracker

The sandboxd image builds Firecracker v1.16.2 from upstream commit
`911f019ed7bbe99798729632b75f90982227c541` with the patches in this directory.
The Dockerfile checks the source commit, uses the release's Rust toolchain,
builds a static musl binary, and runs the discard-range unit tests. Jailer and
snapshot-editor still come from the checksum-verified upstream release.

`0001-mark-discarded-ranges-dirty.patch` fixes balloon discards not entering
the dirty bitmap. Without it, Diff snapshots merged onto an earlier memory
image retain the old contents of pages the guest freed, inflating subsequent
archives. The fix is proposed upstream in
[firecracker-microvm/firecracker#6535](https://github.com/firecracker-microvm/firecracker/pull/6535).

The binary keeps its v1.16.2 version and snapshot format. Existing memory
images can be restored without a version-triggered cold boot. Previously
retained free pages are reclaimed once the guest reports them again; this
does not rewrite existing archives.

## Validation and rollout

Dispatch `sandbox-orbs-validation.yml` with `diff_freed_pages=true`. The KVM
test runs the actual production image without a binary override for the
patched case. Stock Diff and Full controls use the Dockerfile's
`firecracker-stock-binary` target. It also upgrades a stock snapshot to the
patched binary, checks freed-memory compaction, and restores each resulting
image to verify live data and another 2 GiB allocation.

Moving only the daemon image does not update Firecracker when `vmm` is enabled:
the separately pinned `sandboxes.vmm.image.tag` selects the binary VMs run.
Promote the new image through the managed environment pins and the normal
deployment gates. Changing the vmm pin replaces the Pod through the existing
pause-and-restore updater, rather than handing VMs over to the old vmm.

Rollback uses the preceding vmm image pin and daemon image through the normal
deployment process. No snapshot format migration is needed, but reverting
the binary reintroduces the stale-page behavior for future Diff snapshots.

Once an upstream release includes the fix, update the release pins, remove
the source-build stage and patch, and return to the official binary. Re-run
the restore validation for that release.
