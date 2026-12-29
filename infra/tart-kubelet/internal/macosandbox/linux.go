package macosandbox

import (
	"context"
	"fmt"
	"log/slog"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Linux templates (`linux-*`, such as linux-arm64) boot an arm64 Linux image
// with nested virtualization, so the guest has /dev/kvm and QEMU or an
// Android emulator runs hardware-accelerated. Apple offers nested
// virtualization to Linux guests only, on M3 or later.
//
// They run beside the macOS templates with fewer features. Saving a nested
// VM's state is unproven, so the VM boots without --suspendable, a pause keeps
// it in memory, and a Linux sandbox has no warm VMs, disk snapshots,
// checkpoints or archives. The workspace is a directory on the root disk, so
// the workspace size is not enforced.
const linuxTemplatePrefix = "linux-"

func linuxTemplate(name string) bool { return strings.HasPrefix(name, linuxTemplatePrefix) }

// The image mounts Tart's directory shares (tag com.apple.virtio-fs.automount)
// here, as macOS mounts them under /Volumes/My Shared Files.
const linuxShares = "/mnt/shared"

// linuxGuestBridge is guestBridge for the Linux image: the Linux build of the
// tools, which installTools keeps in the share's linux directory, and GNU cp,
// which has no -X.
var linuxGuestBridge = strings.NewReplacer(
	`"/Volumes/My Shared Files/sandbox-tools"`, linuxShares+"/sandbox-tools/linux",
	"/bin/cp -X", "/bin/cp",
	"PATH=/opt/homebrew/bin:", "PATH=",
).Replace(guestBridge)

func (r *Record) bridge() string {
	if linuxTemplate(r.Template) {
		return linuxGuestBridge
	}
	return guestBridge
}

// linuxWorkspace makes the sandbox user's workspace on the root disk.
const linuxWorkspace = `set -eu
/usr/bin/sudo -n /usr/bin/install -d -o runner -g runner /home/runner/work`

// nameLinuxGuest is nameGuest for a Linux guest.
func (t *TartRuntime) nameLinuxGuest(ctx context.Context, r *Record) {
	if r.Hostname == "" {
		return
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	out, err := t.client(r).Exec(ctx, r.VMName(), "/usr/bin/sudo", "-n", "/usr/bin/hostnamectl", "hostname", r.Hostname)
	if err != nil {
		slog.Warn("Linux sandbox hostname not set", "sandbox_id", r.SandboxID, "hostname", r.Hostname, "error", err, "output", strings.TrimSpace(string(out)))
	}
}

// nestedVirtualization reports whether this host can give a Linux guest
// nested virtualization: Apple Silicon M3 or later.
var nestedVirtualization = func() bool {
	out, err := exec.Command("/usr/sbin/sysctl", "-n", "machdep.cpu.brand_string").Output()
	return err == nil && nestedChip(string(out))
}

func nestedChip(brand string) bool {
	m := regexp.MustCompile(`^Apple M(\d+)`).FindStringSubmatch(strings.TrimSpace(brand))
	if m == nil {
		return false
	}
	generation, _ := strconv.Atoi(m[1])
	return generation >= 3
}

// hostTemplates drops the Linux templates a host without nested
// virtualization cannot run, so it neither prepares nor reports them.
func hostTemplates(configured []TemplateConfig, nested bool) []TemplateConfig {
	if nested {
		return configured
	}
	served := make([]TemplateConfig, 0, len(configured))
	for _, t := range configured {
		if linuxTemplate(t.Template) {
			slog.Info("host lacks nested virtualization, skipping Linux template", "template", t.Template)
			continue
		}
		served = append(served, t)
	}
	return served
}

var errLinuxCheckpoint = fmt.Errorf("Linux sandboxes cannot be checkpointed: a pause keeps them in memory")
