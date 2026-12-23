# Patched Firecracker

The sandboxd image builds Firecracker v1.16.2 from upstream commit
`911f019ed7bbe99798729632b75f90982227c541` with the patches in this directory.
The Dockerfile checks the source commit, uses the release's Rust toolchain,
builds a static musl binary, and runs the memory unit tests. Jailer and
snapshot-editor still come from the checksum-verified upstream release.

`0001-track-discarded-pages.patch` records discards separately from written
pages. Without it, Diff snapshots merged onto an earlier memory image retain
the old contents of pages the guest freed, inflating subsequent archives.
An untouched discarded page is written as explicit zeros, without reading
guest memory; a page written after its discard is copied normally. Both dirty
tracking and the untracked residency-based Diff mode include the discards.
The record is consumed only after the snapshot has been written and synced.

This replaces the dirty-marking approach rejected in
[firecracker-microvm/firecracker#6535](https://github.com/firecracker-microvm/firecracker/pull/6535#issuecomment-7416404468):
reading discarded pages back can allocate memfd/hugetlbfs memory or invoke
a UFFD handler. The manual KVM dirty-log clearing mechanism is adapted from
the upstream [snapshot-improvements prototype](https://github.com/marco-marangoni/firecracker/tree/cb7bc9c8f631e6412a1999158e3cd53d69546f82),
not a merged upstream fix. It clears only the discarded pages, before the
discard, preserving neighboring and subsequent writes. The seccomp filter
allows that specific ioctl. Hosts lacking manual dirty-log protection retain
the old KVM marks, so correctness is preserved but some zero pages may still
be copied. Shared memfd discards use `MADV_REMOVE` to release backing pages.
This does not add SharedMemfd APIs or change huge-page discard alignment rules.
Upstream tracks the complete fix in [#6494](https://github.com/firecracker-microvm/firecracker/issues/6494).

The binary keeps its v1.16.2 version and snapshot format. Existing memory
images can be restored without a version-triggered cold boot. Previously
retained free pages are reclaimed once the guest reports them again; this
does not rewrite existing archives.

## Validation and rollout

Dispatch `sandbox-orbs-validation.yml` with `diff_freed_pages=true`. The KVM
test runs the actual production image without a binary override for the
patched case. Stock Diff and Full controls use the Dockerfile's
`firecracker-stock-binary` target. It also upgrades a stock snapshot to the
patched binary, checks freed-memory compaction, repeats with UFFD resumes,
and restores each resulting image to verify live data and another 2 GiB
allocation, then snapshots and restores that rewritten memory again.

The exported `firecracker-validation-tests` target runs KVM tests from the
same source: real vCPU writes before and after discards, neighboring dirty
pages in the same bitmap word, Diff-versus-Full equality in both tracking
modes, shared memfd allocation counts, and an active UFFD handler that must
receive no snapshot-induced page faults. Memory tests protect discarded pages
with `PROT_NONE` to reject guest reads and check a failed write followed by retry.

Moving only the daemon image does not update Firecracker when `vmm` is enabled:
the separately pinned `sandboxes.vmm.image.tag`, with its digest, selects the
binary VMs run.
Promote the new image through the managed environment pins and the normal
deployment gates. Changing the vmm pin replaces the Pod through the existing
pause-and-restore updater, rather than handing VMs over to the old vmm.

Rollback uses the preceding vmm image pin and daemon image through the normal
deployment process. No snapshot format migration is needed, but reverting
the binary reintroduces the stale-page behavior for future Diff snapshots.

Once an upstream release includes the fix, update the release pins, remove
the source-build stage and patch, and return to the official binary. Re-run
the restore validation for that release.
