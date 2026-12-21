//go:build !linux

package network

import (
	"errors"
	"net/netip"
)

func (m *Manager) watchEgress(string) {}

func (m *Manager) unwatchEgress(string) {}

func (m *Manager) dropConnections(string, func(netip.Addr) bool) error {
	return errors.New("ending connections requires Linux")
}
