{{- define "pulse.validate" -}}
{{- if ne .Release.Namespace "observability" }}
{{- fail "pilot must be in observability" }}
{{- end }}
{{- if not (has .Values.environment (list "staging" "canary" "production" "management")) }}
{{- fail "Pulse requires an explicit managed environment" }}
{{- end }}
{{- if or (ne .Values.storage.bucket (include "pulse.bucket" .)) (ne .Values.storage.prefix (include "pulse.prefix" .)) }}
{{- fail "Pulse must use the selected environment's bucket and isolated prefix" }}
{{- end }}
{{- if not (has .Values.topology (list "standalone" "cluster")) }}
{{- fail "Pulse topology must be standalone or cluster" }}
{{- end }}
{{- if and (ne .Values.environment "management") (ne .Values.topology "cluster") }}
{{- fail "workload-cluster Pulse must use the distributed cluster topology" }}
{{- end }}
{{- if not (has .Values.migration.standalone (list "" "serving" "draining")) }}
{{- fail "migration.standalone must be empty, serving or draining" }}
{{- end }}
{{- if and .Values.migration.standalone (not (has .Values.environment (list "staging" "canary"))) }}
{{- fail "only staging and canary migrate from a standalone backend" }}
{{- end }}
{{- if and (eq .Values.environment "management") (or (ne .Values.topology "standalone") (not .Values.persistence.hostPath) (not .Values.nodeSelector)) }}
{{- fail "management Pulse is standalone on a hostPath volume pinned with nodeSelector" }}
{{- end }}
{{- if and (eq .Values.topology "cluster") (or (lt (int .Values.cluster.frontend.replicas) 2) (lt (int .Values.cluster.datanode.replicas) 3)) }}
{{- fail "cluster topology needs at least 2 frontends and 3 datanodes" }}
{{- end }}
{{- $tlsMode := include "pulse.tlsMode" . }}
{{- if not (has $tlsMode (list "off" "serve" "only")) }}
{{- fail (printf "tls.mode.%s must be off, serve or only, got %q" .Values.environment $tlsMode) }}
{{- end }}
{{- if and (ne $tlsMode "off") (ne .Values.topology "cluster") }}
{{- fail "tls.mode applies to the cluster topology only" }}
{{- end }}
{{- /* One step per deploy: a jump would cut off clients still on the old step. */}}
{{- $live := lookup "apps/v1" "Deployment" .Release.Namespace "pulse-frontend" }}
{{- if and $live (not .Values.tls.allowModeJump) }}
{{- $liveMode := get ($live.metadata.annotations | default dict) "tuist.dev/tls-mode" | default "off" }}
{{- if and (eq $liveMode "off") (eq $tlsMode "only") }}
{{- fail "tls.mode moves from off to only, which would refuse every plaintext client at once. Deploy serve first and move the clients." }}
{{- end }}
{{- if and (eq $liveMode "only") (eq $tlsMode "off") }}
{{- fail "tls.mode moves from only to off, which would refuse every client already on https://. Deploy serve first and move the clients back." }}
{{- end }}
{{- end }}
{{- $kafkaMode := include "pulse.kafkaTlsOverlay" . }}
{{- if not (has $kafkaMode (list "off" "serve" "use" "internal" "quorum-serve" "quorum")) }}
{{- fail (printf "cluster.kafka.tls.mode.%s must be off, serve, use, internal, quorum-serve or quorum, got %q" .Values.environment $kafkaMode) }}
{{- end }}
{{- if and (ne $kafkaMode "off") (ne .Values.topology "cluster") }}
{{- fail "cluster.kafka.tls.mode applies to the cluster topology only" }}
{{- end }}
{{- $cap := include "pulse.kafkaTlsCap" . }}
{{- if not (has $cap (list "" "off" "serve" "use")) }}
{{- fail (printf "PULSE_KAFKA_TLS_CAP in ConfigMap pulse-kafka-tls-override must be off, serve or use, got %q" $cap) }}
{{- end }}
{{- $quorumCap := include "pulse.kafkaQuorumTlsCap" . }}
{{- if not (has $quorumCap (list "" "off" "serve")) }}
{{- fail (printf "PULSE_KAFKA_QUORUM_TLS_CAP in ConfigMap pulse-kafka-tls-override must be off or serve, got %q" $quorumCap) }}
{{- end }}
{{- /* One step per deploy, compared with what the brokers run (the
annotation, which the cap script also lowers): off to use would restart the
clients onto a listener the brokers may not have yet. */}}
{{- $kafka := lookup "apps/v1" "StatefulSet" .Release.Namespace "pulse-kafka" }}
{{- if $kafka }}
{{- $liveKafka := get ($kafka.metadata.annotations | default dict) "tuist.dev/kafka-tls-mode" | default "off" }}
{{- $nextKafka := include "pulse.kafkaTlsMode" . }}
{{- if and (eq $liveKafka "off") (eq $nextKafka "use") }}
{{- fail "cluster.kafka.tls.mode moves from off to use, which would move the WAL clients to a listener the brokers do not run yet. Deploy serve first (or cap it: mise run k8s:pulse-kafka-tls-cap <env> serve)." }}
{{- end }}
{{- if and (has $liveKafka (list "use" "internal" "quorum-serve" "quorum")) (eq $nextKafka "off") }}
{{- fail (printf "cluster.kafka.tls.mode moves from %s to off, which would stop the brokers' SSL listener while the WAL clients or the other brokers may still use it. Deploy serve first." $liveKafka) }}
{{- end }}
{{- if and (eq $nextKafka "internal") (not (has $liveKafka (list "use" "internal" "quorum-serve"))) }}
{{- fail (printf "cluster.kafka.tls.mode moves from %s to internal. Deploy use first, so the clients' move and the brokers' move are separate steps; from quorum, deploy quorum-serve first." $liveKafka) }}
{{- end }}
{{- /* The controller quorum changes protocol in two rolls: quorum-serve adds
the SSL controller listener on every node, then quorum moves the voters to it.
Each roll keeps a majority of voters able to reach each other. */}}
{{- if and (eq $nextKafka "quorum-serve") (not (has $liveKafka (list "internal" "quorum-serve" "quorum"))) }}
{{- fail (printf "cluster.kafka.tls.mode moves from %s to quorum-serve. Deploy internal first." $liveKafka) }}
{{- end }}
{{- if and (eq $nextKafka "quorum") (not (has $liveKafka (list "quorum-serve" "quorum"))) }}
{{- fail (printf "cluster.kafka.tls.mode moves from %s to quorum, which would move the controller voters to a listener their peers do not run yet. Deploy quorum-serve first." $liveKafka) }}
{{- end }}
{{- if and (eq $liveKafka "quorum") (not (has $nextKafka (list "quorum-serve" "quorum"))) }}
{{- fail (printf "cluster.kafka.tls.mode moves from quorum to %s, which would drop the SSL controller listener the other voters still use. Deploy quorum-serve first (or cap it: mise run k8s:pulse-kafka-tls-cap <env> quorum-serve)." $nextKafka) }}
{{- end }}
{{- end }}
{{- end }}

{{/* This environment's TLS mode on the frontends: off, serve or only. */}}
{{- define "pulse.tlsMode" -}}
{{- get (.Values.tls.mode | default dict) .Values.environment | default "off" -}}
{{- end }}

{{/*
The `mode` Pulse's TlsOption takes for this environment's tls.mode. It reaches
the frontends as env from ConfigMap `pulse-frontend-tls`, not from
config.toml: Pulse ranks its config file above env, and a value in the file
could not be overridden by `pulse-tls-override`, the ConfigMap an operator
creates to revert a step without a deploy.
*/}}
{{- define "pulse.tlsModeOption" -}}
{{- ternary "require" "prefer" (eq (include "pulse.tlsMode" .) "only") -}}
{{- end }}

{{/* The rest of Pulse's TlsOption for the frontends; `mode` comes from env. */}}
{{- define "pulse.tlsOption" -}}
cert_path = "/etc/pulse/tls/tls.crt"
key_path = "/etc/pulse/tls/tls.key"
watch = true
{{- end }}

{{/* This environment's Kafka TLS mode in the values: off, serve, use,
internal, quorum-serve or quorum. */}}
{{- define "pulse.kafkaTlsOverlay" -}}
{{- get (.Values.cluster.kafka.tls.mode | default dict) .Values.environment | default "off" -}}
{{- end }}

{{/* The operator's runtime cap on the Kafka TLS mode (off, serve, use, or empty),
from ConfigMap `pulse-kafka-tls-override`, which the chart never renders. The
pods read the same key through envFrom when they start, so a cap applies
without a deploy (mise run k8s:pulse-kafka-tls-cap) and every later deploy
keeps it. Empty under `helm template`, which has no cluster. */}}
{{- define "pulse.kafkaTlsCap" -}}
{{- $override := lookup "v1" "ConfigMap" .Release.Namespace "pulse-kafka-tls-override" -}}
{{- if $override }}{{ get ($override.data | default dict) "PULSE_KAFKA_TLS_CAP" }}{{ end -}}
{{- end }}

{{/* The operator's runtime cap on the controller quorum's TLS (off, serve, or
empty), key PULSE_KAFKA_QUORUM_TLS_CAP of the same ConfigMap: serve keeps the
SSL controller listener but puts the voters back on plaintext 9093
(quorum-serve), off also drops the listener (internal). A separate key, so
brokers rendered at `internal` keep replicating over SSL when it is set. */}}
{{- define "pulse.kafkaQuorumTlsCap" -}}
{{- $override := lookup "v1" "ConfigMap" .Release.Namespace "pulse-kafka-tls-override" -}}
{{- if $override }}{{ get ($override.data | default dict) "PULSE_KAFKA_QUORUM_TLS_CAP" }}{{ end -}}
{{- end }}

{{/* The Kafka TLS mode this deploy renders: the values' mode, lowered to the cap. */}}
{{- define "pulse.kafkaTlsMode" -}}
{{- $mode := include "pulse.kafkaTlsOverlay" . -}}
{{- $cap := include "pulse.kafkaTlsCap" . -}}
{{- $quorumCap := include "pulse.kafkaQuorumTlsCap" . -}}
{{- if eq $cap "off" }}off
{{- else if and (eq $cap "serve") (has $mode (list "use" "internal" "quorum-serve" "quorum")) }}serve
{{- else if and (eq $cap "use") (has $mode (list "internal" "quorum-serve" "quorum")) }}use
{{- else if and (eq $quorumCap "off") (has $mode (list "quorum-serve" "quorum")) }}internal
{{- else if and (eq $quorumCap "serve") (eq $mode "quorum") }}quorum-serve
{{- else }}{{ $mode }}
{{- end -}}
{{- end }}

{{/* Where the WAL clients find the CA; only `ca.crt` of Secret pulse-tls-ca is mounted. */}}
{{- define "pulse.kafkaCaPath" -}}
/etc/pulse/kafka-ca/ca.crt
{{- end }}

{{- define "pulse.kafkaCaVolume" -}}
- name: kafka-ca
  secret:
    secretName: pulse-tls-ca
    # Only the CA certificate, never its key.
    items: [{key: ca.crt, path: ca.crt}]
    defaultMode: 0444
    optional: false
{{- end }}

{{/* A WAL client's config.toml moved to the SSL listener (cluster.kafka.tls
mode use). The plaintext file stays beside it as config.toml; a pod starts
on it instead when PULSE_KAFKA_TLS_CAP is set. TOML lets [wal.tls] follow
the other tables. */}}
{{- define "pulse.kafkaTlsClientConfig" -}}
{{ replace ".pulse-kafka.observability.svc.cluster.local:9092\"" ".pulse-kafka.observability.svc.cluster.local:9094\"" . }}
[wal.tls]
server_ca_cert_path = "{{ include "pulse.kafkaCaPath" nil }}"
{{- end }}

{{/* Management shares production's bucket under its own root, which its
key's IAM policy is limited to; production's Pulse owns pulse/. */}}
{{- define "pulse.bucket" -}}
{{ printf "tuist-pulso-%s" (ternary "production" .Values.environment (eq .Values.environment "management")) }}
{{- end }}

{{/* The standalone StatefulSet's pod, apart from the cluster's pods, for
Service `pulse`. Service selectors take plain labels only. */}}
{{- define "pulse.standaloneSelector" -}}
app.kubernetes.io/instance: pulse
statefulset.kubernetes.io/pod-name: pulse-0
{{- end }}

{{/* The same pod for network policies: the only Pulse pod without a component.
Cilium leaves statefulset.kubernetes.io/pod-name out of a pod's identity, so a
policy selecting it never matches and the pod falls back to pulse-internal. */}}
{{- define "pulse.standalonePolicySelector" -}}
matchLabels:
  app.kubernetes.io/instance: pulse
matchExpressions:
  - {key: app.kubernetes.io/component, operator: DoesNotExist}
{{- end }}

{{- define "pulse.prefix" -}}
{{ ternary "management/" "pulse/" (eq .Values.environment "management") }}
{{- end }}

{{/* Environments whose frontends also speak PostgreSQL on 4003, for Grafana's
PostgreSQL data source (SQL alert rules over logs); only the PDC agent may
reach it. The list lives here rather than in values so adding an environment
changes only that environment's config checksums and restarts. */}}
{{- define "pulse.postgres" -}}
{{- if and (eq .Values.topology "cluster") (has .Values.environment (list "staging" "canary" "production")) }}true{{ end }}
{{- end }}

{{- define "pulse.readerNamespace" -}}
{{- if eq .Values.environment "management" }}observability
{{- else }}{{ ternary "tuist" (printf "tuist-%s" .Values.environment) (eq .Values.environment "production") }}
{{- end }}
{{- end }}

{{- define "pulse.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: 1000
runAsGroup: 1000
fsGroup: 1000
seccompProfile:
  type: RuntimeDefault
{{- end }}

{{- define "pulse.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
capabilities:
  drop: [ALL]
{{- end }}

{{/* Spread replicas of one component across general nodes, never two per host. */}}
{{- define "pulse.placement" -}}
nodeSelector:
  node.cluster.x-k8s.io/pool: general
affinity:
  podAntiAffinity:
    requiredDuringSchedulingIgnoredDuringExecution:
      - topologyKey: kubernetes.io/hostname
        labelSelector:
          matchLabels:
            app.kubernetes.io/instance: pulse
            app.kubernetes.io/component: {{ . }}
  {{- if eq . "datanode" }}
    # Server pods burst to their 3-CPU limit. A datanode beside one gets only
    # its request's share when the node saturates, and every log read runs on
    # the datanode leading opentelemetry_logs' one region.
    preferredDuringSchedulingIgnoredDuringExecution:
      - weight: 100
        podAffinityTerm:
          topologyKey: kubernetes.io/hostname
          namespaces: [tuist]
          labelSelector:
            matchLabels:
              app.kubernetes.io/instance: tuist
              app.kubernetes.io/component: server
  {{- end }}
{{- end }}

{{/* Combines the pilot and scoped dashboard identities into one passwd file. */}}
{{- define "pulse.authInit" -}}
{{- if .Values.dashboard.enabled }}
  - name: combine-auth
    image: busybox:1.37.0
    command: [sh, -ec]
    args:
      - 'umask 077; cat /inputs/pilot /inputs/dashboard > /auth/passwd'
    securityContext:
      {{- include "pulse.containerSecurityContext" . | nindent 6 }}
    resources:
      requests: {cpu: 10m, memory: 16Mi}
      limits: {memory: 32Mi}
    volumeMounts:
      - {name: auth-inputs, mountPath: /inputs, readOnly: true}
      - {name: auth, mountPath: /auth}
{{- end }}
{{- end }}

{{- define "pulse.authVolumes" -}}
- name: auth
  {{- if .Values.dashboard.enabled }}
  emptyDir: {medium: Memory, sizeLimit: 1Mi}
- name: auth-inputs
  projected:
    defaultMode: 0440
    sources:
      - secret:
          name: pulse-auth
          items: [{key: passwd, path: pilot}]
      - secret:
          name: pulse-dashboard-auth
          items: [{key: passwd, path: dashboard}]
  {{- else }}
  secret: {secretName: pulse-auth, defaultMode: 0440}
  {{- end }}
{{- end }}

{{/* Who may reach the authenticated HTTP API on port 4000. */}}
{{- define "pulse.apiIngress" -}}
- from:
    - podSelector: {}
  ports:
    - {port: 4000, protocol: TCP}
{{- if .Values.dashboard.enabled }}
{{- if ne .Values.environment "management" }}
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ include "pulse.readerNamespace" . }}
      podSelector:
        matchLabels:
          app.kubernetes.io/component: server
  ports:
    - {port: 4000, protocol: TCP}
{{- end }}
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ include "pulse.readerNamespace" . }}
      podSelector:
        matchLabels:
          {{- if eq .Values.environment "management" }}
          # infra/flux/pulse-pdc: management has no Tuist server or chart.
          app.kubernetes.io/name: pdc-agent
          app.kubernetes.io/instance: pulse
          {{- else }}
          app.kubernetes.io/name: tuist
          app.kubernetes.io/instance: tuist
          {{- end }}
          app.kubernetes.io/component: pdc-agent
  ports:
    - {port: 4000, protocol: TCP}
    {{- if include "pulse.postgres" . }}
    - {port: 4003, protocol: TCP}
    {{- end }}
{{- if ne .Values.environment "management" }}
# Kura, the server's processor and registry sync pods, and the registry post
# their copy of each error to /v1/sentry/ (the tuist chart's sentryPulse).
# The server's web pods already have the rule above; no other producer is
# admitted. hostNetwork Kura pods carry a node's identity and come in through
# pulse-host-ingress.
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: {{ include "pulse.readerNamespace" . }}
      podSelector:
        matchExpressions:
          - key: app.kubernetes.io/component
            operator: In
            values: [processor, swift-registry-sync, registry]
  ports:
    - {port: 4000, protocol: TCP}
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: kura
      podSelector:
        matchLabels:
          app.kubernetes.io/name: kura
  ports:
    - {port: 4000, protocol: TCP}
# The symptoms evaluator (infra/helm/symptoms) reads evidence from the HTTP
# API as its own read-only `symptoms` user (symptomsReader), from its own
# namespace.
- from:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: symptoms-{{ .Values.environment }}
      podSelector:
        matchLabels:
          app.kubernetes.io/name: symptoms
          app.kubernetes.io/component: evaluator
  ports:
    - {port: 4000, protocol: TCP}
{{- end }}
{{- end }}
{{- end }}

{{- define "pulse.logging" -}}
[logging]
level = "info"
log_format = "json"
append_stdout = true
enable_file_logging = false
{{- end }}

{{- define "pulse.svc" -}}
{{ . }}.observability.svc.cluster.local
{{- end }}

{{- define "pulse.peers" -}}
{{- $name := index . 0 -}}{{- $port := index . 1 -}}
{{- $peers := list -}}
{{- range $i := until 3 -}}
{{- $peers = append $peers (printf "\"%s-%d.%s.observability.svc.cluster.local:%d\"" $name $i $name (int $port)) -}}
{{- end -}}
[{{ join ", " $peers }}]
{{- end }}

{{/* Each region keeps the WAL topic it was created with, and metasrv keeps
serving every topic it ever created, so changing this only moves new regions. */}}
{{- define "pulse.walTopicPrefix" -}}
pulse_wal_topic
{{- end }}
