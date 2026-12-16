package v1alpha1

import (
	corev1 "k8s.io/api/core/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	clusterv1 "sigs.k8s.io/cluster-api/api/core/v1beta1"
)

// Provisioning states of a RackLinuxHost.
const (
	// RackLinuxHostRegistering is a host declared but not yet on the tailnet,
	// with no install the operator can publish for it.
	RackLinuxHostRegistering = "Registering"
	// RackLinuxHostProvisioning is a host with an install published for it
	// that it has not run yet.
	RackLinuxHostProvisioning = "Provisioning"
	// RackLinuxHostProvisioned is a host on the tailnet running the install
	// its reinstallGeneration asks for.
	RackLinuxHostProvisioned = "Provisioned"
	// RackLinuxHostDeprovisioning is a deleted host being retired.
	RackLinuxHostDeprovisioning = "Deprovisioning"
)

// RackLinuxHostSpec is one x86 Linux machine we own, in a rack we operate. It
// is named after the machine's SMBIOS UUID, so the object is the box whatever
// it is called; the name it runs under is spec.hostname. The host joins the
// tailnet by itself from its install, netbooted or from a stick, and the
// operator makes it a node through the CAPI Machine it keeps for it.
type RackLinuxHostSpec struct {
	// Hostname is the name the host runs under: its operating system's, its
	// tailnet device's and its Node's. Changing it rejoins the host under the
	// new name.
	// +kubebuilder:validation:Pattern=`^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$`
	Hostname string `json:"hostname"`

	// Role decides the disk layout the install lays down.
	// +kubebuilder:validation:Enum=edge;services;storage
	Role string `json:"role"`

	// Location is where the box is. `site` composes the providerID.
	Location RackHostLocation `json:"location"`

	// SSHUser is the account the install creates, with the rack's fleet key
	// and passwordless sudo.
	// +kubebuilder:default=tuist
	SSHUser string `json:"sshUser,omitempty"`

	// Tailnet is the identity the host joins the tailnet as.
	Tailnet RackLinuxHostTailnet `json:"tailnet"`

	// BootMAC is the MAC address of the NIC the host netboots from, on the
	// rack's management segment. Unset, the operator takes the one the
	// machine announced as its management port (status.bootMAC).
	// +kubebuilder:validation:Pattern=`^([0-9a-f]{2}:){5}[0-9a-f]{2}$`
	// +optional
	BootMAC string `json:"bootMAC,omitempty"`

	// Node is what the host's Node registers with.
	// +optional
	Node RackLinuxHostNode `json:"node,omitempty"`

	// TPMCheckCode is the check code of the machine's TPM endorsement key from
	// the vendor's acceptance report, which the preinstall image's unit sheet
	// shows: the first 64 bits of the key's SHA-256 in hex. Set, the host's TPM
	// is pinned only to a key that has it, and the internet boot server takes
	// the machine's announcements.
	// +kubebuilder:validation:Pattern=`^[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}-?[0-9a-fA-F]{4}$`
	// +optional
	TPMCheckCode string `json:"tpmCheckCode,omitempty"`

	// Online is whether the host should be powered on. The operator powers it
	// on or off through AMT to match.
	// +kubebuilder:default=true
	Online bool `json:"online"`

	// ReinstallGeneration reinstalls the host whenever it is raised above
	// status.provisioning.installedGeneration, which records the generation
	// the host's current install ran for.
	// +kubebuilder:validation:Minimum=0
	// +optional
	ReinstallGeneration int64 `json:"reinstallGeneration,omitempty"`

	// AMT is what the operator does with the host's Intel AMT, which shares
	// the management port and can power a host whose OS is gone.
	// +optional
	AMT RackLinuxHostAMT `json:"amt,omitempty"`

	// BMC is the host's baseboard management controller, as on the ASUS
	// RS501A. While the host has no activated AMT, the operator drives it
	// over Redfish, through an edge: it reads the power state hourly, to keep
	// PowerReachable current, and power-cycles the host into its network boot
	// for a reinstall. It logs in as admin with a password derived from the
	// rack power cards' root key, adopting a BMC that still has a factory
	// one, or the one a person left in the Secret <name>-bmc as
	// adopt-password. It pins the certificate the BMC first presents there, as
	// tls-sha256.
	// +optional
	BMC *RackLinuxHostBMC `json:"bmc,omitempty"`

	// Edge is how an edge reaches the internet on its first boot, before its
	// rack-edge pod runs: through the other edge, over the site's VRRP VLAN.
	// The chart renders it from the site definition
	// (infra/helm/tuist/rack-sites/<site>.yaml, written by rack:fleet
	// render). Unset, an edge's install takes DHCP on its uplinks.
	// +optional
	Edge *RackLinuxHostEdge `json:"edge,omitempty"`

	// ClusterNetwork joins the host to the cluster's pod network (Cilium)
	// instead of the rack-local bridge, so its pods reach Services and other
	// nodes' pods and are reached from them. Unset, the host runs the
	// rack-local bridge and nothing in the cluster reaches its pods.
	// +optional
	ClusterNetwork *RackLinuxHostClusterNetwork `json:"clusterNetwork,omitempty"`
}

// RackLinuxHostClusterNetwork is how the rest of the cluster reaches a rack
// host that runs Cilium. Every node tunnels to every other at its InternalIP,
// so the host needs one the cluster can reach: the site's public address,
// whose ports the site's edges forward to the host.
type RackLinuxHostClusterNetwork struct {
	// PublicAddress is the site's WAN address. It becomes the Node's
	// InternalIP, and the host holds it on a dummy interface so the kubelet
	// and Cilium can bind it. The site's edges forward the cluster's tunnel
	// (8472/udp), WireGuard (51871/udp), Cilium health (4240/tcp) and kubelet
	// (10250/tcp) ports on it to Address, from the cluster's nodes only. One
	// host per address.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	PublicAddress string `json:"publicAddress"`

	// Address is the host's own address on the site's machines segment, the
	// one the edges forward to.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	Address string `json:"address"`
}

// RackLinuxHostEdge is an edge's end of the site's VRRP VLAN, as the
// rack-edge pod sets it up: an active-backup bond, vrrp0, over one VLAN
// interface per uplink, vrrp0-<n> on the n-th uplink, with the edge's VRRP
// address and a default route through the other edge.
type RackLinuxHostEdge struct {
	// Uplinks are the OS names of the interfaces the edge's data links leave
	// from, in the site's order.
	// +kubebuilder:validation:MinItems=1
	// +kubebuilder:validation:MaxItems=2
	// +kubebuilder:validation:items:Pattern=`^[a-z][a-z0-9]{0,14}$`
	Uplinks []string `json:"uplinks"`

	// VRRP is the edge's address on the site's VRRP VLAN, and its way out.
	VRRP RackLinuxHostEdgeVRRP `json:"vrrp"`

	// WAN is the site's static uplink, which the edge takes on its own while
	// no rack-edge pod runs on it and nobody else answers for the address:
	// the first edge of a site has no other edge to go out through. Its
	// rack-edge pod gives it up before keepalived takes the WAN.
	// +optional
	WAN *RackLinuxHostEdgeWAN `json:"wan,omitempty"`
}

// RackLinuxHostEdgeWAN is a site's static uplink, as the site definition's
// management.edge.wan names it.
type RackLinuxHostEdgeWAN struct {
	// VLAN is the VLAN the WAN rides once the site's ToRs carry it. A factory
	// ToR passes the carrier untagged.
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=4094
	VLAN int32 `json:"vlan"`

	// Address is the site's WAN address, with the prefix length.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$`
	Address string `json:"address"`

	// Gateway is the carrier's end of the WAN.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	Gateway string `json:"gateway"`
}

// RackLinuxHostEdgeVRRP is an edge's address on the site's VRRP VLAN.
type RackLinuxHostEdgeVRRP struct {
	// VLAN is the site's VRRP VLAN.
	// +kubebuilder:validation:Minimum=1
	// +kubebuilder:validation:Maximum=4094
	VLAN int32 `json:"vlan"`

	// Address is the edge's VRRP address, with the prefix length.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$`
	Address string `json:"address"`

	// Peer is the other edge's VRRP address, the edge's default route until
	// keepalived gives it the WAN.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	Peer string `json:"peer"`
}

// RackLinuxHostNode is what a rack host's Node registers with.
type RackLinuxHostNode struct {
	// Labels are registered on top of the labels every rack Linux node
	// carries.
	// +optional
	Labels map[string]string `json:"labels,omitempty"`

	// Taints are registered with the Node.
	// +optional
	Taints []corev1.Taint `json:"taints,omitempty"`
}

// RackLinuxHostBMC is a host's baseboard management controller.
type RackLinuxHostBMC struct {
	// Address is the BMC's IPv4 address on the site's management segment.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	Address string `json:"address"`

	// MAC is the BMC's MAC address, what its derived passwords are derived
	// for. The operator sends the BMC no password until the edge's neighbour
	// table shows this MAC at Address, on the link the edge routes it over,
	// so without it the BMC is not driven.
	// +kubebuilder:validation:Pattern=`^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$`
	// +optional
	MAC string `json:"mac,omitempty"`
}

// RackLinuxHostAMT is what the operator does with a host's Intel AMT.
type RackLinuxHostAMT struct {
	// Activate has the operator activate AMT in admin control mode, with the
	// fleet's provisioning certificate and an admin password it generates and
	// keeps in the Secret <name>-amt. Unset, the operator activates the AMT of
	// the hardware models the fleet lists (--rack-linux-amt-products).
	// Turning it off does not deactivate AMT.
	// +optional
	Activate *bool `json:"activate,omitempty"`

	// Address is the static IPv4 address, with its prefix length, the
	// operator gives activated AMT on the management segment, so AMT keeps
	// one address whatever happens to the host. Unset, the operator takes
	// one from the fleet's AMT address range.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$`
	// +optional
	Address string `json:"address,omitempty"`

	// Gateway is the segment's gateway, which a static address needs. Unset,
	// the fleet's is used.
	// +kubebuilder:validation:Pattern=`^([0-9]{1,3}\.){3}[0-9]{1,3}$`
	// +optional
	Gateway string `json:"gateway,omitempty"`
}

// RackLinuxHostTailnet is the identity a host's install key joins it as.
type RackLinuxHostTailnet struct {
	// Tags the host's device must carry, the tags its install key is minted
	// with. A device with the host's hostname and without all of them is not
	// this host.
	// +kubebuilder:validation:MinItems=1
	Tags []string `json:"tags"`
}

// RackLinuxHostStatus is the observed state of one host.
type RackLinuxHostStatus struct {
	// BootMAC is the boot MAC in effect: spec.bootMAC, or the management port
	// the machine announced.
	// +optional
	BootMAC string `json:"bootMAC,omitempty"`

	// Hardware is what the machine announced about itself, taken once from its
	// RackLinuxCandidate and kept.
	// +optional
	Hardware *RackLinuxHostHardware `json:"hardware,omitempty"`

	// TPM is the machine's TPM, pinned once. The boot server seals the host's
	// seed to it, and hands it to nothing that cannot open it.
	// +optional
	TPM *RackLinuxHostTPM `json:"tpm,omitempty"`

	// Provisioning is where the host is in its life: registering,
	// provisioning an install, provisioned, or deprovisioning.
	// +optional
	Provisioning RackLinuxHostProvisioningStatus `json:"provisioning,omitempty"`

	// Tailnet is the host's current tailnet device. Every install registers a
	// new device, so a new deviceID means the box was reinstalled.
	// +optional
	Tailnet *RackLinuxHostTailnetStatus `json:"tailnet,omitempty"`

	// Install is the install published for the host, until a new tailnet
	// device shows it has run.
	// +optional
	Install *RackLinuxHostInstallStatus `json:"install,omitempty"`

	// WANInInstall is whether the host's latest install put its site's WAN in
	// its netplan, as the first edge of the site with no other edge to go out
	// through. It outlives Install. Only such an edge keeps the WAN on its first
	// uplink: an edge installed through another never had it there, and taking
	// it while the other is briefly off the tailnet cuts this one off.
	// +optional
	WANInInstall bool `json:"wanInInstall,omitempty"`

	// Boot is what the site's boot server reports about the published install.
	// The boot server writes it, and nothing else.
	// +optional
	Boot *RackLinuxHostBootStatus `json:"boot,omitempty"`

	// Power is the host's power state: on while it is on the tailnet, as AMT
	// reports it otherwise.
	// +optional
	Power *RackLinuxHostPowerStatus `json:"power,omitempty"`

	// AMT is the host's Intel AMT as rpc reports it on the host.
	// +optional
	AMT *RackLinuxHostAMTStatus `json:"amt,omitempty"`

	// BMC is what the operator last read from the host's BMC.
	// +optional
	BMC *RackLinuxHostBMCStatus `json:"bmc,omitempty"`

	// +optional
	Conditions clusterv1.Conditions `json:"conditions,omitempty"`
}

// RackLinuxHostHardware is what a machine announced about itself. The boot
// server hands a host's seed only to one of its NICs. To take it again, as
// after replacing a NIC, delete the host's RackLinuxCandidate and its
// status.hardware, and boot its install stick.
type RackLinuxHostHardware struct {
	// Product is the machine's SMBIOS vendor and product name.
	// +optional
	Product string `json:"product,omitempty"`

	// Serial is the machine's SMBIOS serial number.
	// +optional
	Serial string `json:"serial,omitempty"`

	// NICs are the machine's network ports, and BootMAC its management port.
	// +optional
	NICs []RackLinuxCandidateNIC `json:"nics,omitempty"`
	// +optional
	BootMAC string `json:"bootMAC,omitempty"`

	// PinnedAt is when the host took it from its RackLinuxCandidate.
	// +optional
	PinnedAt *metav1.Time `json:"pinnedAt,omitempty"`
}

// RackLinuxHostTPM is a host's TPM, by its endorsement key: from the machine's
// first announcement, or read from the running host over SSH. To pin another,
// as after replacing the board, delete the host's status.tpm.
type RackLinuxHostTPM struct {
	// EK is the TPM's RSA endorsement key, base64 PKIX DER, and Fingerprint
	// its SHA-256.
	EK string `json:"ek"`
	// +optional
	Fingerprint string `json:"fingerprint,omitempty"`

	// Source is where it was pinned from: Announcement or Host.
	Source string `json:"source"`

	// PinnedAt is when.
	PinnedAt metav1.Time `json:"pinnedAt"`
}

// Where a host's TPM was pinned from.
const (
	RackLinuxHostTPMFromAnnouncement = "Announcement"
	RackLinuxHostTPMFromHost         = "Host"
)

// RackLinuxHostProvisioningStatus is where a host is in its life.
type RackLinuxHostProvisioningStatus struct {
	// State is Registering, Provisioning, Provisioned or Deprovisioning.
	// +optional
	State string `json:"state,omitempty"`

	// InstalledGeneration is the reinstallGeneration the host's current
	// install ran for.
	// +optional
	InstalledGeneration int64 `json:"installedGeneration,omitempty"`

	// Message says what the host is waiting for.
	// +optional
	Message string `json:"message,omitempty"`

	// LastTransitionTime is when State last changed.
	// +optional
	LastTransitionTime *metav1.Time `json:"lastTransitionTime,omitempty"`
}

// RackLinuxHostInstallStatus is one published install.
type RackLinuxHostInstallStatus struct {
	// KeyID is the ID of the single-use join key the install carries.
	KeyID string `json:"keyID"`

	// BootMAC is the MAC address the install is published for.
	BootMAC string `json:"bootMAC"`

	// Generation is the reinstallGeneration the install is for.
	// +optional
	Generation int64 `json:"generation,omitempty"`

	// PreviousDeviceID is the host's tailnet device when the install was
	// published; a different device is the install having run.
	// +optional
	PreviousDeviceID string `json:"previousDeviceID,omitempty"`

	OfferedAt metav1.Time `json:"offeredAt"`

	// ExpiresAt is when the join key expires; an install still needed then is
	// published again with a new key.
	ExpiresAt metav1.Time `json:"expiresAt"`

	// HostKeyFingerprint is the SHA-256 fingerprint of the SSH host key the
	// install gives the host, which the operator trusts the new install by.
	// +optional
	HostKeyFingerprint string `json:"hostKeyFingerprint,omitempty"`

	// TriggeredAt is when the operator rebooted the host into the install.
	// +optional
	TriggeredAt *metav1.Time `json:"triggeredAt,omitempty"`
}

// RackLinuxHostBootStatus is what a site's boot servers report about the
// install published for a host. It describes the install with KeyID, and is
// stale once another is published.
type RackLinuxHostBootStatus struct {
	// KeyID is the join key of the install it reports on.
	KeyID string `json:"keyID"`

	// Servers are the boot servers holding the install with the installer
	// ready to serve it. The operator reboots a host into its install only
	// once the boot server that answers its netboot is among them: the one
	// holding the site's provisioning address, or, for an edge, every other
	// edge of its site, since the edge's own goes down with it.
	// +optional
	// +listType=map
	// +listMapKey=node
	Servers []RackLinuxHostBootServer `json:"servers,omitempty"`

	// ServedTo is the MAC the install's seed was handed out to, and
	// ServedAddress the address that asked. The boot server hands the seed to
	// no other MAC.
	// +optional
	ServedTo string `json:"servedTo,omitempty"`

	// +optional
	ServedAddress string `json:"servedAddress,omitempty"`

	// ServedAt is when the seed was first handed out.
	// +optional
	ServedAt *metav1.Time `json:"servedAt,omitempty"`

	// Attested is whether the seed went out sealed to the host's pinned TPM,
	// rather than to the MAC that asked.
	// +optional
	Attested bool `json:"attested,omitempty"`
}

// RackLinuxHostBootServer is one boot server holding a host's install, ready
// to serve it.
type RackLinuxHostBootServer struct {
	// Node is the edge the boot server runs on.
	Node string `json:"node"`

	// HoldsAddress is whether the edge held the site's provisioning address
	// when it reported.
	// +optional
	HoldsAddress bool `json:"holdsAddress,omitempty"`

	// At is when it reported.
	At metav1.Time `json:"at"`
}

// RackLinuxHostPowerStatus is a host's power state.
type RackLinuxHostPowerStatus struct {
	// State is On or Off.
	// +optional
	State string `json:"state,omitempty"`

	// Source is what reported it: Tailnet, for a host connected to the
	// tailnet, or AMT.
	// +optional
	Source string `json:"source,omitempty"`

	// ObservedAt is when it was reported.
	// +optional
	ObservedAt *metav1.Time `json:"observedAt,omitempty"`

	// Changes counts the power changes made since the state last matched
	// spec.online. Each one waits twice as long as the one before.
	// +optional
	Changes int32 `json:"changes,omitempty"`
}

// RackLinuxHostAMTStatus is the host's Intel AMT.
type RackLinuxHostAMTStatus struct {
	// ControlMode is AMT's activation state: pre-provisioning, client or
	// admin.
	// +optional
	ControlMode string `json:"controlMode,omitempty"`

	// Version is the AMT firmware's.
	// +optional
	Version string `json:"version,omitempty"`

	// Link is the wired link AMT sees on the management port: up or down.
	// +optional
	Link string `json:"link,omitempty"`

	// Address is AMT's own IPv4 address on the management port.
	// +optional
	Address string `json:"address,omitempty"`

	// AssignedAddress is the static address the operator gives AMT, with its
	// prefix length: spec.amt.address, or one from the fleet's range.
	// +optional
	AssignedAddress string `json:"assignedAddress,omitempty"`

	// UUID is the machine's SMBIOS UUID as AMT reports it.
	// +optional
	UUID string `json:"uuid,omitempty"`

	// ObservedAt is when the operator last read AMT's state.
	// +optional
	ObservedAt *metav1.Time `json:"observedAt,omitempty"`

	// LastActivation is when the operator last tried to activate AMT.
	// +optional
	LastActivation *metav1.Time `json:"lastActivation,omitempty"`

	// ActivationError is why that attempt failed.
	// +optional
	ActivationError string `json:"activationError,omitempty"`

	// MEBxPasswordSet reports that the operator replaced MEBx's factory
	// password with the one it keeps in the host's AMT Secret.
	// +optional
	MEBxPasswordSet bool `json:"mebxPasswordSet,omitempty"`

	// LastConfiguration is when the operator last configured activated AMT
	// (its MEBx password, its address), and ConfigurationError why that
	// failed.
	// +optional
	LastConfiguration *metav1.Time `json:"lastConfiguration,omitempty"`

	// +optional
	ConfigurationError string `json:"configurationError,omitempty"`

	// LastPowerAction is the last power change the operator asked AMT for.
	// +optional
	LastPowerAction *RackLinuxHostAMTPowerAction `json:"lastPowerAction,omitempty"`

	// LastPowerRead is the last time the operator read the host's power
	// state from AMT, through an edge, as action read. It is read hourly while
	// the host is on the tailnet, so a path that would not power the host on
	// shows before it is needed.
	// +optional
	LastPowerRead *RackLinuxHostAMTPowerAction `json:"lastPowerRead,omitempty"`
}

// RackLinuxHostBMCStatus is what the operator last read from a host's BMC.
type RackLinuxHostBMCStatus struct {
	// PowerState is the host's power state as the BMC last reported it: On
	// or Off.
	// +optional
	PowerState string `json:"powerState,omitempty"`

	// LastPowerRead is the operator's last read of the host's power state
	// from the BMC, through an edge, as action read. It is read hourly, and
	// a minute after a read that failed.
	// +optional
	LastPowerRead *RackLinuxHostAMTPowerAction `json:"lastPowerRead,omitempty"`

	// LastPowerAction is the operator's last power change through the BMC,
	// as action pxe for a reinstall's power cycle into the network boot,
	// with the edge it went through.
	// +optional
	LastPowerAction *RackLinuxHostAMTPowerAction `json:"lastPowerAction,omitempty"`

	// BIOS is the operator's last comparison of the host's BIOS settings,
	// as of its last POST, with the rack's baseline. It is read with the
	// power state, in the same BMC session.
	// +optional
	BIOS *RackLinuxHostBIOSCheck `json:"bios,omitempty"`

	// Boot is the operator's last read of how the host will boot, in the
	// same BMC session as the power state.
	// +optional
	Boot *RackLinuxHostBootRead `json:"boot,omitempty"`
}

// RackLinuxHostBootRead is one read of a host's boot override and boot
// options from its BMC. It only reads: nothing is written to the BMC.
type RackLinuxHostBootRead struct {
	// At is when the operator read them.
	At metav1.Time `json:"at"`

	// Override is the boot override in effect, as "<enabled> <target>
	// <mode>", for example "Once Pxe UEFI". Empty for none.
	// +optional
	Override string `json:"override,omitempty"`

	// PendingOverride is the override written to the BMC's settings
	// object, which it hands the firmware at the next POST. Empty for none.
	// +optional
	PendingOverride string `json:"pendingOverride,omitempty"`

	// Order is the firmware's boot order, by boot option reference.
	// +optional
	Order []string `json:"order,omitempty"`

	// Options lists the firmware's boot options as "<reference>: <name>
	// (<UEFI device path>)", with " [disabled]" on a disabled one. A
	// network entry names its port's MAC in the device path.
	// +optional
	Options []string `json:"options,omitempty"`

	// Error is why they could not be read.
	// +optional
	Error string `json:"error,omitempty"`
}

// RackLinuxHostBIOSCheck is one read of a host's BIOS settings against the
// rack's baseline. It only reads: nothing is written to the BIOS.
type RackLinuxHostBIOSCheck struct {
	// At is when the operator read the settings.
	At metav1.Time `json:"at"`

	// Drift lists each setting that differs from the baseline, as
	// "<setting>: have <value>", for example "IPv4 PXE Support: Enabled:
	// have Disabled". It is empty when the BIOS matches the baseline.
	// +optional
	Drift []string `json:"drift,omitempty"`

	// Settings lists every BIOS setting as of the last POST, as "<menu> /
	// <name> [<attribute>]: <value>", named from the BIOS's attribute
	// registry, for example "Advanced/Network Stack Configuration / IPv4
	// PXE Support [NWSK001]: Enabled". An attribute the registry does not
	// name is "[<attribute>]: <value>".
	// +optional
	Settings []string `json:"settings,omitempty"`

	// SettingsError is why the registry could not be read, which leaves
	// Settings unnamed.
	// +optional
	SettingsError string `json:"settingsError,omitempty"`

	// Error is why the settings could not be read.
	// +optional
	Error string `json:"error,omitempty"`
}

// RackLinuxHostAMTPowerAction is one power change asked of a host's AMT, or
// a read of its power state from AMT or the BMC.
type RackLinuxHostAMTPowerAction struct {
	// Action is on, off, a tuist.dev/reboot value (cycle, reset or pxe), or
	// read for a read of the power state.
	Action string `json:"action"`

	// At is when the operator asked.
	At metav1.Time `json:"at"`

	// Via is the host whose SSH session reached AMT or the BMC.
	// +optional
	Via string `json:"via,omitempty"`

	// Error is why the change was not made.
	// +optional
	Error string `json:"error,omitempty"`
}

// RackLinuxHostTailnetStatus is one tailnet device.
type RackLinuxHostTailnetStatus struct {
	// DeviceID is the Tailscale device ID.
	// +optional
	DeviceID string `json:"deviceID,omitempty"`

	// Name is the device's MagicDNS name.
	// +optional
	Name string `json:"name,omitempty"`

	// Address is the device's tailnet IPv4 address: what the operator dials
	// and what the kubelet advertises as the node's InternalIP.
	// +optional
	Address string `json:"address,omitempty"`

	// Connected reports whether the device is connected to the tailnet now.
	// +optional
	Connected bool `json:"connected,omitempty"`

	// Created is when the device registered.
	// +optional
	Created *metav1.Time `json:"created,omitempty"`

	// LastSeen is when the device was last connected.
	// +optional
	LastSeen *metav1.Time `json:"lastSeen,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:resource:path=racklinuxhosts,scope=Namespaced,categories=cluster-api,shortName=rlh
// +kubebuilder:validation:XValidation:rule="self.metadata.name.matches('^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')",message="a RackLinuxHost is named after the machine's SMBIOS UUID, in lowercase"
// +kubebuilder:validation:XValidation:rule="self.spec.location.site != ''",message="spec.location.site is required; it composes the providerID"
// +kubebuilder:validation:XValidation:rule="!has(self.spec.edge) || self.spec.role == 'edge'",message="only an edge has spec.edge"
// +kubebuilder:printcolumn:name="Hostname",type=string,JSONPath=".spec.hostname"
// +kubebuilder:printcolumn:name="Role",type=string,JSONPath=".spec.role"
// +kubebuilder:printcolumn:name="State",type=string,JSONPath=".status.provisioning.state"
// +kubebuilder:printcolumn:name="Tailnet",type=string,JSONPath=".status.tailnet.address"
// +kubebuilder:printcolumn:name="Connected",type=boolean,JSONPath=".status.tailnet.connected"
// +kubebuilder:printcolumn:name="Power",type=string,JSONPath=".status.power.state"
// +kubebuilder:printcolumn:name="Site",type=string,priority=1,JSONPath=".spec.location.site"
// +kubebuilder:printcolumn:name="BootMAC",type=string,priority=1,JSONPath=".status.bootMAC"
// +kubebuilder:printcolumn:name="Device",type=string,priority=1,JSONPath=".status.tailnet.deviceID"
// +kubebuilder:printcolumn:name="Install",type=string,priority=1,JSONPath=".status.install.keyID"
// +kubebuilder:printcolumn:name="AMT",type=string,priority=1,JSONPath=".status.amt.controlMode"
// +kubebuilder:printcolumn:name="PowerReachable",type=string,priority=1,JSONPath=".status.conditions[?(@.type==\"PowerReachable\")].status"
// +kubebuilder:printcolumn:name="TPM",type=string,priority=1,JSONPath=".status.tpm.fingerprint"
// +kubebuilder:printcolumn:name="Age",type="date",JSONPath=".metadata.creationTimestamp"

// RackLinuxHost is one x86 Linux machine in a rack we operate.
type RackLinuxHost struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   RackLinuxHostSpec   `json:"spec,omitempty"`
	Status RackLinuxHostStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true

// RackLinuxHostList is a list of RackLinuxHost.
type RackLinuxHostList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []RackLinuxHost `json:"items"`
}

func init() {
	SchemeBuilder.Register(&RackLinuxHost{}, &RackLinuxHostList{})
}

func (h *RackLinuxHost) GetConditions() clusterv1.Conditions {
	return h.Status.Conditions
}

func (h *RackLinuxHost) SetConditions(c clusterv1.Conditions) {
	h.Status.Conditions = c
}
