# kata-kvm-kernel

Kata's x86_64 guest kernel with KVM built in, used by ordinary managed Linux
runner pools by default. `runnersFleetLinux.nestedVirtualization.defaultEnabled`
is the internal rollback switch; Android emulators need no special profile. Stock Kata guest kernels set
only `CONFIG_KVM_GUEST` and have no module support, so a Kata guest can
never expose `/dev/kvm` without this kernel.

- `kvm.conf` is the only delta: `CONFIG_VIRTUALIZATION`, `CONFIG_KVM`,
  `CONFIG_KVM_AMD`, `CONFIG_KVM_INTEL` and `CONFIG_KVM_IOAPIC`, all `=y`.
  Kata merges fragments onto allnoconfig, so every KVM sub-option the
  fragment does not name is off; without `KVM_IOAPIC`, `KVM_CREATE_IRQCHIP`
  fails with ENOTTY and an emulator stalls before booting (revision 1).
- `build.sh <out>` clones the Kata release in `release.env`, drops the
  fragment into `tools/packaging/kernel/configs/fragments/x86_64/`, and runs
  `build-kernel.sh` with the flags kata-static uses for the default x86_64
  kernel (`-x -m`). `build-kernel.sh` fails when a requested symbol is not
  in the final `.config`, and the script checks the five symbols again.
- `check-kvm.sh` runs inside a Kata container given `/dev/kvm` and, as root
  and as `nobody`, creates a VM, its in-kernel irqchip and a vCPU.
- `.github/workflows/kata-kvm-kernel.yml` builds on PRs, verifies on a
  GitHub-hosted runner (a nested-virtualization VM) by booting a Kata
  container on the new kernel, and on `main` publishes
  `kata-kvm-kernel@<KATA_VERSION>-<REVISION>` with the kernel, its
  `.sha256` and its `.config`. A published revision is never rebuilt.

`KATA_VERSION` must match `kataVersion` in the CAPI provider
(`controllers/linux/linux_cloudinit.go`), and `kataKVMKernelRelease` in
`controllers/linux/kata_kvm.go` pins the release hosts install
(`TestKataKVMKernelMatchesKataVersion`). A Kata bump therefore means: bump
`release.env` (including `KATA_SHA256`, the kata-go-static archive's digest,
which the verify job and hosts check before unpacking it), merge, then bump
`kataVersion`, `kataKVMKernelRelease` and `kataStaticSHA256`
(`TestKataStaticSHA256MatchesKataKVMKernelRelease`).

The runner-pool end-to-end fixture lives in
[`android-smoke/`](android-smoke/AGENTS.md). Dispatch the staging Linux smoke
workflow with `nested_kvm=true` after deploying the controller, provider and
chart. It exercises the ordinary workflow queue and automatic host proof,
CDI allocation, unprivileged KVM, Gradle Managed Devices and Macrobenchmark.
