# Tuist runners-controller: a Go controller-runtime operator that
# reconciles RunnerPool + RunnerAssignment CRDs into Pod + per-Pod
# ServiceAccount pairs on the customer-runners namespace. Runs in
# the chart's release namespace (one Deployment + leader election);
# Pods + SAs it materializes land in tuist-runners.

FROM scratch AS certificate-trust
COPY infra/certificate-trust/pem-store.sh infra/certificate-trust/policy.json /

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder
ENV GOTOOLCHAIN=local

WORKDIR /src/runners-controller
COPY infra/runner-cache /src/runner-cache
COPY infra/runners-controller/go.mod infra/runners-controller/go.sum ./
RUN go mod download

COPY infra/runners-controller ./

ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/manager ./cmd/manager && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/cache-volumes ./cmd/cache-volumes && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/kvm-device-plugin ./cmd/kvm-device-plugin && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/kvm-nri-plugin ./cmd/kvm-nri-plugin && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/kata-vcpu-pin ./cmd/kata-vcpu-pin


# The git-lfs the checkout populator runs, pinned and verified before it is
# installed: it runs as root on trees from customer repositories.
FROM --platform=$BUILDPLATFORM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS git-lfs
ARG TARGETARCH
ARG GIT_LFS_VERSION=3.8.0
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) sum=e455e00f15d9b95661b8d53498ffb0c3367962cf1ec73c31ab7369516cd6ab8d ;; \
      arm64) sum=ac9c8efac980bb0505ead384d087e2acb6486fd8498691a2165fa174ec6118c2 ;; \
      *) echo "no pinned git-lfs for $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    # busybox wget has no retry option, and a single GitHub 5xx would fail the release.
    for attempt in 1 2 3 4 5; do \
      wget -q -O /tmp/git-lfs.tar.gz "https://github.com/git-lfs/git-lfs/releases/download/v${GIT_LFS_VERSION}/git-lfs-linux-${TARGETARCH}-v${GIT_LFS_VERSION}.tar.gz" && break; \
      [ "$attempt" -lt 5 ] || exit 1; \
      sleep $((attempt * 5)); \
    done; \
    echo "$sum  /tmp/git-lfs.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/git-lfs.tar.gz -C /tmp; \
    install -D -m 0755 "/tmp/git-lfs-${GIT_LFS_VERSION}/git-lfs" /out/git-lfs

# The storage agent needs reflink copies, loop devices and ext4 formatting, and
# git with the pinned git-lfs to build cached checkouts, and dmsetup to read the
# Kata thin pool's free space; keep those out of the
# controller's distroless runtime.
FROM debian:bookworm-slim@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c AS cache-volumes
RUN apt-get update && apt-get install -y --no-install-recommends coreutils util-linux mount e2fsprogs dmsetup ca-certificates git \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt
COPY --from=git-lfs /out/git-lfs /usr/local/bin/git-lfs
COPY --from=builder /out/cache-volumes /usr/local/bin/cache-volumes
COPY infra/runners-controller/scripts/provision-cache-filesystem.sh /usr/local/bin/provision-cache-filesystem
ENTRYPOINT ["/usr/local/bin/cache-volumes"]

FROM gcr.io/distroless/static-debian13:nonroot@sha256:516757106de35205efb70b91ba03f6f1298424a0678c603255cf2852a7000087

COPY --from=builder /out/manager /usr/local/bin/manager
# Run by the kvm-device-plugin DaemonSet as root, which kubelet's
# device-plugin directory requires; see cmd/kvm-device-plugin.
COPY --from=builder /out/kvm-device-plugin /usr/local/bin/kvm-device-plugin
# Run by the kvm-nri-plugin DaemonSet as root, which containerd's NRI socket
# requires; see cmd/kvm-nri-plugin.
COPY --from=builder /out/kvm-nri-plugin /usr/local/bin/kvm-nri-plugin
# Run by the kata-vcpu-pin DaemonSet as root with CAP_SYS_NICE, to set the
# affinity of the host's QEMU threads; see cmd/kata-vcpu-pin.
COPY --from=builder /out/kata-vcpu-pin /usr/local/bin/kata-vcpu-pin

USER nonroot:nonroot

ENTRYPOINT ["/usr/local/bin/manager"]
