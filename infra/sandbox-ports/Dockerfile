FROM --platform=$BUILDPLATFORM golang:1.26.10-alpine3.23 AS builder
WORKDIR /src
COPY infra/sandbox-ports/go.mod infra/sandbox-ports/go.sum ./
RUN go mod download
COPY infra/sandbox-ports/*.go ./
ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/sandbox-ports .

FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
COPY --from=builder /out/sandbox-ports /usr/local/bin/sandbox-ports
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/sandbox-ports"]
