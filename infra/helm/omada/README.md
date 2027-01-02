# Omada SDN Controller

Wraps [mbentley's chart](https://github.com/mbentley/docker-omada-controller/tree/master/helm/omada-controller-helm)
so the controller's lifecycle is handled the way everything else here is.

**The controller for the rack fleet, still under evaluation.** It exists to
answer whether the controller can take over switch management from
[`infra/rack-switch-fleet`](../../rack-switch-fleet/AGENTS.md)'s SSH driver, and it
is deployed to the production cluster, where the rack belongs.

## Why it might replace the SSH driver

TP-Link's own list of what a controller-managed switch can do covers everything
the fleet renders: management address and VLAN, hostname, RSTP, per-port
spanning tree, LLDP, VLANs, port configuration. Under the controller, SSH also
becomes read-only, which would delete the fleet's `apply` and `replace` and
leave its driver doing the reading it is better at.

## What its API can do

On 6.3 the Open API has a write endpoint for every setting the fleet renders on
a standalone switch. On 5.15 it did not: spanning-tree mode and LAGs were
writable only for stacks. That is why `values.yaml` pins the image tag. Two
settings, spanning-tree mode and per-port spanning-tree settings, can be written
but not read back, so verification still reads `show running-config` over SSH.

The endpoint documentation is served by the controller itself, at
`https://<controller>:8043/doc.html`, with the raw document at `/v3/api-docs`.
The measurement and the per-setting table are in
[omada-assessment.md](../../rack-switch-fleet/omada-assessment.md).

## Where it runs, and how switches reach it

One controller for the rack fleet, because a switch can be adopted by only one
at a time: the cluster the rack belongs to, production for alder (it was staging
while the rack was built at home). There is no copy per environment; the
switch-side equivalent of a canary is the apply order the site definition
enforces.

Nothing about it is public. The Tailscale operator gives its Service a tailnet
device, `omada`, and the switches reach that through the rack's edge node, which
translates their traffic onto its own tailnet address
(the rack-edge DaemonSet, see
[`rack-switch-fleet/AGENTS.md`](../../rack-switch-fleet/AGENTS.md)). L2
discovery does not cross into the cluster, so a switch is told where the
controller is with `controller inform-url` and the controller's tailnet IP
(`mise run rack:omada inform <device>`); switches have no resolver for MagicDNS
names. DHCP option 138 is the equivalent for a factory switch, and `rack:ztp`
serves the segment that would carry it.

Its HTTPS certificate comes from a CA of its own, which cert-manager keeps in
this namespace (`templates/tls.yaml`), for the Service's names and the tailnet
name in `tls.extraDNSNames`. The rack switch controller verifies against that
CA (the `ca.crt` of `omada-controller-tls`). The controller reads the
certificate when it starts, so a renewal, a month before the five years are
up, takes effect at its next restart.

## What it costs to run

A StatefulSet with two volumes. The data volume holds adoption state for every
device, so losing it means re-adopting the rack by hand; it is a real PVC rather
than an emptyDir even while this is an evaluation.

Switches keep forwarding when the controller is unreachable; only changes wait.
That is what makes running it in a cluster the switches carry acceptable, and it
is why the console path and the fleet CLI stay whichever way this goes.

## The cluster gRPC service, and why the image floor and the NetworkPolicy

TP-Link bulletin 143607 (CVE-2026-126501 through -126506) is about the
controller's internal cluster-coordination gRPC service. The serious one is
CVE-2026-126502 (CVSS 9.3): it invokes Spring beans and static methods by name
through that service, so an attacker who can reach it runs code on the
controller, which on this rack manages the switches. -126504 is the same
service answering cluster methods with no authentication; -126501 and -126506
are its channel's weak, unauthenticated crypto; -126503 is the admin password
hash stored unsalted.

`6.3.0.45`, the pinned tag, opens that gRPC service on `:9098`, on all
interfaces, plaintext and unauthenticated, **even though this chart runs one
controller and never a cluster** (the controller logs `FailoverClusterEnable is
false` and starts the server anyway). Proven by running that exact image
locally: `:9098` listened, a neighbouring container reached it, gRPC reflection
answered with no credentials, and a `cluster.service.*` method ran application
code from an empty unauthenticated request. `6.4.0.53`, the Linux fix, stops the
gRPC server when it is not clustered (`Stop grpc server.` in its log), so
`:9098` no longer listens.

Two layers, because the image is a vendor binary we do not control:

- **The NetworkPolicy** (`templates/networkpolicy.yaml`) is the layer that is
  deployed now. This cluster runs Cilium in policy mode `default`, and nothing
  else selected the controller pod, so it was default-allow: any pod in the
  cluster could reach `:9098` directly by pod IP (the tailnet could not —
  `:9098` is not in the Service, and the Tailscale proxy only forwards the
  Service). The policy selects the pod, which makes it default-deny ingress, and
  admits only the node (kubelet probes), the rack switch controller (Open API),
  and the Tailscale proxy (the switch channels and the UI). `:9098` is in no
  rule, so it stays closed to the cluster whatever the image binds.
- **The image floor**, bumping `values.yaml` to `6.4.0.53`, removes the
  vulnerable service and the unsalted hash at the source. It is **staged but
  held**: the bump crosses a major line, so the Open API write coverage must be
  re-measured per `../../rack-switch-fleet/omada-assessment.md` before the
  controller is trusted to drive the switches, and the admin password rotated
  after the upgrade (the hash was stored unsalted). Both are human steps. Until
  the bump lands, the NetworkPolicy is what keeps `:9098` off the cluster.

If CVE-2026-126502 had been used, the controller log (shipped to the
observability cluster by `k8s-monitoring-alloy-logs`, and kept on the pod's 1Gi
log PVC, which the controller rolls at 50 MB up to a 512 MB cap) would show
gRPC invocations of `cluster.service.*` or `omada.dispatcher.service.*` methods,
for example the `ResolveSpringBeanCall` / `ResolveStaticCall` of
`ResolveCallCrossInstanceForLocalService` or a `NodeGrpcDispatchService.Dispatch`.
There is no authentication line to look for, because the service does not
authenticate; the signal is a cluster/dispatch gRPC call existing at all on a
controller that is not clustered.

## Standing it up

`.github/workflows/omada-deployment.yml` deploys it on a merge that touches
this chart or the site definition, or on dispatch, to the cluster the rack
belongs to: the env whose namespace the site definition's
`kubernetes.namespace` is (`tuist-<env>`, or `tuist` for production;
`mise run rack:fleet env`), with `values-<env>.yaml`. A dispatch naming another
env installs the controller alone there, which is how the controller a rack
moves to is stood up before its switches are pointed at it. It is a workflow
rather than a command because creating the namespace needs rights an engineer
does not have.

The admin account and the Open API client are created in the controller's own
first-boot wizard, at `https://omada.<tailnet>.ts.net:8043`, so no
ExternalSecret can seed them. Store the admin login in 1Password, and the API
client as the item `management.controller.credential_item` in the site
definition names ("omada production open api"), with `client-id` and
`client-secret` fields; `rack:omada` reads it from there. The API client needs
the Administrator role over the site the switches are adopted into.

After the wizard, `mise run rack:omada controller --create-device-account` sets
what the switches depend on from the site definition, and is safe to re-run:
the address the controller tells switches to connect back to (its tailnet IP;
it starts unset), SSH on for the site's switches (it starts off, and adoption
applies it), and the site's device account, which adoption puts on every
switch in place of its own login. The account comes from the 1Password item
`management.controller.device_account_item` names; the flag creates it with a
generated password the first time. Skip the wizard's device step: adoption
goes through `rack:omada adopt`, which runs the same settings first.
