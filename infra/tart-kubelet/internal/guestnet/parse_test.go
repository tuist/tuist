package guestnet

import (
	"maps"
	"testing"
)

// Two guests on macOS 27.0 (26A428), as ifconfig and arp printed them. The
// first guest to start is on the second port.
const (
	macOS27Bridge = `bridge100: flags=8a63<UP,BROADCAST,SMART,RUNNING,ALLMULTI,SIMPLEX,MULTICAST> mtu 1500 index 37
	options=63<RXCSUM,TXCSUM,TSO4,TSO6>
	ether fe:b2:14:3c:91:64
	inet 192.168.64.1 netmask 0xffffff00 broadcast 192.168.64.255
	Configuration:
		id 0:0:0:0:0:0 priority 0 hellotime 0 fwddelay 0
		ipfilter disabled flags 0x0
	member: vmenet0 flags=20803<LEARNING,DISCOVER,PRIVATE,VIRTIO>
	        ifmaxaddr 0 port 36 priority 0 path cost 0
	        hostfilter 0 hw: 0:0:0:0:0:0 ip: 0.0.0.0
	member: vmenet1 flags=20803<LEARNING,DISCOVER,PRIVATE,VIRTIO>
	        ifmaxaddr 0 port 38 priority 0 path cost 0
	        hostfilter 0 hw: 0:0:0:0:0:0 ip: 0.0.0.0
	Address cache:
		6:dc:e6:54:7e:f0 Vlan1 vmenet1 1200 flags=0<>
		9e:c1:89:b6:a2:da Vlan1 vmenet0 1200 flags=0<>
	nd6 options=201<PERFORMNUD,DAD>
`
	macOS27Addresses = `6:dc:e6:54:7e:f0 Vlan1 vmenet1 1200 flags=0<>
9e:c1:89:b6:a2:da Vlan1 vmenet0 1200 flags=0<>
`
	macOS27ARP = `? (192.168.64.1) at fe:b2:14:3c:91:64 on bridge100 ifscope permanent [bridge]
? (192.168.64.17) at 6:dc:e6:54:7e:f0 on bridge100 ifscope [bridge]
? (192.168.64.18) at 9e:c1:89:b6:a2:da on bridge100 ifscope [bridge]
? (192.168.86.192) at (incomplete) on en0 ifscope [ethernet]
? (224.0.0.251) at 1:0:5e:0:0:fb on bridge100 ifscope permanent [ethernet]
`
)

func TestParsesMacOS27(t *testing.T) {
	found := parseMembers(macOS27Bridge)
	parseAddresses(macOS27Addresses, found)
	if len(found) != 2 {
		t.Fatalf("found %d ports", len(found))
	}
	for name, mac := range map[string]string{"vmenet0": "9e:c1:89:b6:a2:da", "vmenet1": "06:dc:e6:54:7e:f0"} {
		p := found[name]
		if p == nil || !p.private || !p.discover || p.filterMAC != "" || p.filterIP != "" || !maps.Equal(p.macs, map[string]bool{mac: false}) {
			t.Fatalf("%s = %+v", name, p)
		}
	}
	s := &state{bridge: "bridge100"}
	parseARP(macOS27ARP, s)
	if len(s.arp) != 0 || !maps.Equal(s.changeable, map[string]bool{"192.168.64.17": true, "192.168.64.18": true}) {
		t.Fatalf("permanent %v, changeable %v", s.arp, s.changeable)
	}
	s.bridge = "bridge101"
	if parseARP(macOS27ARP, s); len(s.changeable) != 0 {
		t.Fatalf("took %v from another interface", s.changeable)
	}
}

// The same host after every setting went on the guest at vmenet1.
const (
	macOS27PinnedBridge = `	member: vmenet0 flags=20803<LEARNING,DISCOVER,PRIVATE,VIRTIO>
	        ifmaxaddr 0 port 36 priority 0 path cost 0
	        hostfilter 0 hw: 0:0:0:0:0:0 ip: 0.0.0.0
	member: vmenet1 flags=20801<LEARNING,PRIVATE,VIRTIO>
	        ifmaxaddr 0 port 38 priority 0 path cost 0
	        hostfilter 1 hw: 6:dc:e6:54:7e:f0 ip: 192.168.64.17
`
	macOS27PinnedAddresses = `6:dc:e6:54:7e:f0 Vlan1 vmenet1 0 flags=1<STATIC>
9e:c1:89:b6:a2:da Vlan1 vmenet0 1187 flags=0<>
`
	macOS27PinnedARP = `? (192.168.64.1) at fe:b2:14:3c:91:64 on bridge100 ifscope permanent [bridge]
? (192.168.64.17) at 6:dc:e6:54:7e:f0 on bridge100 ifscope permanent [bridge]
? (192.168.64.18) at 9e:c1:89:b6:a2:da on bridge100 ifscope [bridge]
`
)

func TestReadsAPinnedGuestOnMacOS27(t *testing.T) {
	s := &state{bridge: "bridge100", ports: parseMembers(macOS27PinnedBridge)}
	parseAddresses(macOS27PinnedAddresses, s.ports)
	parseARP(macOS27PinnedARP, s)
	if p := s.ports["vmenet1"]; !s.pinned(p) || p.filterMAC != "06:dc:e6:54:7e:f0" || p.filterIP != "192.168.64.17" {
		t.Fatalf("vmenet1 = %+v, arp %v", p, s.arp)
	}
	if s.pinned(s.ports["vmenet0"]) {
		t.Fatal("the unfiltered guest reads as pinned")
	}
}
