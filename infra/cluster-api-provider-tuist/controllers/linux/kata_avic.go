package linux

import (
	"context"
	"fmt"
	"regexp"
	"strings"
	"time"

	corev1 "k8s.io/api/core/v1"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	bootstrap "github.com/tuist/tuist/infra/macos-host-bootstrap"
)

// AVIC lets an AMD CPU deliver interrupts between a guest's vCPUs without a
// VM exit. kvm_amd reads it only when it loads, and the module cannot unload
// while any VM holds it, so a running host changes it only once it is empty.
// The manager's --kata-avic sets what Kata hosts should run:
//
//   - KataAVICOn or KataAVICOff: a host on the other setting takes a rollout
//     slot (shared with the kubelet config re-push and the devmapper
//     conversion, so at most --linux-rollout-max-draining hosts are out at
//     once), is cordoned, waits until its jobs, sandboxes and remote execution
//     VMs are gone, reloads kvm_amd with the setting and is uncordoned.
//   - empty: nothing is reloaded, and a host holding a slot gives it back.
//     This is how a rollout is paused; KataAVICOff rolls it back.
//
// A host that does not empty within kataAVICDrainTimeout is given back and
// left for this boot. Its modprobe option (kataKVMSetup) applies the setting
// at its next boot. A reload that fails keeps the slot and the cordon, so a
// host that lost nested virtualization stops the rollout.
const (
	KataAVICOn  = "on"
	KataAVICOff = "off"

	// kataAVICAnnotation records what the host runs on this boot:
	// "<Y|N|absent|skipped-Y|skipped-N>@<boot ID>".
	kataAVICAnnotation = "tuist.dev/kata-avic"
	// kataAVICDrainingAnnotation holds a rollout slot while the host drains:
	// "<cordoned|was-cordoned> <RFC 3339 time the slot was taken>".
	kataAVICDrainingAnnotation = "tuist.dev/kata-avic-draining"

	kataAVICDrainTimeout = time.Hour
	kataAVICRecheck      = time.Minute
)

// rolloutSlotAnnotations are the Node annotations that each hold one of the
// in-place rollouts' slots (rolloutSlotsTaken).
var rolloutSlotAnnotations = []string{kataBlockRootfsConvertingAnnotation, kubeletConfigDrainingAnnotation, kataAVICDrainingAnnotation}

var kataAVICResult = regexp.MustCompile(`(?m)^tuist-kata-avic: (Y|N|absent|busy)\b.*$`)

func kataAVICWant(mode string) string {
	switch mode {
	case KataAVICOn:
		return "Y"
	case KataAVICOff:
		return "N"
	}
	return ""
}

// renderKataAVICScript prints the host's AVIC setting as
// "tuist-kata-avic: <Y|N|absent>". With reload it first reloads kvm_amd with
// want when the setting differs, printing "tuist-kata-avic: busy" when a VM
// still holds the module, and fails when the reloaded module lost nesting.
func renderKataAVICScript(bootstrapUser, want string, reload bool) string {
	sudo, _ := escalation(bootstrapUser)
	option := "1"
	if want == "N" {
		option = "0"
	}
	doReload := "0"
	if reload {
		doReload = "1"
	}
	return strings.NewReplacer("@SUDO@", sudo, "@WANT@", want, "@OPTION@", option, "@RELOAD@", doReload).Replace(`#!/usr/bin/env bash
set -euo pipefail
@SUDO@bash -s <<'TUIST_KATA_AVIC'
set -euo pipefail
p=/sys/module/kvm_amd/parameters
if [ ! -r $p/avic ]; then echo "tuist-kata-avic: absent"; exit 0; fi
now=$(cat $p/avic)
if [ "$now" = @WANT@ ] || [ @RELOAD@ != 1 ]; then echo "tuist-kata-avic: $now"; exit 0; fi
# The kernel refuses to unload kvm_amd while a VM holds it, which is the
# check that the host is empty.
if ! modprobe -r kvm_amd 2>/dev/null; then
  echo "tuist-kata-avic: busy (kvm_amd refcnt $(cat /sys/module/kvm_amd/refcnt 2>/dev/null))"
  exit 0
fi
if ! modprobe kvm_amd avic=@OPTION@; then
  modprobe kvm_amd || true
  echo "kvm_amd did not load with avic=@OPTION@" >&2
  exit 1
fi
for _ in $(seq 1 50); do [ -c /dev/kvm ] && break; sleep 0.1; done
test -c /dev/kvm
case "$(cat $p/nested)" in 1|Y) ;; *) echo "kvm_amd lost nested virtualization" >&2; exit 1 ;; esac
echo "tuist-kata-avic: $(cat $p/avic)"
TUIST_KATA_AVIC
`)
}

func (r *OVHDedicatedMachineReconciler) runKataAVICScript(ctx context.Context, machine *infrav1.OVHDedicatedMachine, node *corev1.Node, script string) (string, error) {
	if r.KataAVICRunScript != nil {
		return r.KataAVICRunScript(ctx, machine, node, script)
	}
	host := nodeInternalIP(node)
	if host == "" {
		return "", fmt.Errorf("node %s reports no InternalIP", node.Name)
	}
	fleet := firstNonEmpty(machine.Spec.FleetName, machine.Namespace+"-"+machine.Name)
	key, err := r.CredentialsManager.EnsureFleetSSHKey(ctx, fleet)
	if err != nil {
		return "", err
	}
	creds, err := r.CredentialsManager.GetMachineBootstrap(ctx, machine.Name)
	if err != nil {
		return "", err
	}
	if creds == nil || creds.HostFingerprint == "" {
		return "", fmt.Errorf("the AVIC reload requires the established SSH host fingerprint")
	}
	return runScriptOverSSH(ctx, ovhBootstrapUser, host, key, script, bootstrap.NewHostKeyState(creds.HostFingerprint))
}

// kataAVICJoinSetup brings a joining Kata host's kvm_amd onto --kata-avic
// before its kubelet starts. The module loaded at boot, before the option
// existed, and once the kubelet runs, Pods start VMs that hold it, so without
// this every new host joined on the other setting and reconcileKataAVIC had to
// drain it straight away. No VM exists yet, so the unload succeeds; if
// something does hold the module, the host keeps its setting and reconcileKataAVIC's
// drained reload still applies.
func kataAVICJoinSetup(sudo string, kataRuntime bool, mode string) string {
	want := kataAVICWant(mode)
	if !kataRuntime || want == "" {
		return ""
	}
	option := "1"
	if want == "N" {
		option = "0"
	}
	return strings.NewReplacer("@SUDO@", sudo, "@WANT@", want, "@OPTION@", option).Replace(`@SUDO@bash -s <<'TUIST_KATA_AVIC_JOIN'
set -euo pipefail
p=/sys/module/kvm_amd/parameters
if [ -r $p/avic ]; then
  echo 'options kvm_amd avic=@OPTION@' > /etc/modprobe.d/tuist-kvm-amd.conf
  if [ "$(cat $p/avic)" != @WANT@ ]; then
    if modprobe -r kvm_amd; then
      modprobe kvm_amd
    else
      echo "kvm_amd is in use; avic=@OPTION@ applies once the host is drained"
    fi
  fi
  echo "kvm_amd avic=$(cat $p/avic)"
fi
TUIST_KATA_AVIC_JOIN
`)
}

// reconcileKataAVIC brings the host onto --kata-avic, one drained host per
// rollout slot. It returns how soon to look again while the host waits for a
// slot or drains.
func (r *OVHDedicatedMachineReconciler) reconcileKataAVIC(ctx context.Context, machine *infrav1.OVHDedicatedMachine, node *corev1.Node) (time.Duration, error) {
	logger := log.FromContext(ctx)
	slot, since, holding := kataAVICSlot(node)
	want := kataAVICWant(r.KataAVIC)
	if want == "" || !machine.Spec.KataRuntime || node.Labels[KataRuntimeSelectorLabel] != "true" {
		if holding {
			logger.Info("kata AVIC rollout paused; giving the rollout slot back", "node", node.Name)
			return 0, r.releaseKataAVICSlot(ctx, node, slot, "")
		}
		return 0, nil
	}
	boot := node.Status.NodeInfo.BootID
	record := node.Annotations[kataAVICAnnotation]
	switch record {
	case want + "@" + boot, "skipped-" + want + "@" + boot, "absent@" + boot:
		if holding {
			return 0, r.releaseKataAVICSlot(ctx, node, slot, "")
		}
		return 0, nil
	}

	if !holding {
		// Read the host once per boot before taking a slot for it.
		if !strings.HasSuffix(record, "@"+boot) || strings.HasPrefix(record, "skipped-") {
			got, err := r.kataAVICRun(ctx, machine, node, want, false)
			if err != nil {
				return 0, err
			}
			if err := annotateNode(ctx, r.Client, node, kataAVICAnnotation, got+"@"+boot); err != nil {
				return 0, err
			}
			if got == want || got == "absent" {
				return 0, nil
			}
		}
		taken, err := rolloutSlotsTaken(ctx, r.reader())
		if err != nil {
			return 0, err
		}
		limit := r.KataBlockRootfsMaxConverting
		if limit <= 0 {
			limit = DefaultKataBlockRootfsMaxConverting
		}
		if taken >= limit {
			return kataAVICRecheck, nil
		}
		slot = kataBlockRootfsCordonedByUs
		if node.Spec.Unschedulable {
			slot = kataBlockRootfsWasCordoned
		}
		before := node.DeepCopy()
		if node.Annotations == nil {
			node.Annotations = map[string]string{}
		}
		node.Annotations[kataAVICDrainingAnnotation] = slot + " " + time.Now().UTC().Format(time.RFC3339)
		node.Spec.Unschedulable = true
		if err := r.Client.Patch(ctx, node, client.MergeFrom(before)); err != nil {
			return 0, fmt.Errorf("take a kata AVIC rollout slot on Node %s: %w", node.Name, err)
		}
		logger.Info("cordoned to reload kvm_amd with AVIC", "node", node.Name, "avic", want)
		return kataAVICRecheck, nil
	}

	got, err := r.kataAVICRun(ctx, machine, node, want, true)
	if err != nil {
		return 0, err
	}
	if got == "busy" {
		if time.Since(since) < kataAVICDrainTimeout {
			return kataAVICRecheck, nil
		}
		logger.Info("kata AVIC reload gave up: the host did not empty in time; it applies at the next boot", "node", node.Name, "after", kataAVICDrainTimeout)
		return 0, r.releaseKataAVICSlot(ctx, node, slot, "skipped-"+want+"@"+boot)
	}
	if got != want && got != "absent" {
		return 0, fmt.Errorf("kvm_amd on %s reloaded with avic=%s, want %s", node.Name, got, want)
	}
	logger.Info("reloaded kvm_amd", "node", node.Name, "avic", got)
	return 0, r.releaseKataAVICSlot(ctx, node, slot, got+"@"+boot)
}

func (r *OVHDedicatedMachineReconciler) kataAVICRun(ctx context.Context, machine *infrav1.OVHDedicatedMachine, node *corev1.Node, want string, reload bool) (string, error) {
	out, err := r.runKataAVICScript(ctx, machine, node, renderKataAVICScript(ovhBootstrapUser, want, reload))
	if err != nil {
		return "", fmt.Errorf("kata AVIC on %s: %w", node.Name, err)
	}
	m := kataAVICResult.FindStringSubmatch(out)
	if m == nil {
		return "", fmt.Errorf("kata AVIC on %s: no result in %q", node.Name, truncate([]byte(out), 500))
	}
	return m[1], nil
}

func kataAVICSlot(node *corev1.Node) (slot string, since time.Time, holding bool) {
	value, ok := node.Annotations[kataAVICDrainingAnnotation]
	if !ok {
		return "", time.Time{}, false
	}
	slot, at, _ := strings.Cut(value, " ")
	since, err := time.Parse(time.RFC3339, at)
	if err != nil {
		since = time.Now()
	}
	return slot, since, true
}

// releaseKataAVICSlot frees the slot, records what the host runs when record
// is set, and uncordons the Node if this rollout cordoned it and no other
// rollout holds it.
func (r *OVHDedicatedMachineReconciler) releaseKataAVICSlot(ctx context.Context, node *corev1.Node, slot, record string) error {
	before := node.DeepCopy()
	delete(node.Annotations, kataAVICDrainingAnnotation)
	if record != "" {
		node.Annotations[kataAVICAnnotation] = record
	}
	if slot == kataBlockRootfsCordonedByUs {
		other := false
		for _, key := range rolloutSlotAnnotations {
			if node.Annotations[key] != "" {
				other = true
			}
		}
		if !other {
			node.Spec.Unschedulable = false
		}
	}
	if err := r.Client.Patch(ctx, node, client.MergeFrom(before)); err != nil {
		return fmt.Errorf("release the kata AVIC rollout slot on Node %s: %w", node.Name, err)
	}
	return nil
}

func annotateNode(ctx context.Context, c client.Client, node *corev1.Node, key, value string) error {
	before := node.DeepCopy()
	if node.Annotations == nil {
		node.Annotations = map[string]string{}
	}
	node.Annotations[key] = value
	if err := c.Patch(ctx, node, client.MergeFrom(before)); err != nil {
		return fmt.Errorf("annotate Node %s: %w", node.Name, err)
	}
	return nil
}
