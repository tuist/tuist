# Find eligible builder and runner images on Docker Hub. We use Ubuntu/Debian
# instead of Alpine to avoid DNS resolution issues in production.
#
# https://hub.docker.com/r/hexpm/elixir/tags?page=1&name=ubuntu
# https://hub.docker.com/_/ubuntu?tab=tags
#
# This file is based on these images:
#
#   - https://hub.docker.com/r/hexpm/elixir/tags - for the build image
#   - https://hub.docker.com/_/debian?tab=tags&page=1&name=bookworm-slim - for the release image
#   - https://pkgs.org/ - resource for finding needed packages
#   - Ex: hexpm/elixir:1.19.7-erlang-28.5.0.10-debian-bookworm-20261123-slim
#
# Tag and digest change in the same edit: Docker pulls by the digest alone.
ARG BUILDER_IMAGE=hexpm/elixir:1.19.7-erlang-28.5.0.10-debian-bookworm-20261123-slim@sha256:e38de83b4a135e49c512773282c941e4dc39e8001a1c82ff2210defc1ee57471
ARG RUNNER_IMAGE=debian:bookworm-20261123-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e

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

FROM node:24-slim@sha256:57701ab7c5e907b8a28c043c4ae5dad66156fc2016bc05602f07d688cf2c0202 AS npm-deps
ENV CI=1
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates && rm -rf /var/lib/apt/lists/*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt
# Replace Node's bundled roots; --use-system-ca would only add the OS roots.
ENV NODE_OPTIONS=--use-openssl-ca \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
COPY --from=aube-builder /aube/target/release/aube /usr/local/bin/aube

COPY package.json aube-lock.yaml /app/noora/
COPY js/ /app/noora/js/
COPY css/ /app/noora/css/
COPY lib/ /app/noora/lib/
COPY mix.exs README.md /app/noora/

WORKDIR /app/noora
RUN aube install

RUN mkdir -p priv/static
RUN aube run build
RUN ./node_modules/.bin/esbuild css/noora.css --bundle --minify --outfile=./priv/static/noora.css

FROM ${BUILDER_IMAGE} AS builder

# install build dependencies
RUN apt-get update -y && apt-get install -y build-essential git ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

ENV HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt
ENV REBAR_OFFLINE=1
# prepare build dir - mirror local layout: noora at /app, storybook at /app/storybook
WORKDIR /app/storybook

# install hex + rebar
RUN mix local.hex --force && \
    mix local.rebar --force

# set build ENV
ENV MIX_ENV="prod"

COPY storybook/mix.exs storybook/mix.lock ./
RUN mkdir config

# copy compile-time config files before we compile dependencies
# to ensure any relevant config change will trigger the dependencies
# to be re-compiled.
COPY storybook/config/config.exs storybook/config/${MIX_ENV}.exs config/

# Copy pre-built noora assets from npm-deps stage (path: ".." resolves to /app)
COPY --from=npm-deps /app/noora /app

RUN mix deps.get --only $MIX_ENV

RUN mix deps.compile

COPY storybook/priv priv

COPY storybook/lib lib

COPY storybook/storybook storybook

COPY storybook/assets assets

RUN mix assets.deploy

# Compile the release
RUN mix compile

# Changes to config/runtime.exs don't require recompiling the code
COPY storybook/config/runtime.exs config/

COPY storybook/rel rel
RUN mix release

# start a new build stage so that the final image will only contain
# the compiled release and other runtime necessities
FROM ${RUNNER_IMAGE}

RUN apt-get update -y && \
    apt-get install -y libstdc++6 openssl libncurses5 locales ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

# Set the locale
RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen

ENV LANG en_US.UTF-8
ENV LANGUAGE en_US:en
ENV LC_ALL en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

# set runner ENV
ENV MIX_ENV="prod"

# Only copy the final release from the build stage
COPY --from=builder --chown=nobody:root /app/storybook/_build/${MIX_ENV}/rel/noora_storybook ./

USER nobody

CMD ["/app/bin/server"]
