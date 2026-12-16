package bootstrap

import (
	"context"
	"fmt"
	"sort"
	"strings"

	"golang.org/x/crypto/ssh"
)

// SandboxStorePath is tart-kubelet's macOS sandbox store
// (infra/tart-kubelet/macos-sandboxes.md, "Runtime, identity and recovery").
const SandboxStorePath = "/var/lib/tart-userdata/.macos-sandboxes"

// SandboxState lists what in a host's macOS sandbox store is bound to the Node
// that made it: a journal per sandbox (records/<id>.json) and the VM of each
// sandbox (tart/vms/sbx-<id>). tart-kubelet refuses every VM launch on a Node
// whose UID differs from the one these name ("sandbox journal ownership
// mismatch"), so a host must not change hands while any are left. Warm VMs
// (sbw-) are disposable and not listed.
func SandboxState(ctx context.Context, cfg Config) ([]string, string, error) {
	signer, err := ssh.ParsePrivateKey(cfg.SSHPrivateKey)
	if err != nil {
		return nil, "", fmt.Errorf("parse ssh key: %w", err)
	}
	hk := NewHostKeyState(cfg.KnownHostFingerprint)
	client, err := Dial(cfg.IP, cfg.SSHUser, signer, hk)
	if err != nil {
		return nil, "", err
	}
	defer client.Close()
	out, err := RunCommandOutput(ctx, client, renderSandboxStateScript(SandboxStorePath), nil)
	if err != nil {
		return nil, hk.Observed(), fmt.Errorf("list the host's macOS sandboxes: %w", err)
	}
	return parseSandboxState(out), hk.Observed(), nil
}

// renderSandboxStateScript prints one line per journal (journal:<id>) and per
// sandbox VM (vm:<name>). It only reads. The store belongs to the SSH user,
// which tart-kubelet runs as. A directory that is missing holds nothing; one
// that cannot be read fails the script, so an unreadable store never reads as
// an empty one.
func renderSandboxStateScript(root string) string {
	return fmt.Sprintf(`set -eu
root=%[1]s
if [ -d "$root/records" ]; then
  entries="$(ls -1 "$root/records")"
  printf '%%s\n' "$entries" | sed -n 's/\.json$//p' | sed 's/^/journal:/'
fi
if [ -d "$root/tart/vms" ]; then
  entries="$(ls -1 "$root/tart/vms")"
  printf '%%s\n' "$entries" | sed -n 's/^sbx-/vm:sbx-/p'
fi
`, shellQuote(root))
}

func parseSandboxState(out string) []string {
	var items []string
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimSpace(line)
		if strings.HasPrefix(line, "journal:") || strings.HasPrefix(line, "vm:") {
			items = append(items, line)
		}
	}
	sort.Strings(items)
	return items
}
