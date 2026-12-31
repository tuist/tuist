#!/usr/bin/env bash
# Builds the sandbox guest kernels with and without nested KVM.
# Usage: build.sh <output-dir>. Needs the kernel build dependencies installed
# (gcc, make, flex, bison, bc, libelf-dev, libssl-dev).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="$(mkdir -p "$1" && cd "$1" && pwd)"
# shellcheck source=release.env
. "$here/release.env"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

src="$work/linux-$KERNEL_VERSION"
curl -fsSL --retry 3 -o "$work/linux.tar.xz" "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$KERNEL_VERSION.tar.xz"
echo "$KERNEL_SOURCE_SHA256  $work/linux.tar.xz" | sha256sum -c -
tar -xJf "$work/linux.tar.xz" -C "$work"
git init -q --bare "$work/drivers"
git -C "$work/drivers" fetch -q --depth 1 https://github.com/amazonlinux/linux.git "$DRIVER_BASE" "$DRIVER_COMMIT"
git -C "$work/drivers" diff "$DRIVER_BASE" "$DRIVER_COMMIT" -- \
  drivers/{misc,ptp}/{Kconfig,Makefile} drivers/misc/sysgenid.c drivers/ptp/ptp_vmclock.c \
  drivers/virt/vmgenid.c include/uapi/linux/{sysgenid,vmclock-abi}.h | git -C "$src" apply --whitespace=nowarn
curl -fsSL --retry 3 -o "$work/base.config" "$BASE_CONFIG_URL"
echo "$BASE_CONFIG_SHA256  $work/base.config" | sha256sum -c -

for variant in default kvm; do
  cp "$work/base.config" "$src/.config"
  if [[ $variant == kvm ]]; then
    cat "$here/kvm.conf" >> "$src/.config"
  fi
  make -C "$src" olddefconfig >/dev/null
  for symbol in SYSGENID VMGENID PTP_1588_CLOCK_VMCLOCK VIRTIO_VSOCKETS VIRTIO_PMEM FS_DAX; do
    grep -qx "CONFIG_$symbol=y" "$src/.config" || { echo "$symbol missing from $variant" >&2; exit 1; }
  done
  if [[ $variant == kvm ]]; then
    while read -r setting; do
      [[ $setting == CONFIG_* ]] || continue
      grep -Fxq "$setting" "$src/.config" || { echo "$setting missing from $variant" >&2; exit 1; }
    done < "$here/kvm.conf"
  elif grep -q '^CONFIG_KVM=' "$src/.config"; then
    echo 'Unexpected KVM support in default kernel' >&2
    exit 1
  fi
  make -C "$src" -j"$(nproc)" vmlinux >/dev/null
  name="vmlinux-$KERNEL_VERSION-$variant-$REVISION"
  cp "$src/vmlinux" "$out/$name"
  cp "$src/.config" "$out/$name.config"
  (cd "$out" && sha256sum "$name" | tee "$name.sha256")
done
