ARG DOCKER_IMAGE_PREFIX=
ARG DOCKER_OFFICIAL_IMAGE_PREFIX=
# DEBIAN_SUITE picks the Debian release the Elixir builder, the Swift parser
# builder and the runtime share. Trixie ships OpenSSL 3.5, which OTP's crypto
# needs at compile time for ML-KEM: only there does `:ssl.groups(:default)`
# offer the post-quantum x25519mlkem768 TLS group. Managed deploys pick the
# suite per environment from `server.image.debianSuite` in
# infra/helm/tuist/values-managed-<env>.yaml, which also selects the image
# tag (trixie builds are tagged `<tag>-trixie`). Self-host releases
# (server-build-publish.yml) build trixie too. Drop the bookworm images
# once nothing builds them.
ARG DEBIAN_SUITE=bookworm
# Renovate bumps the *_IMAGE tags and digests below, always together: a
# reference with both is pulled by the digest alone. The Elixir and OTP versions in the
# builder tags match mise.toml.
ARG BOOKWORM_BUILDER_IMAGE="${DOCKER_IMAGE_PREFIX}hexpm/elixir:1.20.5-erlang-29.2-debian-bookworm-20261123-slim@sha256:87f6cbd472afca79152339b366435581745b558164a8346ea36bb1b01ed4f075"
ARG BOOKWORM_RUNNER_IMAGE="${DOCKER_OFFICIAL_IMAGE_PREFIX}debian:bookworm-20261027-slim@sha256:99c0b25c46d0214d5a2091092e7908907dcaecd6a962cde0ac700acee222b6f3"
# Swift 6.4 includes the FoundationNetworking fix for concurrent registry
# redirects on Bookworm (swiftlang/swift-corelibs-foundation#5448).
ARG BOOKWORM_SWIFT_IMAGE="${DOCKER_OFFICIAL_IMAGE_PREFIX}swift:6.4.1-bookworm@sha256:e677be0af505f8888d2151774b24b996a82728b853a0eab477d82e9df49e5e55"
ARG TRIXIE_BUILDER_IMAGE="${DOCKER_IMAGE_PREFIX}hexpm/elixir:1.20.5-erlang-29.2-debian-trixie-20261123-slim@sha256:0f79ca207fc3e2974f95b5f820361dd771262d91217e9ac4d62a91483fee6b05"
ARG TRIXIE_RUNNER_IMAGE="${DOCKER_OFFICIAL_IMAGE_PREFIX}debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0"
ARG TRIXIE_SWIFT_IMAGE="${DOCKER_OFFICIAL_IMAGE_PREFIX}swift:6.4.1-trixie@sha256:060d080a78139ef8f114a03ef0d0c036f6ed7930274a576efa0e14ec7d959c9d"
ARG NODE_IMAGE="${DOCKER_OFFICIAL_IMAGE_PREFIX}node:22-slim@sha256:c88745c2d38bc82ba20d2bdfdb18423b1d2b8968dbcfc6dbae140044ed14b31e"

# One alias per suite; the stages below start `FROM <alias>-${DEBIAN_SUITE}`,
# and BuildKit never pulls the suite it does not use.
FROM ${BOOKWORM_BUILDER_IMAGE} AS elixir-bookworm
FROM ${TRIXIE_BUILDER_IMAGE} AS elixir-trixie
FROM ${BOOKWORM_RUNNER_IMAGE} AS debian-bookworm
FROM ${TRIXIE_RUNNER_IMAGE} AS debian-trixie
FROM ${BOOKWORM_SWIFT_IMAGE} AS swift-bookworm
FROM ${TRIXIE_SWIFT_IMAGE} AS swift-trixie

FROM scratch AS certificate-trust
COPY infra/certificate-trust/pem-store.sh infra/certificate-trust/policy.json /

# Keep Aube 1.6.2's esbuild behavior, but rebuild its embedded TLS verifier/roots.
FROM rust:1.94-bookworm@sha256:6ae102bdbf528294bc79ad6e1fae682f6f7c2a6e6621506ba959f9685b308a55 AS aube-builder
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates cmake \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt
WORKDIR /aube
RUN git init . && git remote add origin https://github.com/endevco/aube.git \
    && git fetch --depth 1 origin e7b898917c43ba72da002d12f2588f7bfa7e6890 \
    && git checkout --detach FETCH_HEAD \
    && cargo update -p rustls-webpki --precise 0.103.16 \
    && cargo update -p webpki-roots --precise 1.0.10 \
    && cargo build --release --locked --bin aube

# ========================================
# Stage: Swift parser builder
# Builds the native xcactivitylog parser. It ships as a standalone executable
# under the release's priv dir (see Stage `release-with-parser` below) and is
# bundled into every runtime image — the same release boots as the web
# server or as an Oban processor pod depending on TUIST_PROCESSOR_MODE.
# ========================================
FROM swift-${DEBIAN_SUITE} AS swift-builder

RUN apt-get update -qq && apt-get install -y -qq unzip ca-certificates > /dev/null 2>&1 \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

WORKDIR /nif

COPY server/native/xcactivitylog_nif/Package.swift .
COPY server/native/xcactivitylog_nif/Package.resolved .
COPY server/native/xcactivitylog_nif/Sources/ Sources/
COPY server/native/xcactivitylog_nif/Tests/ Tests/
COPY server/native/xcactivitylog_nif/.swiftpm/ .swiftpm/

RUN swift build -c release --replace-scm-with-registry --product xcactivitylog-parser && \
    cp .build/release/xcactivitylog-parser /nif/xcactivitylog-parser && \
    mkdir -p /nif/swift-libs && \
    cp -a /usr/lib/swift/linux/lib*.so* /nif/swift-libs/

# Isolate the shipped artifacts so downstream COPYs do not materialize the
# Swift toolchain and .build tree on a fresh BuildKit worker.
FROM scratch AS swift-artifacts
COPY --from=swift-builder /nif/xcactivitylog-parser /xcactivitylog-parser
COPY --from=swift-builder /nif/swift-libs/ /swift-libs/

# ========================================
# Stage 1: NPM dependencies
# ========================================
FROM ${NODE_IMAGE} AS npm-deps
ENV CI=1
ENV XDG_DATA_HOME="/aube-data"
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt
# Replace Node's bundled roots; --use-system-ca would only add the OS roots.
ENV NODE_OPTIONS=--use-openssl-ca \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
COPY --from=aube-builder /aube/target/release/aube /usr/local/bin/aube
COPY server/package.json /app/package.json
COPY server/pnpm-lock.yaml /app/pnpm-lock.yaml
WORKDIR /app
RUN --mount=type=cache,id=aube,target=/aube-data/aube aube install --frozen-lockfile

# Build noora static assets (JS + CSS) from source
COPY noora/package.json noora/aube-lock.yaml /noora/
WORKDIR /noora
RUN --mount=type=cache,id=aube,target=/aube-data/aube aube install
COPY noora /noora
RUN aube run build
WORKDIR /app

# Empty by default. CI can supply production project builds with
# --build-context mix-cache=<directory>, without replacing fetched dependencies.
FROM elixir-${DEBIAN_SUITE} AS mix-cache
RUN mkdir /_build

# ========================================
# Stage 2: Base dependencies builder
# ========================================
FROM elixir-${DEBIAN_SUITE} AS deps-builder

RUN apt-get update -y && apt-get upgrade -y && apt-get install -y build-essential ca-certificates curl git \
  && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
  && update-ca-certificates \
  && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

ENV HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt
ENV REBAR_OFFLINE=1
WORKDIR /app

RUN mix local.hex --force && \
  mix local.rebar --force

ARG MIX_ENV=prod
ENV MIX_ENV=$MIX_ENV
ARG TUIST_HOSTED=1
ENV TUIST_HOSTED=$TUIST_HOSTED

# Longer per-request hex.pm timeout to absorb transient network hiccups
# during the first resolver fetch. No measurable effect on fast networks.
ENV HEX_HTTP_TIMEOUT=120

# Cap the BEAM at 2 schedulers for every compile in this stage and the two
# that branch from it. og-images and builder compile concurrently, so the
# default (4 schedulers each on the 4-core runner) oversubscribes to 8
# threads holding ~8 in-flight module copies, which OOM-kills the 16 GB
# runner mid-build ("lost communication"). 2 each = 4 total still saturates
# the cores, without the memory spike.
ENV ELIXIR_ERL_OPTIONS="+S 2"

COPY server/mix.exs server/mix.lock ./
COPY server/mise/tasks/cldr mise/tasks/cldr
RUN mkdir config

# Resolve and compile fetched dependencies independently of local source edits.
COPY tuist_common/mix.exs /tuist_common/mix.exs
COPY tuist_ex/mix.exs /tuist_ex/mix.exs
COPY noora/mix.exs /noora/mix.exs
COPY condukt/mix.exs /condukt/mix.exs
COPY mldsa/mix.exs /mldsa/mix.exs

# Retry deps.get up to 3 times — hex.pm resolver can fall through to an empty
# local cache on network flakes, producing "Unknown package in lockfile"
# errors on packages that clearly exist in mix.lock. Exit non-zero if every
# attempt fails (the naive `|| sleep && break` form was masking failures).
# Cache mounts for hex/rebar stores speed up redownloads when mix.lock changes.
RUN --mount=type=secret,id=github_token,env=GITHUB_TOKEN \
    --mount=type=cache,id=mix-hex,target=/root/.hex \
    --mount=type=cache,id=mix-rebar3,target=/root/.cache/rebar3 \
    set -e; \
    if [ -n "${GITHUB_TOKEN:-}" ]; then \
      auth_header="$(printf 'x-access-token:%s' "$GITHUB_TOKEN" | base64 | tr -d '\n')"; \
      export GIT_CONFIG_COUNT=1; \
      export GIT_CONFIG_KEY_0='http.https://github.com/.extraheader'; \
      export GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $auth_header"; \
    fi; \
    attempts=0; \
    until mix deps.get --only $MIX_ENV; do \
      attempts=$((attempts + 1)); \
      if [ $attempts -ge 3 ]; then \
        echo "mix deps.get failed after $attempts attempts" >&2; \
        exit 1; \
      fi; \
      sleep 5; \
    done

# Config files must be present before compiling dependencies. All three
# managed envs (prod/can/stag) ship in the image so the runtime can
# select one via TUIST_DEPLOY_ENV, but only ${MIX_ENV}.exs is actually
# imported at compile time by config/config.exs.
COPY server/config/config.exs config/
COPY server/config/prod.exs server/config/can.exs server/config/stag.exs config/

RUN mix deps.compile --skip-local-deps
# Prefetch CLDR locale JSON before the full-locale compile so ex_cldr does not
# fall back to rate-limited raw.githubusercontent.com downloads. Authenticate
# via a BuildKit secret (never baked into a layer) to lift the unauthenticated
# rate ceiling; the script stays unauthenticated when no secret is mounted
# (local builds). The `env=` secret target needs the built-in Dockerfile
# frontend >= 1.10 (BuildKit 0.16 / Docker Engine 27.3, Sep 2024) — every CI
# path here provisions a current BuildKit via setup-buildx-action, so no
# `# syntax=` pin (and its Docker Hub frontend pull) is needed.
RUN --mount=type=secret,id=github_token,env=GITHUB_TOKEN \
    mise/tasks/cldr/prefetch-locale-data.sh

# ========================================
# Stage 3: Main application builder
# ========================================
FROM deps-builder AS compiled

COPY tuist_common /tuist_common
COPY tuist_ex /tuist_ex
COPY noora /noora
COPY condukt/lib /condukt/lib
COPY condukt/priv /condukt/priv
COPY mldsa/Makefile /mldsa/Makefile
COPY mldsa/lib /mldsa/lib
COPY mldsa/c_src /mldsa/c_src
COPY server/priv priv
COPY skills/skills priv/static/skills
COPY server/assets assets
COPY server/native native

# Xcode example READMEs needed by Tuist.Docs.Loader in source and release paths
COPY examples/xcode /examples/xcode
COPY examples/xcode priv/examples/xcode

COPY server/lib lib
# Erlang sources, such as the tuist_dist_epmd module rel/env.sh names with
# -epmd_module once TLS distribution is on.
COPY server/src src

# Colocated hooks and CSS (phoenix-colocated) are written only when their module
# compiles, so restored project builds without them would drop those modules'
# assets from the bundles. Snapshots without the folder are not restored.
RUN --mount=type=bind,from=mix-cache,source=/,target=/mix-cache \
    mkdir -p "_build/${MIX_ENV}/lib" && \
    if [ -d /mix-cache/phoenix-colocated ]; then \
      cp -a /mix-cache/_build/. "_build/${MIX_ENV}/lib/" && \
      cp -a /mix-cache/phoenix-colocated "_build/${MIX_ENV}/phoenix-colocated"; \
    fi && \
    mix compile --warnings-as-errors

# Keep fetched dependencies layer-cached; retain only the four local projects
# and their colocated assets.
# Export before assets/release so the snapshot never contains an old release.
FROM scratch AS mix-cache-export
ARG MIX_ENV=prod
COPY --from=compiled /app/_build/${MIX_ENV}/lib/tuist/ /_build/tuist/
COPY --from=compiled /app/_build/${MIX_ENV}/lib/tuist_common/ /_build/tuist_common/
COPY --from=compiled /app/_build/${MIX_ENV}/lib/tuist_ex/ /_build/tuist_ex/
COPY --from=compiled /app/_build/${MIX_ENV}/lib/noora/ /_build/noora/
COPY --from=compiled /app/_build/${MIX_ENV}/phoenix-colocated/ /phoenix-colocated/

FROM compiled AS builder

COPY server/config/runtime.exs config/
COPY server/rel rel

COPY --from=npm-deps /app/node_modules /app/node_modules
COPY --from=npm-deps /noora/priv/static /noora/priv/static
COPY --from=npm-deps /noora/node_modules /noora/node_modules
RUN mix assets.deploy

RUN mix release

# ========================================
# Stage: Release with parser
# Places the Swift parser executable under the release's tuist app priv dir,
# where Tuist.Processor.XCActivityLogParser looks it up at runtime.
# ========================================
FROM builder AS release-with-parser

COPY --from=swift-artifacts /xcactivitylog-parser /tmp/nif/xcactivitylog-parser

RUN TUIST_REL_DIR=$(ls -d /app/_build/${MIX_ENV}/rel/tuist/lib/tuist-*) && \
    mkdir -p "$TUIST_REL_DIR/priv/native" && \
    cp /tmp/nif/xcactivitylog-parser "$TUIST_REL_DIR/priv/native/" && \
    chmod +x "$TUIST_REL_DIR/priv/native/xcactivitylog-parser"

# ========================================
# Stage: Common runtime
# ========================================
FROM debian-${DEBIAN_SUITE} AS runner-base

# Builds that pass APT_CACHE_BUST rebuild the apt layer so `apt-get upgrade`
# picks up the latest security patches. Deployed images pass the ISO week, so
# the layer is rebuilt once a week (and when the runner image changes): that
# week's deploys share it and nodes pull it once, while Debian security fixes
# still reach production within a week. When the image scan flags a fix Debian
# published after that week's layer was built, bump `apt-layer-revision` below
# to rebuild the layer on the next deploy.
ARG APT_CACHE_BUST=0
# Trixie no longer packages libncurses5; OTP links ncurses 6 (libtinfo6).
ARG DEBIAN_SUITE
RUN : "APT_CACHE_BUST=${APT_CACHE_BUST} apt-layer-revision=7" \
  && if [ "$DEBIAN_SUITE" = bookworm ]; then ncurses=libncurses5; else ncurses=libncurses6; fi \
  && apt-get update -y && \
  apt-get upgrade -y && \
  apt-get install -y curl build-essential chromium fonts-noto-cjk fonts-noto-core gcc wget libvips libstdc++6 openssl "$ncurses" locales ca-certificates postgresql-client zip unzip git tini \
  && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
  && update-ca-certificates \
  && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

# Runtime Open Graph image rendering launches Chromium as `nobody`, whose home is
# `/nonexistent`. Route it through a wrapper that exports a writable HOME so
# `--headless=new` can bind its DevTools port instead of timing out. See
# server/rel/og-chromium for the full rationale.
COPY server/rel/og-chromium /usr/local/bin/og-chromium
RUN chmod +x /usr/local/bin/og-chromium
ENV TUIST_OG_IMAGE_CHROME_PATH=/usr/local/bin/og-chromium

WORKDIR "/app"
RUN chown nobody /app

ARG MIX_ENV=prod
ARG TUIST_HOSTED=1
ARG TUIST_VERSION=0.0.0
ARG EMBED_CLICKHOUSE=false
ENV MIX_ENV=$MIX_ENV
ENV TUIST_HOSTED=$TUIST_HOSTED
ENV TUIST_VERSION=$TUIST_VERSION

# Swift runtime libs the parser links against. Small (~20 MB) but carried by
# every release image because any pod may run in processor mode
# (TUIST_PROCESSOR_MODE=true) and spawn the xcactivitylog parser.
COPY --from=swift-artifacts /swift-libs/ /usr/local/lib/
RUN ldconfig

# Release taken from release-with-parser so xcactivitylog-parser is already
# under lib/tuist-<vsn>/priv/native where Tuist.Processor.XCActivityLogParser
# expects it.
COPY --from=release-with-parser --chown=nobody:root /app/_build/${MIX_ENV}/rel/tuist ./

# Runtime secrets are read from the environment (1Password via ESO in managed
# envs), not from a baked-in encrypted blob — there's nothing to copy here.

# Optionally embed ClickHouse for environments without a separate ClickHouse service
# (e.g. preview environments). Set EMBED_CLICKHOUSE=true to enable. The build
# fails unless the keyring holds exactly ClickHouse's signing key.
RUN if [ "$EMBED_CLICKHOUSE" = "true" ]; then \
  echo "Installing embedded ClickHouse..."; \
  curl -fsSL 'https://packages.clickhouse.com/rpm/lts/repodata/repomd.xml.key' | gpg --dearmor -o /usr/share/keyrings/clickhouse-keyring.gpg && \
  [ "$(gpg --show-keys --with-colons /usr/share/keyrings/clickhouse-keyring.gpg | awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }')" = 3A9EA1193A97B548BE1457D48919F6BD2B48D754 ] && \
  echo "deb [signed-by=/usr/share/keyrings/clickhouse-keyring.gpg] https://packages.clickhouse.com/deb stable main" > /etc/apt/sources.list.d/clickhouse.list && \
  apt-get update && \
  DEBIAN_FRONTEND=noninteractive apt-get install -y clickhouse-server clickhouse-client && \
  apt-get clean && rm -rf /var/lib/apt/lists/* && \
  mkdir -p /var/lib/clickhouse/coordination/log /var/lib/clickhouse/coordination/snapshots && \
  chown -R nobody:nogroup /var/lib/clickhouse /var/log/clickhouse-server /etc/clickhouse-server; \
  fi

COPY server/clickhouse-preview-config.xml /tmp/clickhouse-preview-config.xml
RUN if [ "$EMBED_CLICKHOUSE" = "true" ]; then \
  cp /tmp/clickhouse-preview-config.xml /etc/clickhouse-server/config.d/preview.xml; \
  fi && rm -f /tmp/clickhouse-preview-config.xml

# ========================================
# Stage: Default runtime
# Boots as web server by default; set TUIST_PROCESSOR_MODE=true to run as an
# Oban processor pod (queue consumer, no web endpoint). The Swift parser ships
# in runner-base, so no extra overlay is required for either role.
# ========================================
FROM runner-base AS runner

USER nobody

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
  CMD curl -fsS http://127.0.0.1:8080/ready || exit 1

ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sh", "-c", "/app/bin/start"]
