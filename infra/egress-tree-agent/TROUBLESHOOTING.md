# egress-tree-agent troubleshooting

Operator procedures for the per-node egress HTB tree. The architecture,
invariants, and alert signals are in [AGENTS.md](AGENTS.md); this file is
what to run when something is wrong.

## Breakglass: remove shaping from the kura nodes

Use this when the shaping is suspected of hurting traffic — throttled
tenants, `kura_egress_tree_direct_packets` or
`kura_egress_tree_return_dropped_packets` growing,
`node_softnet_dropped_total` climbing on the kura pools, a datapath
regression after an agent or Cilium upgrade — and you want the nodes back on
the plain Cilium path now, without depending on the agent working.

**Stopping the agent does not stop shaping.** The tcx links are bpffs-pinned
under `/sys/fs/bpf/kura-egress-tree/` and shutdown does no teardown, by
design (enforcement survives restarts and upgrades). After
`egressTreeAgent.enabled: false` or `kubectl delete ds`, every pod that was
already shaped stays shaped until that pod is deleted; only pods created
afterwards run unshaped. The wipe below is what actually removes the
enforcement.

What is on a node and what removes it:

| State | Removed by |
|---|---|
| Per-pod tcx programs, pinned at `/sys/fs/bpf/kura-egress-tree/pods/<lxc*>/link` | unlinking the pin — the agent closes its FDs after pinning, so the pin is the last reference and `rm` detaches the program |
| Return program, pinned at `/sys/fs/bpf/kura-egress-tree/return/link` | same |
| `kura-egress0`/`kura-egress1` veth pair, the HTB tree, the per-device sysctls | `ip link del kura-egress0` (deleting one end removes its peer and everything attached) |

**The order is load-bearing.** A pod program that is still attached when
`kura-egress0` disappears keeps redirecting into a dead ifindex and that
pod's egress is dropped. Pod pins first, then the return pin, then the
device — never the other way around.

### 1. Remove it

```bash
gh workflow run cluster-maintenance.yml -f environment=<env> -f action=egress-shaping-remove
```

A reviewer approves the run. It deletes the DaemonSet, waits for the agents to
stop, wipes every Ready node of `egressTreeAgent.nodePools` in the order above
and checks that nothing is left. It works the same when the agent is already
disabled. With GitHub down, run
`KUBE_CONTEXT="" mise run k8s:cluster-maintenance <env> egress-shaping-remove`
with the admin kubeconfig in `KUBECONFIG` (infra/k8s/onboarding.md). A
self-hosted release, whose DaemonSet lives in the release namespace, needs the
`egress_wipe` script of `infra/mise/tasks/k8s/cluster-maintenance.sh` run by
hand on each node.

The run fails when a node is not Ready, its agent does not stop or its wipe
failed, after wiping the others. Run it again once that node is back. Exec and
logs do not reach every Kura node, so the result of each comes from its pod's
status.

### 2. Keep it removed

The next `server-deployment.yml` run re-creates a deleted DaemonSet, so set
`egressTreeAgent.enabled: false` in `infra/helm/tuist/values-managed-<env>.yaml`
at the same time, and do not deploy that env until it lands: a returning agent
shapes every annotated pod again within seconds of starting.

### 3. Verify

In Grafana, the `kura_egress_tree_*` series stop (the exporter is gone) and
the tenant symptom that triggered this clears. The wire-leg pacing from the
`kubernetes.io/egress-bandwidth` annotation (Cilium bandwidth manager) still
applies; only the shared-tree floors, ceilings, and box cap are gone.

No kura pod needs restarting: once its program is detached, a pod's traffic
takes Cilium's normal path from the next packet on. Exercised on the k01 lab
(2026-08-28, two nodes, one tenant class plus a lab pod at `ceil 300mbit`):
the agent's removal alone left throughput at 284 Mbit/s; the wipe took 13 s
for both nodes, moved it to line rate, and a 4 Hz probe against a shaped
kura pod's `/up` saw no failure across it. Deleting `kura-egress0` before the
pins, on the same setup, blackholed the shaped pod until the pins were
removed — the ordering above is not theoretical.

### Re-enabling

Set `egressTreeAgent.enabled: true` and deploy. The agent rebuilds from zero
host state (trampoline, tree, pins) and re-attaches to every annotated pod
within a couple of seconds of starting; nothing from the wipe needs undoing.
