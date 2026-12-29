# Tag and digest change in the same edit: Docker pulls by the digest alone.
ARG BUILDER_IMAGE=hexpm/elixir:1.20.5-erlang-29.2-debian-trixie-20261123-slim@sha256:0f79ca207fc3e2974f95b5f820361dd771262d91217e9ac4d62a91483fee6b05
ARG RUNNER_IMAGE=debian:trixie-20261123-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0

FROM scratch AS certificate-trust
COPY infra/certificate-trust/pem-store.sh infra/certificate-trust/policy.json /

FROM ${BUILDER_IMAGE} AS builder

RUN apt-get update -y && apt-get install -y build-essential git zip ca-certificates \
	&& sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
	&& update-ca-certificates \
	&& apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

ENV HEX_CACERTS_PATH=/etc/ssl/certs/ca-certificates.crt
ENV REBAR_OFFLINE=1
WORKDIR /app

RUN mix local.hex --force && \
	mix local.rebar --force

ENV MIX_ENV="prod"

COPY registry/mix.exs registry/mix.lock ./

# Copy tuist_common for path dependency
COPY tuist_common /tuist_common

RUN mix deps.get --only $MIX_ENV
RUN mkdir config

COPY registry/config/config.exs registry/config/${MIX_ENV}.exs config/
RUN mix deps.compile

COPY registry/lib lib

RUN mix compile

COPY registry/config/runtime.exs config/

COPY registry/rel rel
COPY registry/priv priv
RUN mix release

FROM ${RUNNER_IMAGE}

# `apt-get upgrade` installs the security fixes published since the pinned
# Debian snapshot was built.
RUN apt-get update -y && \
	apt-get upgrade -y && \
	apt-get install -y libstdc++6 openssl locales ca-certificates \
	&& sed -i -e 's|^mozilla/emSign_ECC_Root_CA_-_G3.crt|!&|' -e 's|^mozilla/Comodo_AAA_Services_root.crt|!&|' /etc/ca-certificates.conf \
	&& update-ca-certificates \
	&& apt-get clean && rm -f /var/lib/apt/lists/*_*
RUN --mount=type=bind,from=certificate-trust,target=/certificate-trust bash /certificate-trust/pem-store.sh check /etc/ssl/certs/ca-certificates.crt

RUN sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen && locale-gen

ENV LANG=en_US.UTF-8
ENV LANGUAGE=en_US:en
ENV LC_ALL=en_US.UTF-8

RUN groupadd -g 990 tuist_registry && useradd -u 990 -g tuist_registry tuist_registry

WORKDIR "/app"

ENV MIX_ENV="prod"

COPY --from=builder --chown=tuist_registry:tuist_registry /app/_build/${MIX_ENV}/rel/tuist_registry ./

USER tuist_registry

CMD ["/app/bin/tuist_registry", "start"]
