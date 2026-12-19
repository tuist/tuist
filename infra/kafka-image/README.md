# Kafka image

`ghcr.io/tuist/kafka:<version>-tuist.<n>` is upstream's `apache/kafka` image
for the version in `source.env` with its Temurin 21 JRE replaced by the
Temurin 25 JRE in `source.env`. Everything else (Kafka install, user,
entrypoint) is upstream's. `.github/workflows/kafka-image.yml` builds it,
checks it, and publishes from `main`. Tags are immutable: bump `TUIST_BUILD`
for any change.

## Why

Pulse's WAL brokers (`infra/helm/pulse`, `cluster.kafka.image`) speak TLS 1.3
to the Pulse clients, to each other and on the controller quorum. Temurin 21
before 21.0.14 and Temurin 25 before 25.0.5 have no hybrid post-quantum key
exchange, so those links negotiate classical X25519. Temurin 25.0.5 ships
JEP 527 and offers and accepts X25519MLKEM768 by default, so brokers on this
image go hybrid with each other and with Pulse's client, which offers
X25519MLKEM768 first, with no Kafka setting. Kafka 4.3 builds and tests on
Java 25 upstream.

`build.sh` starts a one-node broker from the image with TLS on the broker and
controller listeners, runs Kafka's own client over TLS, and fails unless an
OpenSSL 3.5 client limited to X25519MLKEM768 completes a TLS 1.3 handshake on
both listeners.

The image keeps upstream's `kafka.jsa` and `storage.jsa`, class-data archives
dumped by Java 21 that only upstream's launch script loads. They don't match
this JVM; the chart starts `kafka-server-start.sh` directly and never loads
them.

Drop this image for the first `apache/kafka` release whose JRE is Temurin
25.0.5 or 21.0.14 or later.
