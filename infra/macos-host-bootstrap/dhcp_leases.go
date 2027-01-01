package bootstrap

import (
	"context"
	"fmt"
	"strings"
)

// dhcpLeasesPath is the lease list of macOS's DHCP server (bootpd), which
// gives vmnet's guests their addresses.
const dhcpLeasesPath = "/var/db/dhcpd_leases"

// DHCPLeaseReset is what ResetDHCPLeases found or did.
type DHCPLeaseReset struct {
	// State is one of the DHCPLeases* constants.
	State string
	// Backup is the copy of the list the reset made, for DHCPLeasesReset.
	Backup string
	// Detail is the running VMs, the entries and duplicates the list held,
	// or what went wrong.
	Detail string
}

const (
	// DHCPLeasesVMsRunning: a VM runs, so nothing was changed. Clearing the
	// list under a running VM would let the next VM be given its address.
	DHCPLeasesVMsRunning = "running"
	// DHCPLeasesReset: the list was copied aside and removed, and bootpd
	// restarted if launchd had it loaded.
	DHCPLeasesReset = "reset"
	// DHCPLeasesAbsent: there was no list to clear.
	DHCPLeasesAbsent = "absent"
	// DHCPLeasesNoBootpd: a bootpd process runs that launchd does not know as
	// com.apple.bootpd, so it could not be restarted and nothing was changed.
	DHCPLeasesNoBootpd = "no-bootpd"
	// DHCPLeasesRewritten: bootpd wrote entries back after the restart.
	DHCPLeasesRewritten = "rewritten"
)

// renderDHCPLeaseResetScript clears the lease list at path. It refuses while
// any VM runs: a VM runs while a tart process runs it (tart list's State is
// not updated when a backgrounded VM exits). launchd loads bootpd only while
// vmnet needs it, so with no VM it is usually not loaded and nothing holds the
// list in memory: removing the file is enough. A loaded bootpd is restarted
// so it does not write its old list back. Every line it prints is
// "<state> <detail>".
func renderDHCPLeaseResetScript(path string) string {
	return fmt.Sprintf(`set -eu
lease=%[1]s
sudo -n true
running=$(ps -A -o ucomm=,args= | awk '$1 == "tart" && $3 == "run" { print $4 }' | tr '\n' ' ')
if [ -n "$running" ]; then
  echo "running $running"
  exit 0
fi
loaded=1
sudo -n launchctl print system/com.apple.bootpd >/dev/null 2>&1 || loaded=0
if [ "$loaded" = 0 ] && pgrep -x bootpd >/dev/null 2>&1; then
  echo "no-bootpd a bootpd process runs that launchd has no system/com.apple.bootpd for"
  exit 0
fi
if [ ! -e "$lease" ]; then
  echo "absent"
  exit 0
fi
entries=$(grep -c 'ip_address=' "$lease" || true)
duplicates=$(grep 'ip_address=' "$lease" | sort | uniq -d | wc -l | tr -d ' ')
backup="$lease.tuist-$(date -u +%%Y%%m%%dT%%H%%M%%SZ)"
sudo -n cp -p "$lease" "$backup"
sudo -n rm -f "$lease"
if [ "$loaded" = 1 ]; then
  sudo -n launchctl kickstart -k system/com.apple.bootpd
  sleep 2
fi
if [ -s "$lease" ]; then
  echo "rewritten $backup bootpd wrote $(grep -c 'ip_address=' "$lease" || true) entries back"
  exit 0
fi
echo "reset $backup $entries entries, $duplicates duplicated"
`, shellQuote(path))
}

func parseDHCPLeaseReset(out string) (DHCPLeaseReset, error) {
	line := strings.TrimSpace(out)
	if i := strings.LastIndexByte(line, '\n'); i >= 0 {
		line = line[i+1:]
	}
	state, rest, _ := strings.Cut(line, " ")
	switch state {
	case DHCPLeasesReset, DHCPLeasesRewritten:
		backup, detail, _ := strings.Cut(rest, " ")
		return DHCPLeaseReset{State: state, Backup: backup, Detail: detail}, nil
	case DHCPLeasesVMsRunning, DHCPLeasesAbsent, DHCPLeasesNoBootpd:
		return DHCPLeaseReset{State: state, Detail: strings.TrimSpace(rest)}, nil
	}
	return DHCPLeaseReset{}, fmt.Errorf("unexpected output from the lease reset: %q", line)
}

// ResetDHCPLeases clears the host's DHCP lease list when no VM runs.
func (s *OSUpdateSession) ResetDHCPLeases(ctx context.Context) (DHCPLeaseReset, error) {
	out, err := RunCommandOutput(ctx, s.client, renderDHCPLeaseResetScript(dhcpLeasesPath), nil)
	if err != nil {
		return DHCPLeaseReset{}, err
	}
	return parseDHCPLeaseReset(out)
}
