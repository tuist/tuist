# syntax=docker/dockerfile:1.7@sha256:a57df69d0ea827fb7266491f2813635de6f17269be881f696fbfdf2d83dda33e

# Firecracker guest template for sandboxd (infra/sandboxd/AGENTS.md).
#
# The image's only job is to carry a kernel and an ext4 rootfs onto a node:
# the rootfs is Ubuntu 24.04 with a coding-agent toolchain and four
# guest binaries (sbx-init as PID 1, sbx-agent on vsock, sbx-worker for
# Managed Agents work items, sbx-executor for REAPI actions). There is no systemd.
#
# Stages:
#   builder  compiles the guest binaries (native arch, cross-compiled to amd64)
#   guest    the filesystem the guest boots, assembled with apt
#   tuist-cli  fetches the Tuist CLI pinned in tuist-cli.env
#   tools    the read-only tools drive and the initramfs that mounts it
#   kernel   fetches the guest kernel
#   rootfs   turns the guest stage into rootfs.ext4 by running the image
#   imagebuild  sbx-imagebuild, which does the same without running the image
#   final    a small image whose entrypoint installs /template onto the node

ARG KERNEL_URL=https://s3.amazonaws.com/spec.ccfc.min/firecracker-ci/v1.15/x86_64/vmlinux-6.1.155
# SHA-256 of the file at KERNEL_URL, which the build always checks: a build that
# passes another KERNEL_URL passes its KERNEL_SHA256 too.
ARG KERNEL_SHA256=e20e46d0c36c55c0d1014eb20576171b3f3d922260d9f792017aeff53af3d4f2
ARG NODE_MAJOR=22
# Each SHA-256 below is of the file its version downloads, so a version bump
# has to carry it: ant's .deb and mise's linux-x64.tar.gz (both in the release's
# checksums), amp-linux-x64 (the version's linux-x64-amp.sha256) and the npm
# registry's agent-browser tarball.
ARG ANT_VERSION=1.30.0
ARG ANT_SHA256=63870b802e32c0f25f960e47843d37bbeed2d46e70f5332258785cf872f4ce84
ARG MISE_VERSION=2026.12.15
ARG MISE_SHA256=9dc994017cf6af3c8f73cd9ab06539bc76282561259d6b34af4577e36a08eaec
ARG AMP_VERSION=0.0.1793104576-gc52692
ARG AMP_SHA256=fdc30a88aeca5aad920ee32af6e87c9875e5e055497911183ed0265f49a53fa0
ARG AGENT_BROWSER_VERSION=0.38.1
ARG AGENT_BROWSER_SHA256=89a7df4761ff335e4dd5367e4cf04cecb9ba4e2cc130a0220f798d188414dc6c
# agent-browser's Chrome for Testing: Google's stable version and the SHA-256 of
# its linux64 zip, which Google does not publish.
# .github/workflows/update-sandbox-chrome.yml opens a pull request for each new
# stable version; merge it promptly, since it carries Chrome's security fixes.
ARG CHROME_VERSION=159.0.8154.112
ARG CHROME_SHA256=6b10f4a9d82f26bff4c2ad4884f3ff955245de7cd8c9ec0745eee485fdd2f4eb
# Amp Desktop's compositor and streamer (labwc, waymote) as Amp's x64 orb image
# ships them in /opt/amp-wayland. That image builds the directory in its own
# layer, so the template fetches only that blob (about 6 MB), pinned by its
# digest, rather than the 1.8 GB image. To update, read the newest
# amp-orb:latest amd64 manifest and take the layer whose history line is
# `COPY /opt/amp-wayland /opt/amp-wayland`. Its only GPL component is labwc
# 0.9.8 (GPL-2.0, source at https://github.com/labwc/labwc/tree/0.9.8); the
# rest is MIT: wlroots, wayland, libdrm, pixman, libdisplay-info, libliftoff
# and waymote (https://github.com/rockorager/waymote). Update this note with
# the digest.
ARG AMP_WAYLAND_LAYER=sha256:b58c683ff7705c1c59a29d579ff837ed87093da83c33c3a6b7f19fda29e888ff
# Keep with claudeCodeVersion and its checksums in cmd/sbx-worker/claude_code.go:
# sbx-worker uses this copy only when it is that exact build.
ARG CLAUDE_CODE_VERSION=2.1.311
ARG CLAUDE_CODE_SHA256=86dc1fcc69498159eaf15f446613e847010f9036bfbbdffd4c49350be8489ada
# Struo, which thread agents build and test with first; SHA-256 of
# struo-<version>-x86_64-unknown-linux-gnu.tar.gz from the release's .sha256.
ARG STRUO_VERSION=1.0.0
ARG STRUO_SHA256=e6677aa4e086ea3d1c0b70fc06341f4c978c06fd0b2d0aee586aff46be048a33
ARG VERSION=dev
# Ubuntu archive for every apt stage. archive.ubuntu.com and
# security.ubuntu.com served the runner pool at under 1 MB/s for hours, which
# pushed the template build past its timeout; this mirror served it at about
# 74 MB/s. Plain HTTP because the base image has no CA bundle yet; apt
# verifies the archive signatures either way.
ARG UBUNTU_MIRROR=http://mirrors.edge.kernel.org/ubuntu
# What the template boots: the `guest` stage below (the default template), or
# any linux/amd64 OCI image reference, pinned by digest, such as the Linux
# runner image. Either way the `agents` stage adds the sandbox guest contract
# and `rootfs` turns the result into rootfs.ext4. TEMPLATE_NAME is recorded
# in metadata.json.
ARG GUEST_IMAGE=guest
ARG TEMPLATE_NAME=default
# Where the final stage takes rootfs.ext4 and metadata.json from: the
# `rootfs` stage (`rootfs-template`), or `imagebuild-template`, a build
# context holding sbx-imagebuild's output (scripts/imagebuild.sh), which
# sandbox-image.yml publishes.
ARG TEMPLATE_SOURCE=rootfs-template

FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS elixir-toolchain
ARG UBUNTU_MIRROR
RUN sed -i -E "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#${UBUNTU_MIRROR}/#" /etc/apt/sources.list.d/ubuntu.sources
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl unzip libssl3t64 libncurses6 libtinfo6 \
    && rm -rf /var/lib/apt/lists/*
ARG ERLANG_VERSION=29.2
ARG ERLANG_SHA256=ae41f072f9a07336cdd921c8f53eb81c12ae8fc6d9140dd6c17703f2b51ca30b
ARG ELIXIR_VERSION=1.20.5
ARG ELIXIR_SHA256=f424d6f0bb710a1d4898f2645d8ad6cab3f5eab8d71848c0dda2579d3a8e8a06
ARG HEX_VERSION=2.7.0
ARG HEX_SHA256=f248381ceb4bef12c990b223a7f998113b1997cb58d29b9883b7d03a0b990f9e
ARG REBAR_VERSION=3.28.0
ARG REBAR_SHA256=4a8bdd1fc845742833988db73012b232a3e9fd048011189ae9e0cecf70bdb7a2
ENV PATH=/opt/elixir/bin:/opt/erlang/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    MIX_HOME=/opt/mix
# Compile Hex and Rebar with this OTP; their old prebuilt BEAMs cannot load on 29.
RUN set -eu; \
    curl -fsSL --retry 3 "https://builds.hex.pm/builds/otp/amd64/ubuntu-24.04/OTP-${ERLANG_VERSION}.tar.gz" -o /tmp/otp.tar.gz; \
    echo "${ERLANG_SHA256}  /tmp/otp.tar.gz" | sha256sum -c -; \
    mkdir -p /opt/erlang /opt/elixir /opt/mix; \
    tar -xzf /tmp/otp.tar.gz --strip-components=1 -C /opt/erlang; \
    /opt/erlang/Install -minimal /opt/erlang; \
    curl -fsSL --retry 3 "https://builds.hex.pm/builds/elixir/v${ELIXIR_VERSION}-otp-${ERLANG_VERSION%%.*}.zip" -o /tmp/elixir.zip; \
    echo "${ELIXIR_SHA256}  /tmp/elixir.zip" | sha256sum -c -; \
    unzip -q /tmp/elixir.zip -d /opt/elixir; \
    curl -fsSL --retry 3 "https://codeload.github.com/hexpm/hex/tar.gz/refs/tags/v${HEX_VERSION}" -o /tmp/hex.tar.gz; \
    echo "${HEX_SHA256}  /tmp/hex.tar.gz" | sha256sum -c -; \
    mkdir /tmp/hex; tar -xzf /tmp/hex.tar.gz --strip-components=1 -C /tmp/hex; \
    (cd /tmp/hex && MIX_ENV=prod mix archive.build -o /tmp/hex.ez); \
    mix archive.install /tmp/hex.ez --force; \
    curl -fsSL --retry 3 "https://codeload.github.com/erlang/rebar3/tar.gz/refs/tags/${REBAR_VERSION}" -o /tmp/rebar.tar.gz; \
    echo "${REBAR_SHA256}  /tmp/rebar.tar.gz" | sha256sum -c -; \
    mkdir /tmp/rebar; tar -xzf /tmp/rebar.tar.gz --strip-components=1 -C /tmp/rebar; \
    (cd /tmp/rebar && ./bootstrap); \
    install -m 0755 /tmp/rebar/rebar3 /opt/mix/rebar3; \
    elixir --version; HEX_OFFLINE=true mix hex.info; /opt/mix/rebar3 version; \
    rm -rf /tmp/otp.tar.gz /tmp/elixir.zip /tmp/hex.ez /tmp/hex.tar.gz /tmp/hex /tmp/rebar.tar.gz /tmp/rebar

FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS builder
# sbx-worker's checkout tests build and export real repositories, and its
# session setup tests run scripts with the guest's /bin/bash.
RUN apk add --no-cache git bash
WORKDIR /src
COPY go.mod go.sum ./
RUN --mount=type=cache,target=/go/pkg/mod go mod download
COPY cmd ./cmd
COPY internal ./internal
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    go vet ./... && \
    # sbx-macos is the bridge of Tart guests on rack Macs, not of this image.
    # Its fencing tests need an init that reaps orphans, which a build step
    # lacks; the provider image workflow runs them on macOS.
    go test $(go list ./... | grep -v /cmd/sbx-macos)
ARG VERSION
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
    go build -trimpath -ldflags="-s -w -X main.version=${VERSION}" -o /out/ ./cmd/...

# The Tuist CLI, a static musl binary, pinned in tuist-cli.env rather than here
# so a bump leaves the rootfs source alone; the tools drive carries it.
FROM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab AS tuist-cli
RUN apk add --no-cache curl
COPY tuist-cli.env /tmp/tuist-cli.env
RUN set -eu; . /tmp/tuist-cli.env; mkdir -p /out; \
    curl -fsSL --retry 3 -o /tmp/tuist.tar.gz \
        "https://github.com/tuist/tuist/releases/download/${TUIST_VERSION}/tuist-linux-x86_64.tar.gz"; \
    echo "${TUIST_SHA256}  /tmp/tuist.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/tuist.tar.gz -C /out tuist; \
    chmod 0755 /out/tuist; rm /tmp/tuist.tar.gz; \
    test "$(/out/tuist version)" = "${TUIST_VERSION}"

# The read-only tools drive (tools.ext4, labelled sbx-tools) carrying the
# guest binaries at their guest paths, and the initramfs whose /init,
# sbx-boot, binds them over the rootfs (internal/toolsdrive). sandboxd attaches
# both with TOOLS_DRIVE; the rootfs keeps its own copies until every daemon
# boots this way. bsdtar reads the initramfs back as a check of its format.
# sandboxd may attach the drive as virtio-pmem (TOOLS_PMEM), which sbx-boot
# mounts with DAX: that needs page-sized blocks, which -b sets whatever
# mke2fs.conf says for small file systems, and a size Firecracker maps
# without padding (a multiple of 2 MiB).
FROM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab AS tools
RUN apk add --no-cache e2fsprogs libarchive-tools
COPY --from=builder /out/sbx-boot /out/sbx-initrd /out/sbx-init /out/sbx-agent /out/sbx-worker /out/sbx-executor /tmp/bin/
COPY scripts/template-prepare.sh /tmp/bin/sbx-template-prepare
COPY --from=tuist-cli /out/tuist /tmp/bin/tuist
RUN set -eu; \
    mkdir -p /tools/sbin /tools/usr/local/bin /out; \
    install -m 0755 /tmp/bin/sbx-init /tools/sbin/sbx-init; \
    for bin in sbx-agent sbx-worker sbx-executor sbx-template-prepare tuist; do \
        install -m 0755 "/tmp/bin/$bin" "/tools/usr/local/bin/$bin"; \
    done; \
    used_mib="$(du -sm /tools | cut -f1)"; \
    size_mib="$((used_mib + used_mib / 4 + 16))"; \
    truncate -s "$(((size_mib + 1) / 2 * 2))M" /out/tools.ext4; \
    mkfs.ext4 -q -F -b 4096 -L sbx-tools -O ^has_journal -E root_owner=0:0 -d /tools /out/tools.ext4; \
    /tmp/bin/sbx-initrd -init /tmp/bin/sbx-boot -out /out/initrd; \
    bsdtar -tvf /out/initrd; \
    bsdtar -tvf /out/initrd | grep -Eq '^-rwxr-xr-x .* init$'; \
    bsdtar -tvf /out/initrd | grep -Eq '^crw------- .* dev/console$'; \
    bsdtar -tvf /out/initrd | grep -Eq ' sbx-boot-pmem$'; \
    ls -l /out

FROM --platform=$BUILDPLATFORM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab AS amp-wayland
RUN apk add --no-cache curl jq tar
ARG AMP_WAYLAND_LAYER
RUN set -eu; \
    registry=us-central1-docker.pkg.dev; repository=amp-prod-0/amp-orb/amp-orb; \
    token=$(curl -fsS --retry 3 "https://$registry/v2/token?scope=repository:$repository:pull&service=$registry" | jq -r .token); \
    curl -fsSL --retry 3 -H "Authorization: Bearer $token" -o /tmp/layer.tgz \
        "https://$registry/v2/$repository/blobs/${AMP_WAYLAND_LAYER}"; \
    echo "${AMP_WAYLAND_LAYER#sha256:}  /tmp/layer.tgz" | sha256sum -c -; \
    mkdir /out && tar -xzf /tmp/layer.tgz -C /out opt/amp-wayland; \
    test -x /out/opt/amp-wayland/bin/labwc; \
    test -x /out/opt/amp-wayland/bin/waymote-gateway; \
    test -x /out/opt/amp-wayland/libexec/waymote-streamd

# Same Ubuntu digest as infra/linux-runner-image's default base, so sandbox
# guests and Linux CI jobs share system libraries and native build caches.
# Renovate bumps both together (see renovate.json).
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS guest
ENV DEBIAN_FRONTEND=noninteractive
ARG UBUNTU_MIRROR
RUN sed -i -E "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#${UBUNTU_MIRROR}/#" /etc/apt/sources.list.d/ubuntu.sources
RUN apt-get update && apt-get install -y --no-install-recommends \
        bash coreutils ca-certificates curl wget git git-lfs openssh-client gnupg sudo tzdata locales \
        iproute2 iputils-ping dnsutils procps psmisc less vim-tiny nano jq ripgrep fd-find unzip zip tar \
        xz-utils zstd bzip2 build-essential clang libclang-dev pkg-config cmake python3 python3-pip python3-venv \
        e2fsprogs util-linux lsof strace htop tmux rsync sqlite3 libssl-dev zlib1g-dev libncurses6 libtinfo6 \
        ffmpeg imagemagick \
    && rm -rf /var/lib/apt/lists/*

# No-network actions resolve these root-owned tools through the image binding.
COPY --from=elixir-toolchain /opt/erlang /opt/erlang
COPY --from=elixir-toolchain /opt/elixir /opt/elixir
COPY --from=elixir-toolchain /opt/mix /opt/mix

# Amp Desktop: the packages Amp's custom-image contract lists next to
# /opt/amp-wayland, plus the libraries its labwc links (about 40 MiB). Nothing
# starts at boot: Amp starts the session when the Desktop tab or the agent asks,
# so the template snapshot and an orb that never opens Desktop are unchanged.
# Amp installs Google Chrome on the session's first start.
RUN apt-get update && apt-get install -y --no-install-recommends \
        dbus-x11 fonts-dejavu-core foot gsettings-desktop-schemas libglib2.0-bin \
        libegl1 libgles2 libgtk-3-0t64 libinput10 liblcms2-2 libseat1 libxcb-composite0 \
        libxcb-ewmh2 libxcb-icccm4 libxcb-render0 libxcb-res0 libxcb-xfixes0 libxkbcommon0 \
        libxml2 libnss3-tools pulseaudio swaybg wlr-randr xsettingsd xwayland \
    && rm -rf /var/lib/apt/lists/*
COPY --from=amp-wayland /out/opt/amp-wayland /opt/amp-wayland
RUN export LD_LIBRARY_PATH=/opt/amp-wayland/lib/x86_64-linux-gnu:/opt/amp-wayland/lib \
    && ! ldd /opt/amp-wayland/bin/labwc /opt/amp-wayland/libexec/waymote-streamd | grep "not found" \
    && /opt/amp-wayland/bin/labwc --version

# Node.js from nodesource and the GitHub CLI from its own repo; both signed.
# The keys are committed (apt-keys/, as https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key
# and https://cli.github.com/packages/githubcli-archive-keyring.gpg served them)
# rather than fetched: a fetched key vouches for whatever its host serves with it.
ARG NODE_MAJOR
COPY apt-keys/ /tmp/apt-keys/
RUN install -d -m 0755 /etc/apt/keyrings \
    && gpg --dearmor -o /etc/apt/keyrings/nodesource.gpg < /tmp/apt-keys/nodesource.asc \
    && echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" > /etc/apt/sources.list.d/nodesource.list \
    && install -m 0644 /tmp/apt-keys/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli-archive-keyring.gpg \
    && echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" > /etc/apt/sources.list.d/github-cli.list \
    && apt-get update && apt-get install -y --no-install-recommends nodejs gh \
    && rm -rf /var/lib/apt/lists/* /tmp/apt-keys

# The Anthropic CLI is the fallback worker when sbx-worker cannot be used.
ARG ANT_VERSION
ARG ANT_SHA256
RUN curl -fsSL --retry 3 -o /tmp/ant.deb \
        "https://github.com/anthropics/anthropic-cli/releases/download/v${ANT_VERSION}/ant_${ANT_VERSION}_linux_amd64.deb" \
    && echo "${ANT_SHA256}  /tmp/ant.deb" | sha256sum -c - \
    && apt-get update && apt-get install -y --no-install-recommends /tmp/ant.deb \
    && ln -s /usr/ant /usr/local/bin/ant \
    && rm -f /tmp/ant.deb && rm -rf /var/lib/apt/lists/*

# mise for per-project toolchains: shims in scripts, full activation in
# interactive shells. From mise's CDN, then GitHub, like .github/actions/mise.
ARG MISE_VERSION
ARG MISE_SHA256
RUN mise="mise-v${MISE_VERSION}-linux-x64.tar.gz" \
    && { curl -fsSL --retry 3 -o /tmp/mise.tar.gz "https://mise.jdx.dev/v${MISE_VERSION}/${mise}" \
        || curl -fsSL --retry 3 -o /tmp/mise.tar.gz "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/${mise}"; } \
    && echo "${MISE_SHA256}  /tmp/mise.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/mise.tar.gz --no-same-owner --strip-components=2 -C /usr/local/bin mise/bin/mise \
    && rm /tmp/mise.tar.gz \
    && cat > /etc/profile.d/mise.sh <<'EOF'
if [ -x /usr/local/bin/mise ]; then
    case "$-" in
        *i*) eval "$(/usr/local/bin/mise activate bash)" ;;
        *) eval "$(/usr/local/bin/mise activate bash --shims)" ;;
    esac
fi
EOF

# Amp's custom-image contract requires a glibc Linux binary and a `user`
# account with passwordless sudo. The CLI is pinned by version and hash.
# `user` takes UID/GID 1000 from the base image's `ubuntu` account so it owns
# what Linux runner jobs (`runner`, UID 1000) write to caches and checkouts,
# and one custom image's ownership holds on both.
ARG AMP_VERSION
ARG AMP_SHA256
RUN curl -fsSL --retry 3 "https://static.ampcode.com/cli/${AMP_VERSION}/amp-linux-x64" -o /usr/local/bin/amp \
    && echo "${AMP_SHA256}  /usr/local/bin/amp" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/amp \
    && userdel --remove ubuntu \
    && groupadd --gid 1000 user && useradd --uid 1000 --create-home --gid user --shell /bin/bash user \
    && echo 'user ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/amp-user \
    && chmod 0440 /etc/sudoers.d/amp-user \
    && visudo -cf /etc/sudoers.d/amp-user
COPY --chmod=0755 orb-bootstrap.sh /usr/local/bin/sbx-orb-bootstrap

# Claude Code's self-hosted runner, which sbx-worker runs as `user` for Claude
# Code cloud sessions.
ARG CLAUDE_CODE_VERSION
ARG CLAUDE_CODE_SHA256
RUN curl -fsSL --retry 3 "https://downloads.claude.ai/claude-code-releases/${CLAUDE_CODE_VERSION}/linux-x64/claude" -o /usr/local/bin/claude \
    && echo "${CLAUDE_CODE_SHA256}  /usr/local/bin/claude" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/claude

# Amp's own orb image ships agent-browser the same way: a global npm install,
# then Chrome for Testing and its system libraries, with the browser in
# /home/user/.agent-browser where the CLI looks for it. This does what
# `agent-browser install --with-deps` does as `user`, which would take whichever
# Chrome is stable that day, unchecked: the packages are the ones it installs on
# Ubuntu 24.04 (cli/src/install.rs, apt_dependency_specs), so compare them when
# bumping AGENT_BROWSER_VERSION. The CLI itself has no npm dependencies.
ARG AGENT_BROWSER_VERSION
ARG AGENT_BROWSER_SHA256
RUN curl -fsSL --retry 3 -o /tmp/agent-browser.tgz \
        "https://registry.npmjs.org/agent-browser/-/agent-browser-${AGENT_BROWSER_VERSION}.tgz" \
    && echo "${AGENT_BROWSER_SHA256}  /tmp/agent-browser.tgz" | sha256sum -c - \
    && npm install -g /tmp/agent-browser.tgz && rm /tmp/agent-browser.tgz \
    && test "$(agent-browser --version)" = "agent-browser ${AGENT_BROWSER_VERSION}" \
    && apt-get update && apt-get install -y --no-remove \
        libxcb-shm0 libx11-xcb1 libx11-6 libxcb1 libxext6 libxrandr2 libxcomposite1 libxcursor1 \
        libxdamage1 libxfixes3 libxi6 libgtk-3-0t64 libpangocairo-1.0-0 libpango-1.0-0 libatk1.0-0t64 \
        libcairo-gobject2 libcairo2 libgdk-pixbuf-2.0-0 libxrender1 libasound2t64 libfreetype6 \
        libfontconfig1 libdbus-1-3 libnss3 libnss3-tools libnspr4 libatk-bridge2.0-0t64 libdrm2 \
        libxkbcommon0 libatspi2.0-0t64 libcups2t64 libxshmfence1 libgbm1 \
        fonts-noto-color-emoji fonts-noto-cjk fonts-freefont-ttf \
    && apt-get clean && rm -rf /var/lib/apt/lists/* /root/.npm
ARG CHROME_VERSION
ARG CHROME_SHA256
RUN curl -fsSL --retry 3 -o /tmp/chrome.zip \
        "https://storage.googleapis.com/chrome-for-testing-public/${CHROME_VERSION}/linux64/chrome-linux64.zip" \
    && echo "${CHROME_SHA256}  /tmp/chrome.zip" | sha256sum -c - \
    && runuser -u user -- env HOME=/home/user sh -euc 'cd /home/user && mkdir -p .agent-browser/browsers \
        && unzip -q /tmp/chrome.zip -d .agent-browser/browsers \
        && mv .agent-browser/browsers/chrome-linux64 ".agent-browser/browsers/chrome-$1" \
        && ".agent-browser/browsers/chrome-$1/chrome" --version | grep -F " $1"' sh "${CHROME_VERSION}" \
    && rm /tmp/chrome.zip

# Agents read the project's Tuist data with no setup: the Tuist CLI, which signs
# in with the sandbox's own identity, and a skill for when to use it. Amp also
# loads skills from ~/.claude/skills. No MCP server is preinstalled: users and
# projects that want Tuist's MCP add it themselves. The tools drive binds its
# own copy over this one; the rootfs keeps it for nodes without the drive.
COPY --from=tuist-cli --chown=root:root --chmod=0755 /out/tuist /usr/local/bin/tuist
# Struo for builds and tests (`Tuist.Threads.Agent`). It reports a build's
# progress to the file `STRUO_PROGRESS` names, which every sandbox command sets
# (`Tuist.Sandboxes.Commands`). Its binary links libasound for `--sound`.
ARG STRUO_VERSION
ARG STRUO_SHA256
RUN apt-get update && apt-get install -y --no-install-recommends libasound2t64 \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL --retry 3 -o /tmp/struo.tar.gz \
        "https://github.com/tuist/struo/releases/download/${STRUO_VERSION}/struo-${STRUO_VERSION}-x86_64-unknown-linux-gnu.tar.gz" \
    && echo "${STRUO_SHA256}  /tmp/struo.tar.gz" | sha256sum -c - \
    && tar -xzf /tmp/struo.tar.gz -C /usr/local/bin struo \
    && chown root:root /usr/local/bin/struo && chmod 0755 /usr/local/bin/struo && rm /tmp/struo.tar.gz \
    && test "$(struo --version)" = "struo ${STRUO_VERSION}"
COPY agent-home/skills/ /home/user/.claude/skills/
RUN chown -R user:user /home/user/.claude

RUN locale-gen en_US.UTF-8 && update-locale LANG=C.UTF-8 \
    && git lfs install --system --skip-repo \
    && usermod -s /bin/bash root \
    && cat >> /root/.bashrc <<'EOF'

# sandboxd: interactive shells start in the workspace.
case "$-" in *i*) cd /workspace 2>/dev/null ;; esac
EOF
# The `android` template's guest (GUEST_IMAGE=android): the default guest plus
# an Android SDK under /opt/android with one x86_64 system image, for the
# cloud Android emulators `Tuist.Sandboxes.Devices` drives. It boots the KVM
# kernel (infra/sandbox-kvm-kernel), which sandbox-image.yml passes as
# KERNEL_URL. Each package is a pinned zip checked by SHA-256 rather than an
# sdkmanager install, which always takes the channel's newest revision; the
# emulator is the one the staging proof ran (37.3.10, 2026-12-14). The system
# image is Google APIs API 34 x86_64 rather than AOSP's: it carries Google's
# ARM translation (`libndk_translation`, abilist `x86_64,arm64-v8a`), so APKs
# that ship only arm64 native libraries install and run. Google publishes its
# SHA-1 (e0f6c9a0…); the SHA-256 is of the same zip. The emulator zip carries
# no package.xml, which avdmanager needs to see it installed, so one is
# written from its revision.
FROM guest AS android
ARG ANDROID_CMDLINE_TOOLS=commandlinetools-linux-17093898_latest.zip
ARG ANDROID_CMDLINE_TOOLS_SHA256=c71a5ad028f8cd0ed744b0876beb0007f93d082a7ba3e215685bb2b6420da9d3
ARG ANDROID_PLATFORM_TOOLS=platform-tools_r37.0.3-linux.zip
ARG ANDROID_PLATFORM_TOOLS_SHA256=214548146cadb2ca3508143d8a1d4be4c59de5bb837253e3ede89ed74cf450d1
ARG ANDROID_EMULATOR=emulator-linux_x64-16970787.zip
ARG ANDROID_EMULATOR_SHA256=a4405349d8a9c52136ab7861e5331dc40e85574bd91cb8889a298a2ff4c52e26
ARG ANDROID_SYSTEM_IMAGE=sys-img/google_apis/x86_64-34_r14.zip
ARG ANDROID_SYSTEM_IMAGE_SHA256=783a40134baf4f3012d4464fbe1571b1612a0dbd2e7a44d14bd8328923443833
ARG ANDROID_SYSTEM_IMAGE_PATH=system-images/android-34/google_apis
ENV ANDROID_HOME=/opt/android ANDROID_SDK_ROOT=/opt/android
# Java for avdmanager and apkanalyzer; the rest are libraries the headless
# emulator still links (the proof's list).
RUN apt-get update && apt-get install -y --no-install-recommends \
        openjdk-17-jre-headless libx11-6 libxcomposite1 libxcursor1 libxi6 libxtst6 libxrandr2 libxrender1 \
        libpulse0 libnss3 libxkbcommon-x11-0 libxcb-cursor0 libasound2t64 libglu1-mesa \
    && rm -rf /var/lib/apt/lists/*
RUN set -eu; base=https://dl.google.com/android/repository; tmp="$(mktemp -d)"; \
    fetch() { curl -fsSL --retry 3 -o "$tmp/pkg.zip" "$base/$1" && echo "$2  $tmp/pkg.zip" | sha256sum -c - >/dev/null; }; \
    mkdir -p "$ANDROID_HOME/cmdline-tools" "$ANDROID_HOME/$ANDROID_SYSTEM_IMAGE_PATH"; \
    fetch "$ANDROID_CMDLINE_TOOLS" "$ANDROID_CMDLINE_TOOLS_SHA256"; \
    unzip -q "$tmp/pkg.zip" -d "$tmp" && mv "$tmp/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"; \
    fetch "$ANDROID_PLATFORM_TOOLS" "$ANDROID_PLATFORM_TOOLS_SHA256" && unzip -q "$tmp/pkg.zip" -d "$ANDROID_HOME"; \
    fetch "$ANDROID_EMULATOR" "$ANDROID_EMULATOR_SHA256" && unzip -q "$tmp/pkg.zip" -d "$ANDROID_HOME"; \
    fetch "$ANDROID_SYSTEM_IMAGE" "$ANDROID_SYSTEM_IMAGE_SHA256" && unzip -q "$tmp/pkg.zip" -d "$ANDROID_HOME/$ANDROID_SYSTEM_IMAGE_PATH"; \
    rm -rf "$tmp"; \
    revision="$(sed -n 's/^Pkg.Revision=//p' "$ANDROID_HOME/emulator/source.properties")"; \
    major="${revision%%.*}"; rest="${revision#*.}"; minor="${rest%%.*}"; micro="${rest#*.}"; \
    printf '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><ns2:repository xmlns:ns2="http://schemas.android.com/repository/android/common/02" xmlns:ns5="http://schemas.android.com/repository/android/generic/02"><localPackage path="emulator" obsolete="false"><type-details xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xsi:type="ns5:genericDetailsType"/><revision><major>%s</major><minor>%s</minor><micro>%s</micro></revision><display-name>Android Emulator</display-name></localPackage></ns2:repository>\n' \
        "$major" "$minor" "$micro" > "$ANDROID_HOME/emulator/package.xml"; \
    # The checks the device scripts rely on: an AVD on the image, apkanalyzer
    # and adb run, then the AVD goes so the template holds none.
    export ANDROID_AVD_HOME="$(mktemp -d)"; \
    echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n check \
        -k "$(printf '%s' "$ANDROID_SYSTEM_IMAGE_PATH/x86_64" | tr / ';')" -d pixel_7 >/dev/null; \
    "$ANDROID_HOME/emulator/emulator" -list-avds | grep -qx check; \
    "$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" --help >/dev/null 2>&1 || [ "$?" = 1 ]; \
    "$ANDROID_HOME/platform-tools/adb" version >/dev/null; \
    rm -rf "$ANDROID_AVD_HOME"; \
    chown -R user:user "$ANDROID_HOME"; \
    printf 'export ANDROID_HOME=/opt/android ANDROID_SDK_ROOT=/opt/android\nexport PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"\n' \
        > /etc/profile.d/android.sh
# emuview, the emulators' live view (emuview/emuview.py): hash-pinned wheels in
# its own venv, and gRPC stubs generated from the emulator's own proto, so they
# always match the emulator the template pins.
COPY --chmod=0755 emuview/emuview /usr/local/bin/emuview
COPY emuview/emuview.py emuview/requirements.txt /opt/tuist/emuview/
RUN set -eu; dir=/opt/tuist/emuview; \
    python3 -m venv "$dir/venv"; \
    "$dir/venv/bin/pip" install --no-cache-dir --require-hashes --only-binary :all: -r "$dir/requirements.txt" >/dev/null; \
    "$dir/venv/bin/python" -m grpc_tools.protoc -I "$ANDROID_HOME/emulator/lib" \
        --python_out="$dir" --grpc_python_out="$dir" emulator_controller.proto; \
    emuview check

# The sandbox guest contract, added to whichever image GUEST_IMAGE names: the
# guest binaries, and the accounts and tools sandboxd and the server rely on
# (scripts/guest-contract.sh). No package manager runs here, so the same step
# works on any linux/amd64 image; an image that lacks a required tool fails
# the build and names it.
FROM ${GUEST_IMAGE} AS agents
USER root
COPY --from=builder /out/sbx-init /sbin/sbx-init
COPY --from=builder /out/sbx-agent /usr/local/bin/sbx-agent
COPY --from=builder /out/sbx-worker /usr/local/bin/sbx-worker
COPY --from=builder /out/sbx-executor /usr/local/bin/sbx-executor
COPY --chmod=0755 scripts/template-prepare.sh /usr/local/bin/sbx-template-prepare

# Experimental per-image opt-in; account rollout still requires its feature
# flag and this image pin. The root-owned marker is present before snapshotting.
ARG EMBEDDED_EXECUTOR=0
RUN case "$EMBEDDED_EXECUTOR" in \
      0) ;; \
      1) touch /etc/tuist-embedded-executor ;; \
      *) echo "EMBEDDED_EXECUTOR must be 0 or 1" >&2; exit 1 ;; \
    esac

RUN --mount=type=bind,source=scripts/guest-contract.sh,target=/tmp/guest-contract.sh \
    sh /tmp/guest-contract.sh

FROM --platform=$BUILDPLATFORM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab AS kernel
RUN apk add --no-cache curl
ARG KERNEL_URL
ARG KERNEL_SHA256
RUN mkdir -p /out \
    && curl -fsSL --retry 3 -o /out/vmlinux "${KERNEL_URL}" \
    && curl -fsSL --retry 3 -o /out/vmlinux.config "${KERNEL_URL}.config" \
    && echo "${KERNEL_SHA256}  /out/vmlinux" | sha256sum -c -

# The rootfs stage runs natively: mkfs.ext4 -d produces the same image on any
# host, and this keeps the multi-gigabyte populate step off the emulator.
FROM --platform=$BUILDPLATFORM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS rootfs
ARG UBUNTU_MIRROR
ARG TEMPLATE_NAME
RUN sed -i -E "s#https?://(archive|security)\.ubuntu\.com/ubuntu/?#${UBUNTU_MIRROR}/#" /etc/apt/sources.list.d/ubuntu.sources
RUN apt-get update && apt-get install -y --no-install-recommends e2fsprogs \
    && rm -rf /var/lib/apt/lists/*
ARG KERNEL_URL
RUN mkdir -p /out
COPY --from=agents / /rootfs
# /etc/hostname, hosts and resolv.conf are bind mounts inside a build
# container, so their defaults are seeded here where they are plain files.
# sbx-init rewrites all three at boot.
# The filesystem is sized to its contents plus room for ext4's own metadata,
# not to what a guest gets: the image layer carries the file dense, so every
# GiB here would cost every node's image store. install-template.sh grows it
# to ROOTFS_SIZE on the node.
RUN mkdir -p /rootfs/dev /rootfs/proc /rootfs/sys /rootfs/run /rootfs/tmp /rootfs/workspace /rootfs/mnt/memory \
    && rm -f /rootfs/etc/resolv.conf \
    && echo sandbox > /rootfs/etc/hostname \
    && printf '127.0.0.1\tlocalhost\n127.0.1.1\tsandbox\n::1\tlocalhost ip6-localhost ip6-loopback\n' > /rootfs/etc/hosts \
    && used_mib="$(du -sxm /rootfs | cut -f1)" \
    && truncate -s "$((used_mib + used_mib / 4 + 1024))M" /out/rootfs.ext4 \
    && mkfs.ext4 -q -F -L rootfs -d /rootfs -E lazy_itable_init=0,lazy_journal_init=0 /out/rootfs.ext4 \
    && kernel="$(basename "${KERNEL_URL}")" && kernel="${kernel#vmlinux-}" \
    && runner_uid="$(awk -F: '$1 == "user" { print $3 }' /rootfs/etc/passwd)" \
    && runner_gid="$(awk -F: '$1 == "user" { print $4 }' /rootfs/etc/passwd)" \
    && test -n "${runner_uid}" && test -n "${runner_gid}" \
    && printf '%s' "${TEMPLATE_NAME}" | grep -Eqx '[a-z0-9]([a-z0-9-]*[a-z0-9])?' \
    && printf '{"name":"%s","kernel":"%s","built_at":"%s","runner_uid":%s,"runner_gid":%s}\n' \
        "${TEMPLATE_NAME}" "${kernel}" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${runner_uid}" "${runner_gid}" > /out/metadata.json \
    && cat /out/metadata.json && ls -la /out && du -h /out/*

# sbx-imagebuild (cmd/sbx-imagebuild, "Image builder" in AGENTS.md): turns an
# OCI image layout into rootfs.ext4 without running anything from the image.
# It carries the guest binaries it adds and an mkfs.ext4 that reads tarballs
# (e2fsprogs 1.47.1+ with libarchive, which Ubuntu 24.04's 1.47.0 lacks).
# Build with --target imagebuild; scripts/imagebuild-parity.sh compares its
# output with the rootfs stage's.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS imagebuild
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates e2fsprogs libarchive13t64 \
    && rm -rf /var/lib/apt/lists/*
COPY --from=builder /out/sbx-init /out/sbx-agent /out/sbx-worker /out/sbx-executor /out/sbx-imagebuild /opt/sbx/
COPY --chmod=0755 scripts/template-prepare.sh /opt/sbx/template-prepare.sh
ENTRYPOINT ["/opt/sbx/sbx-imagebuild", "-guest-bin", "/opt/sbx", "-template-prepare", "/opt/sbx/template-prepare.sh"]

# Build with --target execution-gateway for the stateless public REAPI service.
FROM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab AS execution-gateway
RUN apk add --no-cache ca-certificates
COPY --from=builder /out/reapi-gateway /usr/local/bin/reapi-gateway
USER 65534:65534
EXPOSE 50051
ENTRYPOINT ["/usr/local/bin/reapi-gateway"]

# GNU coreutils for cp --sparse=always and truncate (busybox's cp cannot keep
# holes, and a dense copy would cost every node the full rootfs), e2fsck and
# resize2fs to grow the rootfs to ROOTFS_SIZE.
FROM scratch AS rootfs-template
COPY --from=rootfs /out/rootfs.ext4 /out/metadata.json /

FROM ${TEMPLATE_SOURCE} AS template

FROM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab
RUN apk add --no-cache coreutils e2fsprogs e2fsprogs-extra
COPY --from=kernel /out /template
COPY --from=tools /out /template
COPY --from=template /rootfs.ext4 /metadata.json /template/
COPY install-template.sh /install-template.sh
ENTRYPOINT ["/install-template.sh"]
