# CAPI infrastructure provider for Scaleway Apple Silicon Mac minis.
#
# Owns lifecycle: order/release Mac minis from Scaleway, SSH-bootstrap
# each into a real cluster Node by installing `tart-kubelet`. The image also
# carries the rack boot server (cmd/rack-boot) and the signed iPXE it serves,
# which the tuist chart runs on a rack's edge nodes, and the rack node agent
# (cmd/rack-node, always linux/amd64), which the operator runs on a rack Linux
# host over SSH and the chart runs on each rack node. Several
# darwin/arm64 artifacts ride the linux operator image:
#   - the manager itself (linux/<arch>),
#   - the tart-kubelet binary the operator uploads to each Mac mini at
#     provision and on every drift-detected rolling update,
#   - the tuist-log-shipper binary, which tails the host's logs and
#     pushes them to the in-cluster Alloy receiver over the tailnet,
#   - the upstream `tart.app` tarballs pinned via TART_RELEASES below
#     (the asset GitHub publishes on each Tart release), which the
#     operator extracts onto each Mac mini under
#     /usr/local/lib/tart/<version>.
#   - a noble (Ubuntu 24.04) rebuild of Ubuntu 26.04's OpenSSH, which the
#     operator installs on an OVH or Vultr host whose Machine is annotated
#     tuist.dev/openssh=backport (controllers/linux/host_openssh.go).
# One image, one URL pin in the chart, no separate release artifact.

# Tart releases the image carries, as <version>:<sha256 of tart.tar.gz>.
# Every one of them can be installed in place on an existing Mac mini
# (beside the version its running VMs use) by the host-config drift loop.
# TART_DEFAULT_VERSION is what a fleet runs unless the chart sets
# macosFleet.tart.version; a Machine annotated tuist.dev/tart-version runs
# that release instead. Keep the version the fleet runs today in the list
# until no environment selects it, so rolling back is a values change.
# Before adding a release, read its changelog against the "Tart versions"
# section of infra/tart-kubelet/AGENTS.md. A <version>-tuist.<n> release is
# upstream Tart with the patches in infra/tart-build, published as the
# tart@<version> release of tuist/tuist; only a Machine annotated
# tuist.dev/tart-version runs it until a fleet selects it.
ARG TART_RELEASES="2.32.1:8554ab4f7fc12afe52f9b7e3093a935673cbac737a83973d2db7a0683c814529 2.41.1:e680a734febccfce7d4e910c1f7f13fc3b00f19a181c945e2d746de3214c32c2 2.41.1-tuist.1:a4dfa7046bcd46419470e16e1c6a8fef6f302ac6740fefc819f0fa4dacdf8cec 2.41.1-tuist.3:c292635ba4e1d3d20c93675d65f555e2e4285cd464cf68b43e49664bad93eab7 2.41.1-tuist.5:cc5edc738311a330df1ee3a041546b71daf9489fee4e307d63fa85e5c31afa3c"
ARG TART_DEFAULT_VERSION=2.32.1

# Tailscale upstream tags to cross-build from. The tailscale-builder
# stages below clone github.com/tailscale/tailscale at these tags and
# produce darwin/arm64 `tailscale` + `tailscaled` binaries. Pinning
# here makes the tailnet client reproducible across operator
# deploys; bumping is a deliberate Dockerfile change, same
# convention as TART_VERSION.
#
# TAILSCALE_VERSION is the default a fleet runs
# (/opt/tailscale/tailscale-darwin-arm64.tar.gz). TAILSCALE_NEXT_VERSION
# is carried beside it, and reaches a host only once the chart sets
# macosFleet.tailscale.version or a Machine is annotated
# tuist.dev/tailscale-version. Both live under
# /opt/tailscale/releases/<version>/, so a rollback never needs an image
# build. See "Host Tailscale upgrades" in AGENTS.md.
#
# Each _COMMIT is the commit its tag points to, checked after the clone
# because a tag can be moved upstream. Bump it with the version:
#   git ls-remote https://github.com/tailscale/tailscale 'v<version>^{}'
ARG TAILSCALE_VERSION=1.96.5
ARG TAILSCALE_COMMIT=88200dbb4515f7396384b8f1c9e0a80566d18834
ARG TAILSCALE_NEXT_VERSION=1.106.4
ARG TAILSCALE_NEXT_COMMIT=495fc46e0376ace00c2c941cafd9d43a7be01e73

# node_exporter version, pulled as a pre-built darwin/arm64 binary
# from upstream's GitHub release. Prometheus publishes per-OS/arch
# tarballs for every release; we skip the cross-compile dance
# (which needs Apple SDK headers for IOKit/Mach CGo bindings used
# by the diskstats/meminfo/powersupplyclass collectors) and pull
# the upstream-built artifact directly. Same convention as
# TART_VERSION and TAILSCALE_VERSION: deliberate bump via the
# Dockerfile.
ARG NODE_EXPORTER_VERSION=1.8.2
# SHA-256 of that release's darwin-arm64 tarball, from its sha256sums.txt.
# Bump it together with NODE_EXPORTER_VERSION.
ARG NODE_EXPORTER_DARWIN_ARM64_SHA256=1b50711d389116d0b6d414240e06fbedfc6bbec6a710fef16771c113a1f7e83c

# OpenSSH for OVH and Vultr hosts: Ubuntu 26.04's own source package, rebuilt
# for 24.04 (noble) unchanged except for its version, so config paths,
# systemd units and socket activation stay Ubuntu's. Its sshd offers
# mlkem768x25519-sha256, the post-quantum key exchange the operator's Go
# SSH client offers (noble's OpenSSH 9.6 has only sntrup761, which Go lacks).
# Pinned by the sha256 of each source file (taken from the signed .dsc).
# Bump with Ubuntu 26.04's security updates (resolute-security), and keep
# the ~24.04.1tuist<n> suffix: it marks a host as switched, and noble's own
# versions sort below it.
ARG OPENSSH_NOBLE_SOURCE=1:10.2p1-2ubuntu3.8
ARG OPENSSH_NOBLE_REBUILD=~24.04.1tuist1
ARG OPENSSH_NOBLE_SOURCE_SHA256S="5f83862e65677da1dcb509642feb14a55da88544283949a70d46eb1e2aef2d3d:openssh_10.2p1-2ubuntu3.8.dsc ccc42c0419937959263fa1dbd16dafc18c56b984c03562d2937ce56a60f798b2:openssh_10.2p1.orig.tar.gz 1ba81d3dc8061d6b128847030be6ce420230f81e74a9d7ababf7516a97073f51:openssh_10.2p1-2ubuntu3.8.debian.tar.xz"

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS manager-builder

# The operator's go.mod has `replace ../macos-host-bootstrap`, so both
# modules land under /src for the build to resolve. We do not COPY
# go.work — workspace mode would expect every module the workspace
# declares (including tart-kubelet) to be present, and only bringing
# two of three into manager-builder would fail.
WORKDIR /src
COPY infra/cluster-api-provider-tuist/go.mod \
     infra/cluster-api-provider-tuist/go.sum ./cluster-api-provider-tuist/
COPY infra/macos-host-bootstrap/go.mod \
     infra/macos-host-bootstrap/go.sum ./macos-host-bootstrap/
WORKDIR /src/cluster-api-provider-tuist
RUN go mod download

COPY infra/macos-host-bootstrap /src/macos-host-bootstrap
COPY infra/cluster-api-provider-tuist /src/cluster-api-provider-tuist

ARG TARGETOS
ARG TARGETARCH
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    export GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 && \
    go build -ldflags="-s -w" -o /out/manager ./cmd/manager && \
    go build -ldflags="-s -w" -o /out/rack-boot ./cmd/rack-boot && \
    GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o /out/rack-node-linux-amd64 ./cmd/rack-node


FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS sandbox-tools-builder
WORKDIR /src/sandbox-image
COPY infra/sandbox-image ./
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o /out/sbx-macos ./cmd/sbx-macos && \
    CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o /out/sbx-worker ./cmd/sbx-worker && \
    CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o /out/sbx-executor ./cmd/sbx-executor && \
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o /out/linux/sbx-macos ./cmd/sbx-macos && \
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o /out/linux/sbx-worker ./cmd/sbx-worker

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS kubelet-builder

WORKDIR /src/tart-kubelet
COPY infra/runner-cache /src/runner-cache
COPY infra/sandboxd /src/sandboxd
COPY infra/tart-kubelet/go.mod infra/tart-kubelet/go.sum ./
RUN go mod download

COPY infra/tart-kubelet ./
COPY --from=sandbox-tools-builder /out/ ./internal/macosandbox/bundle/

# Always darwin/arm64 — these binaries run on Mac minis, not on the
# operator host. CGO off keeps the binary statically linked so it has
# no Homebrew dependencies on the target.
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" \
    -o /out/tart-kubelet-darwin-arm64 ./cmd/tart-kubelet


FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS log-shipper-builder

WORKDIR /src
COPY infra/macos-log-shipper ./

# Same shape as the tart-kubelet stage: darwin/arm64 because it runs on the
# Mac mini, CGO off so the binary is statically linked and has no Homebrew
# dependency on the target. It is stdlib-only, so there is nothing to
# `go mod download`.
#
# Why a purpose-built ~6MB binary instead of Grafana Alloy or Promtail: the
# operator uploads every host binary over SSH on each drift roll, so an Alloy
# install (two orders of magnitude larger) would dominate the roll for a
# feature that needs "tail a file, POST it". Promtail is the right size but
# upstream has ended its life.
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" \
    -o /out/tuist-log-shipper-darwin-arm64 ./cmd/tuist-log-shipper


FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS host-sensors-builder

WORKDIR /src
COPY infra/macos-host-sensors ./

# CGO off like every other host binary here: the sensor frameworks are called
# through purego, which is what lets this cross-build from Linux at all.
# node_exporter's own Apple silicon collector needs cgo and the Apple SDK,
# which is why the fleet takes that one as an upstream release instead.
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" \
    -o /out/tuist-host-sensors-darwin-arm64 ./cmd/tuist-host-sensors


FROM --platform=$BUILDPLATFORM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS tart-fetcher

# Pin Tart at image build time. The asset URL pattern is stable:
# https://github.com/openai/tart/releases/download/<version>/tart.tar.gz
# The tarball contains `tart.app/` at top level — we ship it as-is and
# the macOS-host-bootstrap step extracts it to /usr/local/lib/tart/<version>
# on the Mac mini. We don't unpack here because the tarball already
# matches the wire format the bootstrap step pipes into `tar -xzf -`
# over SSH. Each lands at /out/<version>/tart.tar.gz, the layout the
# manager's --tart-releases-dir reads.
ARG TART_RELEASES
ARG TART_DEFAULT_VERSION
RUN apk add --no-cache curl
WORKDIR /out
RUN set -eu; \
    for release in ${TART_RELEASES}; do \
      version="${release%%:*}"; sha="${release#*:}"; \
      mkdir -p "${version}"; \
      url="https://github.com/openai/tart/releases/download/${version}/tart.tar.gz"; \
      case "${version}" in *-tuist.*) \
        url="https://github.com/tuist/tuist/releases/download/tart@${version}/tart.tar.gz";; \
      esac; \
      curl -fsSL -o "${version}/tart.tar.gz" "${url}"; \
      echo "${sha}  ${version}/tart.tar.gz" | sha256sum -c -; \
    done; \
    test -s "${TART_DEFAULT_VERSION}/tart.tar.gz"


FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS tailscale-builder

# Tailscale's open-source `tailscaled` variant — what Tailscale's own
# docs designate as the headless-server path on macOS (see
# https://github.com/tailscale/tailscale/wiki/Tailscaled-on-macOS).
# We build the two upstream Go binaries (tailscale, tailscaled) for
# darwin/arm64 from a pinned source tag and ship them as a tarball.
# The bootstrap step extracts to /usr/local/bin and calls
# `tailscaled install-system-daemon`, which writes its own launchd
# plist — the canonical install path for unattended Mac mini servers.
#
# Why not the .pkg installer at pkgs.tailscale.com: that ships the
# GUI Tailscale.app, and its postinstall script runs GUI lifecycle
# work (osascript hooks, etc) that fails on headless hosts when the
# previously-running daemon holds open the binaries being replaced.
# This variant has no GUI app, no postinstall scripts — just the
# daemon, the CLI, and a launchd plist.
#
# CGO_ENABLED=0: tailscaled's darwin backend uses
# golang.org/x/sys/unix for utun device allocation, no Apple SDK
# headers needed.
ARG TAILSCALE_VERSION
ARG TAILSCALE_COMMIT
RUN apk add --no-cache git
WORKDIR /src
RUN git clone --depth 1 --branch "v${TAILSCALE_VERSION}" \
    https://github.com/tailscale/tailscale . \
    && test "$(git rev-parse HEAD)" = "${TAILSCALE_COMMIT}"
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tailscale ./cmd/tailscale && \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tailscaled ./cmd/tailscaled
# The tarball's hash is part of every host's config hash, so its bytes must
# depend only on the source and the toolchain: a rebuild that changed them
# would restart tailscaled on every host. Hence the commit's date on both
# files, and no name or time in the gzip header.
RUN set -eu; \
    touch -d "@$(git log -1 --format=%ct)" /out/tailscale /out/tailscaled; \
    cd /out; \
    tar cf tailscale-darwin-arm64.tar tailscale tailscaled; \
    gzip -n tailscale-darwin-arm64.tar


# The same build at TAILSCALE_NEXT_VERSION, on the Go its go.mod
# requires (1.106 needs at least Go 1.27.4; the golang images refuse to fetch
# another toolchain).
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine3.24@sha256:73ccbb50bd7aee45389a12248d61e76f144a841429551fd6208201b535b09868 AS tailscale-next-builder
ARG TAILSCALE_NEXT_VERSION
ARG TAILSCALE_NEXT_COMMIT
RUN apk add --no-cache git
WORKDIR /src
RUN git clone --depth 1 --branch "v${TAILSCALE_NEXT_VERSION}" \
    https://github.com/tailscale/tailscale . \
    && test "$(git rev-parse HEAD)" = "${TAILSCALE_NEXT_COMMIT}"
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tailscale ./cmd/tailscale && \
    GOOS=darwin GOARCH=arm64 CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tailscaled ./cmd/tailscaled
RUN set -eu; \
    touch -d "@$(git log -1 --format=%ct)" /out/tailscale /out/tailscaled; \
    cd /out; \
    tar cf tailscale-darwin-arm64.tar tailscale tailscaled; \
    gzip -n tailscale-darwin-arm64.tar


FROM --platform=$BUILDPLATFORM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS node-exporter-fetcher

# Upstream's pre-built darwin/arm64 binary. Prometheus publishes
# per-OS/arch tarballs (`node_exporter-<v>.darwin-arm64.tar.gz`)
# for every release — pulls the binary built on their own CI with
# the Apple SDK in scope, so we get the full collector set
# (diskstats, meminfo, powersupplyclass) that a CGO_ENABLED=0
# cross-compile from Linux can't produce.
#
# Tarball layout: `node_exporter-<v>.darwin-arm64/node_exporter`.
# We strip the version-dir on extraction so the binary lands at
# /out/node_exporter-darwin-arm64 regardless of which version is
# pinned.
ARG NODE_EXPORTER_VERSION
ARG NODE_EXPORTER_DARWIN_ARM64_SHA256
RUN apk add --no-cache curl tar
WORKDIR /out
RUN set -eu; \
    curl -fsSL -o /tmp/node_exporter.tar.gz \
      "https://github.com/prometheus/node_exporter/releases/download/v${NODE_EXPORTER_VERSION}/node_exporter-${NODE_EXPORTER_VERSION}.darwin-arm64.tar.gz"; \
    echo "${NODE_EXPORTER_DARWIN_ARM64_SHA256}  /tmp/node_exporter.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/node_exporter.tar.gz --strip-components=1 "node_exporter-${NODE_EXPORTER_VERSION}.darwin-arm64/node_exporter"; \
    rm /tmp/node_exporter.tar.gz; \
    mv node_exporter node_exporter-darwin-arm64


# Always linux/amd64, like the hosts it is for. Build profiles drop the GNOME
# askpass, the installer udebs and the test suite; the three packages a host
# runs (openssh-client, openssh-server, openssh-sftp-server) are built as in
# the archive.
FROM --platform=linux/amd64 ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391 AS openssh-noble-builder
ARG OPENSSH_NOBLE_SOURCE
ARG OPENSSH_NOBLE_REBUILD
ARG OPENSSH_NOBLE_SOURCE_SHA256S
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      build-essential ca-certificates curl dpkg-dev debhelper dh-exec dh-runit libaudit-dev libedit-dev \
      libfido2-dev libkrb5-dev libpam0g-dev libselinux1-dev libssl-dev libwrap0-dev \
      pkgconf systemd-dev zlib1g-dev
WORKDIR /build
# Launchpad keeps every published version but goes down at times; the
# archive pool serves the same files until a version is superseded for a
# while. The pins check either source. Both answered 502/503 for minutes at
# once on 2026-12-09, failing every build and its retry, so the download
# alternates between them for up to four rounds.
RUN set -eu; \
    for pin in ${OPENSSH_NOBLE_SOURCE_SHA256S}; do \
      sha="${pin%%:*}"; file="${pin#*:}"; \
      for round in 1 2 3 4; do \
        curl -fsSL --max-time 60 -o "${file}" "https://launchpad.net/ubuntu/+archive/primary/+sourcefiles/openssh/${OPENSSH_NOBLE_SOURCE}/${file}" \
          || curl -fsSL --max-time 60 -o "${file}" "http://archive.ubuntu.com/ubuntu/pool/main/o/openssh/${file}" \
          && break; \
        [ "${round}" -lt 4 ] || exit 1; \
        sleep 20; \
      done; \
      echo "${sha}  ${file}" | sha256sum -c -; \
    done; \
    dpkg-source --no-check -x openssh_*.dsc src; \
    cd src; \
    version="${OPENSSH_NOBLE_SOURCE}${OPENSSH_NOBLE_REBUILD}"; \
    date="$(dpkg-parsechangelog -S Date)"; \
    { printf 'openssh (%s) noble; urgency=medium\n\n' "${version}"; \
      printf '  * Rebuild of Ubuntu 26.04 openssh %s for 24.04 (noble), for\n' "${OPENSSH_NOBLE_SOURCE}"; \
      printf '    mlkem768x25519-sha256. No source changes.\n\n'; \
      printf ' -- Tuist <infra@tuist.dev>  %s\n\n' "${date}"; \
      cat debian/changelog; } > debian/changelog.new; \
    mv debian/changelog.new debian/changelog; \
    DEB_BUILD_OPTIONS="nocheck parallel=$(nproc)" dpkg-buildpackage -us -uc -b \
      -Ppkg.openssh.nognome,noudeb,nocheck; \
    mkdir /out; \
    for p in openssh-client openssh-server openssh-sftp-server; do \
      cp "/build/${p}_${version#*:}_amd64.deb" /out/; \
    done; \
    echo "${version}" > /out/VERSION; \
    test "$(dpkg-deb -f /out/openssh-server_*.deb Version)" = "${version}"


FROM --platform=$BUILDPLATFORM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f AS netboot-fetcher

# iPXE on the firmware's network driver (snponly), which then fetches
# everything else over HTTP, in the iPXE project's Secure Boot build: the
# firmware's PXE loads snponly-shim.efi, a shim signed by Microsoft's UEFI CA,
# and it loads snponly.efi, signed by the iPXE project's CA, which it trusts.
# The rack boot server (cmd/rack-boot) serves both over TFTP.
ARG IPXE_VERSION=2.0.0
ARG IPXE_SHA256=01a526d4cc791fc30362259c609d6c506cc64a7bdff51b9a5eb788354e17eee1
RUN apk add --no-cache curl \
 && curl -fsSL -o /tmp/ipxeboot.tar.gz "https://github.com/ipxe/ipxe/releases/download/v${IPXE_VERSION}/ipxeboot.tar.gz" \
 && echo "${IPXE_SHA256}  /tmp/ipxeboot.tar.gz" | sha256sum -c - \
 && mkdir -p /tmp/ipxe /out \
 && tar -xzf /tmp/ipxeboot.tar.gz -C /tmp/ipxe \
 && cp -L /tmp/ipxe/ipxeboot/x86_64-sb/snponly-shim.efi /tmp/ipxe/ipxeboot/x86_64-sb/snponly.efi /out/ \
 && test -s /out/snponly-shim.efi && test -s /out/snponly.efi


FROM gcr.io/distroless/static-debian13:nonroot@sha256:516757106de35205efb70b91ba03f6f1298424a0678c603255cf2852a7000087

COPY --from=manager-builder /out/manager /usr/local/bin/manager
COPY --from=manager-builder /out/rack-boot /usr/local/bin/rack-boot
COPY --from=manager-builder /out/rack-node-linux-amd64 /opt/rack-node/rack-node-linux-amd64
COPY --from=netboot-fetcher /out/ /opt/rack-netboot/
COPY --from=kubelet-builder /out/tart-kubelet-darwin-arm64 /opt/tart-kubelet/tart-kubelet-darwin-arm64
COPY --from=tart-fetcher /out/ /opt/tart/
ARG TAILSCALE_VERSION
ARG TAILSCALE_NEXT_VERSION
COPY --from=tailscale-builder /out/tailscale-darwin-arm64.tar.gz /opt/tailscale/tailscale-darwin-arm64.tar.gz
COPY --from=tailscale-builder /out/tailscale-darwin-arm64.tar.gz /opt/tailscale/releases/${TAILSCALE_VERSION}/tailscale-darwin-arm64.tar.gz
COPY --from=tailscale-next-builder /out/tailscale-darwin-arm64.tar.gz /opt/tailscale/releases/${TAILSCALE_NEXT_VERSION}/tailscale-darwin-arm64.tar.gz
COPY --from=node-exporter-fetcher /out/node_exporter-darwin-arm64 /opt/node-exporter/node_exporter-darwin-arm64
COPY --from=log-shipper-builder /out/tuist-log-shipper-darwin-arm64 /opt/log-shipper/tuist-log-shipper-darwin-arm64
COPY --from=host-sensors-builder /out/tuist-host-sensors-darwin-arm64 /opt/host-sensors/tuist-host-sensors-darwin-arm64
COPY --from=openssh-noble-builder /out/ /opt/openssh-noble/

# The release a fleet runs unless the chart sets CAPI_TART_VERSION.
ARG TART_DEFAULT_VERSION
ENV CAPI_TART_VERSION=${TART_DEFAULT_VERSION}

USER nonroot:nonroot

ENTRYPOINT ["/usr/local/bin/manager"]
