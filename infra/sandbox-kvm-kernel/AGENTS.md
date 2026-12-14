# sandbox-kvm-kernel

The Firecracker sandbox guest kernel with KVM built in, so a sandbox can run
x86_64 Android emulators (cloud Android emulators). It is the kernel
`infra/sandbox-image` boots by default (`KERNEL_URL`, Firecracker CI's
6.1.155), rebuilt from the same source and config plus `kvm.conf`; nothing
else changes. The default kernel sets only `CONFIG_KVM_GUEST`, so a sandbox
never has `/dev/kvm` without this one.

- `release.env` pins the source: Amazon Linux's microVM kernel tag that
  Firecracker CI builds from, and the commit it must resolve to. Kernel.org's
  6.1.155 is not the same kernel: it lacks `SYSGENID`, `VMCLOCK` and Amazon's
  driver updates. It also pins Firecracker CI's config by SHA-256.
- `.github/workflows/sandbox-kvm-kernel.yml` builds it on PRs and on `main`
  publishes `vmlinux-<kernel>-kvm-<revision>`, its `.config` and `.sha256` as
  the immutable `sandbox-kvm-kernel@<kernel>-<revision>` release, which
  `infra/sandbox-image/android-kernel` names for the `android` template.
  Bump `REVISION` to publish a changed kernel, then that file.
- `build.sh <out>` merges `kvm.conf` onto that config, runs `olddefconfig`,
  fails when a fragment symbol did not survive it, and builds `vmlinux`.
  Needs gcc, make, flex, bison, bc, libelf-dev and libssl-dev; about 3
  minutes on 16 cores.

Hosts already load `kvm_amd` with nested virtualization for Kata runners,
and Firecracker passes `svm` to guests because sandboxd sets no CPU template.
Proven on staging on 2026-12-14 (`validation/validate-android-emulator.sh`
in sandboxd): a server-placed sandbox on this kernel had `/dev/kvm` with
nested paging, the emulator's `-accel-check` found KVM usable, and two API 34
x86_64 emulators cold booted in 21 and 23 s.

Never pause a sandbox while an emulator runs. Firecracker snapshots carry no
nested state: on restore the guest kernel overflowed its stack in
`exc_page_fault` under the emulator's KVM ioctl and panicked, and sandboxd
fell back to a cold boot on the sandbox's disks a minute later, losing its
memory. Save the emulator first (`adb emu avd snapshot save`, 2.6 s, 1.2 GB),
stop it, and start it again from that snapshot after the resume (loaded in
2 s).
