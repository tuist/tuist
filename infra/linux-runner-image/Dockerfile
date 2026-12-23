# syntax=docker/dockerfile:1.7@sha256:a57df69d0ea827fb7266491f2813635de6f17269be881f696fbfdf2d83dda33e

# Tuist Linux runner image — Ubuntu base (24.04 by default, 22.04 with
# `--build-arg OS_VERSION=ubuntu-22.04`) with the GitHub
# Actions runner binary and Tuist's dispatch-poll script baked in.
# Designed to run as a single-job Pod on Hetzner Cloud nodes
# managed by the runners-controller. After `./run.sh --jitconfig
# <config>` exits, the container exits and the Pod's controller
# reaps it; a replacement Pod is created on the next reconcile.
#
# This file is the Linux analog of `infra/runner-image/runner.pkr.hcl`
# (the Tart-based macOS image). The Linux side is dramatically
# simpler because we don't need a VM substrate — containers do the
# isolation, kubelet projects the SA token at a standard path, no
# launchd or tart-kubelet env-share dance.
#
# Renovate opens RUNNER_VERSION bumps via `renovate.json` config
# matching the same pattern as the macOS image; each one carries the
# new RUNNER_SHA256.

# Global scope: `FROM base-${OS_VERSION}` below only sees ARGs declared
# before the first FROM.
ARG OS_VERSION=ubuntu-24.04
# The actions/runner release the `agent` and `runner` stages install.
# renovate: datasource=custom.actions-runner-linux-x64 depName=actions/runner
ARG RUNNER_VERSION=2.337.0
ARG RUNNER_ARCH=x64
# SHA-256 of actions-runner-linux-x64-${RUNNER_VERSION}.tar.gz, from the
# release notes (GitHub also records it as the asset's digest). The archive
# is checked against it before it is unpacked. Renovate updates it with the
# version: its regex reads from RUNNER_VERSION to here, so keep them together.
ARG RUNNER_SHA256=70920811a4f8ad4328818682bca5c6469c1c942fab52448868071d0063816613

FROM --platform=$BUILDPLATFORM golang:1.26.12-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS runner-shell-agent-builder

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY cmd ./cmd
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    go test ./...

ARG TARGETOS=linux
ARG TARGETARCH=amd64
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/runner-shell-agent ./cmd/runner-shell-agent && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tuist-cache-volume ./cmd/tuist-cache-volume && \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tuist-node-shim ./cmd/tuist-node-shim

FROM --platform=$BUILDPLATFORM golang:1.26.12-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS gitlab-runner-builder
WORKDIR /src
COPY gitlab-runner/go.mod gitlab-runner/go.sum ./
RUN go mod download
COPY gitlab-runner/*.go ./
ARG TARGETOS=linux
ARG TARGETARCH=amd64
RUN --mount=type=cache,target=/root/.cache/go-build \
    --mount=type=cache,target=/go/pkg/mod \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tuist-gitlab-runner .

# Executor for runner jobs created through the Tuist API. Stdlib only.
FROM --platform=$BUILDPLATFORM golang:1.26.12-bookworm@sha256:3b99e9aac875be108f84977411858dff8155b1ee26f154a4c025139f7b3353ff AS job-runner-builder
WORKDIR /src
COPY job-runner/go.mod ./
COPY job-runner/*.go ./
ARG TARGETOS=linux
ARG TARGETARCH=amd64
RUN --mount=type=cache,target=/root/.cache/go-build \
    GOOS=${TARGETOS} GOARCH=${TARGETARCH} CGO_ENABLED=0 \
    go build -trimpath -ldflags="-s -w" -o /out/tuist-job-runner .

# Android SDK resolver. sdkmanager is a JVM tool, so it runs here in a
# JDK stage and only the resolved SDK is copied into the final image,
# which installs its own JDK from apt below.
#
# Platforms and build-tools are selected by a version FLOOR, not pinned:
# every release at or above it that Google publishes gets installed. This
# image runs customer workflows, so it cannot assume anyone's compileSdk
# — a customer on a newer platform than we happened to pin would fail at
# Gradle configuration exactly like a missing SDK. GitHub's hosted image
# takes the same approach (`platform_min_version` / `build_tools_min_version`
# in its toolset), which also means new platforms roll in on the next
# SDK-stage rebuild with no platform version bump anywhere.
#
# The cmdline-tools archive is fetched straight from Google because
# sdkmanager is what installs every other component (it cannot install
# itself), and is held at the release GitHub's hosted image pins.
# sdkmanager stamps a schema version into each installed package's
# package.xml, and current cmdline-tools writes v4 while AGP 8.7 parses
# only up to v3 — which makes every Gradle invocation warn about the
# skew. Keep it behind the AGP releases customers are likely to run.
FROM eclipse-temurin:21-jdk-jammy@sha256:22f88be5b263ffcbe2e2d70eeea13478a6010736146194f0bfb7f68d91d5bbf1 AS android-sdk

ARG ANDROID_CMDLINE_TOOLS_ARCHIVE=commandlinetools-linux-11076708_latest.zip
# SHA-256 Google lists for that archive on developer.android.com/studio.
ARG ANDROID_CMDLINE_TOOLS_SHA256=2d2d50857e4eb553af5a6dc3ad507a17adf43d115264b1afc116f95c92e5e258
ARG ANDROID_PLATFORM_MIN_VERSION=34
ARG ANDROID_BUILD_TOOLS_MIN_VERSION=34

ENV ANDROID_SDK_ROOT=/opt/android-sdk

COPY --from=certificate-trust /pem-store.sh /java-store.sh /policy.json /opt/tuist/certificate-trust/
RUN apt-get update \
    && apt-get install -y --no-install-recommends bash ca-certificates curl openssl unzip \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && bash /opt/tuist/certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt \
    && bash /opt/tuist/certificate-trust/java-store.sh filter "${JAVA_HOME}/lib/security/cacerts" \
    && bash /opt/tuist/certificate-trust/java-store.sh check "${JAVA_HOME}/lib/security/cacerts" \
    && rm -rf /var/lib/apt/lists/*

RUN mkdir -p "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && curl -fSL "https://dl.google.com/android/repository/${ANDROID_CMDLINE_TOOLS_ARCHIVE}" \
         -o /tmp/cmdline-tools.zip \
    && echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/cmdline-tools.zip" | sha256sum -c - \
    && unzip -qq /tmp/cmdline-tools.zip -d "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && rm /tmp/cmdline-tools.zip \
    # sdkmanager only resolves ANDROID_SDK_ROOT when it sits at
    # cmdline-tools/latest; the archive unpacks to cmdline-tools/.
    && mv "${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools" "${ANDROID_SDK_ROOT}/cmdline-tools/latest" \
    # Licenses are accepted at build time. Without the hashes under
    # $ANDROID_SDK_ROOT/licenses, Gradle refuses the platform at
    # configuration time the same way a missing SDK does.
    && yes | "${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" --licenses > /dev/null \
    # Enumerate what Google currently publishes and keep everything at or
    # above the floor, rather than hardcoding a list that silently rots.
    # `rc` build-tools are excluded the way the hosted image excludes them.
    # Take package ids from the first column of the "Available Packages"
    # table rather than grepping the raw text: ids are matched whole, so
    # preview channels (android-37.2-beta1, build-tools;36.0.0-rc1) drop
    # out instead of being truncated into ids that do not exist. Platform
    # ids carry an optional minor (android-37.0) and an optional extension
    # suffix (android-36-ext18); both are real, separate packages.
    && available="$("${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" --list \
         | sed -n '/Available Packages:/,$p' | cut -d'|' -f1 | tr -d ' ' | sort -u)" \
    && platforms="$(echo "$available" | grep -E '^platforms;android-[0-9]+(\.[0-9]+)?(-ext[0-9]+)?$' \
         | awk -F'android-' -v min="${ANDROID_PLATFORM_MIN_VERSION}" '{ split($2, v, "-"); if (v[1] + 0 >= min + 0) print $0 }')" \
    && build_tools="$(echo "$available" | grep -E '^build-tools;[0-9]+\.[0-9]+\.[0-9]+$' \
         | awk -F'build-tools;' -v min="${ANDROID_BUILD_TOOLS_MIN_VERSION}" '{ split($2, v, "."); if (v[1] + 0 >= min + 0) print $0 }')" \
    && test -n "$platforms" && test -n "$build_tools" \
    && echo "Installing platforms:" $platforms \
    && echo "Installing build-tools:" $build_tools \
    && "${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin/sdkmanager" \
         "platform-tools" \
         $platforms \
         $build_tools \
    # World-writable, matching the hosted image: AGP writes into the SDK
    # root (temp dirs, package installs) and the workflow runs as
    # `runner`, not root.
    && chmod -R a+rwX "${ANDROID_SDK_ROOT}"

# One base stage per Ubuntu release a Runner Profile can pick
# (`runnersFleetLinux.osVersions` in the chart). `OS_VERSION` selects one;
# BuildKit builds only the stage it names, so the other base is never
# pulled. Everything after the base is shared, and the large layers
# (`COPY --link` of the Android SDK) do not depend on it.
#
# GitHub-hosted runners set ImageOS, and setup actions such as
# erlef/setup-beam read it to pick a prebuilt binary for the OS, so each
# base sets the value GitHub uses for its release. The image is
# amd64-only (RUNNER_ARCH=x64); an arm64 build would need GitHub's
# `ubuntu24-arm64` / `ubuntu22-arm64`.
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09 AS base-ubuntu-24.04
ENV ImageOS=ubuntu24

FROM ubuntu:22.04@sha256:f8094bc50f643efc04935a4bc01e4050c7e117cfaefc6653c8215aa876f7762f AS base-ubuntu-22.04
ENV ImageOS=ubuntu22

# What the poller, metrics and shell containers execute. They hold the pool's
# dispatch token, so they run this Tuist-owned image rather than the job's
# image, which a custom image may replace. The released `sidecar` adds the
# runner agent bundle below.
FROM base-ubuntu-24.04 AS sidecar-base
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl jq \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
COPY --from=runner-shell-agent-builder /out/runner-shell-agent /usr/local/bin/runner-shell-agent
COPY --chmod=0755 dispatch-poll.sh metrics-sampler.sh /usr/local/bin/
CMD ["/usr/local/bin/dispatch-poll.sh"]

# Tuist's runner agent for job images Tuist did not build, at /opt/tuist-agent
# in the sidecar image. With a pool's `agentImage` set, the runners-controller
# copies /opt/tuist-agent into a volume the job's image mounts at
# TUIST_AGENT_ROOT, and stages the dind sidecar's externals from this image
# rather than the job's, so dockerd never runs a file the job image supplied.
# The image itself runs unchanged. It covers GitHub Actions, GitLab and API
# jobs; Buildkite and Bitrise jobs still need the `runner` image.
FROM base-ubuntu-24.04 AS agent
ARG RUNNER_VERSION
ARG RUNNER_ARCH
ARG RUNNER_SHA256
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /opt/tuist-agent/actions-runner
# The same release, checksum and node renames as the `runner` stage.
RUN curl -fSL "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz" \
        -o /tmp/actions-runner.tar.gz \
    && echo "${RUNNER_SHA256}  /tmp/actions-runner.tar.gz" | sha256sum -c - \
    && tar xzf /tmp/actions-runner.tar.gz \
    && for node in node20 node20_alpine node24 node24_alpine; do \
         mv "externals/${node}/bin/node" "externals/${node}/bin/node.real" || exit 1; \
       done \
    && rm /tmp/actions-runner.tar.gz \
    && mkdir -p /opt/tuist-agent/state
COPY --from=gitlab-runner-builder /out/tuist-gitlab-runner /opt/tuist-agent/bin/tuist-gitlab-runner
COPY --from=job-runner-builder /out/tuist-job-runner /opt/tuist-agent/bin/tuist-job-runner
COPY --from=runner-shell-agent-builder /out/runner-shell-agent /opt/tuist-agent/bin/runner-shell-agent
COPY --from=runner-shell-agent-builder /out/tuist-cache-volume /opt/tuist-agent/bin/tuist-cache-volume
COPY --from=runner-shell-agent-builder /out/tuist-cache-volume /opt/tuist-agent/actions-runner/externals/tuist-cache-volume
COPY --from=runner-shell-agent-builder /out/tuist-node-shim /opt/tuist-agent/actions-runner/externals/node20/bin/node
COPY --from=runner-shell-agent-builder /out/tuist-node-shim /opt/tuist-agent/actions-runner/externals/node20_alpine/bin/node
COPY --from=runner-shell-agent-builder /out/tuist-node-shim /opt/tuist-agent/actions-runner/externals/node24/bin/node
COPY --from=runner-shell-agent-builder /out/tuist-node-shim /opt/tuist-agent/actions-runner/externals/node24_alpine/bin/node
COPY --chmod=0755 run-job.sh vitals.sh memory-report.sh /opt/tuist-agent/bin/
# The sidecar's CA bundle, already filtered by the certificate policy, for
# job images without one (stock ubuntu:24.04 has none); see run-job.sh.
COPY --from=sidecar-base /etc/ssl/certs/ca-certificates.crt /opt/tuist-agent/share/ca-certificates.crt

# Trusted sidecar image (`--target sidecar`), released as `<version>-sidecar`.
# It also carries the agent bundle and serves as `agentImage`: every Linux
# runner Pod already runs this image, so a node holds it before a job image
# arrives, and an account image's Pod pulls only the job image. Keep this
# stage ahead of `runner` so the default target stays the runner image.
FROM sidecar-base AS sidecar
COPY --from=agent /opt/tuist-agent /opt/tuist-agent

# The dockerd sidecar of every Linux runner Pod (`--target dind`), released as
# `<version>-dind`: docker:dind with the packages its command needs
# (mkfs.ext4 for /var/lib/docker, GNU cp for BuildKit cache merges), which it
# would otherwise download on every boot. It runs privileged, so the chart pins
# a reviewed digest (`runnersController.dindImage`) rather than following
# releases: after changing this stage, bump that digest.
FROM public.ecr.aws/docker/library/docker:28-dind@sha256:2a232a42256f70d78e3cc5d2b5d6b3276710a0de0596c145f627ecfae90282ac AS dind
RUN apk add --no-cache e2fsprogs coreutils

FROM base-${OS_VERSION} AS runner

# Set runtime defaults so customer workflows see UTF-8 locales out
# of the box and apt-driven installs in workflow steps don't trip
# on interactive prompts.
ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    RUNNER_ALLOW_RUNASROOT=0

# Tooling layer. Closes most of the gap against GitHub's
# Ubuntu hosted-runner image without going to the multi-language
# multi-version-toolchain extreme (see PR description for what
# stays deferred to a `tuist-linux-runner-fat` variant).
#
# Categorized for readability:
#   - actions/runner runtime: libicu + libssl3 + libkrb5. 24.04 renamed
#     the ICU and OpenSSL runtime packages (libicu74, libssl3t64), so the
#     names come from the base's release
#   - baseline shell + transfer: bash, ca-certificates, curl, wget,
#     gnupg, jq, locales, lsb-release, sudo, tar, unzip, xz-utils
#   - build toolchain: build-essential pulls gcc/g++/make/libc6-dev;
#     autoconf/automake/libtool/pkg-config/cmake/ninja/m4/bison/flex/
#     gettext cover the long tail of NIF + extension builds
#     (bcrypt_elixir, native Python wheels, native gems, etc.)
#   - dev headers: -dev packages most native modules link against
#     when actions/setup-{node,python,ruby,...} compiles them
#   - archive: zip + bzip2 + p7zip-full (unzip + xz-utils already
#     covered above)
#   - VCS extras: git-lfs (assumed present by many CI workflows),
#     openssh-client for ssh-agent / scp / git-over-ssh (required by
#     webfactory/ssh-agent and any workflow step that talks SSH)
#   - DB clients: client-only — services land in containers in
#     workflows that need them
#   - common CLI utilities: ripgrep, fd-find, tree, less, vim,
#     httpie, netcat, dnsutils, iproute2, iputils-ping, file. The Bitrise
#     den agent reads the default interface through `ip`, and fails to
#     start without it
#   - python3 toolchain: python3 + pip + venv so actions/setup-*
#     can bootstrap pip-based tooling without re-installing the
#     interpreter
#
# `actions/runner` registers under a non-root user by default —
# `RUNNER_ALLOW_RUNASROOT=0` enforces it, and the explicit `runner`
# user is created below.
RUN . /etc/os-release \
    && case "$VERSION_ID" in \
         22.04) runtime_packages="libicu70 libssl3" ;; \
         24.04) runtime_packages="libicu74 libssl3t64" ;; \
         *) echo "No runtime packages for Ubuntu $VERSION_ID" >&2; exit 1 ;; \
       esac \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        $runtime_packages \
        bash \
        ca-certificates \
        curl \
        git \
        gnupg \
        jq \
        libkrb5-3 \
        locales \
        lsb-release \
        # The Bitrise CLI copies a git:: step reference into place with
        # rsync, so without it no Bitrise build can use one.
        rsync \
        sudo \
        tar \
        unzip \
        wget \
        xz-utils \
        # actions/cache compresses with zstd when it is on PATH, as on
        # GitHub's hosted image; without it, single-threaded gzip spends about
        # 22 s of a 2 vCPU job per GB saved, against 5 s.
        zstd \
        build-essential \
        autoconf \
        automake \
        libtool \
        pkg-config \
        cmake \
        ninja-build \
        m4 \
        bison \
        flex \
        gettext \
        libssl-dev \
        libffi-dev \
        zlib1g-dev \
        libbz2-dev \
        libreadline-dev \
        libsqlite3-dev \
        libncurses-dev \
        libxml2-dev \
        libxslt1-dev \
        libyaml-dev \
        libcurl4-openssl-dev \
        uuid-dev \
        zip \
        bzip2 \
        p7zip-full \
        file \
        git-lfs \
        openssh-client \
        postgresql-client \
        mariadb-client \
        redis-tools \
        sqlite3 \
        ripgrep \
        fd-find \
        tree \
        less \
        vim-tiny \
        httpie \
        netcat-openbsd \
        dnsutils \
        iproute2 \
        iputils-ping \
        python3 \
        python3-pip \
        python3-venv \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

ENV NODE_OPTIONS=--use-openssl-ca \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    PIP_CERT=/etc/ssl/certs/ca-certificates.crt \
    REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

# JDK 21, as GitHub's hosted Ubuntu image ships it (`JAVA_HOME_21_X64`):
# Gradle cannot run without a JDK, and installing one is the first step of
# every Android job. Ubuntu's headless OpenJDK, so apt's signatures cover it
# and ca-certificates-java builds its trust store from the filtered system
# bundle above, which the check below confirms. Its own layer, so a JDK
# security update does not rebuild the tooling layer. Workflows that need
# another major still bring it with mise or actions/setup-java.
RUN apt-get update \
    && apt-get install -y --no-install-recommends openjdk-21-jdk-headless \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    && java -version
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/java-store.sh check /etc/ssl/certs/java/cacerts
ENV JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64 \
    JAVA_HOME_21_X64=/usr/lib/jvm/java-21-openjdk-amd64

# Let `pip install` write to the system Python on 24.04, which marks it
# externally managed (PEP 668), as GitHub's hosted image does in
# `install-python.sh`. 22.04's pip predates the marker and the option.
RUN . /etc/os-release \
    && if [ "$VERSION_ID" != "22.04" ]; then \
         printf '[global]\nbreak-system-packages = true\n' > /etc/pip.conf; \
       fi

# kubectl + helm + gh: GitHub's Ubuntu runner image pre-installs all
# three (kubectl/helm via `install-kubernetes-tools.sh`, gh via
# `install-github-cli.sh`), so workflow steps assume they're on
# `/usr/local/bin` — k8s deploy / sweep jobs reach for kubectl/helm,
# and jobs that dispatch workflows or comment on PRs reach for gh.
# Mirror that posture here. Versions are Renovate-managed; bumps
# land as `fix(linux-runner-image): …` and route through the
# release flow same as `RUNNER_VERSION`. Each download is checked
# against the SHA-256 pinned next to its version before it is
# unpacked or run, so a bump has to carry the new pair: kubectl's
# from dl.k8s.io's `kubectl.sha256`, helm's from get.helm.sh's
# `.sha256sum`, gh's from the release's `gh_<version>_checksums.txt`.
# renovate: datasource=github-releases depName=kubernetes/kubernetes
ARG KUBECTL_VERSION=1.37.0
ARG KUBECTL_SHA256_AMD64=6129359f4e1f3848a5572ccb0b26cf28b8ca08cef38c95a765b2f64a2c961a2f
ARG KUBECTL_SHA256_ARM64=922df28df248cc00a9e025f947704f1d1482de64ece54cfe57e61f19eaf1eef3
# renovate: datasource=github-releases depName=helm/helm
ARG HELM_VERSION=4.3.0
ARG HELM_SHA256_AMD64=86584a54def73570558f66f5111cc53dfed56689637ae32c1201205d494f54fb
ARG HELM_SHA256_ARM64=31c5794dd55c66a51e6b7d2e2ac7a114ae8b1de41ff1d9ba51748ac973b06a08
# renovate: datasource=github-releases depName=cli/cli
ARG GH_VERSION=2.100.0
ARG GH_SHA256_AMD64=e4d4bb4498e8d007abe545b6568926793ace1b6447da598294a610018cb164be
ARG GH_SHA256_ARM64=ea4e7a581a32ccad6cc7923cb1576ac5859ba4b9a16ab22eb8f8a96e78e2e961
RUN set -eux; \
    ARCH="$(dpkg --print-architecture)"; \
    case "${ARCH}" in \
      amd64) kubectl_sha="${KUBECTL_SHA256_AMD64}"; helm_sha="${HELM_SHA256_AMD64}"; gh_sha="${GH_SHA256_AMD64}" ;; \
      arm64) kubectl_sha="${KUBECTL_SHA256_ARM64}"; helm_sha="${HELM_SHA256_ARM64}"; gh_sha="${GH_SHA256_ARM64}" ;; \
      *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac; \
    curl -fSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" \
         -o /tmp/kubectl; \
    echo "${kubectl_sha}  /tmp/kubectl" | sha256sum -c -; \
    install -m 0755 /tmp/kubectl /usr/local/bin/kubectl; \
    rm /tmp/kubectl; \
    kubectl version --client; \
    curl -fSL "https://get.helm.sh/helm-v${HELM_VERSION}-linux-${ARCH}.tar.gz" \
         -o /tmp/helm.tgz; \
    echo "${helm_sha}  /tmp/helm.tgz" | sha256sum -c -; \
    tar -xzf /tmp/helm.tgz -C /tmp; \
    install -m 0755 "/tmp/linux-${ARCH}/helm" /usr/local/bin/helm; \
    rm -rf /tmp/helm.tgz "/tmp/linux-${ARCH}"; \
    helm version --short; \
    curl -fSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${ARCH}.tar.gz" \
         -o /tmp/gh.tgz; \
    echo "${gh_sha}  /tmp/gh.tgz" | sha256sum -c -; \
    tar -xzf /tmp/gh.tgz -C /tmp; \
    install -m 0755 "/tmp/gh_${GH_VERSION}_linux_${ARCH}/bin/gh" /usr/local/bin/gh; \
    rm -rf /tmp/gh.tgz "/tmp/gh_${GH_VERSION}_linux_${ARCH}"; \
    gh --version

# Docker CLI + buildx + compose plugins. The daemon runs in the
# `dind` native sidecar (`docker:dind`); this image carries only
# the client side. `docker-buildx-plugin` isn't in Ubuntu's repos
# and `docker.io` lags upstream, so we use download.docker.com.
# apt checks the packages against Docker's signing key, so the key
# file itself is pinned: its SHA-256 is that of the key with fingerprint
# 9DC8 5822 9FC7 DD38 854A E2D8 8D81 803C 0EBF CD88, which Docker
# publishes in its install docs.
ARG DOCKER_APT_KEY_SHA256=1500c1f56fa9e26b9b8f42452a553675796ade0807cdce11975eb98170b3a570
RUN install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && echo "${DOCKER_APT_KEY_SHA256}  /etc/apt/keyrings/docker.asc" | sha256sum -c - \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && . /etc/os-release \
    && echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" > /etc/apt/sources.list.d/docker.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* \
    # The base image's docker-clean apt config, dropped now that the image's
    # own installs are done. It disables pkgcache.bin, so every apt command
    # in a job re-parses all lists (0.35 s against 0.01 s per `apt-cache`,
    # 0.56 s against 0.20 s for a no-op `apt-get install`). Keep
    # docker-gzip-indexes: uncompressed lists are 2.5 times the bytes, and
    # writing them to the virtio-fs rootfs adds 0.6 s to `apt-get update`.
    && rm -f /etc/apt/apt.conf.d/docker-clean

# Android SDK, resolved in the `android-sdk` stage above. Gradle
# cannot configure an Android project without a platform + build-tools:
# it fails the task graph with "SDK location not found" before any task
# runs. GitHub's hosted Ubuntu image bakes the SDK in the same way
# (`install-android-sdk.sh`, exporting ANDROID_HOME + ANDROID_SDK_ROOT),
# so workflows assume it is on the machine rather than installing it
# per job — and the path below matches theirs for workflows that
# hardcode it.
#
# Keep every platform/build-tools version above the configured floor,
# but omit NDKs. --link preserves this large layer even when an unrelated
# apt or CLI layer changes. SDK discovery runs again when its stage is
# invalidated (for example by a Renovate base digest update).
COPY --link --from=android-sdk /opt/android-sdk /usr/local/lib/android/sdk
# The copied tree keeps the modes set in the builder stage, but COPY
# creates the destination directory itself as 0755, so the SDK root
# alone would be read-only for `runner`. Re-chmod just that directory —
# a recursive chmod here would rewrite every file into a second ~460MB
# layer.
RUN chmod a+rwx /usr/local/lib/android/sdk
ENV ANDROID_HOME=/usr/local/lib/android/sdk \
    ANDROID_SDK_ROOT=/usr/local/lib/android/sdk

# Non-root runner user. `actions/runner` refuses to register as
# root unless `RUNNER_ALLOW_RUNASROOT=1` is set. Passwordless sudo
# matches the hosted-runner experience. The `docker` group GID is
# pinned to 123 to match the `--group=123` arg the controller
# passes to dockerd in the sidecar, so the runner can reach
# /var/run/docker.sock without sudo. `runner` is UID 1000 on every base:
# cached checkouts and Docker data roots that earlier jobs left are owned
# by it, and a profile can move between OS versions. 24.04 ships an
# `ubuntu` user at UID 1000, which is removed; 22.04 has none.
RUN if id -u ubuntu >/dev/null 2>&1; then userdel --remove ubuntu; fi \
    && groupadd -g 123 docker \
    && useradd -m -u 1000 -d /home/runner -s /bin/bash -G docker runner \
    && echo "runner ALL=(ALL) NOPASSWD: ALL" >> /etc/sudoers \
    && mkdir -p /home/runner/actions-runner \
    && chown -R runner:runner /home/runner \
    && rm -f /home/runner/.bash_logout

# The Buildkite agent lives alongside the GitHub one rather than in a
# second image. Which of the two runs is a per-job decision the server
# makes at dispatch, so a Pod has to be able to serve either; forking the
# image would split the warm pool to save one binary.
#
# Pinned for the same reason RUNNER_VERSION is: the version that ran a
# job should be the version we baked. The agent has no self-update, so
# pinning here is the whole mechanism. Renovate bumps it the same way.
# renovate: datasource=github-releases depName=buildkite/agent
ARG BUILDKITE_AGENT_VERSION=3.138.0
# From the release's own `buildkite-agent-<version>.SHA256SUMS`. A version
# bump has to carry these with it: the download is verified against them
# before anything is extracted, so a stale pair fails the build rather
# than installing an unchecked binary.
ARG BUILDKITE_AGENT_SHA256_AMD64=90017b67de70675c4330ae18b55c21397247fb157831549f0896dffa4ce04b7f
ARG BUILDKITE_AGENT_SHA256_ARM64=1d8445221b67f20e04b962a7a00855023f32423662e1ab3be88c564d4af87c87
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
      amd64) bk_arch=amd64; bk_sha="${BUILDKITE_AGENT_SHA256_AMD64}" ;; \
      arm64) bk_arch=arm64; bk_sha="${BUILDKITE_AGENT_SHA256_ARM64}" ;; \
      *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac; \
    curl -fSL "https://github.com/buildkite/agent/releases/download/v${BUILDKITE_AGENT_VERSION}/buildkite-agent-linux-${bk_arch}-${BUILDKITE_AGENT_VERSION}.tar.gz" \
        -o /tmp/buildkite-agent.tar.gz; \
    echo "${bk_sha}  /tmp/buildkite-agent.tar.gz" | sha256sum -c -; \
    mkdir -p /tmp/buildkite-agent-dist; \
    tar xzf /tmp/buildkite-agent.tar.gz -C /tmp/buildkite-agent-dist; \
    install -m 0755 /tmp/buildkite-agent-dist/buildkite-agent /usr/local/bin/buildkite-agent; \
    rm -rf /tmp/buildkite-agent.tar.gz /tmp/buildkite-agent-dist; \
    buildkite-agent --version

# The Bitrise den agent and the CLI it runs builds with, for the same
# reason. Started without `--fetch-latest-cli`, so neither updates itself.
# The agent checksums are the ones bitrise-io/homebrew-den-agent pins; the
# CLI's come from the release's checksums.txt.
# renovate: datasource=github-releases depName=bitrise-io/bitrise-den-agent
ARG BITRISE_DEN_AGENT_VERSION=2.69.0
ARG BITRISE_DEN_AGENT_SHA256_AMD64=926b332d0f0fb5cd423396658bf0236607eadcb52f2bb8f4ec7d7c74951b6909
ARG BITRISE_DEN_AGENT_SHA256_ARM64=a3ffa2413e829b1e9045195550cbae8d4967f1d17a40ad8ad72dd5680d85b0f5
# renovate: datasource=github-releases depName=bitrise-io/bitrise
ARG BITRISE_CLI_VERSION=3.2.1
ARG BITRISE_CLI_SHA256_AMD64=509952cfde023199f569928aedecf8a6550931df2db2ece6517c6c28492ec3c6
ARG BITRISE_CLI_SHA256_ARM64=8b4e4a9dbb0b01984ce70580c53f07b30fb8aa24961506005f7ea4b6d6d30606
RUN set -eux; \
    case "$(dpkg --print-architecture)" in \
      amd64) agent_arch=amd64; agent_sha="${BITRISE_DEN_AGENT_SHA256_AMD64}"; cli_arch=x86_64; cli_sha="${BITRISE_CLI_SHA256_AMD64}" ;; \
      arm64) agent_arch=arm64; agent_sha="${BITRISE_DEN_AGENT_SHA256_ARM64}"; cli_arch=arm64; cli_sha="${BITRISE_CLI_SHA256_ARM64}" ;; \
      *) echo "unsupported architecture" >&2; exit 1 ;; \
    esac; \
    curl -fSL "https://github.com/bitrise-io/bitrise-den-agent/releases/download/v${BITRISE_DEN_AGENT_VERSION}/bitrise-den-agent-linux-${agent_arch}.zip" \
        -o /tmp/bitrise-den-agent.zip; \
    echo "${agent_sha}  /tmp/bitrise-den-agent.zip" | sha256sum -c -; \
    mkdir -p /tmp/bitrise-den-agent-dist; \
    unzip -q /tmp/bitrise-den-agent.zip -d /tmp/bitrise-den-agent-dist; \
    install -m 0755 /tmp/bitrise-den-agent-dist/bitrise-den-agent /usr/local/bin/bitrise-den-agent; \
    curl -fSL "https://github.com/bitrise-io/bitrise/releases/download/v${BITRISE_CLI_VERSION}/bitrise-Linux-${cli_arch}" \
        -o /tmp/bitrise; \
    echo "${cli_sha}  /tmp/bitrise" | sha256sum -c -; \
    install -m 0755 /tmp/bitrise /usr/local/bin/bitrise; \
    mkdir -p /opt/bitrise/var/log /opt/bitrise/releases /opt/bitrise/bin; \
    touch /opt/bitrise/.env_all.yaml; \
    chown -R runner:runner /opt/bitrise; \
    rm -rf /tmp/bitrise-den-agent.zip /tmp/bitrise-den-agent-dist /tmp/bitrise; \
    bitrise-den-agent --version; \
    bitrise --version

USER runner
WORKDIR /home/runner/actions-runner

# Declared in global scope so the `agent` and `runner` stages install the
# same runner release.
ARG RUNNER_VERSION
ARG RUNNER_ARCH
ARG RUNNER_SHA256

# Download, verify against RUNNER_SHA256 and extract the actions/runner
# tarball. A bump that forgets the checksum fails here instead of
# installing an unchecked runner.
RUN curl -fSL "https://github.com/actions/runner/releases/download/v${RUNNER_VERSION}/actions-runner-linux-${RUNNER_ARCH}-${RUNNER_VERSION}.tar.gz" \
        -o /tmp/actions-runner.tar.gz \
    && echo "${RUNNER_SHA256}  /tmp/actions-runner.tar.gz" | sha256sum -c - \
    && tar xzf /tmp/actions-runner.tar.gz \
    # Each bundled node becomes node.real; the shim takes its name below, so a
    # shim change leaves this layer untouched. A missing directory fails the
    # build: a runner release that changes its node externals needs the shim too.
    && for node in node20 node20_alpine node24 node24_alpine; do \
         mv "externals/${node}/bin/node" "externals/${node}/bin/node.real" || exit 1; \
       done \
    && rm /tmp/actions-runner.tar.gz

USER root

# Jobs fetch Ubuntu packages from OVH's mirror, on the runners' own network.
# Two of the IPs behind archive.ubuntu.com (91.189.92.22 and .24) served the
# runners at under 1 MB/s or timed out, so a job's `apt-get update` took up to
# 95 s instead of 2 s, depending on the IP it drew. security.ubuntu.com stays,
# since mirrors trail security updates by hours. A separate layer, after the
# image's own installs, so only the small layers below it change.
RUN for f in /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list; do \
      if [ -f "$f" ]; then sed -i 's#http://archive\.ubuntu\.com/ubuntu#http://ubuntu.mirrors.ovh.net/ubuntu#g' "$f"; fi; \
    done \
    && grep -rqs '^[^#]*http://ubuntu\.mirrors\.ovh\.net/ubuntu' /etc/apt/sources.list /etc/apt/sources.list.d/ \
    && ! grep -rqs 'archive\.ubuntu\.com' /etc/apt/sources.list /etc/apt/sources.list.d/

# Compiled clients precede scripts so a shell-only release leaves their layers
# untouched, including the copy exposed to Docker job containers via /__e.
COPY --from=gitlab-runner-builder /out/tuist-gitlab-runner /usr/local/bin/tuist-gitlab-runner
COPY --from=job-runner-builder /out/tuist-job-runner /usr/local/bin/tuist-job-runner
COPY --from=runner-shell-agent-builder /out/runner-shell-agent /usr/local/bin/runner-shell-agent
COPY --from=runner-shell-agent-builder /out/tuist-cache-volume /usr/local/bin/tuist-cache-volume
COPY --from=runner-shell-agent-builder /out/tuist-cache-volume /home/runner/actions-runner/externals/tuist-cache-volume
# Points JavaScript actions' GitHub Actions cache at this host's cache agent while
# it answers (cmd/tuist-node-shim), in job containers too through /__e.
COPY --from=runner-shell-agent-builder --chown=runner:runner /out/tuist-node-shim /home/runner/actions-runner/externals/node20/bin/node
COPY --from=runner-shell-agent-builder --chown=runner:runner /out/tuist-node-shim /home/runner/actions-runner/externals/node20_alpine/bin/node
COPY --from=runner-shell-agent-builder --chown=runner:runner /out/tuist-node-shim /home/runner/actions-runner/externals/node24/bin/node
COPY --from=runner-shell-agent-builder --chown=runner:runner /out/tuist-node-shim /home/runner/actions-runner/externals/node24_alpine/bin/node

# Global Buildkite hooks execute with the job-scoped report token. The poller
# and metrics sidecar hold the dispatch SA token; run-job.sh never receives it.
# Set permissions during COPY: a later chmod would copy unchanged binaries
# into another layer whenever a script changes.
COPY --chmod=0755 buildkite-hooks/ /usr/local/share/tuist/buildkite-hooks/
COPY --chmod=0755 bitrise-hooks/ /usr/local/share/tuist/bitrise-hooks/
COPY --chmod=0755 dispatch-poll.sh run-job.sh vitals.sh memory-report.sh metrics-sampler.sh /usr/local/bin/

USER runner
RUN printf 'set -e\necho login-shell-ready\nexit 0\n' | env SHLVL=0 /bin/bash --login

# Default CMD is the poll loop, used by the poller init container.
# The runner main container overrides this with run-job.sh via the
# controller's podtemplate. On a single-container (non-split)
# deployment dispatch-poll.sh execs the runner itself.
CMD ["/usr/local/bin/dispatch-poll.sh"]
