# Node plugin for the kura-volumes.tuist.dev CSI driver. See AGENTS.md.
#
# Ubuntu (not alpine/distroless): the driver shells out to cryptsetup,
# losetup, mount and mkfs.xfs, and noble ships the same cryptsetup and
# xfsprogs generation as the hosts, so LUKS2 headers and XFS feature flags
# written from the container match what the host tooling expects.
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder

WORKDIR /src
COPY infra/kura-volumes-csi/go.mod infra/kura-volumes-csi/go.sum ./
RUN go mod download

COPY infra/kura-volumes-csi ./

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev
ARG GO_TAGS=""
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -tags "${GO_TAGS}" -ldflags="-s -w -X main.version=${VERSION}" -o /out/kura-volumes-csi ./cmd/kura-volumes-csi

FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

# ca-certificates: the key fetch verifies the server's public TLS certificate.
# lvm2: volumes live in the node's volume group when it has one.
# thin-provisioning-tools: LVM must check thin metadata during activation.
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates cryptsetup-bin lvm2 thin-provisioning-tools xfsprogs util-linux mount \
    && rm -rf /var/lib/apt/lists/* \
    && test -s /etc/ssl/certs/ca-certificates.crt \
    && test -x /usr/sbin/thin_check \
    && /usr/sbin/thin_check --version

COPY --from=builder /out/kura-volumes-csi /usr/local/bin/kura-volumes-csi

USER 0:0
ENTRYPOINT ["/usr/local/bin/kura-volumes-csi"]
