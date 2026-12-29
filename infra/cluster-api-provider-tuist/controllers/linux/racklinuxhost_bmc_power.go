package linux

import (
	"context"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strings"
	"time"

	"golang.org/x/crypto/ssh"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/types"
	clusterv1 "sigs.k8s.io/cluster-api/api/core/v1beta1"

	infrav1 "github.com/tuist/tuist/infra/cluster-api-provider-tuist/api/v1alpha1"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/capiconditions"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/rackcard"
	"github.com/tuist/tuist/infra/cluster-api-provider-tuist/internal/redfish"
)

// bmcLinkFunc runs fn with a dialer onto the site's management segment
// through via, once via shows address is on one of its links, and returns
// errAMTNotOnLink, before running fn, when it is not.
type bmcLinkFunc func(ctx context.Context, via *infrav1.RackLinuxHost, address string, fn func(netDialFunc) error) error

const (
	bmcAdminUser         = "admin"
	bmcAdministratorUser = "Administrator"
	// bmcAdoptPasswordKey is where a person puts the admin password a BMC
	// holds when it is neither derived nor a factory one. The operator moves
	// the BMC onto its derived password and removes the key.
	bmcAdoptPasswordKey = "adopt-password"

	// bmcBootTimeout bounds a power cycle into the network boot: a graceful
	// shutdown, a forced one when that does not take, the one-time boot and
	// the power-on.
	bmcBootTimeout  = 6 * time.Minute
	bmcShutdownWait = 3 * time.Minute
	bmcForceOffWait = time.Minute
	bmcPollInterval = 5 * time.Second
)

// bmcFactoryPasswords are what an RS501A's admin account ships with:
// primeLine's, then ASUS's. bmcAdministratorFactoryPassword is ASUS's for the
// second account.
var (
	bmcFactoryPasswords             = []string{"Primeline1", "admin"}
	bmcAdministratorFactoryPassword = "superuser"
)

// errBMCLoginRefused is a BMC that took none of the passwords the operator
// knows for its admin account. It is not tried again for an hour, so the
// operator does not lock the account.
var errBMCLoginRefused = errors.New("the BMC refused its derived password and every factory one")

// bmcCanPower reports whether the operator drives the host's power through its
// BMC: it has one, and no activated AMT.
func (r *RackLinuxHostReconciler) bmcCanPower(host *infrav1.RackLinuxHost) bool {
	return host.Spec.BMC != nil && !r.amtCanPower(host)
}

// bmcSecretName is the Secret holding the pin of the certificate the host's
// BMC first presented, and a password for the operator to adopt it with.
func bmcSecretName(host *infrav1.RackLinuxHost) string {
	return host.Name + "-bmc"
}

// reconcileBMCPower reads the power state of a host driven through its BMC,
// hourly, or amtPowerRetryInterval after a read that failed, to keep
// PowerReachable current. The first read adopts the BMC. It returns when to
// look again, or 0 for a host it does not read.
func (r *RackLinuxHostReconciler) reconcileBMCPower(ctx context.Context, host *infrav1.RackLinuxHost) time.Duration {
	if !r.bmcCanPower(host) {
		return 0
	}
	if host.Status.BMC == nil {
		host.Status.BMC = &infrav1.RackLinuxHostBMCStatus{}
	}
	if read := host.Status.BMC.LastPowerRead; read != nil {
		interval := amtPowerReadInterval(read)
		if strings.HasPrefix(read.Error, errBMCLoginRefused.Error()) {
			interval = amtPowerCheckInterval
		}
		if wait := read.At.Add(interval).Sub(r.now()); wait > 0 {
			return wait
		}
	}
	record := &infrav1.RackLinuxHostAMTPowerAction{Action: "read", At: metav1.NewTime(r.now())}
	host.Status.BMC.LastPowerRead = record
	var state string
	via, err := r.withBMC(ctx, host, func(bmc *redfish.Client) error {
		var err error
		if state, err = readBMCPowerState(ctx, bmc); err != nil {
			return err
		}
		host.Status.BMC.BIOS = checkBIOS(ctx, bmc, r.now())
		host.Status.BMC.Boot = readBoot(ctx, bmc, r.now())
		return nil
	})
	record.Via = via
	if err != nil {
		record.Error = err.Error()
		return amtPowerRetryInterval
	}
	host.Status.BMC.PowerState = state
	return amtPowerCheckInterval
}

// checkBIOS compares the host's BIOS settings with the rack's baseline. A
// failed read is recorded on the check and leaves the power read standing.
func checkBIOS(ctx context.Context, bmc *redfish.Client, now time.Time) *infrav1.RackLinuxHostBIOSCheck {
	check := &infrav1.RackLinuxHostBIOSCheck{At: metav1.NewTime(now)}
	drift, err := bmc.Check(ctx, redfish.Baseline)
	if err != nil {
		check.Error = fmt.Sprintf("read the BIOS settings: %v", err)
		return check
	}
	for _, d := range drift {
		check.Drift = append(check.Drift, fmt.Sprintf("%s: have %v", d.What, d.Have))
	}
	settings, err := bmc.BIOSSettings(ctx)
	if err != nil {
		check.SettingsError = err.Error()
	}
	for _, s := range settings {
		entry := fmt.Sprintf("[%s]: %v", s.Attribute, s.Value)
		if s.Name != "" {
			entry = strings.TrimPrefix(s.Menu+" / ", " / ") + s.Name + " " + entry
		}
		check.Settings = append(check.Settings, entry)
	}
	return check
}

// readBoot reads the host's boot override and boot options. A failed read is
// recorded on the read and leaves the power read standing.
func readBoot(ctx context.Context, bmc *redfish.Client, now time.Time) *infrav1.RackLinuxHostBootRead {
	read := &infrav1.RackLinuxHostBootRead{At: metav1.NewTime(now)}
	boot, err := bmc.Boot(ctx)
	if err != nil {
		read.Error = fmt.Sprintf("read the boot options: %v", err)
		return read
	}
	read.Override, read.PendingOverride, read.Order = boot.Override, boot.Pending, boot.Order
	for _, o := range boot.Options {
		entry := fmt.Sprintf("%s: %s (%s)", o.Reference, o.Name, o.DevicePath)
		if !o.Enabled {
			entry += " [disabled]"
		}
		read.Options = append(read.Options, entry)
	}
	return read
}

// readBMCPowerState is the host's power state as On or Off. Redfish's
// PoweringOff is still on; PoweringOn and Paused are not yet.
func readBMCPowerState(ctx context.Context, bmc *redfish.Client) (string, error) {
	state, err := bmc.PowerState(ctx)
	if err != nil {
		return "", fmt.Errorf("read the BMC's power state: %w", err)
	}
	if state == "On" || state == "PoweringOff" {
		return rackPowerOn, nil
	}
	return rackPowerOff, nil
}

// bootNetworkOnceOverBMC power-cycles the host into its firmware's PXE entry
// for its boot MAC, once, through its BMC: it finds that entry, shuts the host
// down, forcing it off when it does not stop within bmcShutdownWait, sets the
// one-time boot to the entry, which the BMC takes only while the host is off,
// and powers it on. Without an enabled entry for the boot MAC, or with a BMC
// that does not take a one-time boot to an entry, it leaves the host as it
// is. It returns how the host went off and the entry it boots.
func (r *RackLinuxHostReconciler) bootNetworkOnceOverBMC(ctx context.Context, host *infrav1.RackLinuxHost) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, bmcBootTimeout)
	defer cancel()
	how := "it was off"
	if host.Status.BMC == nil {
		host.Status.BMC = &infrav1.RackLinuxHostBMCStatus{}
	}
	record := &infrav1.RackLinuxHostAMTPowerAction{Action: "pxe", At: metav1.NewTime(r.now())}
	host.Status.BMC.LastPowerAction = record
	via, err := r.withBMC(ctx, host, func(bmc *redfish.Client) error {
		boot, err := bmc.Boot(ctx)
		if err != nil {
			return fmt.Errorf("read the boot options: %w", err)
		}
		entry, ok := boot.PXEEntry(host.Status.BootMAC)
		if !ok {
			return fmt.Errorf("the firmware has no enabled UEFI PXE IPv4 entry for boot MAC %s", host.Status.BootMAC)
		}
		if !boot.CanBootOnceTo() {
			return fmt.Errorf("the BMC does not take a one-time boot to a boot entry (UefiBootNext); it allows %s", strings.Join(boot.Targets, ", "))
		}
		state, err := readBMCPowerState(ctx, bmc)
		if err != nil {
			return err
		}
		if state == rackPowerOn {
			if err := bmc.Reset(ctx, redfish.ResetGracefulShutdown); err != nil {
				return fmt.Errorf("shut the host down: %w", err)
			}
			how = "shut down"
			off, err := r.waitBMCPowerOff(ctx, bmc, bmcShutdownWait)
			if err != nil {
				return err
			}
			if !off {
				if err := bmc.Reset(ctx, redfish.ResetForceOff); err != nil {
					return fmt.Errorf("force the host off after %s: %w", bmcShutdownWait, err)
				}
				how = fmt.Sprintf("forced off after %s", bmcShutdownWait)
				if off, err = r.waitBMCPowerOff(ctx, bmc, bmcForceOffWait); err != nil {
					return err
				} else if !off {
					return fmt.Errorf("the host was still on %s after it was forced off", bmcForceOffWait)
				}
			}
		}
		if err := bmc.BootOnceTo(ctx, entry.Reference); err != nil {
			return fmt.Errorf("set the one-time boot to %s: %w", entry.Reference, err)
		}
		if err := bmc.Reset(ctx, redfish.ResetOn); err != nil {
			return fmt.Errorf("power the host on: %w", err)
		}
		how += ", booting " + entry.Reference + " " + entry.Name
		return nil
	})
	record.Via = via
	if err != nil {
		record.Error = err.Error()
	}
	return how, err
}

// waitBMCPowerOff reads the power state until it is Off or wait passes, and
// reports whether it went off.
func (r *RackLinuxHostReconciler) waitBMCPowerOff(ctx context.Context, bmc *redfish.Client, wait time.Duration) (bool, error) {
	poll := r.BMCPollInterval
	if poll == 0 {
		poll = bmcPollInterval
	}
	deadline := time.Now().Add(wait)
	for {
		state, err := readBMCPowerState(ctx, bmc)
		if err != nil {
			return false, err
		}
		if state == rackPowerOff {
			return true, nil
		}
		if time.Now().After(deadline) {
			return false, nil
		}
		select {
		case <-ctx.Done():
			return false, ctx.Err()
		case <-time.After(poll):
		}
	}
}

// withBMC runs fn with a client logged in to the host's BMC as admin, through
// the first connected edge of its site that has the BMC on a link of its own,
// with spec.bmc.mac at its address, and returns that edge's name.
func (r *RackLinuxHostReconciler) withBMC(ctx context.Context, host *infrav1.RackLinuxHost, fn func(*redfish.Client) error) (string, error) {
	if host.Spec.BMC.MAC == "" {
		return "", errors.New("spec.bmc.mac is not set; the operator sends a BMC no password before an edge shows that MAC at its address")
	}
	rootKey, err := r.bmcRootKey(ctx)
	if err != nil {
		return "", err
	}
	vias, err := r.managementTunnelHosts(ctx, host)
	if err != nil {
		return "", err
	}
	link := r.BMCLink
	if link == nil {
		link = func(ctx context.Context, via *infrav1.RackLinuxHost, address string, fn func(netDialFunc) error) error {
			return r.onManagementLink(ctx, r.sshFleet(), via, address, bmcNeighborIs(ctx, via, address, host.Spec.BMC.MAC), fn)
		}
	}
	address := host.Spec.BMC.Address
	var missed []string
	for _, via := range vias {
		err := link(ctx, via, address, func(dial netDialFunc) error {
			bmc, err := r.loginBMC(ctx, host, rootKey, dial)
			if err != nil {
				return err
			}
			return fn(bmc)
		})
		if errors.Is(err, errAMTNotOnLink) {
			missed = append(missed, err.Error())
			continue
		}
		return via.Name, err
	}
	return "", fmt.Errorf("no edge of site %q reaches the BMC at %s: %s", host.Spec.Location.Site, address, strings.Join(missed, "; "))
}

// bmcNeighborIs accepts via's route to a BMC only when via's neighbour table
// holds mac at address on the device that route leaves by. It runs before any
// password is sent: the passwords are derived for mac, and nothing else
// holds the address to the BMC whose MAC it is, since a new BMC's certificate
// is pinned at its first login. A tailnet peer or one of via's own addresses
// has no neighbour entry, and another device on the segment has another MAC.
func bmcNeighborIs(ctx context.Context, via *infrav1.RackLinuxHost, address, mac string) func(*ssh.Client, string) error {
	return func(c *ssh.Client, route string) error {
		dev := fieldAfter(route, "dev")
		// A TCP handshake, sending nothing, resolves the neighbour.
		if conn, err := c.DialContext(ctx, "tcp", net.JoinHostPort(address, "443")); err == nil {
			conn.Close()
		}
		session, err := c.NewSession()
		if err != nil {
			return fmt.Errorf("%w: open a session on %s: %v", errAMTNotOnLink, via.Name, err)
		}
		neighbors, err := session.Output("ip neigh show " + address)
		session.Close()
		if err != nil {
			return fmt.Errorf("%w: read %s's neighbour table: %v", errAMTNotOnLink, via.Name, err)
		}
		for _, line := range strings.Split(string(neighbors), "\n") {
			if dev != "" && fieldAfter(line, "dev") == dev && strings.EqualFold(fieldAfter(line, "lladdr"), mac) {
				return nil
			}
		}
		return fmt.Errorf("%w: %s reaches %s on %q, where its neighbour table holds %q, not the BMC's MAC %s",
			errAMTNotOnLink, via.Name, address, dev, strings.TrimSpace(string(neighbors)), mac)
	}
}

// fieldAfter is the word after key in line, as ip prints its attributes.
func fieldAfter(line, key string) string {
	fields := strings.Fields(line)
	for i := 0; i+1 < len(fields); i++ {
		if fields[i] == key {
			return fields[i+1]
		}
	}
	return ""
}

// bmcRootKey is the root key the BMCs' passwords are derived from, the one
// the rack power cards' are.
func (r *RackLinuxHostReconciler) bmcRootKey(ctx context.Context) ([]byte, error) {
	if r.BMCRootKeySecret.Name == "" {
		return nil, errors.New("the BMC passwords' root key is not configured (--rack-card-root-secret)")
	}
	secret := &corev1.Secret{}
	if err := r.Get(ctx, r.BMCRootKeySecret, secret); err != nil {
		return nil, fmt.Errorf("read the BMC passwords' root key %s: %w", r.BMCRootKeySecret, err)
	}
	key, err := rackcard.ParseRootKey(secret.Data["key"])
	if err != nil {
		return nil, fmt.Errorf("the BMC passwords' root key %s: %w", r.BMCRootKeySecret, err)
	}
	return key, nil
}

// loginBMC logs in to the host's BMC as admin with its derived password. A BMC
// that refuses it is adopted: the operator logs in with the password a person
// left in the Secret, else a factory one, and moves admin onto the derived
// password, and Administrator too while it still has its factory one. The
// BMC's certificate is pinned at the first login.
func (r *RackLinuxHostReconciler) loginBMC(ctx context.Context, host *infrav1.RackLinuxHost, rootKey []byte, dial netDialFunc) (*redfish.Client, error) {
	secret, err := r.bmcSecret(ctx, host)
	if err != nil {
		return nil, err
	}
	pin := string(secret.Data[amtTLSPinKey])
	var presented string
	client := func(user, password string) *redfish.Client {
		return &redfish.Client{
			Endpoint: "https://" + host.Spec.BMC.Address,
			Username: user,
			Password: password,
			HTTP: &http.Client{Timeout: 30 * time.Second, Transport: &http.Transport{
				DialContext:       dial,
				DisableKeepAlives: true,
				TLSClientConfig:   pinnedTLS("the BMC", pin, &presented),
			}},
		}
	}
	site := host.Spec.Location.Site
	identity := rackcard.Identity(host.Spec.BMC.MAC, host.Spec.Hostname)
	derived := rackcard.BMCPassword(rootKey, site, identity, rackcard.RoleBMCAdmin)
	candidates := []string{derived}
	if adopt := string(secret.Data[bmcAdoptPasswordKey]); adopt != "" {
		candidates = append(candidates, adopt)
	}
	candidates = append(candidates, bmcFactoryPasswords...)

	for _, password := range candidates {
		bmc := client(bmcAdminUser, password)
		if _, err := bmc.PowerState(ctx); bmcRefused(err) {
			continue
		} else if err != nil {
			return nil, fmt.Errorf("log in to the BMC at %s: %w", host.Spec.BMC.Address, err)
		}
		changed := false
		if pin == "" && presented != "" {
			secret.Data[amtTLSPinKey] = []byte(presented)
			pin = presented
			changed = true
		}
		if password != derived {
			if err := bmc.SetPassword(ctx, bmcAdminUser, derived); err != nil {
				return nil, fmt.Errorf("move the BMC's admin account onto its derived password: %w", err)
			}
			administrator := client(bmcAdministratorUser, bmcAdministratorFactoryPassword)
			if _, err := administrator.PowerState(ctx); err == nil {
				if err := administrator.SetPassword(ctx, bmcAdministratorUser,
					rackcard.BMCPassword(rootKey, site, identity, rackcard.RoleBMCAdministrator)); err != nil {
					return nil, fmt.Errorf("move the BMC's Administrator account onto its derived password: %w", err)
				}
			}
			r.Recorder.Eventf(host, corev1.EventTypeNormal, "BMCAdopted",
				"Moved the BMC at %s onto its derived passwords", host.Spec.BMC.Address)
			bmc = client(bmcAdminUser, derived)
		}
		if _, ok := secret.Data[bmcAdoptPasswordKey]; ok {
			delete(secret.Data, bmcAdoptPasswordKey)
			changed = true
		}
		if changed {
			if err := r.saveBMCSecret(ctx, secret); err != nil {
				return nil, err
			}
		}
		return bmc, nil
	}
	return nil, fmt.Errorf("%w; put the admin password it holds in Secret %s/%s, key %s",
		errBMCLoginRefused, secret.Namespace, secret.Name, bmcAdoptPasswordKey)
}

// bmcSecret is the host's BMC Secret, a new one when it has none yet. It
// holds no password the operator can derive.
func (r *RackLinuxHostReconciler) bmcSecret(ctx context.Context, host *infrav1.RackLinuxHost) (*corev1.Secret, error) {
	secret := &corev1.Secret{}
	name := types.NamespacedName{Namespace: r.CredentialsManager.Namespace, Name: bmcSecretName(host)}
	if err := r.Get(ctx, name, secret); apierrors.IsNotFound(err) {
		secret = &corev1.Secret{ObjectMeta: metav1.ObjectMeta{Name: name.Name, Namespace: name.Namespace,
			Labels: map[string]string{"app.kubernetes.io/managed-by": "capi-scaleway-applesilicon"}}}
	} else if err != nil {
		return nil, fmt.Errorf("read the BMC's Secret %s: %w", name, err)
	}
	if secret.Data == nil {
		secret.Data = map[string][]byte{}
	}
	return secret, nil
}

func (r *RackLinuxHostReconciler) saveBMCSecret(ctx context.Context, secret *corev1.Secret) error {
	var err error
	if secret.ResourceVersion == "" {
		err = r.Create(ctx, secret)
	} else {
		err = r.Update(ctx, secret)
	}
	if err != nil {
		return fmt.Errorf("record the BMC's certificate pin in %s/%s: %w", secret.Namespace, secret.Name, err)
	}
	return nil
}

// bmcRefused reports a BMC that refused the login.
func bmcRefused(err error) bool {
	var rfErr *redfish.Error
	return errors.As(err, &rfErr) && rfErr.Status == http.StatusUnauthorized
}

// reportBMCReachable records in PowerReachable whether the host's BMC
// answered the last read, and reports whether it did.
func reportBMCReachable(host *infrav1.RackLinuxHost) bool {
	var read *infrav1.RackLinuxHostAMTPowerAction
	if host.Status.BMC != nil {
		read = host.Status.BMC.LastPowerRead
	}
	switch {
	case read == nil:
		conditions.MarkUnknown(host, PowerReachableCondition, "NotRead", "the BMC has not been read through an edge yet")
		return false
	case strings.HasPrefix(read.Error, errBMCLoginRefused.Error()):
		conditions.MarkFalse(host, PowerReachableCondition, "BMCLoginRefused", clusterv1.ConditionSeverityWarning,
			"the BMC at %s refused the operator's logins at %s: %s", host.Spec.BMC.Address, read.At.UTC().Format(time.RFC3339), read.Error)
		return false
	case read.Error != "":
		conditions.MarkFalse(host, PowerReachableCondition, "BMCUnreachable", clusterv1.ConditionSeverityWarning,
			"the last read of the BMC at %s, at %s, failed: %s", host.Spec.BMC.Address, read.At.UTC().Format(time.RFC3339), read.Error)
		return false
	}
	conditions.MarkTrue(host, PowerReachableCondition)
	return true
}
