package linux

import (
	"archive/tar"
	"bytes"
	"context"
	"crypto/sha256"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"

	corev1 "k8s.io/api/core/v1"
	"k8s.io/client-go/tools/record"
	"sigs.k8s.io/cluster-api/util/patch"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/log"
)

// Post-quantum key exchange for the provider's own SSH. Its Go client
// (golang.org/x/crypto/ssh) offers mlkem768x25519-sha256 first but not
// sntrup761x25519-sha512, and Ubuntu 24.04's OpenSSH 9.6 has only the
// latter, so every provider connection to an OVH or Vultr host falls back to
// curve25519-sha256 over the internet. The operator image carries a noble
// rebuild of Ubuntu 26.04's OpenSSH (/opt/openssh-noble, built in the
// Dockerfile from a pinned source package), whose sshd offers ML-KEM.
//
// A Machine annotated tuist.dev/openssh=backport gets those packages; =stock
// puts Ubuntu 24.04's own back. No annotation leaves the host alone, so this
// ships dark and each host is switched on its own. The switch runs on the
// host as a transient oneshot unit (host_openssh.sh), which validates the
// config with the new sshd before installing, keeps the stock packages for
// the way back, restarts only the listener (sessions survive), and rolls back
// unless a local connection then gets through key exchange.
const (
	// OpenSSHAnnotation on an OVHDedicatedMachine or VultrMachine selects the
	// host's OpenSSH: OpenSSHBackport or OpenSSHStock.
	OpenSSHAnnotation = "tuist.dev/openssh"
	OpenSSHBackport   = "backport"
	OpenSSHStock      = "stock"

	// openSSHAppliedAnnotation holds, on the Node, the mode and hash of the
	// switch that last succeeded there; openSSHFailedAnnotation the one the
	// host refused or rolled back, which is not retried until it changes.
	openSSHAppliedAnnotation = "tuist.dev/openssh-applied"
	openSSHFailedAnnotation  = "tuist.dev/openssh-failed"

	openSSHStateDir       = "/var/lib/tuist/openssh"
	openSSHUnit           = "tuist-openssh-switch"
	openSSHRejectedStatus = 3
	openSSHRollbackFailed = 5
)

//go:embed host_openssh.sh
var hostOpenSSHSwitch string

// OpenSSHBackportPackages is the backport the operator image carries: its
// Debian version and a tar of its three packages plus their SHA256SUMS.
type OpenSSHBackportPackages struct {
	Version string
	tarball []byte

	// PenaltyExempt are the source networks a backport host exempts from
	// OpenSSH 9.8+'s PerSourcePenalties: the shared addresses the operator's
	// and the orbs' connections arrive from. Set it with
	// SetOpenSSHPenaltyExempt.
	PenaltyExempt []string
}

// SetOpenSSHPenaltyExempt sets the networks backport hosts exempt from
// PerSourcePenalties, normalised and deduplicated. The operator's
// connections to OVH and Vultr hosts, which are cluster members, and the
// kube-impersonator's orb tunnel arrive from pod addresses (the cluster's pod
// subnet); a dial routed through the operator's stable egress arrives from
// that address (--ssh-ingress-allow-cidrs). Without an exemption, a few failed
// logins from one of them lock every caller behind it out for a while.
func (b *OpenSSHBackportPackages) SetOpenSSHPenaltyExempt(cidrs []string) error {
	var exempt []string
	for _, raw := range cidrs {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			continue
		}
		prefix, err := netip.ParsePrefix(raw)
		if err != nil {
			addr, addrErr := netip.ParseAddr(raw)
			if addrErr != nil {
				return fmt.Errorf("penalty exemption %q: %w", raw, err)
			}
			prefix = netip.PrefixFrom(addr, addr.BitLen())
		}
		exempt = append(exempt, prefix.Masked().String())
	}
	slices.Sort(exempt)
	b.PenaltyExempt = slices.Compact(exempt)
	return nil
}

var openSSHPackagePattern = regexp.MustCompile(`^(openssh-client|openssh-server|openssh-sftp-server)_(.+)_amd64\.deb$`)

// LoadOpenSSHBackport reads dir: a VERSION file and the openssh-client,
// openssh-server and openssh-sftp-server packages of that version.
func LoadOpenSSHBackport(dir string) (*OpenSSHBackportPackages, error) {
	raw, err := os.ReadFile(filepath.Join(dir, "VERSION"))
	if err != nil {
		return nil, err
	}
	version := strings.TrimSpace(string(raw))
	if !strings.Contains(version, "tuist") {
		return nil, fmt.Errorf("%s: version %q is not a Tuist backport", dir, version)
	}
	// Package file names carry the version without its epoch.
	fileVersion := version[strings.Index(version, ":")+1:]
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	tw := tar.NewWriter(&buf)
	var sums strings.Builder
	found := map[string]bool{}
	for _, entry := range entries {
		m := openSSHPackagePattern.FindStringSubmatch(entry.Name())
		if m == nil {
			continue
		}
		if m[2] != fileVersion {
			return nil, fmt.Errorf("%s: %s is not version %s", dir, entry.Name(), version)
		}
		data, err := os.ReadFile(filepath.Join(dir, entry.Name()))
		if err != nil {
			return nil, err
		}
		if err := tw.WriteHeader(&tar.Header{Name: entry.Name(), Mode: 0o644, Size: int64(len(data))}); err != nil {
			return nil, err
		}
		if _, err := tw.Write(data); err != nil {
			return nil, err
		}
		sum := sha256.Sum256(data)
		fmt.Fprintf(&sums, "%s  %s\n", hex.EncodeToString(sum[:]), entry.Name())
		found[m[1]] = true
	}
	if len(found) != 3 {
		return nil, fmt.Errorf("%s: want the openssh-client, openssh-server and openssh-sftp-server packages, found %d", dir, len(found))
	}
	if err := tw.WriteHeader(&tar.Header{Name: "SHA256SUMS", Mode: 0o644, Size: int64(sums.Len())}); err != nil {
		return nil, err
	}
	if _, err := tw.Write([]byte(sums.String())); err != nil {
		return nil, err
	}
	if err := tw.Close(); err != nil {
		return nil, err
	}
	return &OpenSSHBackportPackages{Version: version, tarball: buf.Bytes()}, nil
}

// renderHostOpenSSHScript renders what the provider pipes to the host's
// `bash -s`: as root, unpack and check the packages (backport only), then
// run host_openssh.sh as a transient oneshot unit and report its log and
// exit status. The unit, not this SSH session, owns the switch: if the
// connection drops, it still finishes or rolls back, and the next reconcile
// finds the result.
func renderHostOpenSSHScript(mode string, backport *OpenSSHBackportPackages) string {
	var b strings.Builder
	b.WriteString("#!/usr/bin/env bash\nset -euo pipefail\nsudo bash -s <<'TUIST_ROOT'\nset -euo pipefail\n")
	version := ""
	if backport != nil {
		version = backport.Version
	}
	exempt := ""
	if backport != nil && mode == OpenSSHBackport {
		exempt = strings.Join(backport.PenaltyExempt, ",")
	}
	fmt.Fprintf(&b, "MODE=%s\nBACKPORT_VERSION=%s\nPENALTY_EXEMPT=%s\nSTATE=%s\nUNIT=%s\n",
		shellSingleQuote(mode), shellSingleQuote(version), shellSingleQuote(exempt), openSSHStateDir, openSSHUnit)
	b.WriteString(`install -d -m 0700 "$STATE" "$STATE/packages"
`)
	if mode == OpenSSHBackport {
		b.WriteString(`dir="$STATE/packages/${BACKPORT_VERSION//:/_}"
if [ ! -f "$dir/SHA256SUMS" ]; then
  rm -rf "$dir.tmp"
  install -d -m 0700 "$dir.tmp"
  base64 -d <<'PACKAGES' | tar -x -C "$dir.tmp"
`)
		encoded := base64.StdEncoding.EncodeToString(backport.tarball)
		for len(encoded) > 76 {
			b.WriteString(encoded[:76] + "\n")
			encoded = encoded[76:]
		}
		b.WriteString(encoded + "\nPACKAGES\n")
		b.WriteString(`  (cd "$dir.tmp" && sha256sum -c --quiet SHA256SUMS) || { echo "openssh: the packages arrived damaged" >&2; exit 1; }
  rm -rf "$dir"
  mv "$dir.tmp" "$dir"
fi
`)
	}
	b.WriteString("cat >\"$STATE/switch.sh\" <<'SWITCH'\n")
	b.WriteString(hostOpenSSHSwitch)
	b.WriteString("SWITCH\n")
	b.WriteString(`if systemctl is-active --quiet "$UNIT.service"; then
  echo "openssh: a switch is still running on this host" >&2
  exit 1
fi
systemctl reset-failed "$UNIT.service" >/dev/null 2>&1 || true
rm -f "$STATE/switch.status"
# Type=oneshot: systemd-run returns once the switch has finished. The unit
# always succeeds and leaves the switch's status in a file.
systemd-run --quiet --collect --unit="$UNIT" --description="Tuist OpenSSH switch ($MODE)" \
  -p Type=oneshot -p TimeoutStartSec=900 \
  --setenv=MODE="$MODE" --setenv=BACKPORT_VERSION="$BACKPORT_VERSION" --setenv=PENALTY_EXEMPT="$PENALTY_EXEMPT" --setenv=STATE="$STATE" \
  /bin/bash -c 'bash "$STATE/switch.sh" >"$STATE/switch.log" 2>&1; echo $? >"$STATE/switch.status"' || true
cat "$STATE/switch.log" 2>/dev/null || true
[ -s "$STATE/switch.status" ] || { echo "openssh: the switch did not report a result" >&2; exit 1; }
exit "$(cat "$STATE/switch.status")"
TUIST_ROOT
`)
	return b.String()
}

// reconcileHostOpenSSH converges a Ready host onto the OpenSSH its Machine's
// tuist.dev/openssh annotation selects. Like reconcileHostSSH it is
// best-effort and never a return path. A converged Node is one annotation
// compare; a host that refused or rolled back the current switch is not
// dialled again until the switch changes (another mode, or another backport
// in a new operator image).
func reconcileHostOpenSSH(ctx context.Context, c client.Client, recorder record.EventRecorder, machine client.Object, node *corev1.Node, backport *OpenSSHBackportPackages, run func(context.Context, string) error) {
	logger := log.FromContext(ctx).WithValues("node", node.Name)
	mode := machine.GetAnnotations()[OpenSSHAnnotation]
	event := func(kind, reason, format string, args ...any) {
		if recorder != nil {
			recorder.Eventf(machine, kind, reason, format, args...)
		}
	}
	switch mode {
	case "":
		return
	case OpenSSHBackport:
		if backport == nil {
			logger.Info("this operator image carries no OpenSSH backport; leaving the host's OpenSSH alone")
			return
		}
	case OpenSSHStock:
	default:
		logger.Info("unknown OpenSSH mode; leaving the host's OpenSSH alone", "mode", mode)
		return
	}

	script := renderHostOpenSSHScript(mode, backport)
	sum := sha256.Sum256([]byte(script))
	want := mode + ":" + hex.EncodeToString(sum[:8])
	if node.Annotations[openSSHAppliedAnnotation] == want || node.Annotations[openSSHFailedAnnotation] == want {
		return
	}

	runErr := run(ctx, script)
	var exit interface{ ExitStatus() int }
	status := -1
	if errors.As(runErr, &exit) {
		status = exit.ExitStatus()
	}
	if runErr != nil && status != openSSHRejectedStatus && status != openSSHRollbackFailed {
		logger.Error(runErr, "OpenSSH switch did not finish; will retry", "mode", mode)
		return
	}

	helper, err := patch.NewHelper(node, c)
	if err != nil {
		logger.Error(err, "stamp OpenSSH switch")
		return
	}
	if node.Annotations == nil {
		node.Annotations = map[string]string{}
	}
	switch {
	case runErr == nil:
		node.Annotations[openSSHAppliedAnnotation] = want
		delete(node.Annotations, openSSHFailedAnnotation)
		logger.Info("switched the host's OpenSSH", "mode", mode)
		event(corev1.EventTypeNormal, "OpenSSHSwitched", "OpenSSH is %s on %s", mode, node.Name)
	case status == openSSHRejectedStatus:
		node.Annotations[openSSHFailedAnnotation] = want
		logger.Error(runErr, "host kept its OpenSSH: the switch was refused or rolled back", "mode", mode)
		event(corev1.EventTypeWarning, "OpenSSHSwitchRefused", "OpenSSH %s refused or rolled back on %s; the host runs what it ran before: %v", mode, node.Name, runErr)
	default:
		node.Annotations[openSSHFailedAnnotation] = want
		logger.Error(runErr, "OpenSSH rollback failed; sshd may not accept connections", "mode", mode)
		event(corev1.EventTypeWarning, "OpenSSHRollbackFailed", "OpenSSH %s failed on %s and so did the rollback; sshd may not accept connections: %v", mode, node.Name, runErr)
	}
	if err := helper.Patch(ctx, node); err != nil {
		logger.Error(err, "stamp OpenSSH switch")
	}
}
