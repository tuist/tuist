package racknode

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/pem"
	"fmt"
	"io/fs"
	"math/big"
	"slices"
	"strings"
	"testing"
	"time"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
)

var testNow = time.Date(2026, 9, 26, 12, 0, 0, 0, time.UTC)

type fakeFile struct {
	data []byte
	mode fs.FileMode
}

// fakeHost is a node: files in memory, and commands answered by what the test
// says each prints or how it fails.
type fakeHost struct {
	files    map[string]fakeFile
	answers  map[string]string
	failures map[string]int
	ran      []string
	// stdin is what each command that read standard input was given.
	stdin []string
	// onRun lets a test change the host when a command runs.
	onRun func(command string)
}

func newFakeHost() *fakeHost {
	h := &fakeHost{files: map[string]fakeFile{}, answers: map[string]string{
		"dpkg-query -W -f=${Status} containerd": "install ok installed",
		"containerd config default":             "[plugins]\n  SystemdCgroup = false\n",
		"hostnamectl --static":                  "ber1-edge-a\n",
		"apt-cache madison kubelet":             " kubelet | 1.34.8-1.1 | https://pkgs.k8s.io/core:/stable:/v1.34/deb  Packages\n kubelet | 1.34.7-1.1 | https://pkgs.k8s.io/core:/stable:/v1.34/deb  Packages\n",
		"dpkg-query -W -f=${Version} kubelet":   "1.34.8-1.1",
	}, failures: map[string]int{}}
	h.files[kubeletKeyring] = fakeFile{data: []byte("key"), mode: 0o644}
	h.files[kubeletSources] = fakeFile{data: []byte("deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.34/deb/ /\n"), mode: 0o644}
	return h
}

// withIdentity gives the kubelet a client certificate valid until notAfter.
func (h *fakeHost) withIdentity(t *testing.T, notAfter time.Time) {
	t.Helper()
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "system:node:ber1-edge-a"}, NotBefore: testNow.Add(-time.Hour), NotAfter: notAfter}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	h.files[KubeletClientCertPath] = fakeFile{data: pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), mode: 0o600}
	h.files[KubeletKubeconfigPath] = fakeFile{data: []byte("apiVersion: v1\n"), mode: 0o600}
}

func (h *fakeHost) ReadFile(p string) ([]byte, error) {
	f, ok := h.files[p]
	if !ok {
		return nil, fs.ErrNotExist
	}
	return f.data, nil
}

func (h *fakeHost) Stat(p string) (fs.FileMode, bool, error) {
	f, ok := h.files[p]
	return f.mode, ok, nil
}

func (h *fakeHost) WriteFile(p string, data []byte, mode fs.FileMode) error {
	h.files[p] = fakeFile{data: append([]byte(nil), data...), mode: mode}
	return nil
}

func (h *fakeHost) RemoveAll(p string) error {
	for name := range h.files {
		if name == p || strings.HasPrefix(name, p+"/") {
			delete(h.files, name)
		}
	}
	return nil
}

func (h *fakeHost) Run(_ context.Context, stdin []byte, name string, args ...string) ([]byte, error) {
	command := strings.Join(append([]string{name}, args...), " ")
	h.ran = append(h.ran, command)
	if stdin != nil {
		h.stdin = append(h.stdin, string(stdin))
	}
	if h.onRun != nil {
		h.onRun(command)
	}
	if code, ok := h.failures[command]; ok {
		return nil, &ExitError{Command: command, Code: code}
	}
	return []byte(h.answers[command]), nil
}

func (h *fakeHost) ranAny(prefix string) bool {
	for _, c := range h.ran {
		if strings.HasPrefix(c, prefix) {
			return true
		}
	}
	return false
}

func testConfig() infrav1.RackNodeConfig {
	return infrav1.RackNodeConfig{
		Hash:     "hash-1",
		Hostname: "ber1-edge-a",
		Files: []infrav1.RackNodeFile{
			{Path: "/etc/modules-load.d/tuist-k8s.conf", Mode: "0644", Group: "modules", Content: "overlay\nbr_netfilter"},
			{Path: "/etc/systemd/network/10-tuist-management.network", Mode: "0644", Group: "network", Content: "[Match]\n"},
			{Path: "/var/lib/kubelet/config.yaml", Mode: "0644", Group: "kubelet", Content: "kind: KubeletConfiguration\n"},
		},
		Absent:     []infrav1.RackNodeFile{{Path: "/etc/tuist/old.conf", Group: "kubelet"}},
		Modules:    []string{"overlay", "br_netfilter"},
		Sysctl:     []infrav1.RackNodeSysctl{{Path: "/etc/sysctl.d/99-tuist-k8s.conf"}, {Path: "/etc/sysctl.d/99-tuist-hardening.conf", Optional: true}},
		Containerd: infrav1.RackNodeContainerd{ConfigPath: "/etc/containerd/config.toml"},
		Kubelet:    infrav1.RackNodeKubelet{Channel: "v1.34", Version: "1.34.8"},
	}
}

func apply(t *testing.T, h *fakeHost, req Request) Result {
	t.Helper()
	res, err := Apply(context.Background(), h, req, Options{Now: func() time.Time { return testNow }, Sleep: func(time.Duration) {}})
	if err != nil {
		t.Fatalf("Apply: %v", err)
	}
	return res
}

func TestApplyWritesTheConfigurationAndRestartsWhatItChanged(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.files["/etc/tuist/old.conf"] = fakeFile{data: []byte("x"), mode: 0o644}

	res := apply(t, h, Request{Config: testConfig()})

	if res.Applied != "hash-1" || res.NeedsBootstrap || res.ForeignJoin {
		t.Fatalf("result %+v", res)
	}
	if got := string(h.files["/etc/modules-load.d/tuist-k8s.conf"].data); got != "overlay\nbr_netfilter\n" {
		t.Fatalf("a file's content %q, want it with a final newline", got)
	}
	if got := string(h.files["/etc/containerd/config.toml"].data); !strings.Contains(got, "SystemdCgroup = true") {
		t.Fatalf("containerd config %q", got)
	}
	if _, ok := h.files["/etc/tuist/old.conf"]; ok {
		t.Fatal("an absent path is still there")
	}
	for _, want := range []string{"modprobe overlay", "modprobe br_netfilter", "sysctl -q -p /etc/sysctl.d/99-tuist-k8s.conf", "networkctl reload", "systemctl restart containerd", "systemctl restart kubelet", "apt-mark hold kubelet"} {
		if !h.ranAny(want) {
			t.Errorf("did not run %q; ran %v", want, h.ran)
		}
	}
	if h.ranAny("systemctl daemon-reexec") {
		t.Error("re-executed systemd, whose configuration did not change")
	}
	if string(h.files[HashPath].data) != "hash-1\n" {
		t.Fatalf("recorded %q", h.files[HashPath].data)
	}

	h.ran = nil
	again := apply(t, h, Request{Config: testConfig()})
	if len(again.Changed) != 0 || len(again.Restarted) != 0 || h.ranAny("systemctl restart") || h.ranAny("networkctl") {
		t.Fatalf("a second apply of the same configuration changed %v and restarted %v", again.Changed, again.Restarted)
	}
}

// ethtoolRings is `ethtool -g` as a Broadcom N225P prints it: the maximums
// first, under the same names as the current sizes.
func ethtoolRings(rx, tx int) string {
	return fmt.Sprintf("Ring parameters for x:\nPre-set maximums:\nRX:\t\t\t2047\nRX Mini:\t\tn/a\nRX Jumbo:\t\t8191\nTX:\t\t\t2047\n"+
		"Current hardware settings:\nRX:\t\t\t%d\nRX Mini:\t\tn/a\nRX Jumbo:\t\t2044\nTX:\t\t\t%d\nRX Buf Len:\t\tn/a\n", rx, tx)
}

// Resizing a ring resets the interface, so only an interface of the driver
// whose rings are smaller than the size is resized, and every apply after
// leaves it alone.
func TestApplyRaisesTheRingsOfTheDriversInterfacesThatAreSmaller(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.answers["ls /sys/class/net"] = "cilium_wg0\neno1\nens17f0np0\nens17f1np1\nlo\n"
	h.failures["readlink /sys/class/net/cilium_wg0/device/driver"] = 1
	h.failures["readlink /sys/class/net/lo/device/driver"] = 1
	h.answers["readlink /sys/class/net/eno1/device/driver"] = "../../../../bus/pci/drivers/igb\n"
	h.answers["readlink /sys/class/net/ens17f0np0/device/driver"] = "../../../../bus/pci/drivers/bnxt_en\n"
	h.answers["readlink /sys/class/net/ens17f1np1/device/driver"] = "../../../../bus/pci/drivers/bnxt_en\n"
	h.answers["ethtool -g ens17f0np0"] = ethtoolRings(511, 511)
	h.answers["ethtool -g ens17f1np1"] = ethtoolRings(2047, 2047)
	h.onRun = func(command string) {
		if command == "ethtool -G ens17f0np0 rx 2047 tx 2047" {
			h.answers["ethtool -g ens17f0np0"] = ethtoolRings(2047, 2047)
		}
	}
	cfg := testConfig()
	cfg.Rings = []infrav1.RackNodeRing{{Driver: "bnxt_en", Size: 2047}}

	res := apply(t, h, Request{Config: cfg})

	if res.Applied != "hash-1" || !slices.Contains(res.Changed, "rings ens17f0np0") {
		t.Fatalf("result %+v", res)
	}
	var resized []string
	for _, c := range h.ran {
		if strings.HasPrefix(c, "ethtool -G") {
			resized = append(resized, c)
		}
	}
	if !slices.Equal(resized, []string{"ethtool -G ens17f0np0 rx 2047 tx 2047"}) {
		t.Fatalf("resized %v", resized)
	}

	h.ran = nil
	again := apply(t, h, Request{Config: cfg})
	if h.ranAny("ethtool -G") || slices.Contains(again.Changed, "rings ens17f0np0") {
		t.Fatalf("a second apply resized again: ran %v", h.ran)
	}
}

// A NIC that refuses a size keeps the hash from being recorded, so the next
// apply retries it, but the kubelet and containerd have been seen to first.
func TestApplyRecordsNoHashWhenARingResizeFails(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.answers["ls /sys/class/net"] = "ens17f0np0\n"
	h.answers["readlink /sys/class/net/ens17f0np0/device/driver"] = "../../../../bus/pci/drivers/bnxt_en\n"
	h.answers["ethtool -g ens17f0np0"] = ethtoolRings(511, 511)
	h.failures["ethtool -G ens17f0np0 rx 2047 tx 2047"] = 1
	cfg := testConfig()
	cfg.Rings = []infrav1.RackNodeRing{{Driver: "bnxt_en", Size: 2047}}

	res, err := Apply(context.Background(), h, Request{Config: cfg}, Options{Now: func() time.Time { return testNow }, Sleep: func(time.Duration) {}})

	if err == nil || res.Applied != "" {
		t.Fatalf("err %v, result %+v", err, res)
	}
	if _, ok := h.files[HashPath]; ok {
		t.Fatal("recorded the hash of a configuration whose rings are not applied")
	}
	if !h.ranAny("systemctl restart kubelet") {
		t.Fatalf("the kubelet waited on the rings; ran %v", h.ran)
	}
}

func TestApplyRestartsADaemonThatIsNotRunning(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	apply(t, h, Request{Config: testConfig()})
	h.ran = nil
	h.failures["systemctl is-active --quiet kubelet"] = 3

	res := apply(t, h, Request{Config: testConfig()})

	if len(res.Restarted) != 1 || res.Restarted[0] != "kubelet" {
		t.Fatalf("restarted %v", res.Restarted)
	}
}

func TestApplyLeavesAHostKubeadmJoined(t *testing.T) {
	h := newFakeHost()
	h.files["/etc/kubernetes/kubelet.conf"] = fakeFile{data: []byte("x"), mode: 0o600}

	res := apply(t, h, Request{Config: testConfig()})

	if !res.ForeignJoin || len(h.ran) != 0 || len(res.Changed) != 0 {
		t.Fatalf("result %+v ran %v", res, h.ran)
	}
}

func TestApplyAsksForABootstrapTokenWhenTheKubeletHasNoIdentity(t *testing.T) {
	for name, identity := range map[string]time.Time{"none": {}, "expiring": testNow.Add(5 * time.Minute)} {
		t.Run(name, func(t *testing.T) {
			h := newFakeHost()
			if !identity.IsZero() {
				h.withIdentity(t, identity)
			}
			res := apply(t, h, Request{Config: testConfig()})
			if !res.NeedsBootstrap || res.Applied != "" || h.ranAny("systemctl restart") {
				t.Fatalf("result %+v ran %v", res, h.ran)
			}
		})
	}
}

func TestApplyJoinsWithABootstrapKubeconfigAndRemovesIt(t *testing.T) {
	h := newFakeHost()
	h.onRun = func(command string) {
		if command == "systemctl restart kubelet" {
			if _, ok := h.files[BootstrapKubeconfigPath]; !ok {
				t.Error("the kubelet started without its bootstrap kubeconfig")
			}
			h.withIdentity(t, testNow.Add(365*24*time.Hour))
		}
	}

	res := apply(t, h, Request{Config: testConfig(), Bootstrap: "token: abcdef.0123456789abcdef"})

	if res.Applied != "hash-1" || res.NeedsBootstrap {
		t.Fatalf("result %+v", res)
	}
	if _, ok := h.files[BootstrapKubeconfigPath]; ok {
		t.Fatal("the bootstrap kubeconfig, which carries the token, is still on the host")
	}
}

func TestApplyFailsAJoinWhoseKubeletGetsNoCertificate(t *testing.T) {
	h := newFakeHost()
	h.answers["journalctl -u kubelet -n 40 --no-pager"] = "kubelet: bootstrap token rejected"
	clock := testNow
	_, err := Apply(context.Background(), h, Request{Config: testConfig(), Bootstrap: "token: x"},
		Options{Now: func() time.Time { return clock }, Sleep: func(d time.Duration) { clock = clock.Add(d) }})

	if err == nil || !strings.Contains(err.Error(), "bootstrap token rejected") {
		t.Fatalf("err %v", err)
	}
	if _, ok := h.files[BootstrapKubeconfigPath]; ok {
		t.Fatal("left the bootstrap kubeconfig behind")
	}
	if _, ok := h.files[HashPath]; ok {
		t.Fatal("recorded a configuration it did not finish applying")
	}
}

func TestApplyInstallsExactlyTheConfiguredKubeletAndNeverDowngrades(t *testing.T) {
	for name, tc := range map[string]struct {
		installed   string
		newer       bool
		wantInstall bool
	}{
		"older":   {installed: "1.34.7-1.1", wantInstall: true},
		"missing": {installed: "", wantInstall: true},
		"newer":   {installed: "1.35.0-1.1", newer: true},
		"same":    {installed: "1.34.8-1.1"},
	} {
		t.Run(name, func(t *testing.T) {
			h := newFakeHost()
			h.withIdentity(t, testNow.Add(24*time.Hour))
			h.answers["dpkg-query -W -f=${Version} kubelet"] = tc.installed
			if !tc.newer {
				h.failures[fmt.Sprintf("dpkg --compare-versions %s gt 1.34.8-1.1", tc.installed)] = 1
			}
			apply(t, h, Request{Config: testConfig()})
			if got := h.ranAny("env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 -y -qq install --allow-change-held-packages kubelet=1.34.8-1.1"); got != tc.wantInstall {
				t.Fatalf("installed %v, want %v; ran %v", got, tc.wantInstall, h.ran)
			}
		})
	}
}

const tailscaleInstall = "systemd-run --wait --collect --quiet --unit=tuist-tailscale-install --setenv=DEBIAN_FRONTEND=noninteractive " +
	"apt-get -o DPkg::Lock::Timeout=600 -y -qq install --allow-downgrades --allow-change-held-packages tailscale="

// Pinning back to the previous release is how a Tailscale upgrade is rolled
// back, so unlike the kubelet it moves in both directions.
func TestApplyInstallsExactlyTheConfiguredTailscaleInEitherDirection(t *testing.T) {
	const madison = " tailscale | 1.106.4 | https://pkgs.tailscale.com/stable/ubuntu noble/main amd64 Packages\n" +
		" tailscale | 1.96.5 | https://pkgs.tailscale.com/stable/ubuntu noble/main amd64 Packages\n"
	for name, tc := range map[string]struct {
		configured  string
		installed   string
		wantInstall bool
	}{
		"upgrade":   {configured: "1.106.4", installed: "1.96.5", wantInstall: true},
		"downgrade": {configured: "1.96.5", installed: "1.106.4", wantInstall: true},
		"same":      {configured: "1.106.4", installed: "1.106.4"},
	} {
		t.Run(name, func(t *testing.T) {
			h := newFakeHost()
			h.withIdentity(t, testNow.Add(24*time.Hour))
			h.answers["dpkg-query -W -f=${Version} tailscale"] = tc.installed
			h.answers["apt-cache madison tailscale"] = madison
			cfg := testConfig()
			cfg.Tailscale = &infrav1.RackNodeTailscale{Version: tc.configured}

			apply(t, h, Request{Config: cfg})

			install := -1
			for i, c := range h.ran {
				if strings.HasPrefix(c, tailscaleInstall) {
					if c != tailscaleInstall+tc.configured {
						t.Fatalf("installed %q, want tailscale=%s", c, tc.configured)
					}
					install = i
				}
			}
			if got := install >= 0; got != tc.wantInstall {
				t.Fatalf("installed %v, want %v; ran %v", got, tc.wantInstall, h.ran)
			}
			if !h.ranAny("apt-mark hold tailscale") {
				t.Error("did not hold tailscale")
			}
			for i, c := range h.ran {
				if install >= 0 && strings.HasPrefix(c, "systemctl restart") && i < install {
					t.Errorf("%q ran before Tailscale was installed", c)
				}
			}
		})
	}
}

func TestApplyRefreshesAptForATailscaleReleaseItDoesNotKnow(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.answers["dpkg-query -W -f=${Version} tailscale"] = "1.96.5"
	h.onRun = func(command string) {
		if command == "env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 -y -qq update" {
			h.answers["apt-cache madison tailscale"] = " tailscale | 1.106.4 | https://pkgs.tailscale.com/stable/ubuntu noble/main amd64 Packages\n"
		}
	}
	cfg := testConfig()
	cfg.Tailscale = &infrav1.RackNodeTailscale{Version: "1.106.4"}

	apply(t, h, Request{Config: cfg})

	if !h.ranAny(tailscaleInstall + "1.106.4") {
		t.Fatalf("did not install 1.106.4; ran %v", h.ran)
	}
}

func TestApplyLeavesTailscaleAloneUnlessConfigured(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	apply(t, h, Request{Config: testConfig()})
	for _, c := range h.ran {
		if strings.Contains(c, "tailscale") {
			t.Errorf("ran %q with no Tailscale release configured", c)
		}
	}

	h = newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	cfg := testConfig()
	cfg.Tailscale = &infrav1.RackNodeTailscale{Version: "1.106.9"}
	if _, err := Apply(context.Background(), h, Request{Config: cfg}, Options{Now: func() time.Time { return testNow }, Sleep: func(time.Duration) {}}); err == nil {
		t.Fatal("applied a Tailscale release apt does not have")
	}
	if h.ranAny("systemd-run") {
		t.Errorf("tried to install a release apt does not have; ran %v", h.ran)
	}
}

func TestApplyAddsTheKubeletRepositoryForAnotherMinor(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	cfg := testConfig()
	cfg.Kubelet = infrav1.RackNodeKubelet{Channel: "v1.35", Version: "1.35.1"}
	h.answers["apt-cache madison kubelet"] = " kubelet | 1.35.1-1.1 | https://pkgs.k8s.io/core:/stable:/v1.35/deb  Packages\n"

	apply(t, h, Request{Config: cfg})

	if !strings.Contains(string(h.files[kubeletSources].data), "stable:/v1.35/deb/") {
		t.Fatalf("sources %q", h.files[kubeletSources].data)
	}
	for _, want := range []string{"curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.35/deb/Release.key", "gpg --batch --yes --dearmor -o " + kubeletKeyring, "env DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 -y -qq update"} {
		if !h.ranAny(want) {
			t.Errorf("did not run %q", want)
		}
	}
}

func TestApplyRenamesTheHostAndRejoinsWithoutItsOldIdentity(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.files["/etc/hosts"] = fakeFile{data: []byte("127.0.0.1 localhost\n127.0.1.1 ber1-edge\n"), mode: 0o644}
	h.answers["hostnamectl --static"] = "ber1-edge\n"

	res := apply(t, h, Request{Config: testConfig(), Rejoin: true})

	if !res.NeedsBootstrap {
		t.Fatalf("result %+v; a rejoin drops the identity, so it needs a bootstrap token", res)
	}
	if !h.ranAny("hostnamectl set-hostname ber1-edge-a") || string(h.files["/etc/hosts"].data) != "127.0.0.1 localhost\n127.0.1.1 ber1-edge-a\n" {
		t.Fatalf("hosts %q ran %v", h.files["/etc/hosts"].data, h.ran)
	}
	if _, ok := h.files[KubeletClientCertPath]; ok {
		t.Fatal("the old identity is still there")
	}
}

func TestApplyTurnsSwapOff(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.answers["swapon --show --noheadings"] = "/swap.img file 4G 0B -2\n"
	h.files["/etc/fstab"] = fakeFile{data: []byte("UUID=abc / ext4 defaults 0 1\n/swap.img none swap sw 0 0\n#/old none swap sw 0 0\n"), mode: 0o644}

	apply(t, h, Request{Config: testConfig()})

	if !h.ranAny("swapoff -a") || string(h.files["/etc/fstab"].data) != "UUID=abc / ext4 defaults 0 1\n#/swap.img none swap sw 0 0\n#/old none swap sw 0 0\n" {
		t.Fatalf("fstab %q", h.files["/etc/fstab"].data)
	}
}

func TestApplyCreatesItsDirectoriesOnce(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.onRun = func(command string) {
		if dir, ok := strings.CutPrefix(command, "mkdir -p "); ok {
			h.files[dir] = fakeFile{mode: fs.ModeDir | 0o755}
		}
	}
	cfg := testConfig()
	cfg.Directories = []string{"/etc/kubernetes/manifests"}

	res := apply(t, h, Request{Config: cfg})
	if !h.ranAny("mkdir -p /etc/kubernetes/manifests") || !contains(res.Changed, "/etc/kubernetes/manifests/") {
		t.Fatalf("changed %v ran %v", res.Changed, h.ran)
	}

	h.ran = nil
	again := apply(t, h, Request{Config: cfg})
	if h.ranAny("mkdir") || len(again.Changed) != 0 {
		t.Fatalf("created a directory that exists: changed %v ran %v", again.Changed, h.ran)
	}
}

func edgeNetworkConfig() infrav1.RackNodeConfig {
	cfg := testConfig()
	cfg.Files = append(cfg.Files,
		infrav1.RackNodeFile{Path: "/etc/systemd/network/05-tuist-edge-uplinks.network", Mode: "0644", Group: "network", Content: "[Match]\nDriver=i40e\n"},
		infrav1.RackNodeFile{Path: "/etc/systemd/networkd.conf.d/10-tuist-edge.conf", Mode: "0644", Group: "networkd", Content: "[Network]\nManageForeignRoutes=no\n"},
		infrav1.RackNodeFile{Path: "/etc/systemd/resolved.conf.d/10-tuist-edge.conf", Mode: "0644", Group: "resolved", Content: "[Resolve]\nDNS=1.1.1.1 8.8.8.8\n"},
	)
	return cfg
}

// networkd and resolved read their own configuration only when they start.
// networkd is restarted once every file is in place, which also reads the
// .network files, so it is not reloaded besides.
func TestApplyRestartsNetworkdAndResolvedForTheirConfiguration(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.onRun = func(command string) {
		if command == "systemctl restart systemd-networkd" {
			for _, p := range []string{"/etc/systemd/network/05-tuist-edge-uplinks.network", "/etc/systemd/networkd.conf.d/10-tuist-edge.conf"} {
				if _, ok := h.files[p]; !ok {
					t.Errorf("networkd restarted before %s was written", p)
				}
			}
		}
	}

	res := apply(t, h, Request{Config: edgeNetworkConfig()})

	for _, unit := range []string{"systemd-networkd", "systemd-resolved"} {
		if !contains(res.Restarted, unit) {
			t.Errorf("restarted %v, want %s", res.Restarted, unit)
		}
	}
	if h.ranAny("networkctl reload") {
		t.Error("reloaded networkd besides restarting it")
	}

	h.ran = nil
	again := apply(t, h, Request{Config: edgeNetworkConfig()})
	if len(again.Restarted) != 0 || h.ranAny("systemctl restart") || h.ranAny("networkctl") {
		t.Fatalf("a second apply of the same configuration restarted %v; ran %v", again.Restarted, h.ran)
	}
}

func TestApplyRestartsOnlyTheDaemonWhoseConfigurationChanged(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	cfg := edgeNetworkConfig()
	apply(t, h, Request{Config: cfg})

	h.ran = nil
	cfg.Files[len(cfg.Files)-1].Content = "[Resolve]\nDNS=9.9.9.9\n"
	res := apply(t, h, Request{Config: cfg})
	if !contains(res.Restarted, "systemd-resolved") || contains(res.Restarted, "systemd-networkd") {
		t.Fatalf("restarted %v, want resolved alone", res.Restarted)
	}

	h.ran = nil
	cfg.Files[len(cfg.Files)-3].Content = "[Match]\nDriver=ixgbe\n"
	res = apply(t, h, Request{Config: cfg})
	if contains(res.Restarted, "systemd-networkd") || !h.ranAny("networkctl reload") {
		t.Fatalf("restarted %v ran %v; a .network file takes a reload", res.Restarted, h.ran)
	}
}

// An apply that wrote networkd's configuration and failed before finishing
// restarts it on the next, though the files no longer differ.
func TestApplyRestartsNetworkdForAConfigurationItDidNotFinishApplying(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	h.failures["systemctl restart systemd-networkd"] = 1
	if _, err := Apply(context.Background(), h, Request{Config: edgeNetworkConfig()}, Options{Now: func() time.Time { return testNow }}); err == nil {
		t.Fatal("an apply whose networkd restart failed succeeded")
	}
	delete(h.failures, "systemctl restart systemd-networkd")

	h.ran = nil
	res := apply(t, h, Request{Config: edgeNetworkConfig()})
	if !contains(res.Restarted, "systemd-networkd") || !contains(res.Restarted, "systemd-resolved") {
		t.Fatalf("restarted %v", res.Restarted)
	}

	h.ran = nil
	other := testConfig()
	other.Hash = "hash-2"
	apply(t, h, Request{Config: other})
	if h.ranAny("systemctl restart systemd-") {
		t.Fatalf("restarted networkd or resolved for a configuration with none of their files; ran %v", h.ran)
	}
}

func TestApplyRestartsNetworkdWhenItsConfigurationIsRemoved(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	apply(t, h, Request{Config: edgeNetworkConfig()})

	h.ran = nil
	cfg := testConfig()
	cfg.Absent = append(cfg.Absent,
		infrav1.RackNodeFile{Path: "/etc/systemd/networkd.conf.d/10-tuist-edge.conf", Group: "networkd"},
		infrav1.RackNodeFile{Path: "/etc/systemd/resolved.conf.d/10-tuist-edge.conf", Group: "resolved"},
	)
	res := apply(t, h, Request{Config: cfg})
	if !contains(res.Restarted, "systemd-networkd") || !contains(res.Restarted, "systemd-resolved") {
		t.Fatalf("restarted %v", res.Restarted)
	}
	if _, ok := h.files["/etc/systemd/networkd.conf.d/10-tuist-edge.conf"]; ok {
		t.Fatal("networkd's configuration is still there")
	}
}

// A unit drop-in takes a daemon-reload, which the apply makes once its files
// are in place, also on a host whose kubelet waits for a bootstrap token. The
// operator runs the apply over SSH, so nothing restarts the unit itself.
func TestApplyReloadsSystemdForAUnitDropIn(t *testing.T) {
	const dropIn = "/etc/systemd/system/ssh.socket.d/10-tuist-no-start-limit.conf"
	h := newFakeHost()
	h.onRun = func(command string) {
		if command == "systemctl daemon-reload" {
			if _, ok := h.files[dropIn]; !ok {
				t.Errorf("reloaded systemd before %s was written", dropIn)
			}
		}
	}
	cfg := testConfig()
	cfg.Files = append(cfg.Files, infrav1.RackNodeFile{Path: dropIn, Mode: "0644", Group: "units", Content: "[Unit]\nStartLimitIntervalSec=0\n"})

	res := apply(t, h, Request{Config: cfg})

	if !res.NeedsBootstrap || !h.ranAny("systemctl daemon-reload") {
		t.Fatalf("result %+v; did not reload systemd for the drop-in; ran %v", res, h.ran)
	}
	for _, c := range h.ran {
		if strings.Contains(c, "ssh") || c == "systemctl daemon-reexec" {
			t.Errorf("ran %q for a unit drop-in", c)
		}
	}
}

func contains(list []string, s string) bool {
	for _, v := range list {
		if v == s {
			return true
		}
	}
	return false
}

// An nftables file defines a table of its own and recreates it when loaded,
// so loading it on every apply undoes anything that flushed it since.
func TestApplyLoadsItsNftablesFilesOnEveryApply(t *testing.T) {
	h := newFakeHost()
	h.withIdentity(t, testNow.Add(24*time.Hour))
	cfg := testConfig()
	cfg.Files = append(cfg.Files, infrav1.RackNodeFile{Path: "/etc/tuist/kubernetes-service.nft", Mode: "0644", Content: "table ip tuist_kubernetes_service {}\n"})
	cfg.Nftables = []string{"/etc/tuist/kubernetes-service.nft"}

	apply(t, h, Request{Config: cfg})
	if !h.ranAny("nft -f /etc/tuist/kubernetes-service.nft") {
		t.Fatalf("did not load the nftables file; ran %v", h.ran)
	}

	h.ran = nil
	apply(t, h, Request{Config: cfg})
	if !h.ranAny("nft -f /etc/tuist/kubernetes-service.nft") {
		t.Fatalf("an apply with nothing changed did not load the nftables file again; ran %v", h.ran)
	}
}
