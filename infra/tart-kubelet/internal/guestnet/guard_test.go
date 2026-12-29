package guestnet

import (
	"context"
	"fmt"
	"io"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"
)

const (
	victimMAC   = "9e:c1:89:06:a2:da"
	attackerMAC = "2a:0b:cc:dd:ee:01"
	victimIP    = "192.168.64.17"
	attackerIP  = "192.168.64.18"
)

// kernel answers and applies the guard's commands the way xnu's if_bridge.c
// and macOS's ifconfig and arp do, printing octets without leading zeros.
type kernel struct {
	ports []*port
	// arp holds the permanent, scoped entries. learned holds the ones guests
	// change, which are scoped too, and unscoped the permanent ones the host
	// ignores while a scoped entry exists.
	arp      map[string]string
	learned  map[string]string
	unscoped map[string]string
	commands []string
	fail     string
}

func short(mac string) string {
	octets := strings.Split(mac, ":")
	for i, o := range octets {
		octets[i] = strings.TrimPrefix(o, "0")
	}
	return strings.Join(octets, ":")
}

func (k *kernel) run(_ context.Context, root bool, name string, args ...string) (string, error) {
	line := strings.Join(append([]string{name}, args...), " ")
	if root {
		k.commands = append(k.commands, line)
		if k.fail != "" && strings.Contains(line, k.fail) {
			return "", fmt.Errorf("refused")
		}
	}
	find := func(name string) *port {
		i := slices.IndexFunc(k.ports, func(p *port) bool { return p.name == name })
		if i < 0 {
			return nil
		}
		return k.ports[i]
	}
	var b strings.Builder
	switch {
	case line == "/sbin/ifconfig -v bridge101":
		fmt.Fprintln(&b, "bridge101: flags=8a63<UP,BROADCAST,SMART,RUNNING,ALLMULTI,SIMPLEX,MULTICAST> mtu 1500 index 25")
		fmt.Fprintln(&b, "\tinet 192.168.64.1 netmask 0xffffff00 broadcast 192.168.64.255")
		for _, p := range k.ports {
			flags := []string{"LEARNING"}
			if p.discover {
				flags = append(flags, "DISCOVER")
			}
			if p.private {
				flags = append(flags, "PRIVATE")
			}
			fmt.Fprintf(&b, "\tmember: %s flags=20803<%s,VIRTIO>\n\t        ifmaxaddr 0 port 22 priority 0 path cost 0\n", p.name, strings.Join(flags, ","))
			on, mac, ip := 0, "0:0:0:0:0:0", "0.0.0.0"
			if p.filterMAC != "" {
				on, mac = 1, short(p.filterMAC)
			}
			if p.filterIP != "" {
				on, ip = 1, p.filterIP
			}
			fmt.Fprintf(&b, "\t        hostfilter %d hw: %s ip: %s\n", on, mac, ip)
		}
	case line == "/sbin/ifconfig bridge101 addr":
		for _, p := range k.ports {
			for mac, static := range p.macs {
				flags := "0<>"
				if static {
					flags = "1<STATIC>"
				}
				fmt.Fprintf(&b, "\t\t%s Vlan1 %s 1199 flags=%s\n", short(mac), p.name, flags)
			}
		}
	case line == "/usr/sbin/arp -an":
		fmt.Fprintln(&b, "? (10.0.0.1) at 0:11:22:33:44:55 on en0 ifscope permanent [ethernet]")
		fmt.Fprintln(&b, "? (192.168.64.1) at be:d0:74:0:1:64 on bridge101 ifscope permanent [bridge]")
		fmt.Fprintln(&b, "? (192.168.64.255) at ff:ff:ff:ff:ff:ff on bridge101 ifscope permanent [bridge]")
		fmt.Fprintln(&b, "? (192.168.64.40) at 2:0:0:0:0:40 on bridge101 ifscope [bridge]")
		for ip, mac := range k.arp {
			fmt.Fprintf(&b, "? (%s) at %s on bridge101 ifscope permanent [bridge]\n", ip, short(mac))
		}
		for ip, mac := range k.learned {
			fmt.Fprintf(&b, "? (%s) at %s on bridge101 ifscope [bridge]\n", ip, short(mac))
		}
		for ip, mac := range k.unscoped {
			fmt.Fprintf(&b, "? (%s) at %s on bridge101 permanent [bridge]\n", ip, short(mac))
		}
	case args[0] == "-s" && !strings.HasSuffix(line, " ifscope bridge101"):
		k.unscoped[args[1]] = args[2]
	case args[0] == "-s":
		k.arp[args[1]] = args[2]
		delete(k.learned, args[1])
	case args[0] == "-d" && strings.HasSuffix(line, " ifscope bridge101"):
		delete(k.arp, args[1])
	case args[1] == "hostfilter":
		if strings.Contains(args[3], ":") {
			find(args[2]).filterMAC = args[3]
		} else {
			find(args[2]).filterIP = args[3]
		}
	case args[1] == "static":
		find(args[2]).macs[args[3]] = true
	case args[1] == "-discover":
		find(args[2]).discover = false
	default:
		return "", fmt.Errorf("unexpected command %s", line)
	}
	return b.String(), nil
}

// booted is a port as vmnet creates it, once the bridge learned the guest.
func booted(name string, macs ...string) *port {
	p := &port{name: name, private: true, discover: true, macs: map[string]bool{}}
	for _, mac := range macs {
		p.macs[mac] = false
	}
	return p
}

func newGuard(k *kernel, guests *[]Guest) *Guard {
	if k.arp == nil {
		k.arp = map[string]string{}
	}
	k.learned = map[string]string{victimIP: victimMAC, attackerIP: attackerMAC}
	k.unscoped = map[string]string{}
	return &Guard{
		Mode:   Enforce,
		Guests: func(context.Context) ([]Guest, error) { return *guests, nil },
		Log:    slog.New(slog.NewTextHandler(io.Discard, nil)),
		run:    k.run,
		bridge: func() (string, error) { return "bridge101", nil },
	}
}

// pinnedNow asks right after the loop read the kernel again.
func (g *Guard) pinnedNow(ip string) (string, error) {
	if _, err := g.refresh(context.Background()); err != nil {
		return "", err
	}
	return g.Pinned(ip)
}

func bothGuests() *[]Guest {
	return &[]Guest{{Name: "victim", MAC: victimMAC, IP: victimIP}, {Name: "attacker", MAC: attackerMAC, IP: attackerIP}}
}

func TestGuardPinsEachGuestToItsPort(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}}
	g := newGuard(k, bothGuests())
	if _, err := g.pinnedNow(victimIP); err == nil {
		t.Fatal("a guest counted as pinned before anything pinned it")
	}
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	for ip, mac := range map[string]string{victimIP: victimMAC, attackerIP: attackerMAC} {
		if got, err := g.pinnedNow(ip); err != nil || got != mac {
			t.Fatalf("%s pinned to %q, %v; want %s", ip, got, err, mac)
		}
	}
	applied := len(k.commands)
	if err := g.reconcile(context.Background()); err != nil || len(k.commands) != applied {
		t.Fatalf("a second pass ran %v, %v", k.commands[applied:], err)
	}
}

// Every setting closes a different way in, so losing any one of them, for
// example because vmnet reset the port, must end the trust in the address.
func TestPinnedNeedsEverySetting(t *testing.T) {
	for name, lose := range map[string]func(*kernel){
		"port gone":               func(k *kernel) { k.ports = k.ports[1:] },
		"mac filter":              func(k *kernel) { k.ports[0].filterMAC = "" },
		"address filter":          func(k *kernel) { k.ports[0].filterIP = "" },
		"static entry":            func(k *kernel) { k.ports[0].macs[victimMAC] = false },
		"flooding on":             func(k *kernel) { k.ports[0].discover = true },
		"not private":             func(k *kernel) { k.ports[0].private = false },
		"arp entry gone":          func(k *kernel) { delete(k.arp, victimIP) },
		"arp entry stolen":        func(k *kernel) { k.arp[victimIP] = attackerMAC },
		"address twice":           func(k *kernel) { k.ports[1].filterIP = victimIP },
		"entry guests can change": func(k *kernel) { k.learned[victimIP] = attackerMAC },
		"only an unscoped entry":  func(k *kernel) { k.unscoped[victimIP] = victimMAC; delete(k.arp, victimIP) },
	} {
		t.Run(name, func(t *testing.T) {
			k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}}
			g := newGuard(k, bothGuests())
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			lose(k)
			if mac, err := g.pinnedNow(victimIP); err == nil {
				t.Fatalf("still pinned to %s", mac)
			}
		})
	}
}

// A lease an attacker forged would report the victim's address, or the
// attacker's own, for the wrong guest. The first pin stands.
func TestGuardNeverMovesOrSharesAnAddress(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}}
	guests := bothGuests()
	(*guests)[1].IP = ""
	g := newGuard(k, guests)
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	(*guests)[0].IP = attackerIP
	(*guests)[1].IP = victimIP
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if mac, err := g.pinnedNow(victimIP); err != nil || mac != victimMAC {
		t.Fatalf("victim's address pinned to %q, %v", mac, err)
	}
	if k.ports[1].filterIP != "" {
		t.Fatalf("attacker's port got %s", k.ports[1].filterIP)
	}
}

func TestGuardLeavesAPortItCannotAttributeUnpinned(t *testing.T) {
	for name, p := range map[string]*port{
		"two known macs": booted("vmenet0", victimMAC, attackerMAC),
		"unknown mac":    booted("vmenet0", "02:00:00:00:00:99"),
		"silent":         booted("vmenet0"),
	} {
		t.Run(name, func(t *testing.T) {
			k := &kernel{ports: []*port{p}}
			g := newGuard(k, bothGuests())
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			if !slices.Equal(k.commands, []string{"/sbin/ifconfig bridge101 -discover vmenet0"}) {
				t.Fatalf("ran %v; want only the flooding off", k.commands)
			}
		})
	}
}

// A guest stops and vmnet gives its port name and address to the next one.
func TestGuardStartsOverForTheNextGuest(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	guests := &[]Guest{{Name: "first", MAC: victimMAC, IP: victimIP}}
	g := newGuard(k, guests)
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	k.ports, *guests = nil, nil
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if len(k.arp) != 0 {
		t.Fatalf("left %v, which cuts off the next guest at that address", k.arp)
	}
	k.ports = []*port{booted("vmenet0", attackerMAC)}
	*guests = []Guest{{Name: "second", MAC: attackerMAC, IP: victimIP}}
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if mac, err := g.pinnedNow(victimIP); err != nil || mac != attackerMAC {
		t.Fatalf("pinned to %q, %v", mac, err)
	}
}

func TestGuardReportsWithoutEnforcing(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}, arp: map[string]string{"192.168.64.30": attackerMAC}}
	g := newGuard(k, bothGuests())
	g.Mode = Observe
	if err := g.reconcile(context.Background()); err != nil || len(k.commands) != 0 {
		t.Fatalf("ran %v, %v", k.commands, err)
	}
	if g.last["vmenet0"] != "ready" {
		t.Fatalf("a port enforcing would pin reads %q", g.last["vmenet0"])
	}
}

// A setting that fails leaves the guest untrusted and the others pinned.
func TestGuardFailsClosed(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}, fail: "static vmenet0"}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err == nil {
		t.Fatal("the failure was not reported")
	}
	if _, err := g.pinnedNow(victimIP); err == nil {
		t.Fatal("a half-pinned guest is trusted")
	}
	if _, err := g.pinnedNow(attackerIP); err != nil {
		t.Fatalf("the other guest is not pinned: %v", err)
	}
}

// A sandbox resumes with its tenant's code running, which can send from any
// MAC before its port is filtered. It is held to its own all the same.
func TestGuardIgnoresMACsThatAreNoGuests(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC, "02:00:00:00:00:99", "02:00:00:00:00:98")}}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if k.ports[0].filterMAC != victimMAC {
		t.Fatalf("filter = %q", k.ports[0].filterMAC)
	}
}

// A port claiming the victim's MAC before the victim is heard gets no address
// while the victim's own port is there unexplained.
func TestGuardPinsNoAddressBesideAnUnattributedPort(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1")}}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if k.ports[0].filterIP != "" || g.last["vmenet1"] != "unattributed" {
		t.Fatalf("pinned %s; the other port reads %q", k.ports[0].filterIP, g.last["vmenet1"])
	}
}

// A disk snapshot keeps its sandbox's MAC. The running sandbox must still be
// filtered, or it could attack its siblings.
func TestGuardHoldsAGuestWhoseMACAStoppedVMShares(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", attackerMAC)}}
	g := newGuard(k, &[]Guest{{Name: "sandbox", MAC: attackerMAC}, {Name: "sbs-1", MAC: attackerMAC}})
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if p := k.ports[0]; p.filterMAC != attackerMAC || p.discover || !p.macs[attackerMAC] || g.last["vmenet0"] != "mac_only" {
		t.Fatalf("port = %+v, state %q", p, g.last["vmenet0"])
	}
}

// Off and observe never sweep, so they first remove what enforcing left. It
// would send a later guest's traffic to the MAC of one long gone.
func TestLeavingEnforceRemovesItsARPEntries(t *testing.T) {
	for _, mode := range []Mode{Off, Observe} {
		t.Run(string(mode), func(t *testing.T) {
			k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
			g := newGuard(k, bothGuests())
			if err := g.reconcile(context.Background()); err != nil || len(k.arp) != 1 {
				t.Fatalf("entries %v, %v", k.arp, err)
			}
			g.Mode = mode
			k.commands = nil
			ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
			defer cancel()
			if err := g.Start(ctx); err != nil || len(k.arp) != 0 {
				t.Fatalf("left %v, %v", k.arp, err)
			}
			if mode == Off && ctx.Err() != nil {
				t.Fatal("a guard that is off keeps running")
			}
			if len(k.commands) != 1 {
				t.Fatalf("ran %v", k.commands)
			}
		})
	}
}

// Once sweep frees an address, no earlier answer may still vouch for it.
func TestSweepNeverOutrunsPinned(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	k.ports = k.ports[1:]
	swept := false
	g.run = func(ctx context.Context, root bool, name string, args ...string) (string, error) {
		if args[0] == "-d" {
			swept = true
			if mac, err := g.Pinned(victimIP); err == nil {
				t.Errorf("still pinned to %s while its entry goes", mac)
			}
		}
		return k.run(ctx, root, name, args...)
	}
	if err := g.reconcile(context.Background()); err != nil || !swept {
		t.Fatalf("swept %v, %v", swept, err)
	}
}

func TestPinnedExpiresWithoutAFreshRead(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := g.Pinned(victimIP); err != nil {
		t.Fatal(err)
	}
	g.readAt = time.Now().Add(-stateAge - time.Second)
	if mac, err := g.Pinned(victimIP); err == nil {
		t.Fatalf("an old read still pins %s", mac)
	}
}

// With two VMs on one MAC, an address cannot say which of them is calling.
func TestGuardPinsNoAddressToASharedMAC(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	g := newGuard(k, &[]Guest{{Name: "image", MAC: victimMAC}, {Name: "runner", MAC: victimMAC, IP: victimIP}})
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if _, err := g.pinnedNow(victimIP); err == nil || k.ports[0].filterMAC != victimMAC {
		t.Fatalf("pinned: %v, filter %q", err == nil, k.ports[0].filterMAC)
	}
}

// A sandbox resumed with its tenant's code running stays silent until a pinned
// runner stops, then sends as that runner. Its port must not get the address.
func TestGuardNeverGivesAStoppedGuestsAddressToAnotherPort(t *testing.T) {
	for name, portName := range map[string]string{"own port": "vmenet1", "reused port name": "vmenet0"} {
		t.Run(name, func(t *testing.T) {
			sandbox := booted(portName)
			k := &kernel{}
			if portName == "vmenet1" {
				k.ports = append(k.ports, sandbox)
			}
			guests := bothGuests()
			g := newGuard(k, guests)
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			(*guests)[0].Started = time.Now()
			k.ports = append(k.ports, booted("vmenet0", victimMAC))
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			if _, err := g.Pinned(victimIP); err != nil {
				t.Fatalf("the runner is not pinned beside an older silent port: %v", err)
			}
			if sandbox.discover && portName == "vmenet1" {
				t.Fatal("the silent port still gets flooded frames")
			}
			sandbox.macs[victimMAC] = false
			k.ports = []*port{sandbox}
			for range 3 {
				if err := g.reconcile(context.Background()); err != nil {
					t.Fatal(err)
				}
				if mac, err := g.Pinned(victimIP); err == nil || sandbox.filterIP != "" {
					t.Fatalf("the sandbox's port is pinned as %s", mac)
				}
			}
		})
	}
}

// Restarting must not unpin the jobs already running.
func TestEnforceKeepsItsEntriesAcrossARestart(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	guests := bothGuests()
	if err := newGuard(k, guests).reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	k.commands = nil
	(*guests)[0].IP = "" // adopted
	arp := k.arp
	g := newGuard(k, guests)
	k.arp, k.learned = arp, nil
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	if err := g.Start(ctx); err != nil || len(k.commands) != 0 {
		t.Fatalf("ran %v, %v", k.commands, err)
	}
	if mac, err := g.Pinned(victimIP); err != nil || mac != victimMAC {
		t.Fatalf("pinned to %q, %v", mac, err)
	}
}

func TestGuardRepairsTheARPEntry(t *testing.T) {
	for name, damage := range map[string]func(*kernel){
		"changeable again":       func(k *kernel) { delete(k.arp, victimIP); k.learned[victimIP] = attackerMAC },
		"another guest's, stuck": func(k *kernel) { k.arp[victimIP] = attackerMAC },
	} {
		t.Run(name, func(t *testing.T) {
			k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
			g := newGuard(k, bothGuests())
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			damage(k)
			if err := g.reconcile(context.Background()); err != nil {
				t.Fatal(err)
			}
			if mac, err := g.Pinned(victimIP); err != nil || mac != victimMAC {
				t.Fatalf("pinned to %q, %v", mac, err)
			}
		})
	}
}

// The same, for a runner that stops before it ever got its address, because a
// sandbox appeared silently during its boot.
func TestGuardNeverGivesAnUnpinnedGuestsAddressToAnotherPort(t *testing.T) {
	sandbox := booted("vmenet1")
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), sandbox}}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if k.ports[0].filterMAC != victimMAC || k.ports[0].filterIP != "" {
		t.Fatalf("runner's port = %+v", k.ports[0])
	}
	sandbox.macs[victimMAC] = false
	k.ports = []*port{sandbox}
	for range 2 {
		if err := g.reconcile(context.Background()); err != nil || sandbox.filterIP != "" {
			t.Fatalf("the sandbox's port has %q, %v", sandbox.filterIP, err)
		}
	}
}

func TestGuardPinsNoAddressToAPortOlderThanTheVM(t *testing.T) {
	sandbox := booted("vmenet0")
	k := &kernel{ports: []*port{sandbox}}
	guests := bothGuests()
	g := newGuard(k, guests)
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	(*guests)[0].Started = time.Now()
	sandbox.macs[victimMAC] = false
	if err := g.reconcile(context.Background()); err != nil || sandbox.filterIP != "" {
		t.Fatalf("the older port has %q, %v", sandbox.filterIP, err)
	}
}

// A silent port goes and a runner's gets its name before the next read. That
// port is the runner's own, so another claiming its MAC meanwhile gets nothing.
func TestGuardNoticesAReusedPortName(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0")}}
	guests := bothGuests()
	g := newGuard(k, guests)
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	(*guests)[0].Started = time.Now()
	impostor := booted("vmenet1", victimMAC)
	k.ports = []*port{booted("vmenet0"), impostor}
	if err := g.reconcile(context.Background()); err != nil || impostor.filterIP != "" {
		t.Fatalf("the impostor has %q, %v", impostor.filterIP, err)
	}
}

// A runner waits without an address while one read of the bridge comes back
// empty. Its port is still the one it booted on.
func TestGuardSurvivesAnEmptyRead(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC)}}
	guests := &[]Guest{{Name: "victim", MAC: victimMAC, Started: time.Now()}}
	g := newGuard(k, guests)
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	ports := k.ports
	k.ports = nil
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	k.ports = ports
	(*guests)[0].IP = victimIP
	if err := g.reconcile(context.Background()); err != nil {
		t.Fatal(err)
	}
	if mac, err := g.Pinned(victimIP); err != nil || mac != victimMAC {
		t.Fatalf("pinned to %q, %v", mac, err)
	}
}

// Until flooding is off, the port can learn a sibling's MAC, so it must not be
// trusted with anything.
func TestGuardPinsNothingWhileAPortStillFloods(t *testing.T) {
	k := &kernel{ports: []*port{booted("vmenet0", victimMAC), booted("vmenet1", attackerMAC)}, fail: "-discover vmenet0"}
	g := newGuard(k, bothGuests())
	if err := g.reconcile(context.Background()); err == nil {
		t.Fatal("the failure was not reported")
	}
	if p := k.ports[0]; p.filterMAC != "" || p.filterIP != "" || g.last["vmenet0"] != "failed" {
		t.Fatalf("port = %+v, state %q", p, g.last["vmenet0"])
	}
	if _, err := g.Pinned(attackerIP); err != nil {
		t.Fatalf("the other guest is not pinned: %v", err)
	}
}

// sudo's child keeps the output open after sudo is killed. Waiting for it would
// stop the loop, and with it every pin.
func TestCommandDoesNotWaitForAnOrphan(t *testing.T) {
	ctx, cancel := context.WithTimeout(context.Background(), 50*time.Millisecond)
	defer cancel()
	began := time.Now()
	if _, err := (&Guard{}).command(ctx, false, "/bin/sh", "-c", "sleep 8 & wait"); err == nil {
		t.Fatal("a command cut short succeeded")
	}
	if took := time.Since(began); took > 5*time.Second {
		t.Fatalf("waited %s", took)
	}
}
