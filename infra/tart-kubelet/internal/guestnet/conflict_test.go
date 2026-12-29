package guestnet

import (
	"context"
	"slices"
	"testing"
)

const (
	nextMAC  = "0a:00:00:00:00:03"
	thirdMAC = "0a:00:00:00:00:04"
)

// conflicted is a host whose DHCP server gave a new guest the address its
// neighbour holds.
func conflicted(t *testing.T, agree bool) (*kernel, *[]Guest, *Guard, *[]string) {
	t.Helper()
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	guests := &[]Guest{{Name: "neighbour", MAC: victimMAC, IP: victimIP}}
	g := newGuard(k, guests)
	asked := &[]string{}
	g.Replace = func(_ context.Context, guest Guest) bool {
		*asked = append(*asked, guest.Name)
		return agree
	}
	pass(t, g)
	add(k, guests, "vmenet1", Guest{Name: "new", MAC: attackerMAC, IP: victimIP})
	pass(t, g)
	return k, guests, g, asked
}

func add(k *kernel, guests *[]Guest, name string, guest Guest) {
	k.ports = append(k.ports, booted(name, guest.MAC))
	*guests = append(*guests, guest)
}

func remove(k *kernel, guests *[]Guest, mac string) {
	k.ports = slices.DeleteFunc(k.ports, func(p *port) bool { return p.filterMAC == mac })
	*guests = slices.DeleteFunc(*guests, func(guest Guest) bool { return guest.MAC == mac })
}

func pass(t *testing.T, g *Guard) {
	t.Helper()
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
}

// wait lets conflictWait go by for every conflict.
func wait(g *Guard) {
	for mac, since := range g.conflicts {
		g.conflicts[mac] = since.Add(-conflictWait)
	}
}

func TestGuardReplacesARefusedGuestOncePerConflict(t *testing.T) {
	k, guests, g, asked := conflicted(t, true)
	if len(*asked) != 0 {
		t.Fatal("asked before the neighbour had time to stop")
	}
	wait(g)
	pass(t, g)
	pass(t, g)
	if !slices.Equal(*asked, []string{"new"}) {
		t.Fatalf("asked for %v; want the new guest, once", *asked)
	}

	// The replacement is given the same address.
	remove(k, guests, attackerMAC)
	add(k, guests, "vmenet2", Guest{Name: "replacement", MAC: nextMAC, IP: victimIP})
	pass(t, g)
	wait(g)
	pass(t, g)
	if len(*asked) != 1 || g.last["vmenet2"] != "address_conflict" {
		t.Fatalf("asked for %v, port reads %q; want no second replacement, and the conflict reported", *asked, g.last["vmenet2"])
	}

	// Its neighbour stops, so it gets the address, and a later guest refused
	// because of it is a new conflict.
	remove(k, guests, victimMAC)
	pass(t, g) // Sweeps the neighbour's entry.
	pass(t, g)
	if mac, err := g.pinnedNow(victimIP); err != nil || mac != nextMAC {
		t.Fatalf("address pinned to %q, %v", mac, err)
	}
	add(k, guests, "vmenet3", Guest{Name: "third", MAC: thirdMAC, IP: victimIP})
	pass(t, g)
	wait(g)
	pass(t, g)
	if !slices.Equal(*asked, []string{"new", "third"}) {
		t.Fatalf("asked for %v", *asked)
	}
}

// The neighbour stops while the refused guest is being stopped. The host must
// keep sending the address's traffic elsewhere, or the guest could take a job.
func TestGuardKeepsARefusedGuestOffTheNetwork(t *testing.T) {
	k, guests, g, _ := conflicted(t, true)
	wait(g)
	pass(t, g)
	remove(k, guests, victimMAC)
	pass(t, g)
	pass(t, g)
	if k.arp[victimIP] != victimMAC || k.ports[0].filterIP != "" {
		t.Fatalf("replies go to %q and the refused port holds %q", k.arp[victimIP], k.ports[0].filterIP)
	}
	remove(k, guests, attackerMAC)
	pass(t, g)
	if len(k.arp) != 0 {
		t.Fatalf("left %v once both guests were gone", k.arp)
	}
}

func TestGuardKeepsAGuestItMayNotReplace(t *testing.T) {
	k, guests, g, asked := conflicted(t, false)
	wait(g)
	pass(t, g)
	pass(t, g)
	if len(*asked) != 1 {
		t.Fatalf("asked %d times within one wait", len(*asked))
	}
	wait(g)
	pass(t, g)
	if len(*asked) != 2 {
		t.Fatalf("asked %d times after two waits", len(*asked))
	}
	remove(k, guests, victimMAC)
	pass(t, g) // Sweeps the neighbour's entry.
	pass(t, g)
	if mac, err := g.pinnedNow(victimIP); err != nil || mac != attackerMAC {
		t.Fatalf("the kept guest did not get the freed address: %q, %v", mac, err)
	}
}

// A setting that did not take leaves a way onto the network, so the guest could
// have a job already or take one while it is being stopped.
func TestGuardReplacesOnlyAGuestItKeepsOffTheNetwork(t *testing.T) {
	for name, lose := range map[string]func(*kernel){
		"refused port has no filter": func(k *kernel) {
			k.ports[1].filterMAC, k.fail = "", "hostfilter vmenet1"
		},
		"holder has no arp entry": func(k *kernel) {
			delete(k.arp, victimIP)
			k.fail = "arp -s"
		},
	} {
		t.Run(name, func(t *testing.T) {
			k, _, g, asked := conflicted(t, true)
			lose(k)
			wait(g)
			if err := g.reconcile(context.Background()); err == nil || len(*asked) != 0 {
				t.Fatalf("asked for %v, %v", *asked, err)
			}
		})
	}
}

func TestDuplicateAddresses(t *testing.T) {
	// ber1-runner-b05's list, shortened: one address twice, first and last.
	entry := func(ip, mac string) string {
		return "{\n\tname=ManagedlMachine\n\tip_address=" + ip + "\n\thw_address=1," + mac + "\n\tidentifier=1," + mac + "\n\tlease=0x6b313b2e\n}\n"
	}
	unique := entry("192.168.64.3", "3e:86:aa:ab:b4:e1") + entry("192.168.64.30", "ca:fc:e4:47:4d:e9")
	if n := duplicateAddresses(unique); n != 0 {
		t.Fatalf("%d duplicates among unique addresses", n)
	}
	again := entry("192.168.64.3", "fa:e0:cc:7a:41:d4")
	if n := duplicateAddresses(unique + again + again); n != 1 {
		t.Fatalf("%d duplicates; want one address, however often it is listed", n)
	}
}
