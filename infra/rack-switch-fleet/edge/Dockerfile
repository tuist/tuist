# The image of what runs on a rack's edge node: the rack-edge DaemonSet
# (infra/helm/rack-edge). The tools its scripts call, keepalived, conntrackd, BIRD for a
# site that announces prefixes of its own, and one program of its own:
# rack-tor-console, which reboots a PicOS ToR that zero-touch provisioning
# missed (tor-console/). Of tailscale only the CLI is used, against the node's
# own tailscaled. The rack's boot server runs from the operator's image instead
# (infra/cluster-api-provider-tuist/cmd/rack-boot).
FROM --platform=$BUILDPLATFORM golang:1.26.12-alpine3.24@sha256:331a6c8bb44067c328e5bf9b1dece056b1583432ece8f14fd160166c12fc98ef AS tor-console
ENV GOTOOLCHAIN=local
ARG TARGETOS
ARG TARGETARCH
WORKDIR /src
COPY tor-console/ .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath -ldflags=-s -o /out/rack-tor-console .

FROM alpine:3.22@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f

RUN apk add --no-cache bird2 conntrack-tools dnsmasq ethtool iproute2 nftables keepalived tailscale 'ca-certificates>=20261020-r0' \
    && update-ca-certificates
COPY --from=tor-console /out/rack-tor-console /usr/local/bin/rack-tor-console
