#!/usr/bin/env bash
#MISE description="Revert Pulse's Kafka WAL TLS (cluster.kafka.tls) at runtime, without a deploy, and cap the mode on later deploys"
#USAGE arg "<env>" help="staging | canary | production"
#USAGE arg "<cap>" help="quorum-serve (controller voters back on plaintext 9093) | internal (also drop the SSL controller listener 9095) | use (brokers replicate over plaintext 9092 again) | serve (also WAL clients back to plaintext 9092) | off (also stop the brokers' SSL listener) | clear (remove the cap)"
set -euo pipefail

# The runtime revert of cluster.kafka.tls (infra/helm/pulse/README.md, "Kafka
# WAL TLS"). It never needs a push, an image or a deploy:
#
#   quorum-serve
#          brokers running `quorum` restart one at a time with the controller
#          voters back on plaintext 9093, keeping SSL 9095 open for peers
#          that have not restarted yet. Every lower cap does this first.
#   internal
#          then brokers running `quorum-serve` restart one at a time without
#          the SSL controller listener. Every lower cap does this first.
#   use    brokers running `internal` restart one at a time and replicate over
#          plaintext 9092 again, each waiting until no partition is
#          under-replicated. The WAL clients stay on 9094. Every lower cap
#          does this first.
#   serve  metasrv and the datanodes restart onto config.toml, which reaches
#          the brokers on plaintext 9092. The brokers keep their SSL listener.
#   off    serve, then the brokers restart one at a time without the SSL
#          listener, each waiting until no partition is under-replicated.
#   clear  Deletes the cap. Running pods keep what they started with; the next
#          deploy renders the values' mode again (the chart refuses `use`
#          from a capped `off`: cap `serve` first).
#
# The quorum caps are PULSE_KAFKA_QUORUM_TLS_CAP (serve or off), the others
# PULSE_KAFKA_TLS_CAP, both in ConfigMap pulse-kafka-tls-override, which
# Helm never renders. The pods read it through envFrom when they start, and
# the chart reads it with `lookup` and renders the capped mode, so every later
# deploy keeps the revert. The script also lowers the pulse-kafka StatefulSet's
# tuist.dev/kafka-tls-mode annotation, so the chart's one-step check compares
# the next deploy with what actually runs.

env=$1
cap=$2
case "$env" in staging | canary | production) ;; *) echo "unknown env $env" >&2; exit 2 ;; esac
case "$cap" in quorum-serve | internal | use | serve | off | clear) ;; *) echo "cap must be quorum-serve, internal, use, serve, off or clear" >&2; exit 2 ;; esac

ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
namespace=observability
override=pulse-kafka-tls-override
context=${KUBE_CONTEXT-tuist-k8s-$env}
kubectl_args=()
[ -n "$context" ] && kubectl_args=(--context "$context")
k() { kubectl "${kubectl_args[@]}" -n "$namespace" "$@"; }
started=$(date +%s)
say() { echo "[$(($(date +%s) - started))s] $*"; }

if [ "$cap" = clear ]; then
  k delete configmap "$override" --ignore-not-found >/dev/null
  say "cap removed; restarted pods and the next deploy use cluster.kafka.tls.mode from the values"
  exit 0
fi

previous=$(k get configmap "$override" -o jsonpath='{.data.PULSE_KAFKA_TLS_CAP}' 2>/dev/null || true)
set_cap() { # <cap>; the cap first: a deploy that starts now already renders it,
  # and every pod that starts from here on reads it.
  k get configmap "$override" >/dev/null 2>&1 || k create configmap "$override" >/dev/null
  k patch configmap "$override" --type merge -p "{\"data\":{\"PULSE_KAFKA_TLS_CAP\":\"$1\"}}" >/dev/null
  say "cap $1 set in $namespace/$override"
}

set_quorum_cap() { # <serve|off>
  k get configmap "$override" >/dev/null 2>&1 || k create configmap "$override" >/dev/null
  k patch configmap "$override" --type merge -p "{\"data\":{\"PULSE_KAFKA_QUORUM_TLS_CAP\":\"$1\"}}" >/dev/null
  say "quorum cap $1 set in $namespace/$override"
}

# The brokers, one at a time from the highest ordinal. Deleting a pod restarts it
# on the same template, so it only rereads the cap.
under_replicated() { # <pod>; prints a count, or "unknown" when Kafka did not answer
  local out
  out=$(k exec "$1" -c kafka -- env KAFKA_HEAP_OPTS=-Xmx128m LOG_DIR=/tmp/logs \
    /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --describe --under-replicated-partitions 2>/dev/null) ||
    { echo unknown; return 0; }
  grep -c 'Topic:' <<< "$out" || true
}
roll_brokers() { # <what the restarted broker no longer does>
  local replicas ordinal pod uid now left
  replicas=$(k get statefulset pulse-kafka -o jsonpath='{.spec.replicas}')
  for ((ordinal = replicas - 1; ordinal >= 0; ordinal--)); do
    pod=pulse-kafka-$ordinal
    uid=$(k get pod "$pod" -o jsonpath='{.metadata.uid}' 2>/dev/null || true)
    k delete pod "$pod" --wait=false >/dev/null
    for _ in $(seq 1 120); do
      now=$(k get pod "$pod" -o jsonpath='{.metadata.uid}' 2>/dev/null || true)
      [ -n "$now" ] && [ "$now" != "$uid" ] && break
      sleep 5
    done
    k wait --for=condition=Ready "pod/$pod" --timeout=10m >/dev/null
    # Ready only means 9092 accepts connections; the next restart waits until
    # this broker is back in every ISR, or min.insync.replicas=2 refuses writes.
    for _ in $(seq 1 120); do
      [ "$(under_replicated "$pod")" = 0 ] && break
      sleep 5
    done
    left=$(under_replicated "$pod")
    [ "$left" = 0 ] || { say "$pod: $left partitions still under-replicated; stopping before the next broker" >&2; exit 1; }
    say "$pod restarted $1"
  done
}
live() { k get statefulset pulse-kafka -o jsonpath='{.metadata.annotations.tuist\.dev/kafka-tls-mode}'; }

# The controller quorum steps down one roll at a time: voters back to 9093
# while every node still serves 9095, then 9095 goes. A node on either side of
# a roll reaches the others, so the quorum keeps its majority throughout.
if [ "$(live)" = quorum ]; then
  set_quorum_cap serve
  roll_brokers "with the controller voters on plaintext 9093"
  k annotate statefulset pulse-kafka tuist.dev/kafka-tls-mode=quorum-serve --overwrite >/dev/null
elif [ "$cap" = quorum-serve ]; then
  set_quorum_cap serve
fi
if [ "$cap" != quorum-serve ]; then
  if [ "$(live)" = quorum-serve ]; then
    set_quorum_cap off
    roll_brokers "without the SSL controller listener"
    k annotate statefulset pulse-kafka tuist.dev/kafka-tls-mode=internal --overwrite >/dev/null
  elif [ "$cap" = internal ]; then
    set_quorum_cap off
  fi
fi
if [ "$cap" = quorum-serve ] || [ "$cap" = internal ]; then
  say "done: Pulse Kafka TLS capped at $cap in $env"
  exit 0
fi

# Brokers replicating over SSL (internal) go back to plaintext replication
# before anything else: a broker that later drops its SSL listener must not
# have peers still fetching from it there.
if [ "$(live)" = internal ]; then
  set_cap use
  roll_brokers "replicating over plaintext 9092"
  k annotate statefulset pulse-kafka tuist.dev/kafka-tls-mode=use --overwrite >/dev/null
  [ "$cap" = use ] || set_cap "$cap"
else
  set_cap "$cap"
fi

# The WAL clients. Only a `use` or `internal` render gives them config-kafka-tls.toml.
if [ "$cap" != use ] && [ -n "$(k get configmap pulse-metasrv-config -o jsonpath='{.data.config-kafka-tls\.toml}' 2>/dev/null)" ]; then
  k rollout restart deployment/pulse-metasrv >/dev/null
  k rollout status deployment/pulse-metasrv --timeout=15m >/dev/null
  say "metasrv restarted onto plaintext 9092"
  # Where the chart holds the datanodes (drainedRolloutEnvironments), the
  # restart waits for pulse-datanode-rollout.sh, which moves each datanode's
  # regions away first; elsewhere the StatefulSet rolls itself. The rollout
  # script runs bare `kubectl`: give it this context through a wrapper.
  k rollout restart statefulset/pulse-datanode >/dev/null
  bin=$(mktemp -d)
  trap 'rm -rf "$bin"' EXIT
  printf '#!/bin/sh\nexec %s %s "$@"\n' "$(command -v kubectl)" "${context:+--context $context}" > "$bin/kubectl"
  chmod +x "$bin/kubectl"
  PATH="$bin:$PATH" PULSE_NAMESPACE=$namespace bash "$ROOT/.github/scripts/pulse-datanode-rollout.sh" rollout
  k rollout status statefulset/pulse-datanode --timeout=60m >/dev/null
  say "datanodes restarted onto plaintext 9092"
fi

if [ "$cap" = off ] && [ "$previous" != off ] &&
  [ -n "$(k get configmap pulse-kafka-config -o jsonpath='{.data.ssl\.properties}' 2>/dev/null)" ]; then
  roll_brokers "without the SSL listener"
fi

# The annotation the chart's one-step check reads: lower it to the cap.
case "$cap:$(live)" in
  off:* | serve:use) k annotate statefulset pulse-kafka tuist.dev/kafka-tls-mode="$cap" --overwrite >/dev/null ;;
esac
say "done: Pulse Kafka TLS capped at $cap in $env"
