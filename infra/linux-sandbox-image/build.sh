#!/bin/bash
# Builds the linux-arm64 sandbox template on a vm-image-builder Mac:
# clones the pinned Ubuntu 24.04 arm64 image, provisions it (provision.sh)
# through Tart's guest agent, reboots it into the 6.8 kernel, keeps only that
# kernel and checks the result.
#
#   build.sh <local VM name>
#
# .github/workflows/linux-sandbox-image.yml pushes the result. The template
# reaches hosts only through the rack fleet's linuxSandboxes values.
set -euo pipefail

name=${1:?usage: build.sh <local VM name>}
here=$(cd "$(dirname "$0")" && pwd)
# Ubuntu 24.04 arm64 with Tart's guest agent, the image the nested
# virtualization proof ran on (tuist-diag-vm start --linux).
base=ghcr.io/cirruslabs/ubuntu@sha256:a7d48cd6b781947ca17d11c32e8477ef9bc1ac2ada166683b6542583177ebd47
log=${RUNNER_TEMP:-/tmp}/$name.log
export TART_NO_AUTO_PRUNE=1

run_pid=
cleanup() {
	tart stop "$name" >/dev/null 2>&1 || true
	[ -z "$run_pid" ] || wait "$run_pid" 2>/dev/null || true
}
trap cleanup EXIT

boot() {
	tart run --no-graphics --no-audio "$name" >"$log" 2>&1 &
	run_pid=$!
	for _ in $(seq 1 90); do
		tart exec "$name" true >/dev/null 2>&1 && return 0
		sleep 2
	done
	echo "guest agent never answered" >&2
	tail -50 "$log" >&2
	return 1
}

stop() {
	tart stop "$name" --timeout 60
	wait "$run_pid" || true
	run_pid=
}

tart delete "$name" >/dev/null 2>&1 || true
tart clone "$base" "$name"
tart set "$name" --cpu 4 --memory 8192 --disk-size 64

boot
tart exec -i "$name" sudo bash -s <"$here/provision.sh"
stop

boot
kernel=$(tart exec "$name" uname -r)
echo "kernel: $kernel"
case "$kernel" in
6.8.*) ;;
*)
	echo "the template boots kernel $kernel, not 6.8" >&2
	exit 1
	;;
esac
tart exec "$name" sh -c '
	id -nG runner | grep -qw kvm || { echo "runner is not in the kvm group: $(id runner)" >&2; exit 1; }
	grep -q com.apple.virtio-fs.automount /etc/fstab || { echo "/etc/fstab has no virtiofs entry" >&2; cat /etc/fstab >&2; exit 1; }
	id -nG runner | grep -qw cvdnetwork || { echo "runner is not in the cvdnetwork group: $(id runner)" >&2; exit 1; }
	[ -x /opt/cuttlefish/bin/launch_cvd ] && [ -s /opt/cuttlefish/super.img ] || { echo "/opt/cuttlefish has no Cuttlefish build" >&2; ls /opt/cuttlefish >&2; exit 1; }
	# This VM has no nested virtualization; the emulator script starts the
	# service in a sandbox when it is not running yet.
	systemctl is-enabled --quiet cuttlefish-host-resources || { echo "cuttlefish-host-resources is not enabled" >&2; exit 1; }
	grep -q "\[advise\]" /sys/kernel/mm/transparent_hugepage/shmem_enabled || { echo "shmem huge pages are off: $(cat /sys/kernel/mm/transparent_hugepage/shmem_enabled)" >&2; exit 1; }
	# QEMU with its default devices, stopped before the first instruction: it
	# exits at once when a ROM they need is missing (efi-virtio.rom, ipxe-qemu).
	status=0; timeout 5 qemu-system-aarch64 -machine virt -cpu cortex-a57 -nographic -S -monitor none -serial none || status=$?
	[ "$status" -eq 124 ] || { echo "qemu-system-aarch64 exited with $status instead of running" >&2; exit 1; }
'
tart exec -i "$name" sudo bash -s <"$here/finish.sh"
stop
