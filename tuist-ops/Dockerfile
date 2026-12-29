# Tag and digest change in the same edit: Docker pulls by the digest alone.
ARG BUILDER_IMAGE=hexpm/elixir:1.20.5-erlang-29.2-debian-trixie-20261123-slim@sha256:0f79ca207fc3e2974f95b5f820361dd771262d91217e9ac4d62a91483fee6b05
ARG RUNNER_IMAGE=debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

FROM scratch AS certificate-trust
COPY infra/certificate-trust/pem-store.sh infra/certificate-trust/policy.json /

FROM ${BUILDER_IMAGE} AS builder

RUN apt-get update -y && apt-get install -y build-essential git ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

ENV HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt
ENV REBAR_OFFLINE=1
WORKDIR /app/tuist-ops

RUN mix local.hex --force && mix local.rebar --force

ENV MIX_ENV="prod"

COPY tuist-ops/mix.exs tuist-ops/mix.lock ./
RUN mkdir config

COPY tuist-ops/config/config.exs tuist-ops/config/${MIX_ENV}.exs config/

RUN mix deps.get --only $MIX_ENV
RUN mix deps.compile

COPY tuist-ops/priv priv
COPY tuist-ops/lib lib
COPY tuist-ops/assets assets

RUN mix compile --warnings-as-errors

# Bundle the operator UI. esbuild resolves Noora from the Hex package's
# prebuilt priv/static/noora.js (no node/npm), and downloads its own
# standalone binary on first run.
RUN mix assets.deploy

COPY tuist-ops/config/runtime.exs config/

COPY tuist-ops/rel rel
RUN mix release

FROM ${RUNNER_IMAGE}

RUN apt-get update -y && \
    apt-get install -y libstdc++6 openssl locales ca-certificates \
    && sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
    && update-ca-certificates \
    && apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

WORKDIR "/app"
RUN chown nobody /app

ENV MIX_ENV="prod"

COPY --from=builder --chown=nobody:root /app/tuist-ops/_build/${MIX_ENV}/rel/tuist_ops ./

USER nobody

CMD ["/app/bin/server"]
