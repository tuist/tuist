#!/usr/bin/env bash
# Boot-qualifies one converted account image (Tuist.Images.Builds' artifact:
# a tar.gz of rootfs.ext4 and metadata.json) on a staging sandboxd node. A Job
# on the daemon's node downloads the artifact, checks its SHA-256, installs it
# as template <name>/<tag> beside the kernel, initrd and tools drive of the
# template image the builder came from (that image's own install-template.sh),
# then drives the daemon's admin API: build the template snapshot, create a
# sandbox, check the guest contract over exec, pause, resume, check again and
# delete. The template is removed afterwards unless KEEP_TEMPLATE=1. The guest
# binaries must come from the tools drive unless EXPECT_TOOLS_DRIVE=0.
#
# INSTALL_VIA=daemon skips the Job's own download and install and sends the
# artifact to the daemon's install_template instead (POST
# /v1/templates/<name>/<tag>/install, ACCOUNT_IMAGES), which boots it with
# the node's default template's kernel, initrd and tools drive. The template
# is then img-<artifact sha256>, the only name the daemon installs it under,
# and <template-image> is only checked for its pin.
#
#   infra/sandboxd/validation/validate-account-image.sh <kubectl-context> \
#     <url-file> <artifact-sha256> <template-image@sha256:...> [namespace] [admin-url]
#
# <url-file> holds a short-lived presigned GET URL for the artifact. It is
# streamed into the waiting Pod over exec stdin, so it is never stored in a
# Kubernetes object, the command line or the Job's log.
set -euo pipefail

CONTEXT="${1:?kubectl context}"
URL_FILE="${2:?file holding a presigned GET URL for the artifact}"
SHA256="${3:?artifact sha256}"
TEMPLATE_IMAGE="${4:?template image the builder came from, pinned by digest}"
NAMESPACE="${5:-tuist-sandboxes}"
ADMIN_URL="${6:-http://tuist-tuist-sandboxd-admin.${NAMESPACE}.svc.cluster.local:9471}"
INSTALL_VIA="${INSTALL_VIA:-job}"
case "$INSTALL_VIA" in
  job) TEMPLATE_NAME="${TEMPLATE_NAME:-acct-qual}" ;;
  daemon) TEMPLATE_NAME="img-${SHA256}" ;;
  *) echo "INSTALL_VIA must be job or daemon" >&2; exit 2 ;;
esac
ROOTFS_SIZE="${ROOTFS_SIZE:-16G}"
KEEP_TEMPLATE="${KEEP_TEMPLATE:-0}"
# 1 fails unless the guest binaries are bound read-only from the tools drive
# (sandboxd's TOOLS_DRIVE); 0 accepts the rootfs's own copies.
EXPECT_TOOLS_DRIVE="${EXPECT_TOOLS_DRIVE:-1}"

[[ "$SHA256" =~ ^[0-9a-f]{64}$ ]] || { echo "artifact sha256 must be 64 lowercase hex characters" >&2; exit 2; }
[[ "$TEMPLATE_IMAGE" == *@sha256:* ]] || { echo "template image must be pinned by digest" >&2; exit 2; }
TAG="${SHA256:0:12}"
JOB="account-image-qualify-$(date +%s)"
k() { kubectl --context "$CONTEXT" -n "$NAMESPACE" "$@"; }

# The template has to land on the node whose daemon boots it.
NODE="$(k get pods -l app.kubernetes.io/component=sandboxd -o jsonpath='{.items[0].spec.nodeName}')"
[ -n "$NODE" ] || { echo "no sandboxd Pod in $NAMESPACE" >&2; exit 1; }
echo "qualifying $TEMPLATE_NAME/$TAG on $NODE"

# The URL reaches the artifact container (job) or the qualify container
# (daemon), whichever downloads or forwards it.
URL_CONTAINER=qualify
INIT_CONTAINERS=""
if [ "$INSTALL_VIA" = job ]; then
  URL_CONTAINER=artifact
  INIT_CONTAINERS="$(cat <<INIT
      initContainers:
        - name: kernel
          image: ${TEMPLATE_IMAGE}
          command: ["/bin/sh", "-ec"]
          args:
            - |
              mkdir -p /work/t
              for f in vmlinux vmlinux.config initrd tools.ext4; do cp --sparse=always /template/\$f /work/t/; done
          volumeMounts:
            - { name: work, mountPath: /work }
        - name: artifact
          image: alpine:3.22
          env:
            - { name: SHA256, value: "${SHA256}" }
          command: ["/bin/sh", "-ec"]
          args:
            - |
              apk add --no-cache curl tar >/dev/null
              # The script streams the URL in over exec once this container runs.
              for i in \$(seq 1 300); do [ -s /work/url ] && break; sleep 2; done
              curl -fsS --max-redirs 0 -o /work/artifact.tar.gz "\$(cat /work/url)"
              rm /work/url
              echo "\$SHA256  /work/artifact.tar.gz" | sha256sum -c -
              # Only the two files the builder writes, nothing else.
              names=\$(tar -tzf /work/artifact.tar.gz | sort | tr '\n' ' ')
              [ "\$names" = "metadata.json rootfs.ext4 " ] || { echo "unexpected entries: \$names"; exit 1; }
              tar -xzf /work/artifact.tar.gz -C /work/t --no-same-owner --sparse metadata.json rootfs.ext4
              rm /work/artifact.tar.gz
              cat /work/t/metadata.json; echo
          volumeMounts:
            - { name: work, mountPath: /work }
        - name: install
          image: ${TEMPLATE_IMAGE}
          env:
            - { name: TEMPLATE_NAME, value: "${TEMPLATE_NAME}" }
            - { name: TEMPLATE_TAG, value: "${TAG}" }
            - { name: ROOTFS_SIZE, value: "${ROOTFS_SIZE}" }
          volumeMounts:
            - { name: work, mountPath: /template, subPath: t }
            - { name: host, mountPath: /host }
INIT
)
"
fi

k apply -f - <<YAML
apiVersion: batch/v1
kind: Job
metadata:
  name: ${JOB}
spec:
  backoffLimit: 0
  activeDeadlineSeconds: 2400
  ttlSecondsAfterFinished: 3600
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
${INIT_CONTAINERS}      containers:
        - name: qualify
          image: alpine:3.22
          env:
            - { name: ADMIN_URL, value: "${ADMIN_URL}" }
            - { name: NAME, value: "${TEMPLATE_NAME}" }
            - { name: TAG, value: "${TAG}" }
            - { name: KEEP_TEMPLATE, value: "${KEEP_TEMPLATE}" }
            - { name: INSTALL_VIA, value: "${INSTALL_VIA}" }
            - { name: SHA256, value: "${SHA256}" }
            - { name: ROOTFS_BYTES, value: "$(numfmt --from=iec "${ROOTFS_SIZE}")" }
          volumeMounts:
            - { name: host, mountPath: /host }
            - { name: work, mountPath: /work }
          command: ["/bin/sh", "-ec"]
          args:
            - |
              apk add --no-cache curl jq >/dev/null
              api() { curl -sS -m 900 -H 'content-type: application/json' "\$@"; }
              id=""
              cleanup() {
                [ -z "\$id" ] || api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/delete" >/dev/null || true
                [ "\$KEEP_TEMPLATE" = 1 ] || rm -rf "/host/templates/\$NAME"
              }
              trap cleanup EXIT
              # exec <label> <script>: runs it as root in the guest; fails unless it exits 0.
              check() {
                out=\$(api -X POST "\$ADMIN_URL/v1/sandboxes/\$id/exec" -d "\$(jq -cn --arg s "\$2" '{cmd:["/bin/bash","-lc",\$s],timeout_ms:120000}')")
                echo "== \$1"; echo "\$out" | jq -r '.stdout, .stderr'
                [ "\$(echo "\$out" | jq -r .exit_code)" = 0 ] || { echo "FAIL \$1: \$(echo "\$out" | jq -c '{exit_code,error}')"; exit 1; }
              }
              if [ "\$INSTALL_VIA" = daemon ]; then
                for i in \$(seq 1 300); do [ -s /work/url ] && break; sleep 2; done
                echo "== install through the daemon"
                # The body travels on stdin, so the URL is in no argument list.
                jq -cn --rawfile u /work/url --arg s "\$SHA256" --argjson b "\$ROOTFS_BYTES" \
                  '{artifact:{url:(\$u|rtrimstr("\\n")),sha256:\$s},rootfs_bytes:\$b}' \
                  | api -fX POST "\$ADMIN_URL/v1/templates/\$NAME/\$TAG/install" --data-binary @- | jq -c .
                rm /work/url
                jq -c '{tag,boot_template,boot_tag,artifact_sha256,rootfs_bytes}' "/host/templates/\$NAME/\$TAG/metadata.json"
                [ "\$(jq -r .artifact_sha256 "/host/templates/\$NAME/\$TAG/metadata.json")" = "\$SHA256" ]
              fi
              # Timings are the daemon's own (build_ms, boot_ms, snapshot_ms, restore_ms).
              echo "== build template snapshot"
              api -fX POST "\$ADMIN_URL/v1/templates/\$NAME/\$TAG/build" -d '{"vcpus":2,"memory_mb":4096}' | jq -c .
              echo "== create"
              res=\$(api -X POST "\$ADMIN_URL/v1/sandboxes" -d "\$(jq -cn --arg n "\$NAME" --arg g "\$TAG" '{template:\$n,template_tag:\$g,vcpus:2,memory_mb:4096,workspace_gb:10,hostname:"acct-qual"}')")
              echo "\$res" | jq -c .
              id=\$(echo "\$res" | jq -r '.id // empty'); [ -n "\$id" ] || exit 1
              contract='set -euo pipefail
                . /etc/os-release; echo "os=\$PRETTY_NAME kernel=\$(uname -r)"
                id user; id builder
                su - user -c "sudo -n true && git --version && bash --version | head -1 && mkfs.ext4 -V 2>&1 | head -1"
                findmnt -n /workspace
                for b in /sbin/sbx-init /usr/local/bin/sbx-agent; do
                  read -r src opts < <(findmnt -n -o SOURCE,OPTIONS --target "\$b")
                  echo "\$b from \$src (\$opts)"
                  if [ "$EXPECT_TOOLS_DRIVE" = 1 ]; then
                    case "\$src" in /dev/vda*) echo "\$b comes from the rootfs, not the tools drive"; exit 1;; esac
                    case ",\$opts," in *,ro,*) ;; *) echo "\$b is not bound read-only"; exit 1;; esac
                  fi
                done
                echo marker > /workspace/marker
                curl -sS -m 10 -o /dev/null -w "github %{http_code}\n" https://api.github.com'
              check "guest contract" "\$contract"
              echo "== pause"; api -fX POST "\$ADMIN_URL/v1/sandboxes/\$id/pause" | jq -c .
              echo "== resume"; api -fX POST "\$ADMIN_URL/v1/sandboxes/\$id/resume" | jq -c .
              check "after resume" 'cat /workspace/marker; su - user -c "git --version"'
              echo "QUALIFIED \$NAME/\$TAG"
YAML

echo "handing the artifact URL to the Pod"
for _ in $(seq 1 120); do
  POD="$(k get pods -l job-name="$JOB" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  if [ -n "$POD" ] && k exec -i "$POD" -c "$URL_CONTAINER" -- sh -c 'umask 077; cat > /work/url.tmp && mv /work/url.tmp /work/url' < "$URL_FILE" 2>/dev/null; then
    break
  fi
  sleep 5
done
echo "waiting for Job/$JOB (download, install, boot)"
for _ in $(seq 1 240); do
  state="$(k get job "$JOB" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{" "}{end}' 2>/dev/null || true)"
  case "$state" in *Complete*|*Failed*) break ;; esac
  sleep 10
done
containers="qualify"
[ "$INSTALL_VIA" = job ] && containers="kernel artifact install qualify"
for c in $containers; do
  echo "----- $c"
  k logs "job/$JOB" -c "$c" 2>&1 || true
done
echo "job: ${state:-unknown}"
[[ "$state" == *Complete* ]]
