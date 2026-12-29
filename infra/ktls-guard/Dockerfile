# ktls-guard: refuses setsockopt(SOL_TCP, TCP_ULP) on every Linux node
# (CVE-2026-145930). See AGENTS.md. Built from the repository root.
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder
ENV GOTOOLCHAIN=local

WORKDIR /src
COPY infra/ktls-guard/go.mod infra/ktls-guard/go.sum ./
RUN go mod download
COPY infra/ktls-guard ./

ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/ktls-guard ./cmd/ktls-guard && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/ktls-probe ./cmd/ktls-probe && \
    go version -m /out/ktls-guard | grep -F ": go1.26.12"

FROM gcr.io/distroless/static-debian13:nonroot@sha256:516757106de35205efb70b91ba03f6f1298424a0678c603255cf2852a7000087

COPY --from=builder /out/ktls-guard /out/ktls-probe /usr/local/bin/

# Root: loading and attaching a tracing program needs CAP_BPF and CAP_PERFMON.
USER 0:0
ENTRYPOINT ["/usr/local/bin/ktls-guard"]
