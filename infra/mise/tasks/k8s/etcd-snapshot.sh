#!/usr/bin/env bash
#MISE description="Take an etcd snapshot of a workload cluster, prove it restores, and copy it to this machine"
#USAGE arg "<out>" help="Local file for the snapshot, such as ~/tuist-staging-etcd.db; must not exist"

# "Backing up etcd" in infra/k8s/clusters/README.md. Needs the workload
# cluster's admin kubeconfig as the current context (a Pod in kube-system
# with host paths, and exec into etcd), so a person runs it.
#
# One Pod on one control-plane node, deleted on exit:
#   save      etcdctl snapshot save from the node's etcd member
#   restore   etcdutl snapshot restore into a new data directory, which also
#             checks the snapshot's own integrity hash
#   restored  an etcd serving that directory, no peers, on unix sockets in
#             the Pod's emptyDir rather than TCP: the Pod needs hostNetwork
#             to reach the live member on the node's 127.0.0.1:2379, and a
#             TCP port would let any host-network process on the node read
#             the restored copy without the client certificate the live
#             member requires
#             (infra/mise/tasks/k8s/test-etcd-snapshot.sh checks both)
#   hold      the Cilium agent image the node already runs, for sha256sum
#             and cat (the etcd image has no shell)
# Then the restored etcd and the live member must return the same keys,
# values and revisions at the snapshot's revision. Values only pass through
# sha256sum; the script prints counts, revisions and hashes.

set -euo pipefail

out="${1:-}"
if [[ -z "$out" ]]; then
  echo "usage: etcd-snapshot <out>" >&2
  exit 2
fi
if [[ -e "$out" ]]; then
  echo "$out exists; pick a new file" >&2
  exit 1
fi

ns=kube-system
etcd_pod="$(kubectl -n "$ns" get pods -l component=etcd --field-selector=status.phase=Running -o jsonpath='{.items[0].metadata.name}')"
node="$(kubectl -n "$ns" get pod "$etcd_pod" -o jsonpath='{.spec.nodeName}')"
etcd_image="$(kubectl -n "$ns" get pod "$etcd_pod" -o jsonpath='{.spec.containers[0].image}')"
tool_image="${TUIST_SNAPSHOT_TOOL_IMAGE:-$(kubectl -n "$ns" get daemonset cilium -o jsonpath='{.spec.template.spec.containers[0].image}')}"
pod="etcd-snapshot-$(date -u +%Y%m%d%H%M%S)"
pki=/etc/kubernetes/pki/etcd
live=(etcdctl --endpoints=https://127.0.0.1:2379 --cacert="$pki/ca.crt" --cert="$pki/healthcheck-client.crt" --key="$pki/healthcheck-client.key")
# etcd takes unix URLs only as host:port, a socket file of that name in its
# working directory (/backup in the restored container, so also for exec).
restored=(etcdctl --endpoints=unix://localhost:12379)

cleanup() { kubectl -n "$ns" delete pod "$pod" --ignore-not-found --wait=false >/dev/null || true; }
trap cleanup EXIT

echo "Snapshot of $etcd_pod on $node ($etcd_image); Pod $ns/$pod"
kubectl create -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $pod
  namespace: $ns
  labels:
    app.kubernetes.io/name: etcd-snapshot
spec:
  nodeName: $node
  hostNetwork: true
  restartPolicy: Never
  # Deleted on exit; this only bounds a run whose terminal went away.
  activeDeadlineSeconds: 3600
  automountServiceAccountToken: false
  enableServiceLinks: false
  tolerations:
    - operator: Exists
  securityContext:
    runAsUser: 0
  initContainers:
    - name: save
      image: $etcd_image
      command: [etcdctl, --endpoints=https://127.0.0.1:2379, --cacert=$pki/ca.crt, --cert=$pki/healthcheck-client.crt, --key=$pki/healthcheck-client.key, snapshot, save, /backup/snapshot.db]
      volumeMounts: [{name: certs, mountPath: $pki, readOnly: true}, {name: backup, mountPath: /backup}]
    - name: restore
      image: $etcd_image
      command: [etcdutl, snapshot, restore, /backup/snapshot.db, --data-dir=/backup/restored, --name=verify, --initial-cluster=verify=unix://localhost:12380, --initial-advertise-peer-urls=unix://localhost:12380]
      volumeMounts: [{name: backup, mountPath: /backup}]
  containers:
    - name: restored
      image: $etcd_image
      workingDir: /backup
      command: [etcd, --data-dir=/backup/restored, --name=verify, --listen-client-urls=unix://localhost:12379, --advertise-client-urls=unix://localhost:12379, --listen-peer-urls=unix://localhost:12380, --initial-advertise-peer-urls=unix://localhost:12380, --initial-cluster=verify=unix://localhost:12380]
      readinessProbe:
        exec: {command: [etcdctl, --endpoints=unix://localhost:12379, endpoint, health]}
        periodSeconds: 2
      volumeMounts: [{name: backup, mountPath: /backup}]
    - name: hold
      image: $tool_image
      command: [sleep, "3600"]
      volumeMounts: [{name: backup, mountPath: /backup, readOnly: true}]
  volumes:
    - {name: certs, hostPath: {path: $pki, type: Directory}}
    - {name: backup, emptyDir: {}}
EOF

# Ready once restore passed and the restored etcd answers; Failed if a step
# exited non-zero (restore refuses a snapshot whose integrity hash is wrong).
for _ in $(seq 300); do
  state="$(kubectl -n "$ns" get pod "$pod" -o jsonpath='{.status.phase} {.status.conditions[?(@.type=="Ready")].status}')"
  [[ "$state" == "Running True" || "$state" == Failed* ]] && break
  sleep 2
done
if [[ "$state" != "Running True" ]]; then
  echo "the snapshot Pod is not Ready ($state); its containers:" >&2
  kubectl -n "$ns" get pod "$pod" -o jsonpath='{range .status.initContainerStatuses[*]}{.name}: {.state}{"\n"}{end}{range .status.containerStatuses[*]}{.name}: {.state}{"\n"}{end}' >&2
  for c in save restore restored; do kubectl -n "$ns" logs "$pod" -c "$c" --tail=5 >&2 2>/dev/null || true; done
  exit 1
fi

status="$(kubectl -n "$ns" exec "$pod" -c restored -- etcdutl snapshot status /backup/snapshot.db -w json)"
rev="$(jq -r .revision <<<"$status")"
echo "Snapshot: revision $rev, $(jq -r .totalKey <<<"$status") keys, $(jq -r .totalSize <<<"$status") bytes"

# Every key, value and revision at the snapshot's revision. Read the live
# member first: the API server compacts every five minutes, and a read at a
# compacted revision fails, which fails the run.
sha256() { if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi | cut -d' ' -f1; }
digest() { jq -c '[.kvs // [] | .[] | [.key, .value, .create_revision, .mod_revision, .version]]' | sha256; }
if ! live_digest="$(kubectl -n "$ns" exec "$etcd_pod" -- "${live[@]}" get "" --from-key --rev="$rev" -w json | digest)"; then
  echo "FAIL: could not read the live member at revision $rev (compacted already?); run again" >&2
  exit 1
fi
restored_digest="$(kubectl -n "$ns" exec "$pod" -c restored -- "${restored[@]}" get "" --from-key --rev="$rev" -w json | digest)"
echo "Contents at revision $rev: live $live_digest, restored $restored_digest"
if [[ "$live_digest" != "$restored_digest" ]]; then
  echo "FAIL: the restored snapshot differs from the live member at revision $rev" >&2
  exit 1
fi
kubectl -n "$ns" exec "$pod" -c restored -- "${restored[@]}" get /registry/ --prefix --keys-only -w json |
  jq -r '[.kvs // [] | .[] | .key | @base64d | split("/")[2]] | group_by(.) | map("\(.[0]) \(length)") | "Restored keys by resource: \(join(", "))"'

remote_sha="$(kubectl -n "$ns" exec "$pod" -c hold -- sha256sum /backup/snapshot.db | cut -d' ' -f1)"
(umask 077 && kubectl -n "$ns" exec "$pod" -c hold -- cat /backup/snapshot.db >"$out")
local_sha="$(sha256 "$out")"
if [[ "$local_sha" != "$remote_sha" ]]; then
  echo "FAIL: the copy's sha256 $local_sha differs from the Pod's $remote_sha; deleting it" >&2
  rm -f "$out"
  exit 1
fi
echo "OK: $out (sha256 $local_sha), revision $rev, restored and identical to the live member."
echo "It holds every Secret in the clear (or encrypted with a key 1Password holds). Store it as README.md \"Backing up etcd\" says, then delete $out."
