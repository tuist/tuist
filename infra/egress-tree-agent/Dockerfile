# DaemonSet agent that enforces the per-node shared egress HTB tree for kura
# pods. See AGENTS.md for the architecture and cmd/agent for the entrypoint.
#
# alpine (not distroless): the agent shells out to `ip` and `tc` for device
# and qdisc management. Root user: it attaches tcx BPF programs and writes
# sysctls. The DaemonSet runs it privileged — see the Helm manifest's
# securityContext comment: the container runtime's read-only /proc/sys mask
# breaks the sysctl writes under a capabilities-only NET_ADMIN/BPF grant.
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder
ENV GOTOOLCHAIN=local

# clang + libbpf headers: the BPF bindings are generated here (bpf2go), not
# committed. The bytecode targets the bpf pseudo-arch, so generating on the
# build platform is correct for every TARGETARCH.
RUN apk add --no-cache clang libbpf-dev linux-headers

WORKDIR /src
COPY infra/egress-tree-agent/go.mod infra/egress-tree-agent/go.sum ./
RUN go mod download

COPY infra/egress-tree-agent ./

ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    go generate ./internal/agent && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/agent ./cmd/agent && \
    go version -m /out/agent | grep -F ": go1.26.12"

FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

RUN apk add --no-cache iproute2 iproute2-tc 'ca-certificates>=20261020-r0' \
    && update-ca-certificates

COPY --from=builder /out/agent /usr/local/bin/agent

USER 0:0
ENTRYPOINT ["/usr/local/bin/agent"]
