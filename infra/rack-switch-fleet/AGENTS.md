# Rack switch fleet configuration

The configuration that applies to a rack's switches as a set: VLANs, the
management interface, the services that are on and off, and the port roles.
Rendered from a site definition, compared against the live switch, and applied
in an order chosen by blast radius.

[`infra/rack-switch-prep`](../rack-switch-prep/AGENTS.md) is the other half.
It gives one switch an identity over its USB-C console (hostname, management
address, SSH, fleet key) before the switch has any usable network presence.
Everything after that first touch lives here, because it applies to switches as
a group and belongs in a reviewed change rather than in a per-device bring-up.

## Testing what is built, when the rack is reachable

Grouped by what each piece needs rather than in one sequence, because two of the
three groups do not touch the running rack and can happen in any order or at the
same time. Only group C needs care.

### Before starting

- dnsmasq, for group B: installed with Homebrew on 2026-09-22.
- The USB Ethernet adapter, for group B, is `en7` (`USB 10/100/1000 LAN`,
  Realtek). `en4`, `en5` and `en11` are not physical adapters. Check with
  `networksetup -listallhardwareports`.
- A password on `ber1-mgmt`'s 1Password item, which `rack:ztp` reads (1Password
  asks for Touch ID) and serves as `secret 0`. No hash to prepare.
- `ber1-mgmt` out of storage, for group B, cabled to `en7`, and its console
  cable in reach in case Auto Install has to be armed by hand.

### Group A: answers the biggest open question, and needs no switches at all

The Omada API question can be settled without touching the rack, which makes it
the cheapest useful thing here.

```
helm dependency update infra/helm/omada
helm upgrade --install omada infra/helm/omada -n omada --create-namespace \
  -f infra/helm/omada/values.yaml -f infra/helm/omada/values-staging.yaml
kubectl -n omada port-forward svc/omada-omada-controller 8043:8043
```

Then open `https://localhost:8043/doc.html` and answer one question: **which
switch settings have write endpoints in the Open API.** Compare against the
capability table in [omada-assessment.md](omada-assessment.md). That decides
whether the controller path is a documented vendor API or an undocumented
community one, which are different decisions, and it decides how much of this
directory survives.

**Done on 2026-09-22**, with the controller run locally in Docker rather than on
staging, since the spec needs no cluster:
`docker run -p 8043:8043 mbentley/omada-controller:6.3.0.45`, then
`curl -k https://localhost:8043/v3/api-docs`. On 6.3 every rendered setting has
a write endpoint; on 5.15 spanning-tree mode and LAGs were stacks-only, so the
chart now pins 6.3.0.45. Spanning-tree state is write-only, so verification
stays on SSH. It is a documented vendor API. The table is in
[omada-assessment.md](omada-assessment.md). What remains is its adoption prototype on
`ber1-mgmt`, now against the staging controller; see "The rack in the staging
cluster" below for the steps and who does each.

### Group B: zero touch, on the bench, with a switch nobody depends on

For a switch the controller will adopt this group is superseded: the rack-edge
pod serves DHCP on the edge node's switch port, which gives each known switch
behind the edge its site address, the edge node as router and the controller's
address in option 138, and a factory switch then appears in the controller by
itself (measured; see "Zero touch through the controller, measured" in
omada-assessment.md). What follows is the Auto Install path for a standalone
switch, and `rack:ztp` refuses to serve while that pod runs (see "Auto Install
on the edge node").

`ber1-mgmt` cabled to `ber1-edge`'s i226-LM port (`enp89s0`), which is where its
management link goes in the real rack anyway, with nothing else on that segment.
Serving from the edge node rather than a laptop is also how it would work in a
data center. This never touches the ToRs.

```
mise run rack:ztp ber1-mgmt --via tuist@<ber1-edge> --interface enp89s0 --dry-run
mise run rack:ztp ber1-mgmt --via tuist@<ber1-edge> --interface enp89s0 --create-credentials
```

`ber1-mgmt` had no 1Password item, since it was never prepped;
`--create-credentials` makes one with a generated password, as prep-switch does.

The provisioning address is `management.edge.provisioning` in the site, and the
rack-edge pod puts it on the switch port. `rack:ztp --via` needs dnsmasq on the
edge node itself (`dnsmasq-base`), and only the password read here asks for
anything (Touch ID); sudo there is passwordless. From a laptop instead,
use the USB Ethernet adapter and drop `--via`:
`sudo ifconfig en7 inet 192.168.50.1 netmask 255.255.255.0 up`, then
`--interface en7`.

Before serving, check the segment really is just the switch:
`sudo tcpdump -i enp89s0 -e -n -c 50` on the edge node should show one source
MAC. On 2026-09-22 it showed `a8:29:48:fe:b4:be`, the SG3452 announcing itself
over LLDP, already asking for DHCP from its factory fallback address
192.168.0.1. That MAC is now in the site definition, and with a MAC recorded
`rack:ztp` answers nothing else on the segment.

With that running, power the switch on. A factory switch may start Auto Install
by itself; if dnsmasq logs no DHCP request within a few minutes, arm it over the
console with `boot autoinstall auto-save` then `boot autoinstall start`.
`auto-save` matters: without it the fetched configuration is applied and never
saved. Do not use `persistent-mode`, which re-runs Auto Install on every boot
and moves VLAN 1 to DHCP each time.

Watch dnsmasq's log for three things in order: the DHCP lease, the TFTP read of
`ber1-mgmt.cfg`, and the TFTP read of `fleet.pub`, which is the served file
downloading the fleet key. The switch then moves to its site address,
192.168.0.13, still on that segment. To reach it there without moving a cable,
give the edge node a host route to it; otherwise move the cable to a free copper
port on a ToR, which puts it on the rack LAN.

Success is the switch coming up on its site address with the rendered
configuration and a working key login, having been touched only for power and
a cable. That is the console cable gone from racking a switch. Confirm with
`mise run rack:fleet preflight ber1-mgmt`, and note the model is
`verified: false` in models.json until its port naming is read off the unit, so
`apply` and `replace` will refuse it until that is corrected.

If it fails, the useful question is which half: no DHCP lease is the segment or
the interface, a lease but no TFTP read is Auto Install not armed or option 67
not reaching it, and a read but no change is the configuration being rejected.
A config read with no `fleet.pub` read means Auto Install did not run the
download line: the switch has the password login only, and
`rack:prep-switch ber1-mgmt --import-key ~/.ssh/ber1-switch-rsa.pub` over the
console finishes the job. Record which it was.

**Done on 2026-09-22, end to end.** Served from `ber1-edge` (the cable was in
`enp87s0`, the i226-V port, that time), Auto Install fetched `ber1-mgmt.cfg`,
saved it and rebooted, and the switch came up at 192.168.0.13 matching the
render and reachable with the fleet key. What it took, in order:

1. The switch ignored every DHCP offer until they were sent by unicast; see
   the SG3452 entry under the traps below. `rack:ztp --via` now does that.
2. This unit was not factory fresh: someone had once added the `tuist` login
   (with `ber1-tor-b`'s password) and the fleet key over the console, and its
   management VLAN was on DHCP. Auto Install was `Stop` with auto-save and
   auto-reboot enabled, so it was started over SSH with
   `boot autoinstall start`. Whether a factory-fresh SG3452 starts it on its
   own is still open, and so is whether the served key download ran, since
   the key was already there.
3. Auto Install saves the fetched file verbatim, so the startup configuration
   held the login in plaintext and the key download, which then failed at
   every boot. `mise run rack:fleet save ber1-mgmt` sealed it, and `preflight`
   now refuses a switch in that state.
4. The switch now carries its own `ber1-mgmt switch admin` login, which
   `--create-credentials` made.

On its site address the switch sits on a segment only `ber1-edge` reaches, so
the fleet tools got to it through the edge node: a macvlan on the served port
in a network namespace holding 192.168.0.250, and `ssh` with
`ProxyCommand=ssh tuist@<ber1-edge> sudo ip netns exec <ns> nc %h %p`, which
keeps the fleet key on the laptop. Giving the rack a routed path to the
management segment is convergence work on the edge node, not this directory's.

### Group C: the live ToRs, where care is needed

Both switches were left with wedged SSH daemons, so **reboot both first**; that
also resets the connection budget, about eight per boot, which decides how
much fits. `locate` and `ports` cost nothing, `preflight` one, `recover` two,
`replace` two and a reboot.

**Done on 2026-09-22.** `ber1-tor-b` came back on DHCP at 192.168.0.82 as
predicted; `locate` found it, `recover` put it back and saved, and its startup
configuration now carries the static address. `ber1-tor-a` confirmed clean.
Kept below as the procedure for the next switch that moves.

Two things the real run showed. `recover`'s first session always leaks a
terminal line, because changing the address ends the session before a logout can
reach the switch; it now clears that line itself, in the session that saves.
The first session reads `show users` while it is open and records its own line,
the newest task, by tid and name; the second clears a line only if exactly that
tid and name are still listed. Anyone who connected in between sits directly
below the second session, which is why the line is never picked by position.
When the identity was not captured or nothing matches it, nothing is cleared
and recover prints how to free the line with `sessions`.
And a save written by the switch from its running configuration puts the
firmware's `#` padding back, while one pushed by `replace` does not, so the
committed backup flips between the two forms. Only padding changes; the diff
ignores it.

`clear line <tid>` was also exercised for the first time, on the line that
leak left, and freed it.

1. `mise run rack:fleet locate ber1-tor-b`
2. `mise run rack:fleet recover ber1-tor-b --from <where locate found it>`
3. `mise run rack:fleet preflight ber1-tor-b`

**Required, on ber1-tor-a.** `mise run rack:fleet preflight ber1-tor-a`, and
nothing else. It was left correct and saved; this confirms it.

**Both experiments ran on 2026-09-22.** The rollback one showed that
`reboot-schedule` gives this hardware a confirmed commit, and `apply` now uses it;
see "Apply is a confirmed commit" below. The connection-limit one, one session
every ten minutes on a fresh boot, separates a leak from a rate limiter; see the
connection budget notes for its result.

Read any unfamiliar command's syntax without probing a complete command with
`?`, which has twice executed something.

## Usage

```
mise run rack:fleet render                  # write the desired configs
mise run rack:fleet render --check          # fail if they are out of date
mise run rack:fleet preflight <device>      # users, drift and a backup, in ONE connection
mise run rack:fleet publish <device> [--context <ctx>]  # what preflight saw, into the RackSwitch status
mise run rack:fleet diff [device]           # live switch against the render
mise run rack:fleet apply <device> --dry-run
mise run rack:fleet apply <device>          # rolls itself back unless it verifies
mise run rack:fleet resolve <device>        # lift the hold a pending rollback left, once it is over
mise run rack:fleet save <device>           # save running, once it matches the render
mise run rack:fleet backup [device]         # startup config into the repo
mise run rack:fleet drift                   # every switch; non-zero on drift
mise run rack:fleet replace <device>        # push the whole config, needs a reboot
mise run rack:fleet locate <device>         # find a switch that moved, by MAC
mise run rack:fleet recover <device> --from <address>   # put it back and save
mise run rack:fleet ports [device]          # what is plugged into each port
mise run rack:fleet sessions <device> [tid] # terminal lines, and free one
mise run rack:fleet probe-tftp <device>     # is the TFTP export text or opaque?
mise run rack:ztp <device> [--via <host>] --interface <iface> [--create-credentials]  # zero touch
mise run rack:write-install-usb <disk> --host <node>   # a stick that makes a rack Linux host a node (infra/rack-nodes)
mise run rack:omada controller|devices|inform|adopt|apply|api [device]  # the Omada controller's side
mise run rack:fleet-test                    # the suite; needs no hardware
mise run rack:fleet-test render edge        # the files a site definition change touches
```

The suite runs in CI on any change under `infra/rack-switch-fleet/` or
`mise/tasks/rack/` (`.github/workflows/rack-switch-fleet.yml`), because most of
what it checks exists to catch an edit that looks like tidying, made by someone
who has never read the change that introduced the rule. A guard that only fires
when a human remembers to run it locally is not much better than a comment. CI
also fails if a credential hash ever reaches this directory.

A note on reading its output: a test runner's prose is a convenience and its
exit code is the fact. Three of these tests were red for several rounds of work
because the tail of the `bats` output looked green.

The suite is one bats file per subject under `tests/` (`render`, `edge`,
`session`, `replace`, `recover`, `apply`, `resolve`, `save`, `omada`, `ztp`),
sharing `tests/helpers.bash`. `rack:fleet-test` runs the files side by side and
prints each file's output whole, with how long it took; names run a subset.
Each file runs against its own copy of this directory and `infra/helm`, made
in `setup_file`, and each test takes the lock in its own `FLEET_LOCK_DIR`, so a
test may render into, edit or add to the committed files without touching the
checkout or another file. Most of the suite's time is fake switches waiting
out the session driver's quiet window, so a new test that drives a session
belongs in a file of its own subject rather than in `render`.

`--site` selects the rack and defaults to `ber1`.

Shell and `ssh`, like `rack:prep-switch` beside it. `fleet.sh` is the
implementation and `mise/tasks/rack/fleet.sh` the operator entry point; the
pieces worth testing on their own are in `lib/`. Rendering needs `jq`,
normalising is `awk`, and the diff is `diff -u`, so there is no interpreter to
install and nothing to build.

A render's cost is the number of `jq` and `yq` processes it starts, so a
function reads the fields it needs from the site in one `jq` call (joined with
`\x1f` and split with `read`) rather than one call per field, per node or per
port, and reads the tuist chart's values file with one `yq` call. `render`
runs the site-wide checks once (`fleet_check_site`) and the edge checks once
(`fleet_edge_check`), and sets `FLEET_SITE_CHECKED` and `FLEET_EDGE_CHECKED`
to the site file so each device's and file's render skips them; when they fail
it leaves the variables empty and every render runs and reports them as
before. `fleet_render_k8s` takes the switch's rendered configuration as an
optional third argument and digests it for `configRevision` instead of
rendering it again.

## What the site definition is for

`sites/ber1.json` holds the rack, not the switches: the management prefix and
VLAN, the services the rack wants on or off, and one entry per device giving its
role, model, address and port assignments. A switch's configuration is rendered
from that, so `us1-tor-a` will differ from `ber1-tor-a` only in site variables
and nothing about a switch gets typed twice.

Port naming is a property of the hardware rather than of the rack, so it lives
in `models.json`. A model whose port naming has not been read off a live unit is
marked `verified: false`: it renders, so the design can be reviewed, but `apply`
refuses it. Both models are verified. `tl-sg3452` was confirmed off `ber1-mgmt`
on 2026-09-22 (hardware 1.30, firmware 1.30.0 Build 20251114): all 52 ports are
`gigabitEthernet 1/0/N`, including the four Gigabit SFP slots, and its running
configuration differed from the render only in hostname and DHCP. An earlier
`ten-gigabitEthernet` guess for 49 to 52 would have put four interfaces it does
not have into its zero-touch configuration.

Network settings beyond the management VLAN are optional; each form was read
off `ber1-tor-b` after the controller wrote it, except a machine's untagged port
(see "The machines segment"):

- `vlans`, at the site: `[{id, name}]`. A port carries every site VLAN tagged
  unless it names its own, which is what the controller does with a port on its
  `All` profile.
- On a port in a device's `ports`: `description` (letters, digits, space,
  `. _ -`, since the controller refuses parentheses), `spanning_tree: false`,
  `vlans`, the tagged VLAN ids it carries, and `status: planned` for a cable
  not plugged in yet, which only the cable schedule reads.
- `lags`, on a device: `[{id, name, ports}]`, LACP, the only kind the controller
  would make. The members take the lag's name and VLANs. Each lag needs at
  least two members, each a recorded cable (a node link or a `ports` entry) to
  the same peer from a different NIC, and a name unique on its switch. An ISL
  is a lag at both ends or at neither, with the same cable count at each.
  A lag facing a node needs the node to bond those NICs with 802.3ad, which
  nothing here configures.
  The two ToRs converge one after the other, so the ISL is down between the two
  writes that make it a lag. Apply it with the rack quiet, then check that
  exactly one edge holds `192.168.0.10`.

The `RackSwitch` object carries the same settings as `spec.config`, for the
reconciler that writes them through the controller, rendered from the same data
as the configuration text so the two cannot disagree.

## Ports, and the machines on the other end

A port's configuration should follow from the role of whatever is plugged into
it, so racking a machine is an edit to data rather than to a template. The site
definition carries that join in two halves, and `fleet_port_map` reads them as
one:

- **`nodes`** is everything in the rack with an identity, whether or not it
  occupies a port: the x86 machines, the crash-cart KVMs, the transfer switches
  and PDUs, and the environmental probes, which occupy no port at all. Each has
  a name, a role from `node_roles`, a `hardware` key into `node_models.json`, a
  `status`, and a `links` entry per cable giving the switch, the port and the
  NIC it leaves from. A link whose `port` is `null` is planned but not patched
  yet, which is most of them today, and a node with no links is a node that is
  reached some other way.
- **`devices[].ports`** carries only what is neither a machine nor an appliance:
  the ISL and the WAN ports.

An appliance is a node like any other. Giving the PDU and the KVMs their own
concept would put them back where the compute ports started, as port numbers
typed into a template with no record of what is on the end.

### Out-of-band, and the socket that looks identical

Every x86 node reaches `ber1-mgmt` on copper, alongside its SFP+ DACs, and that
link is its out-of-band path. Which socket matters: **AMT rides the MS-01's
i226-LM only**, and the i226-V beside it is an identical-looking 2.5G port with
no AMT at all. A management link recorded without its NIC is a link that gets
patched into the wrong hole, and nothing reveals it until the node is the one
that needs recovering.

`node_models.json` is therefore hardware fact, the way `models.json` is for
switches: it names each interface and marks the one that carries out-of-band.
Three things are then checked on every render, so the distinction survives
whoever edits the site next:

- a link's NIC has to exist on that node's hardware
- a management link has to land on an interface marked out-of-band
- a node whose hardware declares an out-of-band interface has exactly one
  management link, and it goes to `ber1-mgmt`; a node whose hardware declares
  none has zero

The third matters because `ber1-mgmt` uplinks to the edges directly and never
through a ToR. A management link landing on a ToR would put out-of-band access
behind the thing it exists to recover.

### Things reached over a bus rather than a port

An environmental probe has an identity and no port. An Eaton EMP Gen 2 has no
Ethernet at all: it hangs off a PDU's USB socket through a USB-to-RS485
converter and draws its power over the same link. Its hardware entry declares no
interfaces, which the out-of-band rule below already reads correctly as "no
management link", and it carries an `attachment` instead of a NIC: the host it
chains off, the bus, its Modbus address, and whether it is the terminated one.

That is the same class of trap as i226-LM versus i226-V, so it is checked the
same way. Every address on a chain has to be unique, address 0 is never
detected, and exactly one probe, the last, carries the termination. Break any of
them and the chain silently fails to enumerate with nothing naming the cause.

### The hardware with no out-of-band path

It is scoped to the hardware rather than to every node because **a Mac mini has
no out-of-band network path at all.** Apple silicon has no BMC and no AMT. Its
recovery is a PDU outlet cycle plus `pmset autorestart 1`, and its console is a
crash-cart KVM wheeled to the box, not a permanent link. Requiring a management
link of one would be wrong; allowing one would record a cable that cannot exist.
Both are refused.

That is worth stating as a fact rather than as an exemption. A mini's
out-of-band is not a network path, it is an outlet, which is what makes the
switched PDU a recovery dependency rather than a convenience: until it has a
driver, a wedged mini in the colo has no remote recovery at all. Having the data
say the hardware declares no out-of-band interface keeps that dependency
visible.

There will eventually be forty or more minis, split A/B across the ToRs. They
are the bulk of this rack, so the tests pin this rule down with a fixture mini
as well as the site's own.

Separate trap, same port: a host OS that bridges the LM port or changes its MAC
kills AMT silently. That is not something this repository can check, but it does
have an owner. The x86 prep track activates AMT with `rpc-go` after the OS
install, and that stage can confirm AMT is actually reachable on the management
VLAN before calling the node done, which a bridged or re-MACed LM port fails.

Nothing may claim a port twice, no link may name a switch the site does not
have, and no port may exceed what the model has. All three are checked on every
render, because a rack grows by editing this data.

The model expresses a node's links individually rather than as "which ToR", so
dual-homing is just a second link. The two edges, `ber1-edge-a` and `ber1-edge-b`,
each have one DAC to each ToR. `ber1-edge-b`'s ToR A DAC is the one bought for
the planned MS-01 `ber1-store-b`, which `alder-store-a` replaced with a DAC of
its own.

Everything else is single-homed, by design. The storage pair splits one node per
ToR, matching the split across opposite ATS chains, so losing a ToR costs one
storage node and never both. `ber1-store-a` is on ToR A and `alder-store-a` on
ToR B. That is redundancy that looks like an untidiness, so a later edit moving
them onto one switch would remove it without appearing to remove anything; the
tests fail if the two storage nodes ever share a ToR. Mac minis follow the same
rule for the same reason: one NIC each, split A/B the way the power feeds are.
The pairs are split the same way on power: the two edges, the two storage nodes
and the two ToRs each resolve to different transfer switches, and the tests fail
if a pair ever shares one (see the power section below).

A node carries a `status`. `alder-store-a` is `planned`: an ASUS RS521A
ordered to replace `ber1-store-a`, not delivered yet. Recording it as planned rather than leaving it
out keeps its ToR assignment reviewable before the hardware exists. A link can
carry a `status` of its own, `planned` while its cable is not in yet on a node
that is.

`cables/<site>.md` is the site's cable schedule: one row per cable, power feeds
included, rendered from the same data by `rack:fleet render` and checked by
`render --check`, so a cable moved in the site definition shows up as a changed
row in review.

`mise run rack:fleet ports` prints the merged map, including the links still
waiting for a port and the ones belonging to a planned node.

The power gear is Eaton throughout: three EATS16N transfer switches and two
EVMAFC20A PDUs. The earlier APC choice was superseded when a single vendor across
ATS and PDU turned out to be the stronger argument. Both are managed, so both
keep a link to `ber1-mgmt` (ports 41-45) and a static `mgmt_address`. Both
speak Eaton's REST API, which is what their controllers target, and that is
recorded on the hardware (`management_protocols`) rather than left to memory;
for the transfer switch it rests on the card being a Network-M2, which is not
yet confirmed on the units (see "RackATS" in the CAPI provider).

Power runs feed -> ATS -> load, or feed -> ATS -> PDU -> load. `ber1-ats-1` is
the critical layer and powers its loads from its own outlets: `ber1-mgmt`,
`ber1-tor-a`, `ber1-edge-a`, `ber1-store-a` and the KVMs, the one-of-a-kind
things everything else is recovered through. The other two each feed one PDU,
and that ATS-plus-PDU pair is a chain: `ber1-ats-2` -> `ber1-pdu-a` (chain A)
and `ber1-ats-3` -> `ber1-pdu-b` (chain B). A node or switch names the device its
cord goes into, `ats` or `pdu` and never both, and a PDU names its ATS, so every
load resolves to exactly one transfer switch, the unit of failure.
`fleet_check_power` enforces that shape and that the edges, the storage pair
and the ToRs each resolve to two different ATSes; a member of one of those pairs
that names no `ats` or `pdu` is an error of its own rather than skipped. The
cable schedule shows each hop as its own row. `rack:fleet render` removes, and
`render --check` reports, a `RackPDU`/`RackATS` object in `k8s/<site>/` whose
device the site no longer has, since the workflow applies the whole directory
and a renamed device would otherwise leave two objects driving one card.

The hops start at the site's `feeds`: one per source, `feed-a` behind every
transfer switch's source 1 and `feed-b` behind source 2 (the house sockets at
home, the A and B whips in the colo). Each transfer switch therefore has two
feed rows, `feed-b → ber1-ats-3 source-2` and so on, and the cord is labelled
`feed-b ↔ ber1-ats-3:source-2` like every other cable. A chain drill pulls
exactly those cords; before they had rows, the drill on 2026-10-06 pulled the
minis' own cords twice. `fleet_check_power` refuses a site with transfer
switches that names no feed for a source, or two.

The prep bay ran `ber1-ats-1`, `ber1-ats-3` and `ber1-pdu-b`, which is the
critical layer plus one chain: enough to fail a chain and watch the rest of the
rack report it. Chain A, `ber1-ats-2` and `ber1-pdu-a`, exists only in the colo.

The drill was run on 2026-10-06 with the three M5 Pro minis on chain B and
two CI jobs running:

- **One feed pulled**, on `ber1-ats-3` and then on `ber1-ats-1`: each switch
  moved the load to its other source and back to its preferred one on restore,
  reported as `Transferred` and `RedundancyLost`/`RedundancyRestored`. Nothing
  downstream noticed: no mini, ToR or edge rebooted, VRRP did not move, and both
  jobs completed.
- **Chain B dark** (both of `ber1-ats-3`'s feeds out for about five minutes):
  the minis, ToR B and edge-b went down. The critical layer kept reporting,
  edge-a kept the power routes, and the MachineHealthCheck flagged the three
  Machines without remediating any. After restore the PDU card answered in
  about three minutes on its pinned certificate, and the minis came back
  together in about 3.5 minutes, the time ToR B takes to boot, with no
  re-bootstrap. edge-b took about 5.5 minutes.

Keep more loads off the critical ATS over time rather than adding to it: gear
bought with two power supplies goes one cord to each chain's PDU and needs no
ATS at all, which leaves the critical layer with only what can never be
dual-corded (JetKVMs, the shepherd, the jig, and `ber1-mgmt` while it has one
supply).

### Outlets are not modelled here, because they already are somewhere else

Which outlet feeds which node is deliberately absent, and not for want of a
source. It belongs to another system:
[`RackHost`](../cluster-api-provider-tuist/AGENTS.md) carries a `power` block of
driver, host and outlet, rendered from `rackFleet.hosts[].power` in
`infra/helm/tuist/values-managed-*.yaml` by
`infra/helm/tuist/templates/rack-fleet.yaml`, and the CAPI provider reads it to
power-cycle a wedged host through `internal/power`. A Mac mini's outlet is
recorded there today.

So the question has an answer, and answering it again here would create a second
one. That matters more than a gap would: an acknowledged gap eventually gets
filled, and filling this one would leave two places to look and two chances to
disagree.

Two things follow. A PDU is a `RackPDU`, adopted and kept configured by the CAPI
provider (see "RackPDU objects" below), and a RackHost names its outlet as
`power: {pdu: <name>, outlet: "<n>"}`; `ber1-runner-b01` to `b06`, `b15` and
`b16` are on `ber1-pdu-b`, `b07` to `b14` on `ber1-pdu-a`. And a mini's outlet and its ToR
must land on the same chain (chain A minis on ToR A, chain B minis on ToR B), so
a mini never depends on the other chain. Crossed, any one ATS failure takes the
whole fleet: half the minis lose power and the other half lose their ToR.
`ber1-tor-b` is on chain B itself, so a chain B mini and its switch lose power
together. `ber1-tor-a` is on the critical layer (`ber1-ats-1`) rather than on
chain A, because it carries the live WAN fibre and every mini already depends
on that layer for the WAN and management; a chain A mini behind it gains no
transfer switch whose failure takes the whole fleet.

This file records which chain a node is on (`ats`/`pdu`), but not the outlet,
which stays the RackHost's, so `fleet_check_rack_hosts` checks it where the
two meet: a node whose RackHost's `power.pdu` resolves to another chain's
transfer switch than its data link's ToR, or names a PDU the site does not
have, fails the render. A ToR on a transfer switch that feeds no PDU, the
critical layer, passes with a mini on either chain. An outlet that is not on a
RackPDU (a desk plug) is not held to a chain.

An outlet's number is the card's (`/powerDistributions/1/outlets/<n>`), and
it is the printed label's: outlet `n` reports `identification.physicalName`
`An`, read off `ber1-pdu-b` on 2026-10-05, the letter being the PDU's one
input. Its `measures` give each outlet's draw, which tells which outlets have
a load without switching anything. The CAPI provider's RackPDU controller reads
every outlet's into the RackPDU's `status.outlets[]` and the
`capt_rackpdu_outlet_*` metrics, whatever is plugged in. Only a RackHost names
its outlet, so only a mini's reading is tied to a node: its `HostDrawing`
condition tells an empty outlet (0 VA) from a mini plugged in and powered off
(about 0.1 W and 4 to 6 VA), whose power button someone has to press, since an
outlet cycle does not start a mini our bootstrap has not set
`pmset autorestart 1` on. The ToR's, edge's and storage node's outlets are
read but stay unnamed, since outlets are not modelled here. The even outlets are hybrid C13/C19
sockets, so every outlet takes the minis' C14 cord.

**Cord colour is the chain.** Chain B's mini cords are blue, and chain A's are
another colour, so a mini with one chain's cord on the other chain's ToR is
visible at a glance.

### RackPDU objects

Each PDU (`evmafc20a`) with a `mgmt_address` is rendered as a `RackPDU` object
into `k8s/<site>/<pdu>.yaml` by `fleet_render_pdu`, beside the RackSwitch
objects, and the workflow applies both to `kubernetes.namespace`: its site,
model, `mac`, address, `chain` (its `ats`), `managedBy: controller` once the
node is `installed` (`standalone`, never contacted, before), and
`outletStateOnStartup: "on"`. There is no revision: the spec is small, and the
controller converges on `metadata.generation`. What the controller does with
it (adopting the card on its factory login, deriving its passwords from the
rack card root key, pinning its certificate on first use, reporting drift) is
"RackPDU" in [`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md).

Nothing is rendered beside the object for its passwords. A card's passwords
are derived from the root key in 1Password (`BER1_RACK_CARD_ROOT`) and the
node's `mac` (or its name, without one), so recording a MAC after a card was
adopted changes its passwords, and the controller rotates the card onto the
new ones at its next pass. A person who needs the web UI runs
`mise run rack:card-password <device>`, which reads the MAC from this
directory's site definition; see "Rack card passwords" in
[`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md).

A power node may carry `mac`, its management card's MAC in lower case, like a
switch. The edge's DHCP reserves the node's `mgmt_address` against it, so a
factory card, which asks for DHCP, lands on its address with the edge as its
router and nobody at it; an unknown MAC still gets the provisioning range. A
node without one is
rendered all the same, gets no reservation, and its RackPDU reports
`AddressReserved=False`.

**A card whose MAC nobody could read off the unit** is cabled to its
management port anyway, and the edge's DHCP log gives its MAC:

1. The card asks for DHCP and takes a provisioning address (`.100` to `.150`
   of `management.edge.provisioning`, a one-hour lease). The controller does
   not find it there: it dials only `spec.address`, and the edges advertise,
   and the tailnet policy grants, only the power nodes' management /32s.
2. Read the MAC from the switches' dnsmasq on the edge holding the management
   address (`kubectl -n omada logs rack-edge-<site>-<edge> -c dhcp`). Each
   Eaton card names itself: a PDU's vendor class is `Eaton Rack PDU Network
   Management Controller` and its host name `enmc2-<MAC>`, a transfer switch's
   `Eaton Gigabit Network Card 3` and `ups-<MAC>`. With every other power node's
   MAC recorded, the one Eaton client in the provisioning range is the card
   on the port.
3. Record the MAC as the node's `mac`, render, and merge. The edge rollout
   restarts dnsmasq with the reservation, and at the card's next renewal, at
   most 30 minutes later, dnsmasq refuses its provisioning address (`DHCPNAK
   ... static lease available`, its answer to a client renewing one address
   while another is reserved for it). The card starts over and gets
   `mgmt_address`. No restart of the card is needed. To move it sooner,
   bounce its port on `ber1-mgmt` from the Omada controller.
4. Check the controller adopted the card it expected: `kubectl get rackpdu
   <name> -o wide` (or `rackats`) shows the serial the card reports.

### RackATS objects

Each transfer switch (`eats16n`) with a `mgmt_address` is rendered the same way
as a `RackATS` into `k8s/<site>/<ats>.yaml` by `fleet_render_ats` (both go
through `fleet_render_power`): its site, model, `mac`, address, `managedBy`
(controller once `installed`) and `preferredSource`, and its card's passwords
are derived the same way. The controller adopts all three.
A transfer switch without a `mac` has no DHCP reservation and its RackATS
reports `AddressReserved=False`; the reservation rule is the PDUs', since both
are installed power nodes behind the edge.

Every transfer switch carries `preferred_source`, 1 or 2: the source the
switch powers the load from whenever it is good. Source 1 is feed A and
source 2 feed B, so a transfer switch prefers the feed its chain is named for:
`ber1-ats-1` (the critical layer) and `ber1-ats-2` (chain A) prefer 1,
`ber1-ats-3` (chain B) prefers 2, which keeps the two chains on different feeds
while both are good. `fleet_check_power` refuses a transfer switch without one
and any other node with one.

What the controller does with the object (adopting the card, keeping the
preferred source, and reading every minute which source powers the load and
whether the other could take it, into status, metrics and events) is "RackATS"
in [`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md).
That observation replaces an SNMP exporter: nothing polls these switches over
SNMP.

### RackSite object

Each site is rendered as a `RackSite` into `k8s/<site>/<site>.yaml` by
`fleet_render_site`, named after the site and applied with the rest of the
directory. Its `spec.contractedPower` comes from the site definition's
`contracted_power`: the power the colocation contract allows, as
`{"from": "YYYY-MM-DD", "watts": N}` steps, each in effect from that day (UTC)
until the next one's. When the contract changes, add a step here. Don't edit the
alert. `fleet_check_contracted_power` refuses a `from` that is not a real day, a
`watts` that is not a whole number above 0, and two steps on one day. A site
without `contracted_power` still gets its object, with no steps. What the
controller does with it is "RackSite" in
[`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md).

### The seam between two inventories, and how it is joined

This file's site definition and `rackFleet.hosts` describe overlapping things.
This one owns switches, cabling and appliances; that one owns the Mac minis with
their serials, addresses, rack positions and outlets, which the CAPI provider
reconciles as `RackHost`. A mini appears in both when it is racked.

They are joined by reference rather than by copy. A node may carry
`rack_host: <name>`, and then it may not restate anything `RackHost` owns:
serial, address, rack, position, power or outlet. Both halves are checked on
every render, so a reference to a host that does not exist fails, and so does a
node that keeps its own copy of a serial. Two records of an outlet is two
chances to disagree, and this side is the one nothing would notice had gone
stale, because the controller acts on the other.

So a racked mini has a node here for its cable, its ToR port and the MAC its
address is reserved against, pointing at its `RackHost` for everything else,
its address included. Not a second description of the machine.
`ber1-runner-b01` to `b03`, one three-up tray of M5 Pro minis on ToR B ports
2 to 4, are the first.

## The switches as Kubernetes objects

A switch is a `RackSwitch` in the `tuist.dev` group, so its state is visible next
to the `RackHost`s behind it rather than only in somebody's terminal. The CRD is
`infra/helm/tuist/crds/tuist.dev_rackswitches.yaml`, generated from the Go types
in `infra/rack-switch-controller/api/v1alpha1` by
`mise run rack-switch-controller:generate`, and in `crds/` for the same reasons
as `RunnerPool`. Helm only installs that directory on first
install, so `server-deployment.yml` applies it on every deploy, and the Rack
Switches workflow applies it too before its objects.

**Spec is rendered, not maintained.** `rack:fleet render` writes `k8s/<site>/`
beside `configs/<site>/` from the same site definition, so the cluster's view of
a switch cannot drift from the configuration rendered for it, and CI fails if
the committed objects are stale. The object names the 1Password item holding the
login and never carries the login.

**They live in the rack's cluster.** Each site names its namespace
(`kubernetes.namespace`); alder is `tuist`, production's, beside its `RackHost`
(it was `tuist-staging` while the rack was built at home). The namespace is
also what names the rack's env, by the tuist chart's convention (`tuist-<env>`,
or `tuist` for production; `mise run rack:fleet env`): the Rack Switches
workflow's objects, `omada-deployment.yml`, the install stick, the card
passwords and the chart values the render reads all follow it, and
`fleet_check_env` in the tests fails when the controller's vault and tailnet
name, or the tuist chart values declaring the rack's hosts and runner pools,
disagree with it. On a merge to `main`, the Rack Switches workflow applies the
CRD and each site's rendered objects there, so the cluster's desired state
follows git.

**Status is pushed by an operator**, with `rack:fleet publish`, into the site's namespace in
the cluster `--context` names (never whatever context happens to be current), which runs a
preflight and records drift, reachability, when it was verified and how many of
the boot's connections have been spent. It is reported against the
`configRevision` it was measured with, so a status can never be read as applying
to a revision it did not see. A switch whose object says `managedBy: controller`
is adopted and converged by the rack switch controller, which writes its status
instead; see [`rack-switch-controller/AGENTS.md`](../rack-switch-controller/AGENTS.md).
The renderer does not emit `mac`, `managedBy` or `config` yet, so every object
is standalone until it does.

### Why this cannot be managed the way a datacentre switch would be

The reasonable objection to all of this is that plenty of people manage switches
programmatically, so a switch that dies after eight logins would be notorious.
Both halves of that are true, and the resolution is that the switches people
manage programmatically at scale are not this kind of switch. They expose
NETCONF, gNMI or RESTCONF, and the tooling talks to an API with a session model
designed for it.

This one offers three surfaces and no API. The SSH CLI, which is what this tool
drives and which degrades with use. A web interface that is a forms UI rather
than an interface, `Server: Web Switch`, answering 501 to a HEAD and serving
XHTML to a GET, so scraping it would be worse than the CLI and not obviously
more robust. And the Omada cloud controller, which is a real management plane
and was rejected deliberately, because controller mode limits the feature set
and wants to own the configuration, which is the opposite of rendering it from
git.

So the constraint is not that nobody automates switches. It is that this class
of switch is not built to be automated, and the one path the vendor leaves open
when you decline its controller is the least robust one it has.

### What a switch with an API would cost instead

Worth weighing when the next rack's switches are bought, because a unit with
NETCONF would make most of this file unnecessary. The shape has to stay the
same: the Mac minis are 10GBASE-T, so this is a multi-gigabit copper switch with
SFP+ uplinks, not a datacentre SFP28 box.

| | Ports | Management | Price |
|---|---|---|---|
| TP-Link SX3832, what we have | 24x 10GBASE-T, 8x SFP+ | SSH CLI, or the Omada controller | **EUR 1,035** each, bought 2026-09-15 |
| FS S5860-24XMG | 24x multigig 10GBASE-T, 4x SFP+, 4x SFP28 | PicOS: NETCONF, RESTCONF, Ansible, OpenFlow | **USD 2,749** |
| Juniper EX4400-24MP | 24x multigig, 100G uplinks | Junos: NETCONF, gNMI, mature ZTP | **GBP 15,460** list |

So an API costs roughly **two and a half times** what we paid, not ten times.
The Juniper number is list, for a PoE++ unit with an 1800 W budget this rack has
no use for, and is here only to mark the far end. The FS box is the like for
like comparison and the one to price properly if this comes up again.

One thing to check before choosing it: our SFP+ ports carry six DACs across the
pair, four of them on ToR B, and the FS has four SFP+ plus four SFP28 rather
than eight SFP+. That is enough, since SFP28 takes a 10G DAC, but it is exactly
enough rather than comfortably.

### Would an API switch make bring-up zero touch?

Not by itself, and the distinction matters. Zero touch comes from ZTP, not from
NETCONF: the switch boots, DHCP hands it a config location, it fetches and
applies. NETCONF is what you get *afterwards*, and it is the part that would
delete this file's SSH machinery and its connection budget.

Both halves are worth separating because **this switch already has the ZTP
half**, and the commands have now been read off the unit rather than assumed:

```
boot autoinstall persistent-mode   # run it again on the next boot
boot autoinstall auto-save         # save what is downloaded as the startup config
boot autoinstall auto-reboot       # reboot once it completes
boot autoinstall retry-count <n>
boot autoinstall start             # begin now
show boot autoinstall              # mode, persistent, save, reboot, retry, state
```

Defaults on a prepped switch: Auto Save enabled, Auto Reboot enabled, retry
count 1, persistent mode disabled, mode Stop.

**Starting it puts VLAN 1 on DHCP**, and the state becomes "Waiting for restart
timeout". That is the feature working, since a switch hunting for a provisioning
server has to get an address from one, but it means a switch with Auto Install
running is not at the address the site definition gives it. Find it by MAC in
the ARP table.

The TFTP check settled what the path was blocked on: the export is text, so a
rendered config is something Auto Install can be handed. **`rack:ztp` serves
it**: dnsmasq for DHCP and TFTP, the configuration rendered from the site
definition, and the boot file offered to one switch by MAC rather than to
whoever asks.

The dangerous half is the DHCP server, not the switch. A second one on a network
people live on hands addresses to their laptops, so `rack:ztp` requires
`--interface`, refuses the interface carrying the default route, refuses one
with no address, binds to exactly one interface and disables DNS entirely
(`port=0`). Use a USB Ethernet adapter with only the switch on the other end.

Two things Auto Install needs that `replace` does not, because a switch being
provisioned from scratch has none of our credentials:

- **A login.** `replace` carries the existing one across from the switch. Here it
  goes in as `user name tuist privilege admin secret 0 <password>`, with the
  password from the switch's 1Password item, and the switch hashes it itself;
  the CLI reference documents `secret 0` as a plaintext password. The dry run
  writes it redacted and a real run deletes the served files when it stops.
- **Its controller, once there is one.** When `management.controller.address`
  is set, `rack:ztp` also sends DHCP option 138 naming it, and the edge path
  translates the provisioning segment into the tailnet, so a factory switch
  shows up in the controller as pending with no configuration file at all. That
  is the zero-touch path through Omada; it has not met hardware yet.
- **The fleet key.** It is not configuration, no export carries it, and Auto
  Install fetches only the configuration file. So the served file runs
  `ip ssh download v2 fleet.pub ip-address <server>` itself, ahead of
  `interface vlan`, while the switch still has its DHCP address on the
  segment; `rack:ztp` serves `fleet.pub` beside the config, converted to the
  RFC4716 form the firmware wants. Whether Auto Install runs a download line is
  what group B finds out; the fallback is `rack:prep-switch --import-key`.

Still to do end to end: an isolated segment, and a switch nobody depends on,
which is what `ber1-mgmt` is while it sits in storage. See group B above for
how to arm it.

What Junos and PicOS offer over that is not the feature but its maturity. ZTP on
those is a mainstream path that thousands of deployments use; DHCP Auto Install
here is a feature on a unit whose SSH daemon stops accepting connections after
eight of them, which is not encouraging about the parts nobody exercises.

So: a NETCONF switch would very likely give zero touch, because of its ZTP
rather than its NETCONF, and would also remove the reason this tool has to nurse
a CLI. Trying Auto Install on what we already own is the cheap experiment, and
it should happen before anyone spends on the theory.

Nothing specific to the SX3832 turned up in a search, though TP-Link has a
documented history of JetStream firmware leaving switches unmanageable until
rebooted, and this unit runs a build from February 2026. The reproduction here
is clean enough to send them: plain `ssh`, a freshly booted switch, eight
connections, the ninth refused.

### Why there is no controller

Not squeamishness: two measured properties of this hardware.

**A reconcile loop cannot afford it.** A switch stops accepting SSH after about
eight connections in a boot, and spacing them ten minutes apart only stretched
that to ten. Observing costs one. Hourly checks are twenty-four a day, so a
loop takes a switch out within half a day without changing anything, and the
failure looks like a healthy switch because it keeps forwarding. Anything
automated has to batch its reads the way `preflight` does, or run rarely enough
to be worth a slot.

**The controller would sit in the failure domain it manages.** The cluster's own
nodes are behind these switches. A controller reconciling `ber1-tor-a` reconciles
its own route to `ber1-tor-a`. That is workable with care, and it is why the
console path and the operator CLI stay whichever way the rest goes.

Correcting drift automatically is cheaper than it looks, and an earlier version
of this file said otherwise. `apply` sends the missing commands to the running
configuration and saves, with **no reboot** unless the change fails; only
`replace` always costs one. So the objection is not the reboot. It is that observing is what burns the budget, and
that a change made during an incident is one somebody meant, which is why
changes stay tied to an approved revision rather than being reconciled.

Both objections are about SSH, not about controllers. The Omada controller keeps
its own management channel to each switch, and on 6.3 its Open API writes
everything rendered here (see [omada-assessment.md](omada-assessment.md)), so a
controller that reconciles `RackSwitch` objects through it pays no connection
budget. SSH then stays for what the API cannot read back, spanning-tree state,
and for the console path. That is the direction; the next section is how far it
has got.

## The rack in the staging cluster

The goal: the switches and the edge node managed from the cluster the rack
belongs to, which is staging while alder is at home and production once it
is in the data center. Where that stands on 2026-09-23:

- **Built and exercised.** `RackSwitch` objects rendered from the site
  definition; `rack:ztp --via` serving zero-touch provisioning from `ber1-edge`,
  run end to end on `ber1-mgmt`; the switches behind the edge node given a path
  into the tailnet by `ber1-edge` (ber1-mgmt carries the route and is reached
  through the edge node by every fleet command).
- **Running in staging.** The controller, deployed by `omada-deployment.yml` and
  on the tailnet as `omada` at `100.84.132.92`, recorded as
  `management.controller.address`, with its site `ber1` and an Open API client
  in 1Password as "omada staging open api" (`client-id`, `client-secret`). The
  `RackSwitch` CRD and the site's objects in `tuist-staging`; editing them needs
  `tuist-edit-rackswitches-write` from
  `infra/helm/pomerium/templates/access-tiers.yaml`, since the built-in `edit`
  role covers no custom resources. `ber1-edge` on the tailnet as
  `tag:tuist-rack-edge`.
- **Adopted: all three switches**, on 2026-09-23. `ber1-mgmt` first, once
  `ber1-edge` clamped the MSS of what it forwards into the tailnet; then
  `ber1-tor-b` and `ber1-tor-a`, once they had a path to the tailnet through
  the edge node (they reach its address on the house network) and the edge node
  translated all three. Every switch's management gateway is now the edge node,
  written by the controller with the address; the ToRs' interim static route
  was removed through a controller CLI configuration. The SX3832 took the same
  treatment from the controller as the SG3452; its baseline is
  `controller-baselines/sx3832.tsv`, measured on `ber1-tor-b` and confirmed on
  `ber1-tor-a`. Adoption replaces a switch's login with the
  site's device account, one account for every switch in the site, and applies
  the site's SSH setting, which starts off. `rack:omada controller` sets both
  from the site definition: SSH on, and the device account from the 1Password
  item `management.controller.device_account_item` names ("ber1 switch device
  account", user `tuist`). A device marked `adopted` in the site definition is
  one the fleet reaches with that account's password, handed to ssh through an
  askpass program reading a file only the operator can open, removed when the
  session closes; every other switch still uses the fleet key. What adoption
  kept and changed of the configuration is in "Adoption, measured on ber1-mgmt"
  in the assessment. Through `rack:omada apply` it takes the hostname,
  spanning-tree mode and port descriptions from its render and keeps them
  across a reboot, and with the controller's own lines left out it matches its
  render; see "Switches the controller has adopted".
- **Zero touch, measured.** `ber1-mgmt` was factory reset through the controller
  and came back by itself: DHCP on `ber1-edge` gave it its site address and
  the controller's, it appeared pending, adoption with the factory login and
  one API pass brought it to its render. Repeated with the rack-edge pod
  serving DHCP and the reconciler's `apply` command adopting: pending under
  three minutes after the reset, matching its render ten minutes after it. See
  "Zero touch through the controller, measured" in the assessment.
- **The reconciler.** [`infra/rack-switch-controller`](../rack-switch-controller/AGENTS.md)
  watches `RackSwitch` objects and drives the controller: it adopts a pending
  switch whose MAC an object names, writes the management address and the
  rest of the render through the Open API, and reports status. Deployed by
  `omada-deployment.yml`. All three objects now say `managedBy: controller`.
- **The edge nodes are nodes.** `ber1-edge-a` and `ber1-edge-b` are
  `RackLinuxMachine`s of staging, each netbooted from the other, on the tailnet
  by themselves, joined and kept converged by the operator ([`infra/rack-nodes`](../rack-nodes/AGENTS.md)). The
  switches' path and their DHCP run there as the rack-edge DaemonSet; see "The
  edge nodes" below. A reboot of the first edge brought the path and DHCP back
  from the pod within half a minute of boot.

## The edge nodes

A site has two edge nodes, active and standby: `ber1-edge-a`, which is preferred,
and `ber1-edge-b`. Each is a node of the rack's cluster that runs one pod, a
kubelet static pod that the rack-edge DaemonSet
([`infra/helm/rack-edge`](../helm/rack-edge)), deployed with the Omada
controller by `omada-deployment.yml`, writes onto the node (see "Cold boot"
below). The pod runs what
`rack:fleet render` writes into `infra/helm/rack-edge/sites/<site>/` from the
site definition (`lib/edge.sh`), and `render --check` in CI fails when those
files no longer match it:

- `keepalived-<node>.conf`, one per edge: keepalived on every edge runs one
  VRRP instance, unicast to the other edge over `management.edge.vrrp`, and
  whichever is master holds every floating address. Today those are the edge
  address on the switch port (`management.edge.address`, the switches'
  gateway) without its prefix route, the provisioning address, a host route
  to each switch marked `behind_edge` and to each installed power device whose
  management link is on one, and the machines' gateway, as a /32 (see
  "The machines segment" below). The WAN address (`management.edge.wan`), its
  IPv6 address and the default routes through them float the same way, so the
  standby holds no WAN address until it takes over (see "The WAN" below). The
  first member is
  preferred and takes the addresses back a minute after it returns, and an edge
  whose switch port has no link never becomes master. An advert counts only
  from the other edge's VRRP address and with the site's password, which the
  chart generates once into the `rack-edge-<site>-vrrp` Secret and keeps on
  every upgrade. Only the edges are on the VRRP VLAN, so a device that can send
  to an edge cannot read it. Delete the Secret and upgrade to rotate it: until
  both edges restart, each ignores the other and both hold the addresses.
- `mgmt-path.sh`, what each edge needs whether it is master or not: the
  uplinks' rings at 4096 RX and TX descriptors (i40e's 512 overflowed on the
  WAN's bursts, counted as `rx_missed_errors` in `ethtool -S`), the VRRP
  VLAN as an active-backup bond (`vrrp0`) over one VLAN interface per uplink,
  so VRRP survives losing either ToR, with this edge's own VRRP address, the
  machines VLAN as a second bond (`machines0`) with this edge's own address on
  it, and three nft tables. One translates every switch's management address,
  and the provisioning range, into tailscale0, clamps the MSS of what it
  forwards, and translates the provisioning range and the machines onto the
  uplinks; one addresses DHCP replies to each known switch's MAC; one keeps
  the machines away from everything but the internet. With a WAN it also
  bonds the WAN VLAN (`wan0`), routes out through the other edge at a metric
  keepalived's default route beats, routes the ToRs' management addresses over
  the uplinks, translates the standby and the management segment onto the
  WAN, and adds a fourth table that closes the WAN to everything the rack did
  not start. It runs at pod
  start and again every five minutes, with the pod's node name picking its
  VRRP address, and refuses a port that carries the node's default route. What
  it installs stays in the kernel when the pod goes; the floating addresses go
  with keepalived, to the other edge.
- `dnsmasq.conf`, DHCP on the switch port, the same on both edges: dnsmasq
  answers only for the ranges whose address the node holds, so only the master
  serves, and the reservations are identical wherever it moves. Each known
  switch behind the edge, and each installed power device behind it with a
  `mac`, gets its site address and the edge address as router,
  anything else the provisioning range, and both get the controller's tailnet
  address in option 138. That option is what makes a factory switch zero touch.
- `dhcp.sh`, what runs that dnsmasq: only while the node holds the edge
  address on the switch port, stopping it when keepalived moves the address
  away and starting it again when it exits. A dnsmasq started before the node
  held the address served nothing once it arrived, and an edge's pod starts
  before keepalived holds anything.
- `dnsmasq-machines.conf`, DHCP on the machines segment, a second dnsmasq that
  is not authoritative, since both edges answer there (see "The machines
  segment" below). Each serves one interface, which is what lets the two share
  port 67. It keeps no lease file (`leasefile-ro`): every lease there is an
  infinite reservation, and a kept one holds an address against a MAC the site
  no longer reserves it for, so dnsmasq refuses it to the MAC that now has it
  (a mini replaced on its predecessor's address would get none).
- `tailnet-routes.sh`, run every 15 seconds by the pod's `routes` container
  through the node's own tailscaled: `tailscale set --advertise-routes` with a
  /32 per machine on the machines segment, the same on both edges, and on the
  edge holding the edge address, a /32 per power device behind the edge (see
  "Power devices on the tailnet" below).
- With `management.edge.netboot`, x86-64 UEFI firmware on the provisioning
  range also gets iPXE's Secure Boot shim (`snponly-shim.efi`, which loads
  `snponly.efi`, with the name kept in the packet's file field), and iPXE its
  script, from the
  provisioning address, where the rack boot server (`rackLinuxFleet.boot` in
  the tuist chart, on both edges) serves the installs the operator publishes,
  and the path translates the provisioning range onto the node's uplinks,
  since a netbooting installer can route through either. An edge serves the
  segment from its i226-V: an i226-LM with vPro never puts a DHCP offer it
  sends on the wire. See [`infra/rack-nodes`](../rack-nodes/AGENTS.md).

The VLANs the edges talk over are `carried_by: edges` in the site's `vlans`:
the switches tag them only on the ports facing an edge's data links and on the
ISL, and declare them only where a port carries them. That is the VRRP VLAN and
the machines VLAN and the WAN VLAN. `management.edge.vrrp`
names the VLAN, its prefix and the members, in order of preference, and every
edge of the site has to be a member.

The pod uses host networking, with NET_ADMIN (and NET_RAW for keepalived and
dnsmasq, and NET_BIND_SERVICE for dnsmasq) rather than privileged. The kernel
loads the bonding and VLAN modules on the first `ip link add`. The `routes`
container has no capability at all: it reaches the node's tailscaled through
its socket, mounted from `/run/tailscale`, and tailscaled trusts a root caller.
Its image (`edge/Dockerfile`, built by `rack-edge-image.yml`) carries only
dnsmasq, iproute2, nftables, keepalived and the tailscale CLI. The rack's boot server runs from the
operator's image instead, which carries iPXE's Secure Boot build.

An edge node is declared in `rackLinuxFleet.hosts` of the tuist chart's values
for the rack's environment, with the `edge` role, whose
`tuist.dev/rack-edge=<site>` label and taint keep everything but the rack-edge
and boot server pods off it (the node exporter and the log collector tolerate
it and use host networking too), and in the site definition as a node with the
`edge` role and a VRRP member. The first edge of a site is installed from a
stick:

```
mise run rack:write-install-usb <disk> --host <node>
```

Every later one netboots from the edge that is up, like any other rack host.
Each node joins the tailnet on first boot, and the operator joins it to the
cluster over the tailnet as a `RackLinuxMachine`, with the tailnet address as
its InternalIP, and keeps it converged; see
[`infra/rack-nodes`](../rack-nodes/AGENTS.md). Every rack Linux node carries
`cilium.io/no-schedule=true` and a local CNI configuration in
`10.254.254.0/24`, used by nothing, so it reports Ready, and its kubelet hands
host-network pods systemd-resolved's stub, which answers tailnet names. An
edge's own networks sit inside the pod CIDR (staging gave `192.168.0.0/24`, the
management prefix, to a runner node), and a Cilium agent would route them into the
tunnel and cut the node off. The operator refuses to join it until the
cluster's Cilium agent stays off that label. The site definition names the node
the fleet commands jump through (`management.edge.ssh`), and the addresses the
edges share (`.interface`, `.address`).

Both edges advertise the same Tailscale subnet routes, the machines' /32s, so
the tailnet fails over between them too. The management prefix is never
advertised, so the tailnet reaches only the addresses the site names.

**Reading the pod's logs.** `kubectl logs` and `exec` reach the edges' kubelets
through a proxy Pod per node (see "Logs and exec" in
[`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md)).
The pod's logs are also in Loki like any other pod's:

```
{cluster="tuist-staging", namespace="omada", container="dhcp"}
{cluster="tuist-staging", namespace="omada", container="path-reapply"}
{cluster="tuist-staging", namespace="omada", container="vrrp"}
```

They get there through `alloy-rack` in
[`infra/helm/k8s-monitoring`](../helm/k8s-monitoring), an Alloy collector on
the node's host network that reads `/var/log/pods` and pushes to the cluster's
Alloy receiver at its tailnet name. Each line carries the time the receiver got
it, so lines the collector catches up on after an outage are stamped late;
dnsmasq's own time is at the start of each line. On the node itself:
`sudo crictl -r unix:///run/containerd/containerd.sock logs <container>`.

**An offer in the log with no request after it** is not a reply that went
missing on its own. What the switch-port dnsmasq does with a client in the
provisioning range:

- It pings the address before offering it and hears no other DHCP packet
  while it waits, so `DHCPDISCOVER` is logged up to three seconds after the
  packet arrived (the `available DHCP range` line beside it carries the
  arrival), and a second client queued behind it waits its turn.
- It unicasts the offer: it puts the address and the client's MAC in the
  node's neighbor table and sends to the address out the switch port. A
  `FAILED` neighbor entry for an offered address afterwards is only that entry
  ageing out.
- `tuist_rack_dhcp` changes the destination MAC of a reply to a known switch
  and nothing else; a test pins that it has no verdict and no policy.
- An installer is a Linux DHCP client, not firmware: it sends no client
  architecture and no iPXE user class, so it gets the plain provisioning
  offer, and `dhcp-no-override` and `dhcp-authoritative` change nothing for it.

None of that loses an offer: Ubuntu's live installer, booted from its ISO with
the stick's seed behind this dnsmasq, its nft table and the edge's start order,
took both provisioning leases and reached the boot server on every run
(2026-10-11). A client that goes quiet after one `DHCPDISCOVER` has stopped
asking. An installer stops when subiquity applies the install's own network
section, DHCP on the uplinks only, which unmanages its 2.5G ports about nine
seconds after they come up (the journals of `ber1-edge-b`'s and
`ber1-store-a`'s installers, kept in `/var/log/installer/installer-journal.txt`
of the system they installed, show it).

`ber1-mgmt` logs every port's link changes, which tells how long a client was
on the segment: `show logging buffer` in a session opened the way
`read_live_config` in `fleet.sh` opens one, through the edge. Its clock is
UTC+1 (`no system-time dst`). On 2026-10-10 `ber1-edge-b`'s ports 2 and 47
came up at 10:01:05 UTC and stayed up until a power cycle at 10:05:18, while
its any-host stick waited for the boot server; each port got one
`DHCPDISCOVER` through, seven to ten seconds after coming up, and nothing
more. Neither the edge nor the
installer's software reproduces that.

### The WAN

The rack's only way to the internet is its upstream's handoff, a static
address with no DHCP: Cogent's `149.6.170.31/31` behind `149.6.170.30`, and
`2001:978:2:b::4:11/127` behind `::4:10`, the upstream's addresses, over which
the site announces prefixes of its own (below).
`management.edge.wan` names the VLAN it rides (4001, `carried_by: edges`), the
addresses and the gateways.

- **The switches.** A port with `purpose: wan` carries the WAN VLAN untagged
  and nothing else, with no spanning tree towards the upstream, so the
  upstream sees the edges and nothing of the rack; without a WAN in the site
  it stays on the management VLAN. `ber1-tor-a` 30 is the Cogent optic,
  `ber1-tor-b` 30 holds the spare, so a failover is moving the LC jumper, and
  `ber1-tor-a` 24 is a copper WAN port for standing in an upstream on the
  bench (a laptop on `149.6.170.30/31` that translates onto its own uplink),
  with nothing in it at the colo. The edges' trunks and the ISL tag the WAN
  VLAN like the edges' other VLANs.
- **One address, floated.** keepalived holds the WAN addresses and the default
  routes through them on the master, so exactly one edge answers for the
  address, and the upstream learns a failover from keepalived's gratuitous ARP
  and unsolicited neighbour advertisement. The IPv6 address rides
  `virtual_ipaddress_excluded`, since an IPv4 instance's adverts carry only
  IPv4 addresses. An edge whose WAN bond has no link never becomes master.
  The upstream's own link is not tracked: there is one, and the standby has no
  address to test it from.
- **Connections survive a failover.** conntrackd on each edge mirrors the
  kernel's connection tracking to the other edge over the VRRP link
  (`conntrackd-<edge>.conf`, FTFW, port 3780), and `conntrackd.sh` commits the
  mirrored entries into the kernel within a second of this edge taking the
  edge address. The new master then translates the old master's connections
  the same way, instead of dropping every NAT'd one, which a deploy of the
  edges did twice. Tested on 2026-12-18 between two staging pods with the
  rendered files: a TCP and a UDP flow with their source NAT moved to the new
  master and back. ICMP is not synced (Alpine has no protocol names for it).
- **The standby goes out through the master.** Every edge routes out through
  the other's VRRP address at metric 200, which keepalived's default route
  beats on the master; the master translates the VRRP prefix onto the WAN.
  That is how the standby stays on the tailnet and in the cluster. The route
  is `proto static`, the protocol networkd gives the same route on an edge
  installed with it (below): with any other, a networkd restart adds a second
  copy beside the pod's.
- **No DHCP on the uplinks.** The operator's converge gives an edge's X710
  uplinks no address and no DHCP, global resolvers and no router
  advertisements (see "Rack-owned Linux hosts" in
  [`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md)).
  The switches' gateway is still the edge address: the master answers ARP for
  it on its uplinks, and `mgmt-path.sh` routes the ToRs' management addresses
  over both uplinks, the node skipping a nexthop whose link is down. The
  management segment reaches the internet translated onto the WAN.
- **A reinstalled edge goes out through the other one.** With no DHCP
  anywhere, a fresh install would reach nothing, the tailnet included, and so
  never be converged. `render` also writes `infra/helm/tuist/rack-sites/<site>.yaml`
  (`fleet_edge_install`): each edge's uplinks, in the order its data links are
  listed (the order `mgmt-path.sh` stacks the edge VLANs in), the VRRP VLAN,
  its VRRP address and the other edge's. The tuist chart puts that on the
  edge's RackLinuxHost (`spec.edge`), and the operator's install builds the
  VRRP bond from it the way `edge_vlan_bond` does, with the standby's default
  route through the master, so the pod later finds it in place. A site with no
  WAN lists no edges there, and its edges' installs keep DHCP on their
  uplinks. It needs the other edge up as master: reinstall one edge at a
  time.
- **The first edge of a site goes out on its own.** With no other edge to go
  out through, it takes the site's static WAN itself: once the WAN's address
  is in the site, each edge in `rack-sites/<site>.yaml` also carries `wan`
  (VLAN, address, gateway), which the install turns into a first-boot WAN
  service ("The first edge of a site" in
  [`infra/cluster-api-provider-tuist`](../cluster-api-provider-tuist/AGENTS.md)).
  It holds the WAN only while no rack-edge pod runs on the node and nobody
  else answers for the address, and records what it holds in
  `/run/rack-edge/first-wan`. `mgmt-path.sh` gives that up before keepalived
  starts, so from the pod's first start the WAN is keepalived's alone.
- **Closed from outside.** `tuist_rack_wan` lets in replies to what the rack
  started, ICMP and ICMPv6 (neighbour discovery included) and tailscaled's UDP
  41641 for direct tailnet paths, and drops everything else arriving on
  `wan0`, except what the edge translated itself (`ct status dnat`): the
  cluster ports of the site's cluster-network storage host, from the
  cluster's nodes only, in the `tuist_cluster_forwards` table the CAPI operator
  renders into the edge's node configuration (see "A storage node on the
  cluster network" in `infra/rack-nodes/AGENTS.md`). The edges' SSH, kubelets
  and boot server are reached over the tailnet only. IPv6 serves the edges themselves: a /127 has
  no room for the machines.
- **The site's own prefixes.** `management.edge.wan.bgp` names the site's AS
  (`asn`, AS218377), the upstream's (`peer_asn`, Cogent's AS174) and the
  prefixes it announces (`95.130.119.0/24` and `2a11:83c0::/29`, registered to
  Tuist GmbH with RIPE route objects and ROAs for AS218377). `render` writes
  `bird.conf` (`fleet_edge_bgp`), and the static pod runs BIRD on both edges
  with it: one session per family to the WAN gateways, bound to the WAN
  addresses and `direct`, so only the master has sessions and they move with
  keepalived. A failover drops the sessions; the new master's connect within
  seconds, and graceful restart asks the upstream to keep the routes
  meanwhile. Each prefix is a blackhole in BIRD's own table and nothing BIRD
  learns goes into the node's routes, so the default through the WAN stays
  keepalived's and announcing changes nothing the rack sends on its own: what
  moves machines onto the prefix is the egress below. Of what the upstream sends, only
  a default route is kept. `birdc -s /run/bird/bird.ctl show protocols` in
  the pod's `bgp` container shows the sessions. CI parses every site's
  `bird.conf` with the runner's BIRD 2 from the Ubuntu archive, installed
  with apt rather than pulled as an image.
- **Egress from the site's own prefix.** `management.edge.wan.egress.prefix`
  is an IPv4 block inside a prefix `bgp` announces (`95.130.119.16/28`), and
  the Mac minis on the machines segment go out to the WAN translated into it
  instead of onto the WAN address: one `snat ... persistent` rule in
  `mgmt-path.sh`, ahead of the segment's masquerade, so a mini keeps the same
  address of the block across its connections. The upstream routes the
  announced prefix to the WAN address, and the replies are untranslated by
  conntrack before routing, so the edges hold no address of the block.
  Alder sets no `egress.nodes`, so every mini moves. The key limits it to the
  named minis, for moving a site over one env at a time (staging's lent
  mini, then canary's, then all).
  The storage nodes never move: their cluster addresses are the WAN address,
  forwarded to them by the edges, and their egress has to match. `render`
  refuses a block outside the announced prefixes and a node that is not a
  Mac mini on the segment (`fleet_edge_check_egress`).
- **Several sites, one range.** Every site with a WAN announces the same
  aggregates (`95.130.119.0/24`, `2a11:83c0::/29`), so the range stays on the
  internet while any one site is up, and the addresses customers allowlist
  (the whole range, in the public network guide) never change when a site
  goes down. A /24 is the longest IPv4 prefix the internet carries, so the
  aggregate alone cannot say which site an address belongs to. Each site
  therefore also announces its own blocks, `management.edge.wan.bgp.site_prefixes`
  (its egress /28), tagged `site_prefix_community`, the upstream's own
  community for keeping a route inside its AS: Cogent's `174:990` ("do not
  send route to BGP customers, or peers"). Not NO_EXPORT (65535:65281):
  Cogent's customer guide does not accept announcements carrying a
  community off its published list, and NO_EXPORT is not on it. The
  upstream routes them to that site and passes only the aggregate on. A
  reply to a mini then reaches the site that sent the request, whichever
  site the internet handed the packet to. Without that, the upstream could
  deliver it to the other site, whose `tuist_rack_wan` drops it. That only
  works while both sites hang off the same upstream AS: a more-specific
  kept inside that AS goes no further. The upstream also has to accept prefixes
  longer than /24 from us, and RPKI has to allow them: each site prefix
  needs its own route object and ROA for AS218377, since the /24's ROA is
  for the /24 alone. `render` refuses an egress outside the site's
  prefixes once it has any, a site prefix outside the aggregates, and two
  sites that both announce an aggregate without site prefixes of their own
  (`fleet_edge_check_sites`). The order matters at a new site: the existing
  sites' site prefixes are live upstream before the new site's session
  first comes up, or the new site starts receiving their replies and
  dropping them.
- **Between the sites, before a link of their own.** Two sites meet over
  the internet, each from its WAN address, in two ways and nothing else. The
  tailnet carries everything people and controllers do (every edge is a
  subnet router for its own site). The cluster network carries everything
  pods do: a storage node on the cluster network is a Cilium node at its
  site's WAN address ("A storage node on the cluster network" in
  `infra/rack-nodes/AGENTS.md`), so store-a and larch's storage node
  replicate pod to pod over VXLAN between the two WAN addresses, the same
  path store-a already uses to Hetzner. Nothing routes one site's machines
  segment to the other's.
- **Between the sites, over their link.** `management.edge.inter_site` is a
  site's end of a carrier's layer 2 link to another site's rack: a VLAN of
  the edges (4002), untagged and alone on the ToR port the link lands on
  (`purpose: inter_site`, alder's ToR B 29 and larch's ToR B 28), with no
  spanning tree: on VLAN 1 two patched ends would bridge alder's management
  network to larch and join the racks' spanning trees. A /29 both sites
  share holds the address the master holds on it and each edge's own. Each
  edge bonds it as `sites0`. The two masters run iBGP (AS218377) with BFD from their floating
  addresses and announce each other their machines segment and WAN address,
  nothing else, and BIRD exports only those two routes into the node
  (`protocol kernel`, which is why the `bgp` container gets NET_ADMIN at a
  linked site). BIRD opens BFD's socket on the floating address only once,
  so on an edge that started as the backup BFD never comes up; `bgp.sh`
  restarts `link_bfd` whenever the edge takes the address, and
  `error wait time 1, 10` brings a session BFD dropped back in seconds
  (BIRD's default waits at least a minute). So:
  - the machines segments reach each other over the link only:
    `mgmt-path.sh` holds an unreachable route under the far segment, which
    the learned route beats while the session is up, and the edges never
    translate it onto the WAN. A mini keeps its own address to the far
    segment; the far edge lets the near segment reach its storage nodes and
    nothing else on its segment.
  - the storage nodes, Cilium nodes at their WAN addresses, reach each other
    over the link while the session is up and over the internet otherwise:
    the near edge translates its storage node to its WAN address towards the
    far WAN address, and the far edge forwards the cluster's ports arriving on
    `sites0` as it does on `wan0` (`tuist_cluster_forwards`).
  - the link is not tracked by keepalived: losing it changes nothing a
    failover would fix.
  `render` refuses a link without exactly one other site on its prefix, in
  the same AS, with every edge a member and addresses of its own.
  - `inter_site.status: planned` keeps the link off the edges: the link port
    carries its VLAN, but the edges' legs and the ISL do not tag it, and every
    edge file renders as if there were no link, so landing it rolls no edge.
    `live` also tags it on the edges' legs and the ISL, which rewrites ports
    on the ToR carrying the WAN. Flipping one site to `live` changes only that
    site's edge files, and `omada-deployment.yml` rolls only that site's
    edges. Each roll fails VRRP over and back, which has cost the site's BGP
    to Cogent minutes before, so flip one site per change, in a quiet window,
    and wait for its session to settle before the other.

### Addresses across sites

Every site keeps its own internal networks, because the tailnet routes them
or reaches them through the edges, so `render` refuses a site whose machines,
management, provisioning or ToR management networks overlap another site's,
and own blocks of the range that overlap (`fleet_edge_check_sites`). The VRRP
link is site-local and the same everywhere. A copy of a site under another
file name (as the tests make) is not a site.

| Network | ber1 | larch |
|---|---|---|
| Machines (VLAN 10) | 10.10.0.0/24 | 10.20.0.0/24 |
| Management | 192.168.0.0/24 (VLAN 1, mgmt switch) | 192.168.60.0/24 (VLAN 20, on the ToRs) |
| Provisioning | 192.168.50.0/24 | 192.168.70.0/24 |
| ToR management links | none | 192.168.61.0/30 (edge-a to tor-a), 192.168.61.4/30 (edge-b to tor-b) |
| Edge VRRP (VLAN 4000) | 10.255.255.0/29 | 10.255.255.0/29 |
| WAN (VLAN 4001) | 149.6.170.31/31, 2001:978:2:b::4:11/127 (Cogent) | 149.6.170.1/31, 2001:978:2:b::4:13/127 (Cogent) |
| Egress and site prefix | 95.130.119.16/28 | 95.130.119.32/28 |

### Cold boot

The edges' workload has to come back with nothing else up, because the WAN it
brings up is how every node reaches the API server: a pod the kubelet only
learns from the API server would never start after a power loss. So it is a
kubelet static pod (`templates/_static-pod.tpl` in the chart). The rack-edge
DaemonSet only installs it: it copies the rendered files to
`/etc/rack-edge/<hash>` and the VRRP password to `/etc/rack-edge-vrrp`, then
writes the manifest naming that directory into the kubelet's static pod path,
`/etc/kubernetes/manifests`, which the operator configures on every rack node.
The hash covers the site files and the manifest, so a change to either is a
new manifest and the kubelet replaces the pod. The DaemonSet's pod is ready
once the static pod's path has run with its hash (`/run/rack-edge/started`),
and rolls one edge at a time, 90 seconds apart. `omada-deployment.yml` installs
the release without waiting on it, like the other releases on rack nodes, since
a dark edge would hold the wait. A configuration nothing runs any more is
deleted once the new one runs.

The static pod outlives the DaemonSet: deleting the release, or an edge's
label, leaves it running, which is what keeps an edge up while its installer
restarts. Taking the workload off an edge is deleting
`/etc/kubernetes/manifests/rack-edge-<site>.yaml` there. Rolled out for the
first time, the operator has to have given the edge its static pod path before
the chart changes: otherwise the old pod goes and nothing starts the new one,
and the rollout stops at the first edge, whose partner keeps the rack up.

Tested in kind on 2026-10-09, on a worker named `ber1-edge-a` with dummy
interfaces for its NICs: with the control plane stopped and every pod sandbox
on the worker stopped, a kubelet restart brought the static pod back from its
manifest, and keepalived put back the WAN address and the default route. A
second configuration replaced the pod and removed the first's directory.

### Power devices on the tailnet

The operator switches the minis' outlets through the PDUs' REST API, from a
cluster Pod, through the egress ProxyGroup, so each installed power node with
a `mgmt_address` whose management link is on a switch behind the edge (today
`ber1-ats-1`, `ber1-ats-3` and `ber1-pdu-b`, on `ber1-mgmt`) is a /32 on the
tailnet too. Three things make that path work, all rendered from the site:

- **Only the master advertises them.** `ber1-mgmt` is reached only through the
  edges' switch ports, and only the master holds the edge address there and
  the host routes to the devices behind it; the standby reaches the
  management segment only through the master. `tailnet-routes.sh` adds the
  power /32s only when the node holds the edge address on the switch port, so
  after a failover they follow the master on the script's next run, within
  15 seconds (`routesReapplySeconds`). At the management path's five minutes,
  an edge deploy left the cluster with no remote power for that long
  (measured 2026-10-05).
- **The master translates what it forwards to them.** A power device
  configured by hand has whatever gateway it was given (`ber1-pdu-b`'s was set
  by hand), so its reply to a tailnet address would leave on the wrong
  network. `mgmt-path.sh` masquerades
  connections from `tailscale0` to them on the switch port, so they arrive
  from the edge address, which is on-link for the device. Tailscale's own
  subnet-route SNAT (`--snat-subnet-routes`, on by default on Linux, and the
  edges join with the default) would do the same; the rule keeps the path
  independent of how the node joined. Their replies into the tailnet are MSS
  clamped like the switches'.
- **The tailnet approves and grants only what the operator uses.**
  `infra/tailscale/acls.json` auto-approves the installed power devices'
  /32s, `192.168.0.14` (`ber1-ats-1`), `192.168.0.15` (`ber1-ats-3`) and
  `192.168.0.16` (`ber1-pdu-b`), for `tag:tuist-rack-edge`, and grants the
  staging cluster `tcp:443` to each, which the RackPDU and RackATS
  controllers dial.

### Auto Install on the edge node

`rack:ztp --via` refuses to serve while anything holds port 67 on the edge
node, which is the rack-edge pod. To serve Auto Install from there, take the
pod off the node and put it back afterwards:

```
kubectl label node ber1-edge-a tuist.dev/rack-edge-
mise run rack:ztp ber1-mgmt --via tuist@ber1-edge-a --interface enp89s0
kubectl label node ber1-edge-a tuist.dev/rack-edge=ber1
```

The provisioning address stays on the port while the pod is away.

## The machines segment

The Mac minis sit on a VLAN of their own behind the edges,
`management.edge.machines`: the VLAN (10 in alder), its gateway with the
segment's prefix (`10.10.0.1/24`), each edge's own address on it (`members`,
`.2` and `.3`), and the resolvers its DHCP hands out (`dns`, public ones, since
nothing on the edges is open to the machines). The prefix stays clear of the
clusters' pod range (`192.168.0.0/16`, which also holds Tart's VM network), the
service range (`10.128.0.0/12`) and the VRRP link.

- **The switches.** A node whose role has `segment: machines` in `node_roles`
  (the runners) is a machine. Its ToR port carries the machines VLAN untagged,
  as its native VLAN, and nothing tagged, so a machine never sees the
  management VLAN. The VLAN is `carried_by: edges`: tagged only on the edges'
  ports and the ISL, and never on a WAN port. The controller writes the
  port's native VLAN through the Open API; its configuration-text form
  (`switchport general allowed vlan 10 untagged`, `switchport pvid 10`,
  `no switchport general allowed vlan 1`) has not been read off a switch yet.
- **Addresses.** A machine's address is its `RackHost`'s
  (`rackFleet.hosts[].address` in the tuist chart's values), reserved in the
  edges' DHCP against the MAC recorded on its link here (`links[].mac`, lower
  case). The render reads the values for it, and refuses a machine without a
  MAC, without a RackHost, or with an address outside the segment or already
  taken by the gateway, an edge or another machine. Both edges answer: each
  holds an address of its own on the segment, and with reservations and no
  pool the two answers are the same answer. Neither is authoritative, which is
  why the segment has a dnsmasq of its own: an authoritative server NAKs a
  request addressed to the other edge ("wrong server-ID"), which ber1-proto-01
  got on its first lease, and whichever reply lands first decides whether the
  machine keeps its address.
- **The gateway** floats with the other addresses, as a /32 beside each edge's
  own /24, so giving it up never takes the edge's own address with it. The
  machines reach the internet through it, translated onto the uplinks.
  Everything else the edges hold is closed to them: the management segment,
  the provisioning range, the VRRP link, the switches' port, the tailnet, and
  of the edge itself everything but DHCP and ping. A runner executes customer
  build code. Nothing separates one machine from another on the segment.
- **The tailnet** reaches each machine at its address, a /32 both edges
  advertise and `infra/tailscale/acls.json` auto-approves for
  `tag:tuist-rack-edge` inside the segment. An edge forwards those connections
  with SNAT from its own address on the segment, the first there whose prefix
  holds the machine's, so they arrive from one of the edges' own addresses,
  which is what `rackFleet.sshIngressAllowCIDRs` lists. A /32 per machine
  rather than the prefix, for the reason the ACL file gives: under its
  catch-all grant, whatever is advertised is reachable from every device on
  the tailnet.
- **The rack's caches** are on the segment too, on its storage nodes: the
  Kura gateway the VMs reach (`rackFleet.vmCacheGatewayCIDRs`) and the VM
  image cache the hosts pull golden bases from (`rackFleet.imageCache.nodes`,
  see "The rack's VM image cache" in `infra/rack-nodes/AGENTS.md`). The render
  refuses either unless it names a storage node of the site that is in the
  rack, at its RackLinuxHost's address, so moving a storage node moves its
  caches in the same change.

Moving a host that is already on another network onto the segment: its SSH
guard admits only the sources its RackHost lists, and the RackHost changes
only with a deploy. So the edges and switches go first, then the host's link,
then the deploy with its new address and the edges' addresses. The first push
to the new address is dropped by the old guard; the operator falls back to the
host's own tailnet identity, and that push admits the edges (measured moving
`ber1-proto-01` on 2026-09-26). Bounce the host's link (`ifconfig en0 down`,
then `up`) rather than only asking DHCP again: a Mac whose link stays up keeps
the previous network's IPv6 address and resolvers, and resolves nothing.

## Apply is a confirmed commit

Before sending anything, `apply` arms `reboot-schedule in 5` without
`save_before_reboot`. It then applies to the running configuration only, reads
it back, and diffs it against the render. Only a clean diff cancels the timer,
and only then is the configuration saved. A change that cuts off the session, a
command the switch rejects, or a result that does not verify all end the same
way: the timer fires and the switch comes back on its saved configuration within
five minutes, with nobody at a console.

Rolling back means returning to the saved configuration, so `apply` refuses a
switch whose running configuration differs from its startup configuration: the
rollback would throw those unsaved changes away along with its own. That
comparison covers every line, including the ones the render does not own and
`diff` ignores, such as `user name` and `system-time ntp`: a rollback restores
those too, so an unsaved credential change is as much at risk as a managed
line. Only terminal noise is normalised away. Both configurations are read in
the session that applies, after the confirmation rather than before it, so a
change made while the prompt waited counts; a running configuration that is
saved but no longer the one the plan was made from stops the run too, with
nothing changed. Neither costs an extra connection.

A run that ends with the timer armed and not confirmed cancelled holds the
rack. That covers a command the switch rejected, a result that did not verify,
an interrupt, and a cancel that failed after the switch already matched the
render. The last is the one the apply ordering cannot catch: the switch passes
it while minutes from rebooting, so without the hold the other ToR could be
changed as this one goes down. The one-change-at-a-time lock (a directory
under `FLEET_LOCK_DIR`, `/tmp` by default) is released as usual, but the run
leaves `rack-fleet-<site>.rollback` beside it, naming the switch, when the
timer was armed and when it fires. Every command that takes the lock (`apply`,
`save`, `replace`, `recover`, and `rack:omada apply` for an adopted switch)
refuses while it is there and says why. The lock and the hold are in
`lib/lock.sh`, which both tools source.

`mise run rack:fleet resolve <device>` is the only thing that lifts it. It
refuses without connecting until the timer's deadline plus five minutes for the
switch to boot, because before then a switch running its saved configuration
does not show it rebooted: the change saved by hand reads the same with the
reboot still to come. After that it opens one session, and lifts the hold only
if the switch answers and its running configuration equals its startup
configuration, every line. If it still differs, the timer was probably
cancelled after all and the change is running unsaved; `preflight` shows where
it stands, and removing the record by hand is the deliberate way out once the
state is one you accept. No later run lifts it on its own, since none can tell
a rollback that finished from one still to come.

Measured on `ber1-tor-b` on 2026-09-22 before it was built: an unsaved change
was discarded when the timer fired, three minutes to the second after arming,
and `reboot-schedule cancel` stopped a second timer from firing. Then `apply`
itself restored a saved `no lldp` drift through this path in fifteen seconds.
`replace` does not use it: it writes the startup configuration and reboots on
purpose, so there is no saved state to fall back to.

## Apply ordering, which is enforced rather than written down

Switches are applied one at a time, in the order `apply_order` gives:

1. `ber1-tor-b`. No WAN path lands on it, so a bad change costs one half of the
   rack's redundancy rather than the site's connectivity. It is also the only
   switch a change is tried on.
2. `ber1-tor-a`. Carries the WAN ports, so a bad change
   takes the site off the internet and takes the path used to fix it along with
   it.
3. `ber1-mgmt`, alone and last. There is one management switch and it is the
   path to JetKVM, AMT and ATS monitoring at once. Its uplinks go straight to
   the edges and never through a ToR, so a ToR change cannot isolate it.

This is a property of the rack's roles, not of a runbook, so it lives in the
site definition. `apply` reads it and refuses a switch whose predecessors have
not been brought up to the render yet, which makes "never both ToRs at once" a
precondition the tool checks rather than a line someone has to remember.
`--skip-order-check` exists for recovering a single switch.

## The export carries a credential, and TFTP is in clear

A full export is not safe to commit. It contains `user name ... secret 5 <hash>`,
and a hash in git history is an offline cracking target that cannot be removed
without rewriting history. `backup` therefore redacts on the way in, and
`probe-tftp` leaves its export in a temp file outside the repository and says
so. Nothing in `backups/` holds a hash, and it should stay that way.

Restoring a dead switch does not need the export either, which is what makes
the redaction free. `rack:prep-switch` installs a login from 1Password over the
console, and `replace` then merges that switch's own unmanaged lines into the
render. The credential goes from 1Password to the switch and never through git.

Separately: **TFTP is unauthenticated and unencrypted**, so every export and
every replace moves that hash across the wire in clear. The server here listens
only for the length of a transfer, which is the right shape, but the thing that
matters is where it listens. This path belongs on the management VLAN and
nowhere else.

## Why the backups are committed

There is exactly one management switch per rack. If it dies, JetKVM, AMT, ATS
monitoring and switch management all go at the same moment. The accepted
mitigation is a cold spare plus a restorable configuration, which turns recovery
into `rack:prep-switch` followed by a restore instead of an afternoon of
archaeology. That makes `backups/` load-bearing rather than hygiene.

`backup` captures `show startup-config` and redacts the local admin hash on the
way in. The password itself lives in 1Password and is `rack:prep-switch`'s to
own.

## Drift

The web UI is right there and it gets used during incidents, which is fine. The
operating rule is that a change made in the UI gets landed in git the same day,
and `rack:fleet drift` is what enforces it: it re-reads every switch, compares
against the render, and exits non-zero when they disagree.

It is not wired to a scheduler yet. The only sensible host is one with
management-VLAN reach that runs repo-checked-out jobs, which today means an
edge node, and the x86 nodes are out of scope for this change. Until then it
is a command to run.

## What the render deliberately does not own

- **The local admin login.** A rendered config is committed, and a password hash
  does not belong in git. `rack:prep-switch` owns it out of 1Password.
- **`system-time ntp`.** A live SX3832 holds
  `system-time ntp UTC <a> <b> 12 <c> <d> <e>`, and where the fetch interval
  sits among the servers is a guess until `system-time ntp ?` is read off a
  unit. Rendering a guess would push it. Worth closing soon: the clock on
  `ber1-tor-b` reads 2006, so NTP is not actually syncing, and the servers it
  points at are the vendor defaults.
- **Anything else whose syntax has not been seen on a real unit.** Guessing a
  command and pushing it is how a switch is lost.

`apply` will not invent a `no` form for a command that is on the switch but not
in the render either. It reports those and leaves them alone, because turning an
arbitrary line into its negation is the same class of guess.

## Hardware and firmware facts worth keeping

- **SSH needs legacy algorithms.** The firmware negotiates only
  `diffie-hellman-group14-sha1` and `ssh-rsa`, which a current OpenSSH refuses.
  The failure reads like an unreachable host, not like a rejected algorithm.
- **One authentication attempt per connection.** The switch closes on the first
  key the client offers, so an agent holding other keys locks you out of your
  own switch. `IdentitiesOnly=yes` and `IdentityAgent=none` are not optional.
- **The coprocess descriptors do not survive a pipeline.** Bash closes a
  coprocess's file descriptors in the subshell a pipeline creates, so nothing in
  `lib/session.sh` may be piped or captured with `$(...)`. `switch_run` leaves
  the output in `SWITCH_OUTPUT` and the caller writes that to a file. Piping it
  fails with "Bad file descriptor" only once a switch is on the other end.
- **A write to a dead coprocess must never be allowed to raise SIGPIPE.** A
  shell killed by SIGPIPE does not run its EXIT trap, so the logout is skipped,
  the switch keeps the session, and enough of those wedge its SSH daemon. That
  is how this tool took `ber1-tor-b` down twice while it was being written.
  SIGPIPE is ignored for as long as a session is open, every write checks its
  status, and `switch_close` runs on INT and TERM as well as EXIT. Depending on
  whether bash has reaped the coprocess yet, the same dead session shows up
  either as SIGPIPE or as "Bad file descriptor", so both are handled.
- **Bash deletes the coprocess array, and `NAME_PID` with it, the moment the
  coprocess is reaped.** A connection that fails fast therefore turns every
  `${SWITCH[0]}` into an unbound variable under `set -u`, which is what a
  refused or wedged switch gives you instead of an error message. Every access
  goes through `switch_alive`, ssh's diagnostics go to a log file so there is
  something left to print once the descriptors are gone, and the dead-session
  check runs before the first read rather than after it.
- **`$?` after a failed `if` is not the condition's status.** An `if` with no
  `else` exits 0, so a `read` timeout was indistinguishable from a successful
  read and the drain gave up on its first interval with an empty buffer. Against
  a real switch that made every command look like it produced nothing at all. A
  fake switch that answers within one read interval hides this completely, which
  is why the one in the tests waits before replying.
- **Answer the pager on a separate window, never by editing the transcript.**
  Removing the prompt from the buffer as it is answered leaves its padding
  spaces behind, and the normaliser needs to see the prompt to know that those
  spaces are an erased line rather than indentation. Getting this wrong makes
  every diff show whitespace drift that is not there.
- **The SSH daemon allows a bounded number of connections per boot, and a clean
  logout does not extend it.** Measured on `ber1-tor-b` on 2026-09-22, freshly
  booted, one connection at a time, nothing else touching the rack: connections
  one to seven succeeded and the eighth was refused, after which port 22 stopped
  completing a handshake entirely. The switch kept forwarding, kept answering
  ping and kept serving its web UI throughout. It does not recover on its own;
  an hour was not enough on two occasions. Recovery is a reboot.

  What is visible in `show users` is that each connection gets a task named
  `tSshNN`, the number only ever goes up, `tSsh00` through `tSsh06` across those
  seven, never reused, while the session table held exactly one row throughout.
  So the logout does end the session and something is still not given back.

  **It is not this tool.** The obvious suspicion, that the coprocess driver
  leaves connections half-open and the switch holds each task until a TCP
  timeout, was tested with plain `ssh` in a loop: no coprocess, no driver, let
  ssh exit on its own. It reached a prompt eight times on a fresh boot and the
  ninth timed out with port 22 closed, which is the same behaviour the driver
  gets. So the count belongs to the switch.

  **Why it happens is still not established**, and it remains a strange thing
  for a switch to do, so do not treat the number as understood. Two explanations
  survive: the daemon leaks a task or a descriptor per accepted connection, or a
  login rate limiter is counting. The connections in both runs were seconds
  apart, so a limiter has not been ruled out, though an hour never cleared it.

  **The knob that exists does not reach this.** `show ip ssh` reports
  `MAX Clients: 5` and `Session Timeout: 360`, and `ip ssh max-client ?` on the
  SX3832 answers `<1-5>`: five is the ceiling, not just the default, so it
  cannot be raised. It is also a limit on *concurrent* clients, and only one was
  ever open. Nothing in the vendor's CLI documents a per-boot total, which is
  what a designed limit would have, and is consistent with this being a defect.

  **Spacing does not reclaim it**, measured on 2026-09-22. On a fresh boot, one
  short session every ten minutes (one gap was three): all ten were accepted,
  `tSsh00` through `tSsh09`, each listing only itself, and the eleventh, ten
  seconds after the tenth, timed out at the TCP connect with the same wedge.
  Ten minutes clears the 360 second session timeout, so neither a rate limiter
  with a short window nor the timeout reclaiming slots explains it. Spacing
  bought two or three connections over back-to-back runs, not a budget that
  refills. Treat it as a per-boot count of roughly eight to ten. A reconcile
  loop is still out: even one read an hour exhausts a switch within half a day.

  The run armed `reboot-schedule in 115` without saving before its first
  connection, so the wedge it ended in cleared itself: the switch rebooted onto
  its saved configuration on schedule with nobody touching it. That is the
  pattern for any experiment that may end in a wedge.

  One trap when measuring this. `logout` makes the switch close the connection,
  so ssh exits 255 and prints "Connection closed by remote host" on a completely
  successful session. Treating the exit code as the result reports every healthy
  connection as a failure, which is how the first attempt at the control above
  "proved" the switch was broken when it was answering perfectly. The signal is
  whether a prompt came back.

  This was worth measuring rather than assuming. The earlier wedge happened
  fifteen seconds after `ber1-tor-a` rebooted and flapped the ISL, which looked
  like an obvious cause and was not: with the rack quiet, a switch wedges on its
  own at the same point.

  **Treat connections as a consumable: about eight per boot, ten at best.** A
  full pass of the runbook costs six of them, because `sessions`, `diff` and `backup` are one
  each and `replace` is two. That leaves one spare, which is too close to plan a
  working session around, and is the argument for batching several reads into a
  single connection rather than for logging out more carefully.

- **A write to a dead coprocess must never be allowed to raise SIGPIPE.** A
  shell killed by SIGPIPE does not run its EXIT trap, so the logout is skipped,
  the switch keeps the session, and enough of those wedge its SSH daemon. That
  is how this tool took `ber1-tor-b` down twice while it was being written.
  SIGPIPE is ignored for as long as a session is open, every write checks its
  status, and `switch_close` runs on INT and TERM as well as EXIT. Depending on
  whether bash has reaped the coprocess yet, the same dead session shows up
  either as SIGPIPE or as "Bad file descriptor", so both are handled.
- **Bash deletes the coprocess array, and `NAME_PID` with it, the moment the
  coprocess is reaped.** A connection that fails fast therefore turns every
  `${SWITCH[0]}` into an unbound variable under `set -u`, which is what a
  refused or wedged switch gives you instead of an error message. Every access
  goes through `switch_alive`, ssh's diagnostics go to a log file so there is
  something left to print once the descriptors are gone, and the dead-session
  check runs before the first read rather than after it.
- **`$?` after a failed `if` is not the condition's status.** An `if` with no
  `else` exits 0, so a `read` timeout was indistinguishable from a successful
  read and the drain gave up on its first interval with an empty buffer. Against
  a real switch that made every command look like it produced nothing at all. A
  fake switch that answers within one read interval hides this completely, which
  is why the one in the tests waits before replying.
- **Answer the pager on a separate window, never by editing the transcript.**
  Removing the prompt from the buffer as it is answered leaves its padding
  spaces behind, and the normaliser needs to see the prompt to know that those
  spaces are an erased line rather than indentation. Getting this wrong makes
  every diff show whitespace drift that is not there.
- **The SSH daemon wedges after a handful of connections, and a clean logout
  does not prevent it.** The switch keeps forwarding, keeps answering ping and
  keeps serving its web UI while port 22 stops completing a handshake. It does
  not recover on its own; an hour was not enough on two separate occasions.
  Recovery is a reboot, or the web UI.

  `exit` from privileged mode drops to user EXEC and keeps the session, so only
  `logout` ends one, and this tool always logs out. That was believed to be the
  fix and **it is not**. On 2026-09-22 `ber1-tor-b` refused its fifth connection
  since boot with every previous one logged out cleanly and `show users` showing
  a single line each time. The logout keeps the session table tidy; something
  else leaks per connection.

  The cause is not established. Two candidates, and they have not been
  separated: the daemon may leak a task slot per connection, which the
  monotonically increasing `tSshNN` name in `show users` is consistent with; or
  the management plane may have been disturbed by the ISL flapping when
  `ber1-tor-a` rebooted fifteen seconds earlier. The experiment that would tell
  them apart is to open connections to a freshly booted switch, one at a time,
  with nothing else happening in the rack, and see whether it wedges at a
  similar count.

  Until it is understood, treat connections as a consumable: **a switch tolerates
  roughly four or five per boot.** A full pass of the runbook costs six, because
  `sessions`, `diff` and `backup` are one each and `replace` is two. That is at
  or over the threshold, which is worth knowing before planning a session and is
  an argument for batching several reads into one connection.
- **`show users` lists the terminal lines and `clear line <tid>` frees one**,
  which is the recovery that does not involve power, and
  `mise run rack:fleet sessions <device> [tid]` is the front end for it. It only
  helps while the daemon still accepts a connection, so run it after any failed
  run rather than waiting until nothing can get in.
- **A failed transfer says `Failed to initialize TFTP.`**, which contains
  neither "Error" nor "Bad command". Matching only on those made a copy that
  reached no server look like a success.
- **`show` output pages** with `Press any key to continue (Q to quit)`, and the
  pager erases itself with a carriage return.
- **A bare CR arrives as CR NUL**, the telnet convention. Two traps follow.
  NUL is not whitespace, so an unscrubbed pager line reads as a configuration
  command that is not there; and awk truncates a record at NUL, which silently
  drops whichever configuration line the pager erased itself in front of. Both
  are why `tr -d '\000'` runs before every awk pass and not after.
- **Port 80 and 443 answer even with `no ip http server`** in the running
  config. Do not read that line as "the web UI is off".
- **`reboot-schedule in <minutes>` asks `(Y/N)`; `reboot-schedule cancel` does
  not.** A pending timer does not appear in `show running-config`, so it never
  shows up as drift. Use the relative `in` form only: the clock comes back as
  2006-01-01 after a reboot while NTP is not syncing, so `at <time>` fires at the
  wrong moment.
- **A switch behind the edge node is reached through it.** `ber1-mgmt`'s only
  uplinks are the edges' ports, so `management.edge` in the site definition
  names the edge node and every fleet command dials the switch with a
  `ProxyCommand` through it; the switch key never leaves the operator's
  machine. The switch prints static routes after `lldp`, which is where the
  render puts the route to the tailnet, because the diff is order-sensitive.
- **The SG3452 ignores broadcast DHCP replies.** Its DHCP client (firmware 1.30)
  sets the broadcast flag, and dnsmasq, following RFC 2131, broadcasts back;
  the switch never answers those, whatever they carry, while it takes a home
  router's unicast offer within 4 ms. Measured on `ber1-mgmt` on 2026-09-22 by
  capturing both. `rack:ztp --via` addresses the replies to the switch's MAC
  with an egress rule on the served port, which needs a Linux server and a MAC
  in the site definition; from a Mac it cannot, so serve an SG3452 `--via`.
- **Firmware lines are not interchangeable.** Hardware `1.20` takes `1.20.x`,
  `V1.6` takes `1.0.x`, and the `V1.6` builds carry higher dates and lower
  version numbers, so "newest" is the wrong instinct and flashing across lines
  bricks the switch.

## Switches the controller has adopted

A device marked `adopted` in the site definition belongs to the site's Omada
controller, and three things change for it.

- **It is changed through the controller.** In the cluster that is the
  reconciler, [`infra/rack-switch-controller`](../rack-switch-controller/AGENTS.md),
  which writes the object's `spec.config` through the Open API when its
  revision moves: management address and gateway, hostname, port descriptions,
  spanning-tree mode, VLANs, lags, every port's VLAN membership and spanning
  tree, and the site's services; and it adopts a pending switch whose MAC an
  object names. From a laptop, `rack:omada apply <device>` writes the hostname,
  spanning-tree mode and descriptions, taking the rack lock and waiting out a
  pending rollback on a ToR; the reconciler's own one-shot `apply` does the
  whole of it for one object. Whatever the API cannot read back is checked
  over SSH with `rack:fleet diff`. The
  SSH write paths, `apply`, `save`, `replace` and `recover`, refuse the device:
  the controller owns its configuration, and TP-Link documents SSH in controller
  mode as show commands only.
- **Drift leaves out what the controller does.** Adoption overrides a few
  rendered lines and adds a set of its own; `controller-baselines/<model>.tsv`
  records both, measured, as `owns` and `adds` rules over (context, command)
  pairs. `diff`, `preflight` and `publish` compare the render less what the
  controller owns against the switch less what it adds, so anything else still
  shows, a change made in the controller's UI included. A model with no baseline
  has not been measured under the controller, and an adopted device of that
  model is refused before its connection is spent. The TL-SG3452 and the SX3832
  have one.
- **It logs in with the controller's device account**, from the 1Password item
  `management.controller.device_account_item` names, instead of the fleet key,
  which adoption removes.

There is no confirmed commit on this path. A reboot of an adopted switch keeps
what the controller wrote, measured on `ber1-mgmt`, so `reboot-schedule` cannot
undo a change; going back means changing the render back and applying again.

## Why not the Omada SDN controller

**The original reasoning does not hold on either count.** See
[omada-assessment.md](omada-assessment.md).

The decision was recorded as "controller mode limits the feature set and wants
to own the configuration". Checked against TP-Link's own list of what a
controller-managed switch can do, everything this directory renders is
supported: management address and VLAN, hostname, RSTP, per-port spanning tree,
LLDP, VLANs, port configuration. The capability objection was wrong.

The write API was the other open question, and it is answered: on controller
6.3 the Open API has a write endpoint for everything rendered here, measured
from the document a running controller serves. On 5.15 spanning-tree mode and
LAGs were writable only for stacks, so the version matters and the chart pins
it. Spanning-tree state is write-only through the API, which keeps SSH as the
verifier.

What adoption does to a configured switch is now measured, on `ber1-mgmt`; see
"Adoption, measured on ber1-mgmt" in the assessment and "Switches the
controller has adopted" above.

## PicOS switches

Rack 2's ToRs are FS S5860-24XMG on PicOS (`s5860-24xmg` in `models.json`,
`"os": "picos"`). The rack switch controller writes them over SSH and NETCONF
(`driver: picos`, see
[`rack-switch-controller`](../rack-switch-controller/AGENTS.md)), so the render
gives a PicOS switch a RackSwitch object and no configuration text: no
`configs/<site>/<switch>.cfg`, and a `configRevision` that is the digest of the
object's `config`. Ports are `te-1/1/1` to `te-1/1/32`: 1 to 24 copper (100M to
10G), 25 to 28 SFP+, 29 to 32 SFP28.

### Port speeds

Every port runs at its default, and nothing sets another: auto on copper and
SFP+ (a 1G copper SFP module links at 1G there with nothing set), 25G on SFP28,
which rack 2's edge and storage DACs run at. Ports 29 to 32 are one speed
group: PicOS commits them all at 25G (or unset) or all at 10G or 1G, and
refuses a mix (measured 2026-10-26), so a 25G leg and a 1G module never share
the SFP28 ports; 1G modules go in 25 to 28. Neither ZTP nor the controller
writes a speed, so a 10G DAC in an SFP28 port, as on the bench, needs one set by
hand on all four.

### Zero touch, served by the edge

A PicOS switch provisions itself only over its management port, eth0, and
rack 2 has no management switch, so each ToR's eth0 is cabled straight to an
edge's first onboard port. The edge node says so:

```json
{"name": "larch-edge-a", "role": "edge", "hardware": "rs501a-e12",
 "tor_management": {"switch": "larch-tor-a", "nic": "lan1", "address": "192.168.61.1/30"}}
```

The ToR's `mgmt_address` is the other host on that /30, and its `mac` is the
one on its label, which is eth0's. `management.picos` holds what the bootstrap
needs, all of it public: `authorized_keys` (the rack switch controller's public
key) and `ntp` (servers' addresses). `rack:fleet render` then writes, for the
rack-edge chart:

- `picos-bootstrap.sh`, from `picos/bootstrap.sh.tmpl`: what a factory switch
  runs from ZTP. It adds `credentials.username` as a super-user with the
  controller's key, gives admin and that user random passwords generated on
  the switch, sets NTP, enables NETCONF, turns ZTP off, and logs `rack-ztp`
  lines that `show log` lists. It carries no secret; the controller sets
  admin's real password when it adopts the switch. For a ToR whose MAC the site
  records with a live WAN port, a third commit sets up its WAN path
  (`fleet_picos_wan_paths`): the carrier's port untagged on the WAN VLAN and
  every port an edge's data link lands on tagged with it, as the controller
  configures them. A factory switch passes the carrier untagged, and the
  controller reaches the switch over that same WAN, so without it the first
  edge of a site would lose its way out the moment its rack-edge pod moved the
  WAN onto the VLAN. The switch matches itself by its management port's MAC,
  the one the edge's DHCP answered, not ZTP's `switch_mac`, which is the system
  MAC one above it; a failure of that commit is only logged. On 2026-10-26 the
  bench unit (larch-tor-a) fetched larch's bootstrap from a factory reset
  and logged `WAN path: te-1/1/27 untagged and te-1/1/{29,30} tagged on VLAN
  4001` three minutes later, with VLAN 4001 named `wan`, te-1/1/27 on
  `native-vlan-id 4001`, 29 and 30 trunks with `members 4001`, and NETCONF on
  and ZTP off as before.
- `ztp-<edge>.conf`: dnsmasq on that edge's link, answering DHCP for the ToR's
  MAC alone, with options 66 (the edge), 67 (`picos-bootstrap.sh`) and 7 (the
  edge, for ZTP's syslog), and serving the chart's site files over TFTP.
- `ztp.sh`, which the static pod's `ztp` container runs: the edge's address on
  the link, an nftables table that forwards the ToR's NTP and nothing else it
  starts (and clamps its MSS into the tailnet), then that dnsmasq.
- In `tailnet-routes.sh`, the ToR's address, advertised by the edge holding
  its end of the link.
- A `tor-console` container (`ztp.sh console`), which reboots the ToR when
  ZTP missed it; below.

### Rebooting a ToR that ZTP missed

`rack-tor-console` (`edge/tor-console`, in the rack-edge image) runs on the edge
that holds the ToR's serial console (the FS USB-to-RJ45 cable, found as
`/dev/serial/by-id/usb-FTDI_*`, 115200 8N1). It checks the ToR's NETCONF port
every 30 seconds; provisioning opens it within about four minutes of power-on.
Once it has stayed closed for eight minutes, it logs in on the console with the
factory login, `admin`/`pica8`, and goes by what the switch says:

- **The login is refused:** the bootstrap replaced admin's password, so the
  switch was provisioned and only its NETCONF is off. It is left alone.
- **The login is taken:** ZTP never ran. The forced change of the factory
  password is answered with a random password only the watcher keeps (the next
  ZTP run replaces it), and the switch is rebooted, so ZTP runs again with the
  edge serving. PicOS ends the session after the change, so the watcher logs
  in again; admin's shell is the CLI, so it runs `start shell sh` and then
  `sudo -n /pica/bin/reboot.sh`. An attempt that fails after the change
  leaves the switch on that password, which the next attempt tries after the
  factory one.

The dialog counts a prompt only once the console has been quiet for 1.5 s:
the CLI prints a prompt-like line and then drops what is typed while it
starts. It tries at most once every twenty minutes. The factory login is the guard: a
provisioned switch cannot be rebooted by it, whatever its ports say.

### What the bench showed

On 26 Oct the cold path ran on the bench with the first ASUS as the edge: a
factory switch whose ZTP had missed, the watcher with a one-minute grace
logging in on the console and rebooting it (10:32), the bootstrap fetched
from the edge over TFTP (10:34) and NETCONF open (10:37), then the PicOS
engine converging and cleaning up a ToR-like configuration through the edge
with zero drift. NTP reached its servers through the edge.

Measured on an S5860-24XMG with PicOS 4.7.1M-EC1, 22 to 25 October 2026:

- ZTP is on from the factory and runs once per boot, about 93 seconds after
  power-on, from the eth0 lease alone: no lease with options 66 and 67 (or 67 as
  an `http://` URL) at that moment, no ZTP until the next boot. An edge cannot
  be up that fast after a site power cut, so a ToR that boots unprovisioned has
  to be rebooted once its edge serves: see "Rebooting a ToR that ZTP missed".
- Its DHCP vendor class (option 60) is `S5860-24XMG`, not the `pica8-p<model>`
  the documentation gives, and it asks for options 66, 67, 7, 43 and 42.
- ZTP fetches the script into `/cftmp/provision.sh` and runs it as root before
  PicOS's CLI exists; the CLI is reached from a `/cftmp/auto/post-xorplus` hook,
  which runs as the CLI starts. `/cftmp/auto` is in the config backup, so a hook
  deletes itself.
- `set system login user <u> authentication public-key` is not valid on
  4.7.1M-EC1; keys go in as `~<u>/.ssh/authorized_keys`, and survive a reboot
  only when listed in `/etc/picos/user_backup_files.lst` before a commit saves.
- ZTP stays on until something turns it off: `ztp_disable` from
  `/usr/bin/ztp-functions.sh` and `set system ztp enable false`.
- The factory reset is `save_config factory-default` (root), which keeps the
  licence. It restores the original `/etc/shadow`, so the reset and the reboot
  go in one `sudo sh -c '/usr/sbin/save_config factory-default &&
  /pica/bin/reboot.sh'`, and nobody may log in between them:
  `/etc/profile.d/picos.sh` saves the running configuration over the reset on
  any login. A reset gives the switch new SSH host keys.
- The RTC is set eight hours fast from the factory; NTP corrects the clock and,
  after about eleven minutes, the RTC.
- The controller's `tuist` user can `sudo` without a password.

### Bringing up a new S5860

Unit 2, a replacement, or unit 1 after its bench time. The aim is that the
hands on site only unbox, rack and cable.

1. **Before it ships to the rack:** put its label MAC (eth0's, the `MAC:` on the
   bottom label) in its `devices[]` entry as `mac`, render, and merge. Nothing
   else about the unit needs knowing in advance. Do not power it on to read
   anything: a box that never booted is the state ZTP is proven from.
2. **On site:** rack it; PSU 1 to an A strip, PSU 2 to a B strip; its **MGMT**
   port (not CONSOLE, not a numbered port: they sit together and look alike) to
   its edge's `lan1`, the middle of the edge's three RJ45 ports; its
   **CONSOLE** port to its edge with the USB-to-RJ45 console cable; data cables
   per the cable schedule. No chassis ground at home; to the rack's earth point
   in the data centre.
3. **Power on, in any order with its edge.** About 90 s after power-on the
   switch asks its edge for DHCP and runs the bootstrap; about 4 minutes after
   power-on the controller can log in. Its RackSwitch goes
   `Adopted=False/NotProvisioned`, then `Adopted=True` with `status.hostKey`
   pinned, then `Converged`.
4. **If it stays `NotProvisioned`:** it booted before its edge served (ZTP
   runs once per boot). The edge's `tor-console` container reboots it about
   eight minutes after the edge is up; its log says what it found. If the
   console cable is not in, power-cycle the switch once its edge is up.
5. **Checks** from anywhere with the controller's key and a tailnet path, as
   `tuist@<mgmt_address>`: `cli -c "show version"` (model, serial, PicOS
   release, licence), `cli -c "show system rpsu;show system fan;show system temperature"`,
   `cli -c "show system ntp-status"`, and `grep ztp_disable /etc/picos/picos_start.conf`
   (`true`). `cli -c "show log last-rows 100"` shows the bootstrap's `rack-ztp` lines.

To provision a switch again, as after a bench or an RMA: from the controller's
user, `sudo sh -c '/usr/sbin/save_config factory-default && /pica/bin/reboot.sh'`,
then clear its RackSwitch's `status.hostKey`, since the reset gives it new host
keys. A switch on the bench at the edge's address has its NTP pointed elsewhere
and the bench key installed; the reset removes both.

## A site with no management switch

Rack 2 (`sites/larch.json`) has none. Its management ports (BMCs and the PDU and
transfer-switch cards) are cabled into the ToRs on a management VLAN
of its own, and each ToR's own management port goes to an edge
(`tor_management`). The render follows from the site data:

- **The management VLAN is one the edges carry** (`carried_by: "edges"`), and
  the edges reach it over their uplinks as `mgmt0`, a bond like `machines0`;
  `management.edge.interface` has to be `mgmt0`. Its address, DHCP and the
  power devices' routes sit on `mgmt0` the way alder's sit on the edge's port
  into its management switch.
- **Only a port with a management link is untagged on that VLAN.** Every other
  port is untagged on VLAN 1, which reaches nothing, so a mini racked before
  it is recorded lands on no segment rather than on the management one. Ports
  facing an edge and the ISL carry it tagged with the other edge VLANs.
- **A management link lands on the opposite ToR**, so a dead ToR's side stays
  reachable through the other one: not the ToR a node's data link is on, the
  one an edge provisions, or, for power gear, the one its chain's minis are on
  (a PDU through the minis on its outlets, a transfer switch through its PDUs).
  `fleet_check_management_links` refuses
  the rest, so nobody tidies the cross-cabling onto one ToR.
- **Dual-PSU gear names `feeds`** (`["feed-a", "feed-b"]`) instead of an `ats`
  or `pdu`: one cord per PSU straight into the facility's rails, which the cable
  schedule lists.
- **A PicOS ToR's management address is not routed over the uplinks**: it is
  the far end of its own link to an edge.

The env's one rack switch controller reconciles every site's switches, so
`helm-values rack-switch-controller` merges the env's sites: alder's Omada
settings and the PicOS sites' 1Password items, which all name the same items.
Each site with edges gets its own rack-edge release (`rack-edge-<site>`; alder's
is `rack-edge`, from before there was a second).
