package podagent

import (
	"context"

	"github.com/tuist/tuist/infra/tart-kubelet/internal/guestnet"
	"github.com/tuist/tuist/infra/tart-kubelet/internal/tart"
)

// NetworkGuests lists this host's VMs for the network guard: the Pods' VMs
// with the address each reported, and the sandboxes' with none, since the host
// reaches those through Tart and never identifies them by address.
//
// A VM adopted after a restart has no address here either. Its port kept the
// one pinned before, and its lease may have been forged since.
func NetworkGuests(store *Store, pods, sandboxes *tart.Client) func(context.Context) ([]guestnet.Guest, error) {
	return func(context.Context) ([]guestnet.Guest, error) {
		entries := map[string]*Entry{}
		for _, entry := range store.Snapshot() {
			entries[entry.VMName] = entry
		}
		var guests []guestnet.Guest
		for _, client := range []*tart.Client{pods, sandboxes} {
			macs, err := client.MACs()
			if err != nil {
				return nil, err
			}
			for name, mac := range macs {
				guest := guestnet.Guest{Name: name, MAC: mac}
				if entry := entries[name]; client == pods && entry != nil {
					guest.IP, _ = entry.watchedIP()
					// createPod sets runStartedAt after sharing the entry, but
					// before anything can record an address.
					if guest.IP != "" {
						guest.Started = entry.runStartedAt
					}
				}
				guests = append(guests, guest)
			}
		}
		return guests, nil
	}
}
