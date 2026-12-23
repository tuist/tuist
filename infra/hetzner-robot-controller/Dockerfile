# Tuist hetzner-robot-controller: a Go controller-runtime
# operator that reflects Hetzner Robot's server inventory into
# `HetznerBareMetalHost` CRs (so caph has something to claim) and
# auto-fills disk WWNs from caph's hardwareDetails (so the install
# flow doesn't stall on empty rootDeviceHints). Runs on the mgmt
# cluster as a small Deployment with leader election.

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder

WORKDIR /src
COPY infra/hetzner-robot-controller/go.mod infra/hetzner-robot-controller/go.sum ./
RUN go mod download

COPY infra/hetzner-robot-controller ./

ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/manager ./cmd/manager


FROM gcr.io/distroless/static-debian13:nonroot@sha256:516757106de35205efb70b91ba03f6f1298424a0678c603255cf2852a7000087

COPY --from=builder /out/manager /usr/local/bin/manager

USER nonroot:nonroot

ENTRYPOINT ["/usr/local/bin/manager"]
