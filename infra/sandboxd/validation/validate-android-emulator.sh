#!/usr/bin/env bash
# Proves cloud Android emulators on one staging sandboxd node: a sandbox
# booted with the KVM guest kernel (infra/sandbox-kvm-kernel) gets /dev/kvm,
# boots x86_64 emulators, and an agent's device actions work over adb. Then
# it pauses and resumes the sandbox with the emulators running, which
# Firecracker does not support for nested guests, and reports what survived.
#
# A Job on the daemon's node installs template android-kvm/<tag>: the default
# template image's rootfs, initrd and tools drive with the KVM kernel in place
# of its own. The Job then drives the daemon's admin API, as
# validate-account-image.sh does, and removes the sandbox and the template
# afterwards unless KEEP_TEMPLATE=1.
#
#   infra/sandboxd/validation/validate-android-emulator.sh <kubectl-context> \
#     <vmlinux> <template-image@sha256:...> [emulators] [namespace] [admin-url]
#
# <vmlinux> is build.sh's output; it and android-emulator-guest.sh are
# streamed into the waiting Pod over exec stdin.
#
# The run on 2026-12-14 used INSTALL_ONLY=1 ROOTFS_SIZE=14G instead, then the
# server: `tuist sandbox create --template android-kvm --vcpus 4 --memory-gb 8
# --workspace-gb 2` (staging's host /data floor refused larger ceilings),
# `tuist sandbox cp` of android-emulator-guest.sh and `sudo bash` of its steps
# through `tuist sandbox exec`. The server pauses an idle sandbox about 30 s
# after its last command, which is the pause the emulators have to survive.
set -euo pipefail

CONTEXT="${1:?kubectl context}"
KERNEL="${2:?vmlinux from infra/sandbox-kvm-kernel/build.sh}"
TEMPLATE_IMAGE="${3:?template image to take the rootfs from, pinned by digest}"
EMULATORS="${4:-3}"
NAMESPACE="${5:-tuist-sandboxes}"
ADMIN_URL="${6:-http://tuist-tuist-sandboxd-admin.${NAMESPACE}.svc.cluster.local:9471}"
VCPUS="${VCPUS:-8}"
MEMORY_MB="${MEMORY_MB:-16384}"
KEEP_TEMPLATE="${KEEP_TEMPLATE:-0}"
here="$(cd "$(dirname "$0")" && pwd)"

[[ "$TEMPLATE_IMAGE" == *@sha256:* ]] || { echo "template image must be pinned by digest" >&2; exit 2; }
[ -s "$KERNEL" ] || { echo "no kernel at $KERNEL" >&2; exit 2; }
NAME=android-kvm
ROOTFS_SIZE="${ROOTFS_SIZE:-20G}"
WORKSPACE_GB="${WORKSPACE_GB:-40}"
TAG="kvm-$(sha256sum "$KERNEL" | cut -c1-12)-${ROOTFS_SIZE,,}"
JOB="android-emulator-validate-$(date +%s)"
k() { kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"; }

NODE="$(k get pods -l app.kubernetes.io/component=sandboxd -o jsonpath='{.items[0].spec.nodeName}')"
[ -n "$NODE" ] || { echo "no sandboxd Pod in $NAMESPACE" >&2; exit 1; }
echo "validating $NAME/$TAG on $NODE with $EMULATORS emulators in $VCPUS vCPU / $MEMORY_MB MiB"

# A VM's memory is charged to the daemon Pod's vmm container, whose limit the
# server grows only for the sandboxes it places (Capacity.grow/3) and shrinks
# back every minute. A VM created through the admin API gets no growth: on
# 2026-12-14 a 16 GiB guest OOM-killed a 1 GiB vmm container within seconds
# of its first apt-get, restarting the daemon. Refuse unless the carve-out
# already holds the guest, such as while a server-placed sandbox of at least
# this shape runs idle on the node.
#
# INSTALL_ONLY=1 installs the template and keeps it, so the server can place
# sandboxes of it (`tuist sandbox create --template android-kvm`) and run the
# guest steps through `tuist sandbox exec`, with the memory reserved properly.
INSTALL_ONLY="${INSTALL_ONLY:-0}"
[ "$INSTALL_ONLY" = 1 ] && KEEP_TEMPLATE=1
POD="$(k get pods -l app.kubernetes.io/component=sandboxd --field-selector "spec.nodeName=$NODE" -o jsonpath='{.items[0].metadata.name}')"
limit="$(k get pod "$POD" -o jsonpath='{.status.containerStatuses[?(@.name=="vmm")].resources.limits.memory}')"
limit_mib=$(( $(numfmt --from=auto "$limit") / 1048576 ))
if [ "$INSTALL_ONLY" != 1 ] && [ "$limit_mib" -lt $(( MEMORY_MB + 1024 )) ]; then
  echo "$POD's vmm container is limited to $limit_mib MiB; a $MEMORY_MB MiB guest needs $(( MEMORY_MB + 1024 )) MiB" >&2
  exit 1
fi

k apply -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 5400
  ttlSecondsAfterFinished: 86400
  template:
    metadata:
      labels:
        tuist.dev/sandboxd-admin-client: "true"
    spec:
      restartPolicy: Never
      nodeSelector:
        kubernetes.io/hostname: ${NODE}
      tolerations:
        - key: tuist.dev/runner-tier
          operator: Exists
          effect: NoSchedule
      volumes:
        - name: work
          emptyDir: {}
        - name: host
          hostPath:
            path: /data/sandboxes
      initContainers:
        - name: payload
          image: alpine:3.22
          command: ["/bin/sh", "-ec"]
          args:
            - |
              # The script streams payload.tar in over exec once this container runs.
              for i in \$(seq 1 300); do [ -s /work/payload.tar ] && break; sleep 2; done
              mkdir -p /work/t /work/p
              tar -xf /work/payload.tar -C /work/p && rm /work/payload.tar
              (cd /work/p && sha256sum -c vmlinux.sha256)
          volumeMounts:
            - { name: work, mountPath: /work }
        - name: files
          image: ${TEMPLATE_IMAGE}
          command: ["/bin/sh", "-ec"]
          args:
            - |
              for f in vmlinux.config initrd tools.ext4 rootfs.ext4 metadata.json; do cp --sparse=always /template/\$f /work/t/; done
              cp /work/p/vmlinux /work/t/vmlinux
          volumeMounts:
            - { name: work, mountPath: /work }
        - name: install
          image: ${TEMPLATE_IMAGE}
          env:
            - { name: TEMPLATE_NAME, value: "${NAME}" }
            - { name: TEMPLATE_TAG, value: "${TAG}" }
            - { name: ROOTFS_SIZE, value: "${ROOTFS_SIZE}" }
          volumeMounts:
            - { name: work, mountPath: /template, subPath: t }
            - { name: host, mountPath: /host }
      containers:
        - name: validate
          image: alpine:3.22
          env:
            - { name: ADMIN_URL, value: "${ADMIN_URL}" }
            - { name: NAME, value: "${NAME}" }
            - { name: TAG, value: "${TAG}" }
            - { name: KEEP_TEMPLATE, value: "${KEEP_TEMPLATE}" }
            - { name: EMULATORS, value: "${EMULATORS}" }
            - { name: VCPUS, value: "${VCPUS}" }
            - { name: MEMORY_MB, value: "${MEMORY_MB}" }
          volumeMounts:
            - { name: host, mountPath: /host }
            - { name: work, mountPath: /work }
          command: ["/bin/sh", "-ec"]
          args:
            - |
              if [ "${INSTALL_ONLY}" = 1 ]; then cat "/host/templates/\$NAME/\$TAG/metadata.json"; echo "INSTALLED \$NAME/\$TAG"; exit 0; fi
              apk add --no-cache curl jq >/dev/null
              api() { curl -sS -m 1800 -H 'content-type: application/json' "\$@"; }
              id=""
              cleanup() {
                [ -z "\$id" ] || api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/delete" >/dev/null || true
                [ "\$KEEP_TEMPLATE" = 1 ] || rm -rf "/host/templates/\$NAME"
              }
              trap cleanup EXIT
              # step <args...>: runs one android-emulator-guest.sh step as root in the guest.
              step() {
                body=\$(jq -cn --rawfile s /work/p/guest.sh --arg a "\$*" '{cmd:["/bin/bash","-c",(\$s + "\n"),"guest"] + (\$a|split(" ")),timeout_ms:1500000}')
                out=\$(api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/exec" -d "\$body")
                echo "== \$* (\$(echo "\$out" | jq -r '.duration_ms // "?"') ms)"; echo "\$out" | jq -r '.stdout // empty, .stderr // empty' | tail -40
                [ "\$(echo "\$out" | jq -r .exit_code)" = 0 ] || { echo "FAIL \$*: \$(echo "\$out" | jq -c '{exit_code,error}')"; return 1; }
              }
              echo "== build template snapshot"
              api -fX POST "\$ADMIN_URL/v1/templates/\$NAME/\$TAG/build" -d "{\"vcpus\":\$VCPUS,\"memory_mb\":\$MEMORY_MB}" | jq -c .
              echo "== create"
              res=\$(api -X POST "\$ADMIN_URL/v1/sandboxes" -d "\$(jq -cn --arg n "\$NAME" --arg g "\$TAG" --argjson c "\$VCPUS" --argjson m "\$MEMORY_MB" '{template:\$n,template_tag:\$g,vcpus:\$c,memory_mb:\$m,workspace_gb:${WORKSPACE_GB},hostname:"android-kvm"}')")
              echo "\$res" | jq -c .
              id=\$(echo "\$res" | jq -r '.id // empty'); [ -n "\$id" ] || exit 1
              step kvm
              step setup
              n=0
              while [ "\$n" -lt "\$EMULATORS" ]; do step boot "\$n" || break; n=\$((n + 1)); done
              step drive 0 || true
              step measure || true
              echo "== pause with \$n emulators booted"; api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/pause" | jq -c .
              echo "== resume"; api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/resume" | jq -c .
              step alive || true
              echo "== cold start after the pause"
              step boot 3 && step drive 3 || true
              echo "DONE \$NAME/\$TAG"
YAML

echo "streaming the kernel and guest script to the Pod"
payload="$(mktemp -d)"
trap 'rm -rf "$payload"' EXIT
cp "$KERNEL" "$payload/vmlinux"
(cd "$payload" && sha256sum vmlinux > vmlinux.sha256)
cp "$here/android-emulator-guest.sh" "$payload/guest.sh"
for _ in $(seq 1 120); do
  POD="$(k get pods -l job-name="$JOB" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [ -n "$POD" ] && tar -C "$payload" -cf - vmlinux vmlinux.sha256 guest.sh \
    | k exec -i "$POD" -c payload -- sh -c 'cat > /work/payload.tmp && mv /work/payload.tmp /work/payload.tar' 2>/dev/null; then
    break
  fi
  sleep 5
done
echo "waiting for Job/$JOB; follow it with: kubectl --context $CONTEXT -n $NAMESPACE logs -f job/$JOB -c validate"
for _ in $(seq 1 540); do
  state="$(k get job "$JOB" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{" "}{end}' 2>/dev/null || true)"
  case "$state" in *Complete*|*Failed*) break ;; esac
  sleep 10
done
for c in payload files install validate; do
  echo "----- $c"
  k logs "job/$JOB" -c "$c" 2>&1 || true
done
echo "job: ${state:-unknown}"
[[ "$state" == *Complete* ]]
