# rack-switch-controller

Kubernetes controller that converges a rack's switches from the `RackSwitch`
objects (`tuist.dev/v1alpha1`) in the rack's namespace, through one of two
drivers (`spec.driver`): `omada` adopts TP-Link switches into the Omada SDN
controller and writes them through its Open API; `picos` reads PicOS switches
over NETCONF and writes them over their CLI with commit confirmed (see
[PicOS switches](#picos-switches)). The Omada driver is the
reconciler [`rack-switch-fleet/omada-assessment.md`](../rack-switch-fleet/omada-assessment.md)
sketches, and the Go form of `rack:omada controller`, `adopt` and `apply`
([`rack-switch-fleet/omada.sh`](../rack-switch-fleet/omada.sh)), whose calls
against the real controller are the measured reference for everything here.

The Omada driver never opens SSH to a switch. SSH stays with
[`rack:fleet`](../rack-switch-fleet/AGENTS.md) for what the API cannot read
back and for the console path.

## Which switches

Only objects with `spec.managedBy: controller`. A standalone object, the
default, gets `status.message` saying so and nothing else: no Omada call, no
other status field. `spec.mac`, `spec.managedBy` and `spec.config` are rendered
by `fleet_render_k8s` in `rack-switch-fleet/lib/config.sh`; until it emits
them every object is standalone and the controller does nothing.

## What a reconcile does

1. **Site settings**, read and written only where they differ: the address the
   Omada controller tells adopted switches to connect back to
   (`--controller-address`, its tailnet IP), site SSH on at port 22, and the
   site's device account from its Secret. The device account replaces every
   adopted switch's login.
2. **Adoption.** The switch is found by MAC in the site's device list, or its
   pending list. A pending switch is adopted with the device account first and
   the factory login (`admin`/`admin` unless a Secret says otherwise) second,
   with an event naming which. An "adoption failed" state counts only once the
   switch has shown another state since the request, since a failure from an
   earlier attempt persists until the controller picks the new one up. The
   attempt lives in memory and is polled every 15 seconds; a new leader starts
   it again. Not in the site at all is `Adopted=False`, reason `NotSeen`.
3. **Converge a connected switch**, in order: the management address, hostname,
   each port's description (empty means `Port<n>`), spanning-tree mode, then
   each other gated step. What the API reads back is written only where it
   differs; what it cannot read back (spanning-tree mode, a port override's
   content) is written on every apply. It then reads the switch again, and the
   drift it reports is what is left. A factory switch adopted through zero
   touch (DHCP option 138 names the controller) comes up on DHCP, which is why
   the address is written first; measured with a factory reset of `ber1-mgmt`,
   after which it was the only difference from the render.

**When it writes.** Adoption, site settings and switch writes happen when the
spec's `configRevision` or `metadata.generation` has moved past
`status.observedRevision` / `status.observedGeneration`, or when the switch has
just been adopted, and never while a switch of the same site with a lower
`applyOrder` is not Ready. A controller-managed switch is Ready by its
condition, which must be about its current generation and revision; a
standalone one when `rack:fleet publish` last saw it at its revision with no
drift. One reconcile at a time, one replica holding the leader lease.

Between changes it only reads, every `--resync-interval` (10 minutes), so drift,
the site settings' included (device host, site SSH, device account), is
reported (`drift: drifted`, `Converged=False` reason `Drifted`, one warning
event) and not written over: a change made during an incident is one somebody
meant. A new revision converges it, and so does the one-shot `apply` below.

## Status

`adopted`, `controllerStatus` (the Omada controller's name for the device's
state), `reachable` (connected), `observedRevision` and `observedGeneration`
(set once a converge wrote everything for them and read back clean), `drift`
(`unknown` when not connected), `lastVerified`, `message`, and conditions
`Adopted`, `Converged`, `Ready`. `connectionsUsedSinceBoot` is only ever
written by `rack:fleet publish`.

## Telemetry

`internal/telemetry` reads every managed Omada switch from the Omada controller
once a minute and exports it on the metrics port, which k8s-monitoring's
annotation autodiscovery scrapes. It asks the controller rather than the switch
for the same reason the rest of this controller does: a switch allows only a
few SSH logins per boot, and SNMP is off site-wide. It runs on the leader only
and shares the reconciler's client, so the controller sees one token and one
reader. A PicOS switch has no such controller, so the reconciler reads its
ports on every pass, which is every resync (see
[PicOS switches](#picos-switches)), and the same exporter serves them.

| Metric | Labels | Omada source | PicOS source |
| --- | --- | --- | --- |
| `rack_switch_up` | `site`, `switch` | device list: 1 when connected | 1 when the pass converged or the port read answered |
| `rack_switch_cpu_utilization_ratio` | `site`, `switch` | device list `cpuUtil` | |
| `rack_switch_memory_utilization_ratio` | `site`, `switch` | device list `memUtil` | |
| `rack_switch_temperature_celsius` | `site`, `switch` | `switches/{mac}/health/detail`, 10-minute average | |
| `rack_switch_port_up` | `site`, `switch`, `port` | | `show interface brief`, Status |
| `rack_switch_optic_temperature_celsius` | `site`, `switch`, `port` | `switches/{mac}/ddm/info` | `show interface diagnostics optics all` |
| `rack_switch_optic_tx_power_dbm` | `site`, `switch`, `port` | `ddm/info` `txPowerDbm` | same |
| `rack_switch_optic_rx_power_dbm` | `site`, `switch`, `port` | `ddm/info` `rxPowerDbm`, `-Inf` on `lossOfSignal` | same; `-Inf` is no light |
| `rack_switch_telemetry_last_success_timestamp_seconds` | | when an Omada poll last completed | |
| `rack_switch_telemetry_errors_total` | `stage` | failed reads, by what was being read | `picos-ports` |

`port` is the front-panel number, as in the spec: `28` for `te-1/1/28`.

`switch` is the `RackSwitch` name, not the controller's device name, which
adoption resets to the MAC. `site` is the `RackSwitch`'s `spec.site`, the rack
site, not the Omada site name the controller is configured with.

What gets exported, and what does not:

- **A disconnected switch exports `rack_switch_up 0` and nothing else.** The
  controller keeps the last numbers of a switch it has lost, and they read as
  current. Nothing per-switch is fetched for it either.
- **A standalone object, or one the site does not list, exports nothing.** There
  is no reading to take for it.
- **A model without a temperature sensor exports no temperature**, rather than a
  zero: the health detail says `support: false` for it.
- **A port with a passive DAC has no optic reading.** Digital diagnostics come from
  the transceiver, so only a real optic reports.
- **An Omada optic reports only with `dataReady` 1**, power included; an
  empty cage reports nothing. The dBm fields are documented from controller
  6.3 on and not yet measured.
- **When the controller cannot be read, every reading is dropped** and the last
  success stays where it was. Alert on its age, not on a missing `rack_switch_up`.
- **A PicOS reading lasts two resyncs.** The reconciler records one per pass; a
  switch it has stopped reconciling drops out, so alert on a missing
  `rack_switch_optic_rx_power_dbm` as well as on its value.
- **A PicOS switch reached whose ports could not be read** exports
  `rack_switch_up` without ports and counts `picos-ports`; so does one whose
  output no longer parses, which a PicOS upgrade that changes the tables would
  cause. A switch the pass never reached exports `rack_switch_up 0`.
- **A multi-channel PicOS optic reports its first channel only.** The
  S5860-24XMG's ports take single-channel modules.

**The chassis temperature's unit is inferred.** The API documents the transceiver
temperature as Celsius and the health detail's average only as "average value of
common dimension, such as cpu, memory", as an integer. Compare it once against a
reading taken on the switch before alerting on an absolute value.

## The API, and the gates

Every call was measured on controller 6.3.0.45 and a real switch;
`internal/omada/omadatest` is a fake that answers the same way, refusals
included. Each step beyond hostname, descriptions and spanning-tree mode is
behind a flag (`gates` in the chart); all are on by default:

- `--enable-management-addressing`, on by default: the static address, mask
  and gateway (the site's edge node, which is the path to the controller) of
  the interface with `mvlan` true, sent back as read less its `status`, with
  the fallback fields the controller refuses the block without. The switch
  keeps its controller connection across the change. Its VLAN is reported,
  never moved. Verified end to end on all three alder switches.
- `--enable-vlans`: creates the site networks `config.vlans` lists (never
  deletes one; a site network is shared by every switch in the site) and writes
  every port's VLAN membership as the spec's list, never as "Allow All", even
  for a port naming every network the site has: "Allow All" would carry a
  network added to the site later without a new revision. The renderer expands
  "every site VLAN" into that list, so a new site VLAN reaches a port through a
  new revision. Every port, because a port the API reports as following its
  profile can still hold an old custom list on the switch (measured on
  ber1-tor-b), and the API cannot return an override's content. Verified end
  to end.
- `--enable-lags`: creates LACP groups through the first member's port
  endpoint, with the spec's `name` (the renderer defaults it to `lag<id>`),
  which the members then carry as their description; the SX3832's
  controller refused a static LAG. `portList` says only that a port is in some
  LAG, with no id (measured on ber1-tor-b), so a LAG is known by the name its
  members carry, and the spec's LAG names must be unique. A LAG whose members
  differ from the spec is deleted and created again, every such LAG deleted
  before any is created, so ports can move between LAGs; drift names the
  members each has and wants. A LAG the spec does not name is reported and
  left, and a wanted port inside one stops the pass before anything is written,
  since its id is unknowable. LAG members are skipped by every other port step,
  as the controller refuses changes to them, and the LAG step runs first so a
  port it frees takes its own settings in the same pass. Verified end to end.
- `--enable-port-spanning-tree`: every port's `spanningTreeEnable`, for the
  same reason as VLAN membership: an override written for its VLANs alone would
  keep an earlier spanning-tree setting. Verified end to end.
- `--enable-site-services`: the site-wide LLDP (nested as `{"lldp":
  {"enable": ...}}`) and SNMP (`snmpV1V2CEnable`, `snmpV3Enable`). Measured;
  SNMP is only ever turned off, since the spec carries no community or user to
  turn it on with.

The controller refuses a port or LAG name that is empty or has parentheses in
it; the CRD admits only `[A-Za-z0-9 ._-]`, up to 32, as the renderer does. A
write the controller refuses anyway ends the pass with `Converged=False`,
reason `ConvergeFailed`, carrying its message, and is retried with backoff.

Two measured endpoints it deliberately does not call:
`POST devices/{mac}/forget` factory-resets a switch and releases it from the
controller, and the device CLI configurations (`cli/config/cli-type/1/save`,
then `cli/configs/config-id/{id}/apply`, one configuration per device, devices
named by `deviceMac`) run configuration lines the structured API does not
model; they removed the ToRs' pre-adoption static route by hand.

## PicOS switches

`spec.driver: picos` is a switch running PicOS (FS S5860-24XMG, PicOS
4.7.1M-EC1), reached at `spec.managementAddress` as `--picos-user` (`tuist`)
with the key in `picos-ssh-key`. Zero-touch provisioning gives the switch that
user and key, NETCONF and a random admin password; see
[`rack-switch-fleet`](../rack-switch-fleet/AGENTS.md). Everything below was
measured on a bench unit, and `internal/picos/bench_test.go` (build tag
`bench`) replays it against a real switch.

In a cluster the management address is on the rack's side of an edge, which
advertises it to the tailnet, and only the Tailscale egress ProxyGroup's
proxies route there. So with `--tailscale-egress-proxy-group` the controller
keeps an ExternalName Service per switch, `rackswitch-<name>` in
`--tailscale-egress-namespace`, annotated `tailscale.com/tailnet-ip` with the
address and carrying ports 22 and 830, and dials its DNS name instead, the way
the operator reaches the RackPDU and RackATS cards. A finalizer
(`tuist.dev/rackswitch-egress`) deletes the Service with the RackSwitch, since
one in another namespace cannot be owned. Without the flag it dials the
address, as on a laptop or the bench.

**Adoption** is the first connection, with `status.hostKey` empty: the
controller accepts the host key the switch presents, sets admin's password to
`picos-admin-password` with a confirmed commit, and pins the key's SHA-256
fingerprint in `status.hostKey`. A switch that does not take the key yet (ZTP
has not run) is `Adopted=False`, reason `NotProvisioned`, and is asked again
every 15 seconds. A switch presenting another key is `HostKeyMismatch` and is
never written to; after a factory reset or a replacement unit, clear
`status.hostKey` once the switch is known to be ours.

**Reads** are NETCONF `get-config` of the running configuration (system
hostname, vlans, interface, lacp), on a connection of their own: the server
closes the whole SSH connection when its NETCONF session ends. **Writes** are
one `cli -c` with `configure`, the difference as `set`/`delete` lines, and
`commit confirmed <--picos-confirm-after>`. The controller then reads the
switch over new connections and confirms with `commit` only if it reads back
as written; a change that cut the controller off, or one that did not take,
undoes itself when the timer runs out. The engine remembers a write it could
not confirm, since a read cannot tell a pending commit from a confirmed one,
and confirms it on the next pass if the switch still matches. A controller
restart in that window forgets it, and the rollback then shows as drift.

**Ports** are read after every pass that reached the switch, for
[telemetry](#telemetry): one `cli -c` running `show interface brief` and
`show interface diagnostics optics all`, as a session on the CLI connection the
client keeps. Telemetry adds no poller and, while that connection stays up, no
login; a dropped one costs one new connection per resync, far under sshd's 20
in 60 seconds. The read gives up after 30 seconds, since one reconcile runs at
a time. The optics row format is measured (larch-tor-b te-1/1/28, 18 Dec 2026:
`te-1/1/28  32.00/89.60  3.28  38.51 [C1]  -1.28 [C1]  -4.18 [C1]  10G_BASE_LR`);
the `all` form, the brief table, and the absence of a pager without a terminal
are from the PicOS 4.4 to 4.7 references and not yet measured. Check them with
`TestBenchPorts` before relying on the alert.

What the controller owns, and deletes when the spec stops naming it: the
hostname, VLANs (not VLAN 1), each port's description, VLAN membership
(`family ethernet-switching`) and LAG membership, LAGs (`aggregate-ethernet`)
with LACP, and each LAG member's LACP rate. A LAG's VLANs are its first member
port's, written on the `aeN` interface. Everything else, the management port,
users, NETCONF and port speeds, is left alone.

What PicOS does that the code is shaped around:

- **libssh 0.8.7 serves NETCONF (port 830)** and completes a handshake only
  when the client offers exactly `curve25519-sha256`, so the client offers
  nothing else. It also loses a packet that arrives right after NEWKEYS: about
  half of all handshakes stalled until the server's 10-second deadline, until
  the client held its first post-NEWKEYS packet back 200 ms.
- **sshd (port 22) rejects a source after 20 new connections in 60 seconds**
  (iptables `recent`, every attempt restarting the window) and above 20
  concurrent ones. The CLI connection is kept and every command is a session
  on it; port 830 is not limited.
- Both servers present the same RSA host key; the client asks sshd for RSA
  too, so one pin covers both.
- **pica_sh echoes every line it runs**, passwords included, so the password
  write returns nothing of what it printed.
- **A trunk's VLANs come back as one entry**, `<members><id>10,4000</id>`, with
  ranges such as `10-12`. An access port echoes `port-mode access` and its
  native VLAN; a trunk without one echoes `native-vlan-id 1`. VLAN 1 untagged
  is the default in both modes and is neither rendered nor read.
- **LAG members run fast LACP.** At PicOS's default slow rate, a member whose
  peer stopped without losing link (an admin-down bnxt port keeps its link)
  stayed in the LAG with its share of traffic lost for the 90-second timeout;
  at fast it left within 3 seconds and a continuous ping lost nothing.
- A rollback of LAG membership bounces the members' links for about a second.
- `commit confirmed <n>` takes seconds. The timer survives the session that
  set it, and a plain `commit` from any later session confirms it.

`internal/picos/picostest` is an in-process SSH server with the same CLI and
NETCONF behaviour, which the controller's tests run against.

## Where it differs from the assessment's sketch

- One leader lease for the controller, not one per site. `rack:fleet` and
  `rack:omada` from a laptop do not take it; they keep their own lock in
  `lib/lock.sh`, so do not run them against a site the controller is changing.
- It does not read spanning-tree state over SSH. What the API cannot read back
  is verified with `mise run rack:fleet diff <device>`.
- No rollback. Going back is a revision with the previous values.

## Where it runs

`infra/helm/rack-switch-controller`, installed into the Omada controller's
namespace (`omada`) by `.github/workflows/omada-deployment.yml`, in the cluster
the rack belongs to, watching the rack's namespace. Both, and the Omada site,
the controller address and the 1Password items below, come from the site
definitions of every rack in the env (`kubernetes.namespace`,
`management.controller` and `management.picos`, merged by
`mise run rack:fleet helm-values rack-switch-controller`), not from per-env
chart values. The pod has a required node
affinity away from rack nodes (`rackNodeLabels`: `kubernetes.io/os=darwin`,
`tuist.dev/runtime=tart`, and `node.cluster.x-k8s.io/instance-type=rack` for the
edge node), because a controller behind the switches it changes would be
reconciling its own path to the Omada controller. A rack node of another kind
joining the cluster adds its label there.

It verifies the Omada controller's certificate against the CA in the
`omada-controller-tls` Secret (`omada.caSecret`), which `infra/helm/omada` has
cert-manager issue; only its `ca.crt` is mounted.

Credentials are files in one directory (`--credentials-dir`): `client-id`,
`client-secret`, `device-username`, `device-password`, and optionally
`factory-username` and `factory-password`. They are read on every reconcile,
so a rotated secret needs no restart. In the cluster two ExternalSecrets fill
them from the `onepassword` ClusterSecretStore, whose vault is the cluster's
(`tuist-k8s-<env>`): the items `management.controller.credential_item` and
`device_account_item` name, which have to exist in that vault.

The Omada driver runs when `omada.site` is set (`--omada-site`), the PicOS
driver when `picos.sshKeyItem` is: a third ExternalSecret then fills
`picos-ssh-key` from that SSH key item's "private key" field and
`picos-admin-password` from `picos.adminPasswordItem`. The key is read once at
start, so rotating it is a restart; the admin password is read on every
adoption. A site with PicOS switches only sets no `omada` values at all.
`picos.egress` (the `tailscale-operator` namespace and the `macmini-egress`
ProxyGroup by default) sets the egress flags and a Role for Services there.

## Running it once from a laptop

The CA comes from a Secret, which no elevation reads, so the `kubectl` below
runs with the env's admin kubeconfig.

```
cd infra/rack-switch-controller
go build -o rack-switch-controller ./cmd/manager
./rack-switch-controller apply --object <RackSwitch yaml> \
  --omada-url https://omada.<tailnet>.ts.net:8043 --site ber1 \
  --controller-address <management.controller.address> --credentials-dir <dir> \
  --omada-ca-file <(kubectl -n omada get secret omada-controller-tls -o jsonpath='{.data.ca\.crt}' | base64 -d)
```

The tailnet name is in the controller's certificate; the jsonpath reads only
the CA, not the key beside it.

It runs the same site settings, adoption and converge for one object, writing
everything its spec asks for, prints each write, and exits non-zero when the
switch does not match afterwards. It sees one object, so it checks no apply
order and takes no lock; do not run it while the in-cluster controller is
changing the same site.

## Development

```
cd infra/rack-switch-controller
go test ./...
go vet ./...
mise run rack-switch-controller:generate   # after editing api/v1alpha1
```

The CRD in `infra/helm/tuist/crds/tuist.dev_rackswitches.yaml` is generated
from `api/v1alpha1`, and CI fails when the committed one is stale.
`controllers/envtest_test.go` runs against a real API server when
`KUBEBUILDER_ASSETS` is set, as CI does.
