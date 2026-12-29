package guestnet

import (
	"os"
	"strings"

	"github.com/prometheus/client_golang/prometheus"
)

// leaseFile is the lease list of macOS's DHCP server, which gives vmnet's guests
// their addresses. Anyone may read it; Tart does to find a guest's address.
const leaseFile = "/var/db/dhcpd_leases"

var duplicateLeases = prometheus.NewGauge(prometheus.GaugeOpts{
	Name: "tuist_vm_dhcp_duplicate_addresses",
	Help: "Addresses the DHCP server's lease list has more than once. It can give such an address to a new VM while another uses it.",
})

func (g *Guard) reportLeases(path string) {
	leases, err := os.ReadFile(path)
	if err != nil {
		// The file appears with a host's first guest.
		if !os.IsNotExist(err) {
			g.Log.Warn("read DHCP leases", "error", err.Error())
		}
		return
	}
	duplicateLeases.Set(float64(duplicateAddresses(string(leases))))
}

func duplicateAddresses(leases string) int {
	entries := map[string]int{}
	duplicates := 0
	for line := range strings.Lines(leases) {
		if ip, ok := strings.CutPrefix(strings.TrimSpace(line), "ip_address="); ok {
			if entries[ip]++; entries[ip] == 2 {
				duplicates++
			}
		}
	}
	return duplicates
}
