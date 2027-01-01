# Privileged DaemonSet daemon that runs Firecracker microVM sandboxes. See
# AGENTS.md for the architecture and cmd/sandboxd for the entrypoint.
#
# alpine (not distroless): the daemon shells out to `ip` and `iptables` for
# the per-sandbox network namespaces and to `cp --reflink=always` (coreutils)
# as the FICLONE fallback. Root user: it drives the jailer, mknods device
# nodes into chroots and chowns files to per-sandbox uids. The same image
# runs the Pod's vmm container (cmd/vmm), which spawns the jailer inside the
# daemon's mount namespace with nsenter (util-linux).
ARG FIRECRACKER_VERSION=v1.16.2
ARG FIRECRACKER_SHA256=32e3cdcd4081f91fe2b024a266f57dcb3b4e5fec5033e0cb22467ad7f7820bda

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder

# go.mod replaces ../runner-cache: pkg/archive shares its sparse extent
# walker and internal/checkout calls its checkout agent API.
WORKDIR /src/sandboxd
COPY infra/runner-cache/go.mod /src/runner-cache/go.mod
COPY infra/sandboxd/go.mod infra/sandboxd/go.sum ./
RUN go mod download

COPY infra/runner-cache /src/runner-cache
COPY infra/sandboxd ./

ARG TARGETOS
ARG TARGETARCH
ARG VERSION=dev
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/sandboxd ./cmd/sandboxd \
    && GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
       go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/vmm ./cmd/vmm \
    && GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
       go build -trimpath -ldflags="-s -w" -o /out/sandbox-data-key ./cmd/sandbox-data-key \
    && GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
       go build -trimpath -ldflags="-s -w" -o /out/egress-proxy ./cmd/egress-proxy

# Build only the VMM from the pinned release source with our discard fix.
# Keep the release's toolchain and version: the patch changes no snapshot format.
# Remove this stage and its COPY once an upstream release fixes #6494.
FROM rust:1.95.0-bookworm@sha256:6258907abe69656e41cd992e0b705cdcfabcbbe3db374f92ed2d47121282d4a1 AS firecracker-patched
RUN apt-get update -qq \
    && apt-get install -y -qq --no-install-recommends \
         musl-tools cmake clang libclang-dev linux-libc-dev libseccomp-dev \
    && rm -rf /var/lib/apt/lists/* \
    && for dir in linux asm asm-generic; do \
         src=/usr/include/$dir; test -d "$src" || src=/usr/include/x86_64-linux-gnu/$dir; \
         ln -s "$src" "/usr/include/x86_64-linux-musl/$dir"; \
       done
ARG FIRECRACKER_VERSION
ARG FIRECRACKER_COMMIT=911f019ed7bbe99798729632b75f90982227c541
RUN git clone -q --depth 1 --branch "$FIRECRACKER_VERSION" \
      https://github.com/firecracker-microvm/firecracker /fc \
    && test "$(git -C /fc rev-parse HEAD)" = "$FIRECRACKER_COMMIT"
WORKDIR /fc
COPY infra/sandboxd/firecracker/*.patch /patches/
RUN git apply --verbose /patches/*.patch \
    && cargo test --locked -q --target x86_64-unknown-linux-musl -p vmm --lib \
         vstate::memory::tests:: -- --test-threads=1 \
    && find build/cargo_target/x86_64-unknown-linux-musl/debug/deps -maxdepth 1 \
         -type f -name 'vmm-*' -executable -exec install -D -m 0755 '{}' /out/vmm-tests \; \
    && cargo build --locked --release --target x86_64-unknown-linux-musl -p firecracker \
    && install -D -m 0755 build/cargo_target/x86_64-unknown-linux-musl/release/firecracker /out/firecracker \
    && /out/firecracker --version

# Firecracker release binaries. Jailer and snapshot-editor stay unmodified.
# The tarball unpacks to
# release-<version>-x86_64/{firecracker,jailer,snapshot-editor}-<version>-x86_64.
FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS firecracker
ARG FIRECRACKER_VERSION
ARG FIRECRACKER_SHA256
RUN apk add --no-cache curl \
    && curl -fsSL -o /tmp/firecracker.tgz \
         "https://github.com/firecracker-microvm/firecracker/releases/download/${FIRECRACKER_VERSION}/firecracker-${FIRECRACKER_VERSION}-x86_64.tgz" \
    && echo "${FIRECRACKER_SHA256}  /tmp/firecracker.tgz" | sha256sum -c - \
    && mkdir -p /tmp/fc && tar -xzf /tmp/firecracker.tgz -C /tmp/fc \
    && install -m 0755 "/tmp/fc/release-${FIRECRACKER_VERSION}-x86_64/firecracker-${FIRECRACKER_VERSION}-x86_64" /usr/local/bin/firecracker \
    && install -m 0755 "/tmp/fc/release-${FIRECRACKER_VERSION}-x86_64/jailer-${FIRECRACKER_VERSION}-x86_64" /usr/local/bin/jailer \
    && install -m 0755 "/tmp/fc/release-${FIRECRACKER_VERSION}-x86_64/snapshot-editor-${FIRECRACKER_VERSION}-x86_64" /usr/local/bin/snapshot-editor

# Export the stock binary only for the KVM regression test's negative control.
FROM scratch AS firecracker-stock-binary
COPY --from=firecracker /usr/local/bin/firecracker /firecracker

# KVM-only unit tests, exported for validation and never shipped in the image.
FROM scratch AS firecracker-validation-tests
COPY --from=firecracker-patched /out/vmm-tests /vmm-tests

FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

# e2fsprogs-extra carries resize2fs, which grows a template installed on
# demand (internal/template/install.go). bash, cryptsetup, xfsprogs, util-linux and findutils serve the init
# container that opens the node's encrypted /data/sandboxes
# (cmd/sandbox-data-key, scripts/provision-sandbox-filesystem.sh).
RUN apk add --no-cache iproute2 iptables e2fsprogs e2fsprogs-extra coreutils curl util-linux-misc \
    bash cryptsetup xfsprogs util-linux findutils

COPY --from=firecracker /usr/local/bin/firecracker /usr/local/bin/jailer /usr/local/bin/snapshot-editor /usr/local/bin/
COPY --from=firecracker-patched /out/firecracker /usr/local/bin/firecracker
COPY --from=builder /out/sandboxd /out/vmm /out/egress-proxy /out/sandbox-data-key /usr/local/bin/
COPY infra/sandboxd/scripts/provision-sandbox-filesystem.sh /usr/local/bin/provision-sandbox-filesystem

USER 0:0
ENTRYPOINT ["/usr/local/bin/sandboxd"]
