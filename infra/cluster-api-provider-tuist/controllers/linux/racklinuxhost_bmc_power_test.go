package linux

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"maps"
	"net"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/prometheus/client_golang/prometheus/testutil"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/capiconditions"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/rackcard"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/redfish/redfishtest"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/tailnet"
)

var testBMCRootKey = []byte("tuist-rack-card-test-root-key-0001")

const testBMCMAC = "A0:AD:9F:25:C7:61"

// fakeBMCLink reaches the fake RS501A BMC through any edge, recording the
// edge and address asked for.
type fakeBMCLink struct {
	bmc         *redfishtest.BMC
	fingerprint string
	dial        netDialFunc
	links       []string
	err         error
}

func newFakeBMCLink(t *testing.T) *fakeBMCLink {
	t.Helper()
	bmc := redfishtest.New()
	server := httptest.NewTLSServer(bmc)
	t.Cleanup(server.Close)
	sum := sha256.Sum256(server.Certificate().Raw)
	return &fakeBMCLink{bmc: bmc, fingerprint: hex.EncodeToString(sum[:]),
		dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, network, server.Listener.Addr().String())
		}}
}

func (l *fakeBMCLink) link(_ context.Context, via *infrav1.RackLinuxHost, address string, fn func(netDialFunc) error) error {
	l.links = append(l.links, via.Name+" "+address)
	if l.err != nil {
		return l.err
	}
	return fn(l.dial)
}

func (l *fakeBMCLink) passwords() map[string]string {
	l.bmc.Mu.Lock()
	defer l.bmc.Mu.Unlock()
	return maps.Clone(l.bmc.Passwords)
}

func bmcRootKeySecret() *corev1.Secret {
	return &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: "rack-card-root", Namespace: rackTestNamespace},
		Data:       map[string][]byte{"key": testBMCRootKey},
	}
}

// bmcEdge is an RS501A edge: no AMT, a BMC on the management segment.
func bmcEdge() *infrav1.RackLinuxHost {
	h := edgeHost()
	h.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: "192.168.60.21", MAC: testBMCMAC}
	return h
}

func derivedBMCPassword(site, hostname string, role rackcard.Role) string {
	return rackcard.BMCPassword(testBMCRootKey, site, rackcard.Identity(testBMCMAC, hostname), role)
}

func newBMCHarness(t *testing.T, objs ...runtime.Object) (*installHarness, *fakeBMCLink) {
	t.Helper()
	h, _ := newPowerHarness(t, append(objs, bmcRootKeySecret())...)
	link := newFakeBMCLink(t)
	h.r.BMCLink = link.link
	h.r.BMCRootKeySecret = types.NamespacedName{Namespace: rackTestNamespace, Name: "rack-card-root"}
	h.r.BMCPollInterval = time.Millisecond
	return h, link
}

func (h *installHarness) bmcSecret(t *testing.T, name string) *corev1.Secret {
	t.Helper()
	secret := &corev1.Secret{}
	if err := h.c.Get(context.Background(), types.NamespacedName{Namespace: rackTestNamespace, Name: name + "-bmc"}, secret); err != nil {
		t.Fatal(err)
	}
	return secret
}

func (h *installHarness) bmcSecretOrNil(t *testing.T, name string) *corev1.Secret {
	t.Helper()
	secret := &corev1.Secret{}
	err := h.c.Get(context.Background(), types.NamespacedName{Namespace: rackTestNamespace, Name: name + "-bmc"}, secret)
	if apierrors.IsNotFound(err) {
		return nil
	} else if err != nil {
		t.Fatal(err)
	}
	return secret
}

// A BMC with primeLine's factory password is adopted at its first read: both
// accounts move onto passwords derived from the root key, nothing derivable is
// stored, and the certificate it presented is pinned.
func TestRackBMCAdoptsAFactoryBMCAndReadsItsPower(t *testing.T) {
	h, link := newBMCHarness(t, bmcEdge(), otherConnectedEdge())
	link.bmc.PowerOn = true
	link.bmc.BIOS["NWSK001"] = "Disabled"
	link.bmc.BIOS["FBO001"] = "FBO001_1"
	link.bmc.Registry = []map[string]any{
		{"AttributeName": "NWSK001", "DisplayName": "IPv4 PXE Support", "MenuPath": "./Advanced/Network Stack Configuration",
			"Value": []map[string]string{{"ValueName": "Enabled", "ValueDisplayName": "Enabled"}, {"ValueName": "Disabled", "ValueDisplayName": "Disabled"}}},
		{"AttributeName": "FBO001", "DisplayName": "Fast Boot", "MenuPath": "./Boot",
			"Value": []map[string]string{{"ValueName": "FBO001_0", "ValueDisplayName": "Disabled"}, {"ValueName": "FBO001_1", "ValueDisplayName": "Enabled"}}},
		{"AttributeName": "CSM000", "DisplayName": "CSM Support", "MenuPath": "./Advanced/CSM Configuration"},
	}
	link.bmc.Override = "Pxe"
	link.bmc.BootOptions = []map[string]any{
		{"Id": "Boot0004", "BootOptionReference": "Boot0004", "DisplayName": "ubuntu", "UefiDevicePath": "HD(1,GPT,0A1B)/\\EFI\\ubuntu\\shimx64.efi", "BootOptionEnabled": true},
		{"Id": "UEFI_PXE_1", "BootOptionReference": "Boot0007", "DisplayName": "UEFI: PXE IPv4 Intel(R) Ethernet", "UefiDevicePath": "PciRoot(0x0)/MAC(34D8685A105A,0x1)/IPv4(0.0.0.0)", "BootOptionEnabled": false},
	}

	got := h.reconcile(t, edgeUUID)

	// The BIOS is read in the same session and compared with the baseline,
	// without writing anything to it.
	wantDrift := []string{
		"Restore AC Power Loss: Power On: have Last State",
		"IPv4 PXE Support: Enabled: have Disabled",
		"Console Redirection on COM2 (SOL): Enabled: have false",
		"Secure Boot: Enabled, factory keys: have false",
	}
	if bios := got.Status.BMC.BIOS; bios == nil || bios.Error != "" || !slices.Equal(bios.Drift, wantDrift) || len(link.bmc.Pending) != 0 {
		t.Fatalf("BIOS check %+v, pending %v; want drift %q and nothing written", bios, link.bmc.Pending, wantDrift)
	}
	// It lists every setting, named from the registry with its displayed
	// value, then those the registry does not name; MAPIDS is left out.
	wantSettings := []string{
		"Advanced/Network Stack Configuration / IPv4 PXE Support [NWSK001]: Disabled",
		"Boot / Fast Boot [FBO001]: Enabled",
		"[AridApmLastState]: Last State", "[NWSK000]: Enabled", "[NWSK006]: Enabled",
		"[SECB001]: Disabled", "[TCG001]: Enabled", "[TER002]: false",
	}
	if bios := got.Status.BMC.BIOS; !slices.Equal(bios.Settings, wantSettings) || bios.SettingsError != "" {
		t.Fatalf("BIOS settings %q (error %q), want %q", bios.Settings, bios.SettingsError, wantSettings)
	}
	// So are the boot override and the firmware's boot entries.
	wantOptions := []string{
		`Boot0004: ubuntu (HD(1,GPT,0A1B)/\EFI\ubuntu\shimx64.efi)`,
		"Boot0007: UEFI: PXE IPv4 Intel(R) Ethernet (PciRoot(0x0)/MAC(34D8685A105A,0x1)/IPv4(0.0.0.0)) [disabled]",
	}
	if boot := got.Status.BMC.Boot; boot == nil || boot.Error != "" || boot.Override != "" || boot.PendingOverride != "Once Pxe UEFI" ||
		!slices.Equal(boot.Order, []string{"Boot0004", "Boot0007"}) || !slices.Equal(boot.Options, wantOptions) {
		t.Fatalf("boot read %+v; want pending Once Pxe UEFI, order Boot0004 Boot0007 and options %q", boot, wantOptions)
	}

	if !slices.Equal(link.links, []string{"ber1-edge-b 192.168.60.21"}) {
		t.Fatalf("links %v, want the BMC reached through the other edge", link.links)
	}
	admin, administrator := derivedBMCPassword("ber1", "ber1-edge", rackcard.RoleBMCAdmin), derivedBMCPassword("ber1", "ber1-edge", rackcard.RoleBMCAdministrator)
	if p := link.passwords(); p["admin"] != admin || p["Administrator"] != administrator || len(admin) != 20 {
		t.Fatalf("BMC passwords %v, want admin %q and Administrator %q", p, admin, administrator)
	}
	c := conditions.Get(got, PowerReachableCondition)
	gauge := testutil.ToFloat64(rackLinuxHostPowerReachableGauge.WithLabelValues("ber1-edge", "ber1"))
	if c == nil || c.Status != "True" || gauge != 1 || got.Status.BMC.PowerState != rackPowerOn || got.Status.BMC.LastPowerRead.Via != "ber1-edge-b" {
		t.Fatalf("condition %+v, gauge %v, bmc %+v; want reachable and on", c, gauge, got.Status.BMC)
	}
	secret := h.bmcSecret(t, edgeUUID)
	if string(secret.Data[amtTLSPinKey]) != link.fingerprint || len(secret.Data) != 1 {
		t.Fatalf("Secret data %v, want only the pin %s", secret.Data, link.fingerprint)
	}

	// An hour on, the derived password is what logs in.
	h.now = installEpoch.Add(amtPowerCheckInterval)
	got = h.reconcile(t, edgeUUID)
	if len(link.links) != 2 || !conditions.IsTrue(got, PowerReachableCondition) || got.Status.BMC.LastPowerRead.Error != "" {
		t.Fatalf("links %v, read %+v; want a second read with the derived password", link.links, got.Status.BMC.LastPowerRead)
	}
}

// A BMC that takes none of the operator's passwords is not tried again for an
// hour, so its account is not locked. A person leaves the password it holds
// in the Secret, which the next read adopts it with and removes. An
// Administrator account a person already changed is left alone.
func TestRackBMCWaitsAnHourOnARefusedLoginAndAdoptsWithThePersonsPassword(t *testing.T) {
	h, link := newBMCHarness(t, bmcEdge(), otherConnectedEdge())
	link.bmc.Passwords = map[string]string{"admin": "Someones-Pa55", "Administrator": "Kept-Pa55"}

	got := h.reconcile(t, edgeUUID)
	if c := conditions.Get(got, PowerReachableCondition); c == nil || c.Reason != "BMCLoginRefused" {
		t.Fatalf("condition %+v, want BMCLoginRefused", c)
	}

	h.now = installEpoch.Add(amtPowerCheckInterval - time.Second)
	h.reconcile(t, edgeUUID)
	if len(link.links) != 1 {
		t.Fatalf("tried the BMC %d times within the hour after a refused login", len(link.links))
	}

	secret := &corev1.Secret{
		ObjectMeta: metav1.ObjectMeta{Name: edgeUUID + "-bmc", Namespace: rackTestNamespace},
		Data:       map[string][]byte{bmcAdoptPasswordKey: []byte("Someones-Pa55")},
	}
	if err := h.c.Create(context.Background(), secret); err != nil {
		t.Fatal(err)
	}
	h.now = installEpoch.Add(amtPowerCheckInterval)
	got = h.reconcile(t, edgeUUID)

	if !conditions.IsTrue(got, PowerReachableCondition) {
		t.Fatalf("condition %+v, want reachable", conditions.Get(got, PowerReachableCondition))
	}
	if p := link.passwords(); p["admin"] != derivedBMCPassword("ber1", "ber1-edge", rackcard.RoleBMCAdmin) || p["Administrator"] != "Kept-Pa55" {
		t.Fatalf("BMC passwords %v, want admin derived and Administrator kept", p)
	}
	if _, ok := h.bmcSecret(t, edgeUUID).Data[bmcAdoptPasswordKey]; ok {
		t.Fatal("the adopt password stayed in the Secret")
	}
}

// A BMC no edge reaches reads as BMCUnreachable and is tried again a minute
// later.
func TestRackBMCUnreachableIsRetriedAfterAMinute(t *testing.T) {
	h, link := newBMCHarness(t, bmcEdge(), otherConnectedEdge())
	link.err = errors.New("read the BMC: dial tcp: i/o timeout")

	got := h.reconcile(t, edgeUUID)
	if c := conditions.Get(got, PowerReachableCondition); c == nil || c.Reason != "BMCUnreachable" {
		t.Fatalf("condition %+v, want BMCUnreachable", c)
	}
	h.now = installEpoch.Add(amtPowerRetryInterval - time.Second)
	h.reconcile(t, edgeUUID)
	link.err = nil
	h.now = installEpoch.Add(amtPowerRetryInterval)
	got = h.reconcile(t, edgeUUID)
	if len(link.links) != 2 || !conditions.IsTrue(got, PowerReachableCondition) {
		t.Fatalf("links %v, condition %+v; want one retry, reachable", link.links, conditions.Get(got, PowerReachableCondition))
	}
}

// A host with activated AMT is read through AMT, whatever spec.bmc says.
func TestRackPowerPrefersActivatedAMTOverTheBMC(t *testing.T) {
	host := activatedAMTEdge("")
	host.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: "192.168.60.21"}
	h, link := newBMCHarness(t, host, otherConnectedEdge(), amtSecret("Stored-Pa55!"))
	got := h.reconcile(t, edgeUUID)
	if len(link.links) != 0 || !conditions.IsTrue(got, PowerReachableCondition) || got.Status.AMT.LastPowerRead == nil {
		t.Fatalf("BMC links %v, AMT read %+v; want it reachable through AMT alone", link.links, got.Status.AMT.LastPowerRead)
	}
}

// A running host with a BMC is reinstalled through it: shut down, a one-time
// network boot set while it is off, and powered on, with nothing run on the
// host itself, whose firmware ignored a one-time boot set from there.
func TestRackInstallReinstallsAHostThroughItsBMC(t *testing.T) {
	host := reinstalling()
	host.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: "192.168.60.23", MAC: testBMCMAC}
	h := newInstallHarness(t, host, otherEdge("ber1-edge-b", rackTestNamespace, "ber1", "edge", true), bmcRootKeySecret())
	link := newFakeBMCLink(t)
	h.r.BMCLink = link.link
	h.r.BMCRootKeySecret = types.NamespacedName{Namespace: rackTestNamespace, Name: "rack-card-root"}
	h.r.BMCPollInterval = time.Millisecond
	link.bmc.PowerOn = true
	// larch-store-a's entries (12 Dec 2026): the boot MAC's PXE entry comes
	// after an onboard port's, which a generic one-time PXE boot picks.
	link.bmc.BootOptions = larchBootOptions(svcMAC)
	link.bmc.Targets = []string{"None", "Pxe", "Hdd", "Cd", "UefiBootNext"}
	h.api.devices = []tailnet.Device{svcDevice("old", "2026-09-01T00:00:00Z", true)}

	h.reconcile(t, svcUUID)
	h.servable(t, svcUUID)
	resetsBefore := len(link.bmc.Resets)
	got := h.reconcile(t, svcUUID)

	link.bmc.Mu.Lock()
	resets, override, next, on := link.bmc.Resets[resetsBefore:], link.bmc.Override, link.bmc.BootNext, link.bmc.PowerOn
	link.bmc.Mu.Unlock()
	if !slices.Equal(resets, []string{"GracefulShutdown", "On"}) || override != "UefiBootNext" || next != "Boot0006" || !on {
		t.Fatalf("resets %v, one-time boot %q to %q, on %v; want a shutdown, the boot MAC's PXE entry Boot0006 once, and power on", resets, override, next, on)
	}
	if len(h.runner.runs) != 0 {
		t.Fatalf("ran %d scripts on the host; the BMC alone reboots it", len(h.runner.runs))
	}
	if got.Status.Install.TriggeredAt == nil {
		t.Fatalf("install %+v, want it triggered", got.Status.Install)
	}
	if last := got.Status.BMC.LastPowerAction; last == nil || last.Action != "pxe" || last.Via != "ber1-edge-b" || last.Error != "" || !last.At.Time.Equal(h.now) {
		t.Fatalf("lastPowerAction %+v, want the power cycle recorded with the edge it went through", last)
	}

	h.now = h.now.Add(time.Minute)
	h.reconcile(t, svcUUID)
	link.bmc.Mu.Lock()
	again := len(link.bmc.Resets) - resetsBefore
	link.bmc.Mu.Unlock()
	if again != 2 {
		t.Fatalf("power-cycled the host again: %d resets", again)
	}
}

// A running host whose GRUB can boot its installer partition is rebooted that
// way, even with a BMC: larch-store-a's firmware ignored every one-time boot
// the BMC set (13 Dec 2026).
func TestRackInstallBootsTheInstallerPartitionThroughGRUBBeforeTheBMC(t *testing.T) {
	host := reinstalling()
	host.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: "192.168.60.23", MAC: testBMCMAC}
	h := newInstallHarness(t, host, otherEdge("ber1-edge-b", rackTestNamespace, "ber1", "edge", true), bmcRootKeySecret())
	link := newFakeBMCLink(t)
	h.r.BMCLink = link.link
	h.r.BMCRootKeySecret = types.NamespacedName{Namespace: rackTestNamespace, Name: "rack-card-root"}
	h.r.BMCPollInterval = time.Millisecond
	link.bmc.PowerOn = true
	link.bmc.BootOptions = larchBootOptions(svcMAC)
	link.bmc.Targets = []string{"None", "Pxe", "Hdd", "Cd", "UefiBootNext"}
	h.runner.reply = func(_, script string) string {
		if strings.Contains(script, "grub-editenv") {
			return "tuist-grub: next_entry=tuist-installer, the installer partition /dev/nvme0n1p1\n"
		}
		return ""
	}
	h.api.devices = []tailnet.Device{svcDevice("old", "2026-09-01T00:00:00Z", true)}

	h.reconcile(t, svcUUID)
	h.servable(t, svcUUID)
	resetsBefore := len(link.bmc.Resets)
	got := h.reconcile(t, svcUUID)

	link.bmc.Mu.Lock()
	resets, override := link.bmc.Resets[resetsBefore:], link.bmc.Override
	link.bmc.Mu.Unlock()
	if len(resets) != 0 || override != "" {
		t.Fatalf("resets %v, one-time boot %q; want the BMC left alone", resets, override)
	}
	if len(h.runner.runs) != 1 || got.Status.Install.TriggeredAt == nil {
		t.Fatalf("runs %d, install %+v; want the GRUB script run once and the install triggered", len(h.runner.runs), got.Status.Install)
	}
	// The partition boots today's resident seed, not the one its vendor wrote:
	// that one could not bring up larch-store-a's 25G port (13 Dec 2026).
	_, encoded, _ := strings.Cut(h.runner.runs[0].script, "printf '%s' '")
	encoded, _, _ = strings.Cut(encoded, "'")
	seed, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		t.Fatalf("the script carries no resident seed: %v", err)
	}
	for _, want := range []string{"force_25g", "servers='http://192.168.50.1:8480"} {
		if !strings.Contains(string(seed), want) {
			t.Errorf("the resident seed lacks %q", want)
		}
	}

	h.now = h.now.Add(time.Minute)
	h.reconcile(t, svcUUID)
	if len(h.runner.runs) != 1 {
		t.Fatalf("rebooted the host again: %d runs", len(h.runner.runs))
	}
}

// A host whose firmware has no enabled PXE entry for its boot MAC is left
// running: another port's entry would only fall back to its disk.
func TestRackInstallLeavesAHostWithoutABootMACEntryRunning(t *testing.T) {
	host := reinstalling()
	host.Spec.BMC = &infrav1.RackLinuxHostBMC{Address: "192.168.60.23", MAC: testBMCMAC}
	h := newInstallHarness(t, host, otherEdge("ber1-edge-b", rackTestNamespace, "ber1", "edge", true), bmcRootKeySecret())
	link := newFakeBMCLink(t)
	h.r.BMCLink = link.link
	h.r.BMCRootKeySecret = types.NamespacedName{Namespace: rackTestNamespace, Name: "rack-card-root"}
	h.r.BMCPollInterval = time.Millisecond
	link.bmc.PowerOn = true
	link.bmc.BootOptions = larchBootOptions(svcMAC)
	link.bmc.BootOptions[2]["BootOptionEnabled"] = false
	h.api.devices = []tailnet.Device{svcDevice("old", "2026-09-01T00:00:00Z", true)}

	h.reconcile(t, svcUUID)
	h.servable(t, svcUUID)
	resetsBefore := len(link.bmc.Resets)
	got := h.reconcile(t, svcUUID)

	link.bmc.Mu.Lock()
	resets, override, on := link.bmc.Resets[resetsBefore:], link.bmc.Override, link.bmc.PowerOn
	link.bmc.Mu.Unlock()
	if len(resets) != 0 || override != "" || !on || got.Status.Install.TriggeredAt != nil {
		t.Fatalf("resets %v, one-time boot %q, on %v, install %+v; want the host left running and the install not triggered", resets, override, on, got.Status.Install)
	}
	if c := conditions.Get(got, InstalledCondition); c == nil || c.Reason != "ReinstallNotStarted" || !strings.Contains(c.Message, "no enabled UEFI PXE IPv4 entry for boot MAC "+svcMAC) {
		t.Fatalf("condition %+v, want ReinstallNotStarted naming the boot MAC", c)
	}
}

// larchBootOptions are larch-store-a's boot entries as its BMC listed them on
// 12 Dec 2026, with bootMAC on its machines-network port: Ubuntu, an onboard
// port's PXE entry, then the machines-network port's PXE and HTTP entries.
func larchBootOptions(bootMAC string) []map[string]any {
	mac := strings.ToUpper(strings.ReplaceAll(bootMAC, ":", ""))
	entry := func(ref, name, path string) map[string]any {
		return map[string]any{"Id": ref, "BootOptionReference": ref, "DisplayName": name, "UefiDevicePath": path, "BootOptionEnabled": true}
	}
	return []map[string]any{
		entry("Boot0001", "Ubuntu", `HD(1,GPT,EF4348B6-0316-4058-AA26-57490260F171,0x800,0x200000)/\EFI\ubuntu\shimx64.efi`),
		entry("Boot0002", "UEFI: PXE IPv4 Intel(R) I350 Gigabit Network Connection", "PciRoot(0x5)/Pci(0x3,0x1)/Pci(0x0,0x0)/MAC(A0AD9F25C51F,0x1)/IPv4(0.0.0.0,0x0,DHCP,0.0.0.0,0.0.0.0,0.0.0.0)"),
		entry("Boot0006", "UEFI: PXE IPv4 Broadcom Network Device", "PciRoot(0x6)/Pci(0x1,0x1)/Pci(0x0,0x0)/MAC("+mac+",0x1)/IPv4(0.0.0.0,0x0,DHCP,0.0.0.0,0.0.0.0,0.0.0.0)"),
		entry("Boot000B", "UEFI: HTTP IPv4 Broadcom Network Device", "PciRoot(0x6)/Pci(0x1,0x1)/Pci(0x0,0x0)/MAC("+mac+",0x1)/IPv4(0.0.0.0,0x0,DHCP,0.0.0.0,0.0.0.0,0.0.0.0)/Uri()"),
	}
}
