#!/usr/bin/env bash
# Builds ghcr.io/tuist/kafka:<KAFKA_VERSION>-tuist.<TUIST_BUILD>, starts a
# one-node KRaft broker from it on each of its JREs with TLS 1.3 listeners,
# checks that Kafka's own tools work over TLS and which group an OpenSSL
# client negotiates (X25519MLKEM768 on Temurin 25, X25519 on the Temurin 21
# kept for the revert), and writes the image reference to <out>/image.env.
set -euo pipefail
out=${1:?usage: build.sh <output directory>}
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
source "$here/source.env"
image="ghcr.io/tuist/kafka:${KAFKA_VERSION}-tuist.${TUIST_BUILD}"
mkdir -p "$out"

docker build \
  --build-arg "KAFKA_IMAGE=$KAFKA_IMAGE" \
  --build-arg "JRE_IMAGE=$JRE_IMAGE" \
  --build-arg "JAVA_VERSION=$JAVA_VERSION" \
  --label "org.opencontainers.image.source=https://github.com/tuist/tuist" \
  --label "org.opencontainers.image.revision=${TUIST_REVISION:-unknown}" \
  --tag "$image" "$here"

java_version=$(docker run --rm --entrypoint java "$image" --version)
echo "$java_version"
grep -q "Temurin-${JAVA_VERSION#jdk-}" <<<"$java_version"
kafka_version=$(docker run --rm --entrypoint /opt/kafka/bin/kafka-topics.sh "$image" --version)
echo "$kafka_version"
grep -q "^${KAFKA_VERSION}" <<<"$kafka_version"

tls=$(mktemp -d)
name="kafka-image-check-$$"
trap 'docker rm -f "$name" >/dev/null 2>&1 || true; rm -rf "$tls"' EXIT
chmod 0755 "$tls"
docker run --rm -v "$tls:/tls" "$CHECK_IMAGE" sh -ec '
apk add --no-cache -q openssl >/dev/null
cd /tls
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
  -subj /CN=localhost -addext subjectAltName=DNS:localhost -keyout key.pem -out tls.crt 2>/dev/null
openssl pkcs8 -topk8 -nocrypt -in key.pem | cat - tls.crt > keystore.pem
chmod 0644 key.pem tls.crt keystore.pem'

# Starts a one-node broker on the JRE at $1 with the same SSL settings as the
# chart's ssl.properties (controller and inter-broker links on TLS, as in
# `quorum`), runs Kafka's client over TLS, and checks that a default OpenSSL
# 3.5 client negotiates group $2 on 9094 and 9095.
check_broker() {
  local java_home=$1 group=$2
  docker rm -f "$name" >/dev/null 2>&1 || true
  docker run -d --name "$name" -v "$tls:/tls:ro" -e LOG_DIR=/tmp/logs \
    -e JAVA_HOME="$java_home" -e PATH="$java_home/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    --entrypoint sh "$image" -ec '
cat > /tmp/server.properties <<EOF
process.roles=broker,controller
node.id=0
controller.quorum.voters=0@localhost:9095
listeners=PLAINTEXT://localhost:9092,SSL://localhost:9094,CONTROLLER_SSL://localhost:9095
advertised.listeners=PLAINTEXT://localhost:9092,SSL://localhost:9094
listener.security.protocol.map=PLAINTEXT:PLAINTEXT,SSL:SSL,CONTROLLER_SSL:SSL
controller.listener.names=CONTROLLER_SSL
inter.broker.listener.name=SSL
log.dirs=/tmp/data
offsets.topic.replication.factor=1
ssl.keystore.type=PEM
ssl.keystore.location=/tls/keystore.pem
ssl.truststore.type=PEM
ssl.truststore.location=/tls/tls.crt
ssl.client.auth=none
ssl.enabled.protocols=TLSv1.3
ssl.protocol=TLSv1.3
EOF
/opt/kafka/bin/kafka-storage.sh format --cluster-id BU3lmXwlRG6RgWY0S-ihGg --config /tmp/server.properties
exec /opt/kafka/bin/kafka-server-start.sh /tmp/server.properties' >/dev/null

  local client='security.protocol=SSL
ssl.truststore.type=PEM
ssl.truststore.location=/tls/tls.crt'
  for _ in $(seq 60); do
    if docker exec "$name" sh -c "printf '%s\n' '$client' > /tmp/client.properties && /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9094 --command-config /tmp/client.properties --create --if-not-exists --topic check --partitions 1 --replication-factor 1" >/dev/null 2>&1; then
      break
    fi
    sleep 2
  done
  docker exec "$name" /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9094 --command-config /tmp/client.properties --describe --topic check ||
    { docker logs "$name" 2>&1 | tail -50; exit 1; }
  # The broker's own java binary, to prove which JRE served the handshakes.
  local java_bin
  java_bin=$(docker exec "$name" sh -c 'for p in /proc/[0-9]*; do if tr "\0" " " < "$p/cmdline" | grep -q kafka.Kafka; then readlink "$p/exe"; break; fi; done')
  echo "broker runs $java_bin"
  [[ "$java_bin" == "$java_home/"* ]]

  local port handshake
  for port in 9094 9095; do
    handshake=$(docker run --rm --network "container:$name" "$CHECK_IMAGE" sh -ec \
      "apk add --no-cache -q openssl >/dev/null && openssl s_client -connect localhost:$port -servername localhost -tls1_3 </dev/null 2>&1" || true)
    if ! grep -q '^New, TLSv1.3' <<<"$handshake" ||
      ! grep -qE "(Negotiated TLS1.3 group|Peer Temp Key): ${group}(,|$)" <<<"$handshake"; then
      echo "$handshake"
      echo "::error::$java_home: port $port did not negotiate $group"
      exit 1
    fi
    echo "$java_home port $port: $(grep -m1 -E 'Negotiated TLS1.3 group|Peer Temp Key' <<<"$handshake")"
  done
}

check_broker /opt/java/openjdk X25519MLKEM768
# The chart's revert switch (PULSE_KAFKA_JRE=21) runs the broker on this JRE.
check_broker /opt/java/openjdk-21 X25519

echo "IMAGE=$image" >"$out/image.env"
