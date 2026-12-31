# sandbox-kvm-kernel

- `build.sh <out>` builds both Firecracker kernels. Only Android gets `kvm.conf` for nested virtualization. Install gcc, make, flex, bison, bc, libelf-dev and libssl-dev.
- `release.env` pins Linux stable and Firecracker CI's config by SHA-256. Keep the Amazon microVM driver commit paired with its upstream base so the driver diff excludes unrelated stable updates.
- `.github/workflows/sandbox-kvm-kernel.yml` publishes `sandbox-kvm-kernel@<kernel>-<revision>` on `main`. Bump `REVISION` for changes on the same kernel. After publication, verify the released binaries and pin the `default` URL and SHA-256 in `infra/sandbox-image/Dockerfile` and the `kvm` pair in `infra/sandbox-image/android-kernel`. Local builds can have different checksums.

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
