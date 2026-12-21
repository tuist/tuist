#!/bin/bash
# Runs as root inside the Ubuntu 24.04 arm64 guest (build.sh) and turns it
# into the linux-arm64 sandbox template: an arm64 Linux sandbox on a rack Mac
# whose guest has /dev/kvm through Apple's nested virtualization, so QEMU and
# Android emulators run hardware-accelerated.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive

# The 6.8 GA kernel. With the 7.0 HWE kernel a nested guest on macOS 27 locks
# up in its GICv3 code; 6.8 ran KVM at native speed on ber1-runner-b01. GRUB
# boots it by default, and finish.sh purges the other kernels once 6.8 runs:
# purging the running kernel here would stop at a prompt.
apt-get update
apt-get install -y --no-install-recommends linux-generic
apt-get purge -y 'linux-generic-hwe-*' 'linux-image-generic-hwe-*' 'linux-headers-generic-hwe-*' 2>/dev/null || true
kernel=$(find /boot -name 'vmlinuz-6.8.*-generic' | sort -V | tail -1)
kernel=${kernel#/boot/vmlinuz-}
echo "GRUB_DEFAULT=\"Advanced options for Ubuntu>Ubuntu, with Linux $kernel\"" >/etc/default/grub.d/99-tuist-kernel.cfg
update-grub

# Sandboxes are short-lived clones: background apt work would only take the
# CPU and the dpkg lock from the user.
systemctl disable --now apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service 2>/dev/null || true

apt-get install -y --no-install-recommends \
	ca-certificates curl git unzip xz-utils cloud-guest-utils \
	qemu-system-arm qemu-efi-aarch64 qemu-utils ipxe-qemu
apt-get clean
rm -rf /var/lib/apt/lists/*

# The sandbox user, as on the macOS template. tart-kubelet's guest bridge runs
# as it, and it opens /dev/kvm through the kvm group.
if ! id runner >/dev/null 2>&1; then
	useradd --create-home --shell /bin/bash runner
fi
usermod -aG kvm runner
echo 'runner ALL=(ALL) NOPASSWD:ALL' >/etc/sudoers.d/runner
chmod 0440 /etc/sudoers.d/runner
install -d -o runner -g runner /home/runner/work

# Let nested guests' RAM use huge pages. crosvm (Cuttlefish) backs it with a
# memfd it madvises, and Ubuntu leaves shmem huge pages off; on 4 KB pages each
# nested stage-2 fault is so costly that Android 17 did not boot in 20 minutes
# on ber1-runner-b01, where with huge pages it boots in about 2.
echo 'w /sys/kernel/mm/transparent_hugepage/shmem_enabled - - - - advise' >/etc/tmpfiles.d/tuist-shmem-hugepages.conf

# Tart shares every --dir under one VirtioFS tag; macOS mounts it under
# /Volumes/My Shared Files, this image at /mnt/shared (tart-kubelet linux.go).
install -d /mnt/shared
grep -q 'com.apple.virtio-fs.automount' /etc/fstab ||
	echo 'com.apple.virtio-fs.automount /mnt/shared virtiofs rw,nofail 0 0' >>/etc/fstab

# Grow the root file system into the disk build.sh sized.
root=$(findmnt -no SOURCE /)
disk=/dev/$(lsblk -no PKNAME "$root")
growpart "$disk" "${root##*[!0-9]}" || true
resize2fs "$root"

# build.sh stops the VM next, and tart stop can power it off before the page
# cache reaches the disk, which would drop the group and fstab edits above.
sync
