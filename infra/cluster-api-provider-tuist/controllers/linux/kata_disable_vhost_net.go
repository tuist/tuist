package linux

import "fmt"

// Mitigates CVE-2026-137688 (qemu-project/qemu#4940), a use-after-free in QEMU's
// vhost-net handling that a root guest can trigger. Kata enables vhost-net by
// default. With disable_vhost_net = true it starts QEMU without vhost=on or
// vhost-net descriptors, so virtio-net runs in QEMU's userspace datapath. That
// costs some network throughput and host CPU, which we have not measured.
//
// This covers vhost-net only: other vhost devices, such as the vsock device
// Kata's agent uses, are unchanged. Kata reads the setting when it creates a
// sandbox, so a VM that is already running, an idle warm runner included, keeps
// vhost-net until it is replaced.
//
// It runs before the other host setup steps, so a failure in one of them cannot
// hold it back. Remove it once kataVersion and the Hetzner worker's pre-bake
// ship a fixed QEMU. Keep in sync with the Hetzner worker's cloud-init files
// (infra/k8s/clusters/bare-metal.yaml).
const kataDisableVhostNetDropInPath = "/opt/kata/share/defaults/kata-containers/config.d/50-tuist-disable-vhost-net.toml"

// A var, like kataVirtiofsDropIn, so the host-config revision test can mutate
// it and prove a change re-runs the in-place repair on existing hosts.
var kataDisableVhostNetDropIn = `# Written by cluster-api-provider-tuist (CVE-2026-137688): run
# virtio-net in QEMU's userspace datapath instead of vhost-net.
[hypervisor.qemu]
disable_vhost_net = true
`

func kataDisableVhostNetSetup(sudo string) string {
	return fmt.Sprintf(`%sbash -s <<'TUIST_KATA_DISABLE_VHOST_NET'
set -euo pipefail
install -d %s
cat > %s <<'TUIST_KATA_DISABLE_VHOST_NET_DROPIN'
%sTUIST_KATA_DISABLE_VHOST_NET_DROPIN
TUIST_KATA_DISABLE_VHOST_NET
`, sudo, "/opt/kata/share/defaults/kata-containers/config.d", kataDisableVhostNetDropInPath, kataDisableVhostNetDropIn)
}
