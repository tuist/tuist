{{/*
Shard storage targets (rack and public stores). The server and the
processor both read and write snapshot blobs through them.
*/}}
{{- define "tuist.shardStorageEnv" -}}
{{- if .Values.server.externalSecrets.shardStorage.item }}
- name: TUIST_SHARD_STORAGE_TARGETS
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" . "component" "server-external-secrets") }}
      key: shard-storage-targets
{{- else if .Values.server.externalSecrets.shardStorage.secret }}
# Published by the separate shard-storage release; absent until it syncs.
- name: TUIST_SHARD_STORAGE_TARGETS
  valueFrom:
    secretKeyRef:
      name: {{ .Values.server.externalSecrets.shardStorage.secret }}
      key: targets.json
      optional: true
{{- end }}
{{- with .Values.server.externalSecrets.shardStorage.publicSecret }}
# Published by the separate public (RustFS) store release.
- name: TUIST_PUBLIC_SHARD_STORAGE_TARGETS
  valueFrom:
    secretKeyRef:
      name: {{ . }}
      key: targets.json
      optional: true
{{- end }}
{{- end }}

{{/*
The server container's database, vault, ClickHouse, cluster and integration
environment.
*/}}
{{- define "tuist.serverContainerEnv" }}{{- $objectStorageAccessKey := include "tuist.objectStorageAccessKey" . }}{{- $objectStorageSecretKey := include "tuist.objectStorageSecretKey" . }}{{- $registryRuntimeSecretName := .Values.registry.runtimeSecretName | default (include "tuist.componentName" (dict "root" . "component" "registry-runtime")) }}{{- $secretName := include "tuist.componentName" (dict "root" . "component" "app-secrets") }}
            {{- include "tuist.shardStorageEnv" . | trim | nindent 12 }}
            {{- if eq .Values.postgresql.mode "cnpg" }}
            # Managed CNPG uses the least-privilege runtime role
            # (`tuist_web` by default). Self-hosted chart installs without
            # managedSecrets keep using the owner Secret for backwards
            # compatibility. The service hostname (`<cluster>-rw`) only
            # resolves to the current primary; CNPG fails the Service over
            # during a promotion.
            - name: DATABASE_URL
              valueFrom:
                secretKeyRef:
                  {{- if .Values.server.managedSecrets }}
                  name: {{ include "tuist.cnpgWebRoleSecretName" . }}
                  {{- else }}
                  name: {{ include "tuist.cnpgAppSecretName" . | quote }}
                  {{- end }}
                  key: uri
            {{- include "tuist.cnpgTLSEnv" (dict "root" . "pooled" false) | nindent 12 }}
            {{- if .Values.server.managedSecrets }}
            # The internal Atlas SQL runner logs in as this role on a connection
            # of its own; Tuist.Release grants it every column but credentials.
            # Optional so a missing Secret disables the runner (503) rather than
            # keeping the server from starting.
            - name: TUIST_ATLAS_DB_READONLY_ROLE
              value: {{ .Values.postgresql.cnpg.roles.opsRo.name | quote }}
            - name: TUIST_ATLAS_DB_READONLY_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {{ include "tuist.componentName" (dict "root" . "component" "pg-tuist-ops-ro") }}
                  key: password
                  optional: true
            {{- end }}
            {{- end }}
            - name: TUIST_DATABASE_SCHEMA
              value: {{ .Values.postgresql.schema | quote }}
            {{- if not .Values.server.managedSecrets }}
            {{- if ne .Values.postgresql.mode "cnpg" }}
            {{- include "tuist.externalPostgresqlSecretEnv" . | nindent 12 }}
            - name: DATABASE_URL
              value: {{ include "tuist.databaseUrl" . | quote }}
            - name: TUIST_USE_SSL_FOR_DATABASE
              value: {{ .Values.server.database.ssl | ternary "1" "0" | quote }}
            {{- end }}
            {{- include "tuist.clickhouseUrlEnv" . | nindent 12 }}
            {{- include "tuist.secretKeyBaseEnv" . | nindent 12 }}
            {{- end }}
            {{- with include "tuist.pulseTLSEnv" (dict "root" . "client" "server") }}{{ . | nindent 12 }}{{ end }}
            - name: TUIST_APP_URL
              value: {{ .Values.server.appUrl | quote }}
            - name: TUIST_LOG_LEVEL
              value: {{ .Values.server.logLevel | quote }}
            - name: TUIST_HOSTED
              value: {{ .Values.server.hosted | ternary "1" "0" | quote }}
            {{- if and .Values.accountImages.enabled .Values.accountImages.builderImage }}
            - name: TUIST_ACCOUNT_IMAGE_BUILDER
              value: {{ .Values.accountImages.builderImage | quote }}
            - name: TUIST_ACCOUNT_IMAGE_BUILDER_FLEET
              value: {{ include "tuist.runnersFleetLinuxName" . | quote }}
            {{- if .Values.accountImages.registry.enabled }}
            {{- $registrySecret := .Values.accountImages.registry.auth.existingSecret | default (include "tuist.componentName" (dict "root" . "component" "account-image-registry")) }}
            - name: TUIST_ACCOUNT_IMAGE_REGISTRY_HOST
              value: {{ .Values.accountImages.registry.host | quote }}
            {{- $registry := .Values.accountImages.registry }}
            {{- if and (not $registry.s3.existingSecret) (not $registry.s3.endpoint) (eq .Values.objectStorage.mode "external") (eq $registry.s3.bucket (include "tuist.objectStorageBucketDefault" .)) }}
            # The registry shares the server's own store, so the server can
            # erase deleted images from it.
            - name: TUIST_ACCOUNT_IMAGE_REGISTRY_STORAGE
              value: {{ dict "image" (printf "%s:%s" $registry.image.repository $registry.image.tag) "root_directory" $registry.s3.rootDirectory "region" ($registry.s3.region | default (include "tuist.objectStorageRegion" .)) "endpoint" (include "tuist.objectStorageEndpoint" .) "node_selector" (mergeOverwrite (deepCopy .Values.global.nodeSelector) $registry.nodeSelector) | toJson | quote }}
            {{- end }}
            - name: TUIST_ACCOUNT_IMAGE_SOURCE_BUILDER
              value: {{ .Values.accountImages.sourceBuilderImage | quote }}
            {{- if and .Values.runnersFleetLinux.enabled .Values.runnersFleetLinux.cacheVolumes.enabled }}
            - name: TUIST_ACCOUNT_IMAGE_BUILD_CACHE_URL
              value: {{ printf "http://%s.%s.svc.cluster.local:8090" (include "tuist.componentName" (dict "root" . "component" "runner-cache-volumes")) (include "tuist.runnerCacheVolumesNamespace" .) | quote }}
            - name: TUIST_ACCOUNT_IMAGE_BUILD_CACHE_ROOT
              value: {{ .Values.runnersFleetLinux.cacheVolumes.hostPath | quote }}
            {{- end }}
            {{- range list "signing-key" "signing-cert" "pull-password" }}
            - name: TUIST_ACCOUNT_IMAGE_REGISTRY_{{ . | upper | replace "-" "_" }}
              valueFrom:
                secretKeyRef:
                  name: {{ $registrySecret }}
                  key: {{ . }}
                  # Without it the server still runs; registry pushes and
                  # pulls are refused instead.
                  optional: true
            {{- end }}
            {{- end }}
            {{- end }}
            {{- include "tuist.encryptionCurrentKeyEnv" . | nindent 12 }}
            {{- with .Values.server.config.previousTokensKey.accessUntil }}
            - name: TUIST_SECRET_KEY_TOKENS_PREVIOUS_ACCESS_UNTIL
              value: {{ . | quote }}
            {{- end }}
            {{- if .Values.server.atlasSupportIngest.enabled }}
            - name: TUIST_ATLAS_SUPPORT_INGEST_TOKEN_PATH
              value: /var/run/secrets/atlas-support-ingest/token
            {{- end }}
            {{- if .Values.server.symptoms.enabled }}
            - name: TUIST_SYMPTOMS_TOKEN_PATH
              value: /var/run/secrets/tuist-symptoms-api/token
            - name: TUIST_SYMPTOMS_URL
              value: {{ required "server.symptoms.url is required when server.symptoms.enabled" .Values.server.symptoms.url | quote }}
            - name: TUIST_SYMPTOMS_EVALUATOR_NAMESPACE
              value: {{ required "server.symptoms.evaluatorNamespace is required when server.symptoms.enabled" .Values.server.symptoms.evaluatorNamespace | quote }}
            - name: TUIST_SYMPTOMS_EVALUATOR_SERVICE_ACCOUNT
              value: {{ .Values.server.symptoms.evaluatorServiceAccount | quote }}
            {{- end }}
            - name: TUIST_SSO_REQUIRE_LOGIN_DOMAIN_VERIFICATION
              value: {{ .Values.server.ssoRequireLoginDomainVerification | ternary "true" "false" | quote }}
            {{- if .Values.server.turnstile.enabled }}
            - name: TUIST_TURNSTILE_ENABLED
              value: "1"
            {{- end }}
            {{- if .Values.server.publicPageChallenge.enabled }}
            - name: TUIST_PUBLIC_PAGE_CHALLENGE_ENABLED
              value: "1"
            {{- end }}
            {{- if .Values.server.kuraCapacityAdmission.enabled }}
            - name: TUIST_KURA_CAPACITY_ADMISSION_ENABLED
              value: "1"
            {{- end }}
            {{- if .Values.server.eventsGrpc.enabled }}
            - name: TUIST_ONCE_EVENTS_GRPC
              value: "on"
            - name: TUIST_ONCE_EVENTS_GRPC_PORT
              value: {{ .Values.server.service.grpcTargetPort | default 4001 | quote }}
            {{- $events := include "tuist.serverEventsConfig" . | fromYaml }}
            {{- $scheme := include "tuist.serverEventsScheme" . }}
            {{- if and $events.enabled $events.host }}
            # Discovery doc source of truth for the gRPC hostname. The server's
            # string-prefix fallback (`events.<request-host>`) only lines up on
            # apex deployments; managed envs run on sub-prefix hosts
            # (`staging.tuist.dev`) where the ingress is at
            # `events-staging.tuist.dev` (dash, not dot), so the controller
            # must be told the real ingress hostname rather than deriving one.
            # The scheme follows the ingress's TLS state so a non-TLS
            # self-hosted install advertises `grpc://`, not `grpcs://`.
            - name: TUIST_ONCE_EVENTS_ENDPOINTS
              value: "{{ $scheme }}://{{ $events.host }}"
            {{- end }}
            {{- end }}
            {{- if .Values.server.config.cacheTokenKey.signing }}
            - name: TUIST_CACHE_TOKEN_SIGNING_ENABLED
              value: "1"
            {{- end }}
            {{- if .Values.registry.enabled }}
            - name: TUIST_REGISTRY_S3_BUCKET
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_REGISTRY_BUCKET
            - name: TUIST_REGISTRY_S3_ENDPOINT
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_ENDPOINT
                  optional: true
            - name: TUIST_REGISTRY_S3_HOST
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_HOST
            - name: TUIST_REGISTRY_S3_REGION
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_REGION
            - name: TUIST_REGISTRY_S3_ACCESS_KEY_ID
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_ACCESS_KEY_ID
            - name: TUIST_REGISTRY_S3_SECRET_ACCESS_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ $registryRuntimeSecretName }}
                  key: S3_SECRET_ACCESS_KEY
            {{- end }}
            {{- if .Values.codebaseSearch.enabled }}
            - name: TUIST_CODEBASE_SEARCH_URL
              value: {{ printf "http://%s:%v" (include "tuist.componentName" (dict "root" . "component" "codebase-search")) .Values.codebaseSearch.service.port | quote }}
            {{- end }}
            {{- with .Values.server.faro.collectorUrl }}
            - name: TUIST_FARO_COLLECTOR_URL
              value: {{ . | quote }}
            {{- end }}
            {{- if .Values.server.faro.receiverHost }}
            - name: TUIST_FARO_RECEIVER_URL
              value: {{ printf "http://%s:%v/collect" .Values.server.faro.receiverHost .Values.server.faro.receiverPort | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.cacheArtifacts | toString) }}
            - name: TUIST_CACHE_ARTIFACT_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.appPreviews | toString) }}
            - name: TUIST_APP_PREVIEW_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.buildArchives | toString) }}
            - name: TUIST_BUILD_ARCHIVE_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.runArtifacts | toString) }}
            - name: TUIST_RUN_ARTIFACT_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.testAttachments | toString) }}
            - name: TUIST_TEST_ATTACHMENT_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            {{- with (.Values.server.artifactRetentionDays.shardBundles | toString) }}
            - name: TUIST_SHARD_BUNDLE_RETENTION_DAYS
              value: {{ . | quote }}
            {{- end }}
            - name: TUIST_SKIP_EMAIL_CONFIRMATION
              value: {{ .Values.server.skipEmailConfirmation | ternary "1" "0" | quote }}
            - name: TUIST_SELF_HOSTING_DEVELOPMENT_MODE
              value: {{ .Values.server.license.selfHostingDevelopmentMode | ternary "1" "0" | quote }}
            {{- if .Values.processor.enabled }}
            # Hand off the :process_build queue entirely to processor pods —
            # without this the server's local Oban worker (default concurrency
            # 2) races the dedicated processor and steals jobs the processor
            # was meant to do, defeating the whole point of a separate parse
            # fleet.
            - name: TUIST_DELEGATE_PROCESS_BUILD
              value: "1"
            # Bazel test reports have a separate queue and concurrency limit,
            # but share the processor deployment. Keep their untrusted parsing
            # off the web pods whenever that deployment is enabled.
            - name: TUIST_DELEGATE_PROCESS_BAZEL_TESTS
              value: "1"
            # Snapshot comparisons decode full-resolution images; keep their
            # memory off the pods that serve requests.
            - name: TUIST_DELEGATE_PROCESS_SNAPSHOTS
              value: "1"
            {{- end }}
            {{- if .Values.xcresultProcessor.enabled }}
            # Hand off the :process_xcresult queue to the macOS xcresult-
            # processor Pods scheduled onto Mac mini nodes via tart-cri.
            # Linux pods don't ship the macOS-only xcresult worker, so
            # without this flag the server's local Oban worker would
            # claim jobs and fail to find it for every
            # test-result archive.
            - name: TUIST_DELEGATE_PROCESS_XCRESULT
              value: "1"
            {{- end }}
            {{- if or .Values.runnersFleet.enabled .Values.runnersFleetLinux.enabled }}
            # Runners namespace. The server reads RunnerPool CRs at
            # dispatch time to discover the fleet name; runner
            # availability follows `server.hosted` and has no
            # chart-level setting.
            - name: TUIST_RUNNER_CACHE_VOLUMES_NAMESPACE
              value: {{ include "tuist.runnerCacheVolumesNamespace" . | quote }}
            - name: TUIST_RUNNER_CACHE_VOLUMES_SA_NAME
              value: {{ include "tuist.componentName" (dict "root" . "component" "runner-cache-volumes") | quote }}
            - name: TUIST_RUNNER_MACOS_CACHE_VOLUMES
              value: {{ .Values.runnersFleet.customCacheVolumes.enabled | quote }}
            - name: TUIST_RUNNER_LINUX_CACHE_VOLUMES
              value: {{ .Values.runnersFleetLinux.cacheVolumes.enabled | quote }}
            - name: TUIST_RUNNERS_NAMESPACE
              value: {{ .Values.runnersFleet.namespace | default "tuist-runners" | quote }}
            # Identity gate for `POST /api/internal/runners/pods/stopped`:
            # only the rendered runners-controller SA can close billing
            # sessions. Mirrors the deployment-time identity defined in
            # `runners-controller-deployment.yaml`.
            - name: TUIST_RUNNERS_CONTROLLER_NAMESPACE
              value: {{ .Release.Namespace | quote }}
            - name: TUIST_RUNNERS_CONTROLLER_SA_NAME
              value: {{ include "tuist.componentName" (dict "root" . "component" "runners-controller") | quote }}
            # The macOS host operator creates each host's `tart-kubelet-<machine>`
            # ServiceAccount here (`--secrets-namespace`). A host authenticates as
            # it to list the cache masters it should prefetch.
            - name: TUIST_RUNNER_HOST_IDENTITY_NAMESPACE
              value: {{ .Release.Namespace | quote }}
            {{- end }}
            {{- if .Values.ampOrbProvider.enabled }}
            - name: TUIST_AMP_PROVIDER_NAMESPACE
              value: {{ .Values.ampOrbProvider.namespace | quote }}
            - name: TUIST_AMP_PROVIDER_URL
              value: {{ .Values.ampOrbProvider.url | quote }}
            - name: TUIST_AMP_PROVIDER_IMAGE
              value: "{{ .Values.ampOrbProvider.image.repository }}:{{ .Values.sandboxes.templateImage.tag }}-provider{{ with (.Values.sandboxes.templateImage.digests | default dict).provider }}@{{ . }}{{ end }}"
            # Claude Code orchestrators share the provider namespace and identity review.
            - name: TUIST_CLAUDE_CODE_PROVIDER_IMAGE
              value: "{{ .Values.ampOrbProvider.image.repository }}:{{ .Values.sandboxes.templateImage.tag }}-claude-code-provider{{ with (.Values.sandboxes.templateImage.digests | default dict).claudeCodeProvider }}@{{ . }}{{ end }}"
            - name: TUIST_AMP_PROVIDER_NODE_SELECTOR
              value: {{ .Values.ampOrbProvider.nodeSelector | toJson | quote }}
            {{- end }}
            {{- if .Values.sandboxes.macos.enabled }}
            # The Xcodes macOS sandboxes serve with an image of their own,
            # the runner catalog's default first, which `xcode_version` is
            # validated against with the bundles' (Tuist.Sandboxes.Xcode).
            - name: TUIST_MACOS_SANDBOX_XCODE_VERSIONS
              value: {{ include "tuist.macosSandboxXcodeVersions" . | fromJsonArray | join "," | quote }}
            {{- with include "tuist.macosSandboxBundles" . | fromJsonArray }}
            # The runner bundles macOS sandboxes serve. A create for one of
            # their Xcodes boots the bundle holding it on the release asked
            # for (Tuist.Sandboxes.Xcode).
            - name: TUIST_MACOS_SANDBOX_BUNDLES
              value: {{ . | toJson | quote }}
            {{- end }}
            {{- end }}
            {{- if .Values.macosFleet.tailscaleEgress.enabled }}
            # Where each Mac's egress Service lives. The server dials a Mac's
            # VNC and sandbox port relays at `<node>.<namespace>.svc.cluster.local`,
            # never at an address the host reports (Tuist.Environment.macos_relay_host/1).
            - name: TUIST_MACOS_EGRESS_NAMESPACE
              value: {{ .Values.macosFleet.tailscaleEgress.namespace | quote }}
            {{- end }}
            {{- if .Values.sandboxPorts.enabled }}
            - name: TUIST_SANDBOX_PORTS_SERVICE_ACCOUNT_USERNAME
              value: "system:serviceaccount:{{ .Release.Namespace }}:{{ include "tuist.componentName" (dict "root" . "component" "sandbox-ports") }}"
            {{- if .Values.sandboxPorts.advertise }}
            - name: TUIST_SANDBOX_PORTS_DOMAIN
              value: {{ required "sandboxPorts.domain is required" .Values.sandboxPorts.domain | quote }}
            {{- end }}
            {{- end }}
            {{- if .Values.sandboxSsh.enabled }}
            - name: TUIST_SANDBOX_SSH_SERVICE_ACCOUNT_USERNAME
              value: "system:serviceaccount:{{ .Release.Namespace }}:{{ include "tuist.componentName" (dict "root" . "component" "sandbox-ssh") }}"
            # Shows SSH keys in settings and names the host there.
            - name: TUIST_SANDBOX_SSH_HOST
              value: {{ required "sandboxSsh.host is required" .Values.sandboxSsh.host | quote }}
            {{- end }}
            {{- if or .Values.sandboxes.enabled .Values.sandboxes.macos.enabled }}
            # Sandboxes namespace: the principal namespace the server requires
            # on the sandboxd node connection's TokenReview.
            - name: TUIST_SANDBOXES_NAMESPACE
              value: {{ .Values.sandboxes.namespace | default "tuist-sandboxes" | quote }}
            # The only ServiceAccounts in that namespace the server accepts as
            # a Linux sandbox node: sandboxd and the remote execution workers.
            # Any other, such as the `default` one a macOS host may mint
            # tokens for, is refused.
            - name: TUIST_LINUX_SANDBOX_NODE_SERVICE_ACCOUNTS
              value: {{ printf "%s,%s" (include "tuist.componentName" (dict "root" . "component" "sandboxd")) (required "sandboxes.remoteExecutionServiceAccount is required" .Values.sandboxes.remoteExecutionServiceAccount) | quote }}
            {{- if .Values.sandboxes.encryptedData.enabled }}
            # The only identity POST /_internal/sandboxes/node-key releases
            # node keys to (Tuist.Sandboxes.NodeKeys).
            - name: TUIST_SANDBOXD_SERVICE_ACCOUNT_USERNAME
              value: "system:serviceaccount:{{ .Values.sandboxes.namespace | default "tuist-sandboxes" }}:{{ include "tuist.componentName" (dict "root" . "component" "sandboxd") }}"
            {{- end }}
            {{- with .Values.sandboxes.billingStartsAt }}
            # When sandbox usage starts being billed (Tuist.Sandboxes.Pricing).
            - name: TUIST_SANDBOXES_BILLING_STARTS_AT
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.simulatorsBillingStartsAt }}
            # When cloud simulator and emulator hosts start being billed (Tuist.Sandboxes.Pricing).
            - name: TUIST_SIMULATORS_BILLING_STARTS_AT
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.simulatorsAndroidWarm }}
            # Warm Android emulators kept for creates to claim (Tuist.Sandboxes.Simulators).
            - name: TUIST_SIMULATORS_ANDROID_WARM
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.simulatorsIosWarm }}
            # Warm Macs, each with a booted iPhone, kept for creates to claim (Tuist.Sandboxes.Simulators).
            - name: TUIST_SIMULATORS_IOS_WARM
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.simulatorsMacCap }}
            # Most Macs cloud iOS simulators hold at once, warm ones included (Tuist.Sandboxes.Simulators).
            - name: TUIST_SIMULATORS_MAC_CAP
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.archiveAfterHours }}
            # Hours an Amp Orb stays paused on its node before its disks move
            # to object storage (Tuist.Sandboxes.Archives).
            - name: TUIST_SANDBOX_ARCHIVE_AFTER_HOURS
              value: {{ . | quote }}
            {{- end }}
            {{- with .Values.sandboxes.archiveCacheAfterMinutes }}
            # Minutes before a paused Orb's archive is uploaded early and its
            # jail kept as a cache (Tuist.Sandboxes.Archives).
            - name: TUIST_SANDBOX_ARCHIVE_CACHE_AFTER_MINUTES
              value: {{ . | quote }}
            {{- end }}
            - name: TUIST_SANDBOX_ARCHIVE_DISK_HIGH_WATER_PERCENT
              value: {{ .Values.sandboxes.archiveDiskHighWaterPercent | quote }}
            {{- if .Values.sandboxes.enabled }}
            # The most the server raises a Linux sandbox daemon's CPU request
            # to (Tuist.Sandboxes.Capacity.sync_cpu/1). Read by the server, so
            # changing it restarts no daemon and pauses no sandbox.
            - name: TUIST_SANDBOX_CPU_CEILING_MILLI
              value: {{ include "tuist.milliCPU" (.Values.sandboxes.maxCpu | default .Values.sandboxes.cpu) | quote }}
            {{- end }}
            {{- end }}
            {{- if .Values.runnersFleetLinux.enabled }}
            # Prefix the dispatch path prepends to a shape key to address
            # a shape pool's RunnerPool CR (`<prefix>-<vcpus>vcpu-<gb>gb`).
            # Injected from the same helper that names the CRs in
            # runner-pool.yaml so the server always resolves to a pool a
            # Pod actually polls, regardless of the helm release name.
            - name: TUIST_RUNNERS_LINUX_POOL_NAME_PREFIX
              value: {{ include "tuist.componentName" (dict "root" . "component" "runner-pool-linux") | quote }}
            {{- with .Values.runnersFleetLinux.pools }}
            # Operator-defined pools predate persisted runner resources.
            # Inject their pod sizing so new replicas can account for queued
            # jobs and live claims written by old replicas.
            {{- $serverPools := list }}
            {{- range . }}
            {{- $podCPU := dig "pod" "cpuMilli" 4000 . | int }}
            {{- $podMemory := dig "pod" "memoryMB" 16384 . | int }}
            {{- $pool := dict "name" (.name | toString) "cpuMilli" $podCPU "memoryMB" $podMemory }}
            {{- $serverPools = append $serverPools $pool }}
            {{- end }}
            - name: TUIST_RUNNER_LINUX_POOLS
              value: {{ $serverPools | toJson | quote }}
            {{- end }}
            {{- with .Values.runnersFleetLinux.shapes }}
            # Single source of truth for the shape catalog: inject the
            # same `runnersFleetLinux.shapes` list that renders the
            # RunnerPool CRs so the server's catalog (dashboard dropdown,
            # profile validation, dispatch) can't drift from the pools
            # that exist. Projected to the fields the server reads;
            # config/runtime.exs parses it into `:runner_linux_shapes`.
            {{- $serverShapes := list }}
            {{- range . }}
            {{- $shape := dict "vcpus" (.vcpus | int) "memoryGb" (.memoryGb | int) }}
            {{- if .default }}{{- $_ := set $shape "default" true }}{{- end }}
            {{- with .runsOn }}{{- $_ := set $shape "runsOn" (dict "vcpus" (.vcpus | int) "memoryGb" (.memoryGb | int)) }}{{- end }}
            {{- $serverShapes = append $serverShapes $shape }}
            {{- end }}
            - name: TUIST_RUNNER_LINUX_SHAPES
              value: {{ $serverShapes | toJson | quote }}
            {{- if include "tuist.runnersLinuxImagePools" $ }}
            # Each shape renders its account-image pool (`<shape>-images`),
            # so runner profiles may pick an account image.
            - name: TUIST_RUNNER_LINUX_IMAGE_POOLS
              value: "1"
            {{- end }}
            {{- if include "tuist.runnersLinuxImageSwitch" $ }}
            - name: TUIST_RUNNER_LINUX_IMAGE_SWITCH
              value: "1"
            {{- end }}
            # The Ubuntu releases the shape pools above run on, limited to
            # those with an image, so profiles only offer an OS with pools.
            {{- $serverOSVersions := list }}
            {{- range include "tuist.runnersLinuxOSVersions" $ | fromJsonArray }}
            {{- $entry := dict "osVersion" .osVersion }}
            {{- if .default }}{{- $_ := set $entry "default" true }}{{- end }}
            {{- $serverOSVersions = append $serverOSVersions $entry }}
            {{- end }}
            - name: TUIST_RUNNER_LINUX_OS_VERSIONS
              value: {{ $serverOSVersions | toJson | quote }}
            {{- end }}
            {{- end }}
            {{- if .Values.runnersFleet.enabled }}
            # macOS analogue of the Linux pool name prefix above. The
            # chart's macOS RunnerPool CRs are named
            # `<componentName>-runner-pool-macos-<xcode-dashes>` (per
            # Xcode profile); injecting the prefix here keeps
            # `Catalog.pool_name/1` in lockstep with the rendered CRs.
            - name: TUIST_RUNNERS_MACOS_POOL_NAME_PREFIX
              value: {{ include "tuist.componentName" (dict "root" . "component" "runner-pool-macos") | quote }}
            {{- $sitePools := list }}
            {{- range .Values.runnersFleet.pools }}
            {{- if .site }}
            {{- $platform := required (printf "runnersFleet.pools[%s].platform is required with a site" .name) .platform }}
            {{- $sitePools = append $sitePools (printf "%s-%s=%s:%s" (include "tuist.componentName" (dict "root" $ "component" "runner-pool")) .name .site $platform) }}
            {{- end }}
            {{- end }}
            {{- range include "tuist.rackCatalogPools" . | fromJsonArray }}
            {{- $sitePools = append $sitePools (printf "%s=%s:macos" .name .site) }}
            {{- end }}
            {{- with $sitePools }}
            # Pools racked at a site, as `<RunnerPool name>=<site>:<platform>`.
            # Their jobs take the site's runner-cache region, and an account
            # on the `runner_site` flag has its profiles routed to the site's
            # catalog pools listed here.
            - name: TUIST_RUNNERS_SITE_POOLS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- with .Values.runnersFleet.shapes }}
            # Same projection as the Linux shapes above, for the macOS
            # fleet. M2-L is the only shape today; this is wired now so
            # future shape diversity doesn't need a chart change.
            {{- $serverMacosShapes := list }}
            {{- range . }}
            {{- $shape := dict "vcpus" (.vcpus | int) "memoryGb" (.memoryGb | int) }}
            {{- if .default }}{{- $_ := set $shape "default" true }}{{- end }}
            {{- $serverMacosShapes = append $serverMacosShapes $shape }}
            {{- end }}
            - name: TUIST_RUNNER_MACOS_SHAPES
              value: {{ $serverMacosShapes | toJson | quote }}
            {{- end }}
            {{- with .Values.runnersFleet.xcodeVersions }}
            # macOS Xcode catalog injection. Mirrors the shape pattern:
            # one source for the chart pool rendering (planned) and the
            # server's `:runner_macos_xcode_versions` validation.
            {{- $serverXcodeVersions := list }}
            {{- range . }}
            {{- $entry := dict "xcodeVersion" (.xcodeVersion | toString) }}
            {{- if .default }}{{- $_ := set $entry "default" true }}{{- end }}
            {{- $serverXcodeVersions = append $serverXcodeVersions $entry }}
            {{- end }}
            - name: TUIST_RUNNER_MACOS_XCODE_VERSIONS
              value: {{ $serverXcodeVersions | toJson | quote }}
            {{- end }}
            {{- with include "tuist.macosBundles" . | fromJsonArray }}
            # The Xcode bundles whose rack pools render, with the Xcodes each
            # holds. Tahoe profiles are routed to the bundle holding their
            # Xcode.
            - name: TUIST_RUNNER_MACOS_BUNDLES
              value: {{ . | toJson | quote }}
            {{- end }}
            {{- with .Values.runnersFleet.prebootedSimulators }}
            # The simulators each profile's image ships pre-booted, which the
            # runner images docs list.
            - name: TUIST_RUNNER_MACOS_PREBOOTED_SIMULATORS
              value: {{ . | toJson | quote }}
            {{- end }}
            {{- with .Values.runnersFleet.macosVersions }}
            # The macOS releases a macOS profile can pick, each with the
            # Xcodes built for it: the same list `tuist.macosCatalogImages`
            # renders the pools from.
            - name: TUIST_RUNNER_MACOS_OS_VERSIONS
              value: {{ . | toJson | quote }}
            {{- end }}
            {{- end }}
            {{- if or .Values.postgresql.cnpg.enabled (eq .Values.postgresql.mode "cnpg") }}
            # Namespace of the CNPG Cluster + Backup CRs (this release's
            # namespace). The /ops/db Backups tab lists those CRs via the
            # K8s API; the server SA's read grant is in postgresql-cnpg.yaml.
            - name: TUIST_CNPG_NAMESPACE
              value: {{ .Release.Namespace | quote }}
            {{- end }}
            {{- include "tuist.licenseEnv" . | nindent 12 }}
            {{- include "tuist.kuraIntrospectionEnv" . | nindent 12 }}
            {{- include "tuist.githubEnv" . | nindent 12 }}
            {{- include "tuist.googleEnv" . | nindent 12 }}
            {{- include "tuist.stripePricesEnv" . | nindent 12 }}
            {{- include "tuist.mailingEnv" . | nindent 12 }}
            {{- with .Values.server.trustedProxies }}
            - name: TUIST_TRUSTED_PROXIES
              value: {{ join "," . | quote }}
            {{- end }}
            {{- if .Values.server.cluster.enabled }}
            - name: TUIST_CLUSTER_DNS_SERVICE
              value: {{ include "tuist.serverHeadlessServiceName" . | quote }}
            - name: TUIST_CLUSTER_APP_NAME
              value: {{ .Values.server.cluster.applicationName | quote }}
            - name: TUIST_CLUSTER_DISTRIBUTION_PORT
              value: {{ .Values.server.cluster.distributionPort | quote }}
            - name: TUIST_CLUSTER_DISTRIBUTION_TLS
              value: {{ include "tuist.distributionTLSMode" . | quote }}
            {{- if ne (include "tuist.distributionTLSMode" .) "off" }}
            - name: TUIST_CLUSTER_TLS_DISTRIBUTION_PORT
              value: {{ .Values.server.cluster.tls.port | quote }}
            - name: TUIST_CLUSTER_TLS_SERVER_NAME
              value: {{ .Values.server.cluster.tls.serverName | quote }}
            {{- end }}
            - name: RELEASE_COOKIE
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.server.cluster.cookieExistingSecret | default (include "tuist.componentName" (dict "root" . "component" "server-cluster")) }}
                  key: {{ .Values.server.cluster.cookieExistingSecretKey | quote }}
            - name: POD_IP
              valueFrom:
                fieldRef:
                  fieldPath: status.podIP
            - name: RELEASE_DISTRIBUTION
              value: "name"
            - name: RELEASE_NODE
              value: "$(TUIST_CLUSTER_APP_NAME)@$(POD_IP)"
            {{- end }}
            {{- include "tuist.serverObjectStorageEnv" . | nindent 12 }}
            - name: TUIST_S3_BUCKET_NAME
              value: {{ include "tuist.objectStorageBucketDefault" . | quote }}
            - name: TUIST_S3_ENDPOINT
              value: {{ include "tuist.objectStorageEndpoint" . | quote }}
            - name: TUIST_S3_REGION
              value: {{ include "tuist.objectStorageRegion" . | quote }}
            - name: TUIST_S3_VIRTUAL_HOST
              value: {{ .Values.server.s3.virtualHost | ternary "1" "0" | quote }}
            - name: TUIST_S3_BUCKET_AS_HOST
              value: {{ .Values.server.s3.bucketAsHost | ternary "1" "0" | quote }}
            {{- if and (eq .Values.objectStorage.mode "external") .Values.objectStorage.external.managedSecrets }}
            - name: TUIST_S3_ACCESS_KEY_ID
              valueFrom:
                secretKeyRef:
                  name: {{ include "tuist.componentName" (dict "root" . "component" "object-storage-external-secrets") }}
                  key: object-storage-access-key
            - name: TUIST_S3_SECRET_ACCESS_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ include "tuist.componentName" (dict "root" . "component" "object-storage-external-secrets") }}
                  key: object-storage-secret-key
            {{- else if and $objectStorageAccessKey $objectStorageSecretKey }}
            - name: TUIST_S3_ACCESS_KEY_ID
              valueFrom:
                secretKeyRef:
                  name: {{ $secretName }}
                  key: object-storage-access-key
            - name: TUIST_S3_SECRET_ACCESS_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ $secretName }}
                  key: object-storage-secret-key
            {{- end }}
            {{- with .Values.server.cacheEndpointUrl }}
            - name: TUIST_CACHE_ENDPOINTS
              value: {{ . | quote }}
            {{- end }}
            - name: TUIST_CACHE_S3_BUCKET_NAME
              value: {{ .Values.server.cacheS3.bucket | quote }}
            - name: TUIST_CACHE_XCODE_S3_BUCKET_NAME
              value: {{ .Values.server.cacheS3.xcodeCacheBucket | quote }}
            {{- with .Values.kuraVolumesCSI.lvmRegions }}
            - name: TUIST_KURA_LVM_REGIONS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- with .Values.kuraVolumesCSI.thinRegions }}
            {{- if not $.Values.kuraVolumesCSI.enabled }}
            {{- fail "kuraVolumesCSI.thinRegions requires kuraVolumesCSI.enabled, which installs the kura-thin-encrypted-nvme StorageClass" }}
            {{- end }}
            - name: TUIST_KURA_THIN_REGIONS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- with .Values.kuraVolumesCSI.thinEnrolledRegions }}
            {{- if not $.Values.kuraVolumesCSI.enabled }}
            {{- fail "kuraVolumesCSI.thinEnrolledRegions requires kuraVolumesCSI.enabled, which installs the kura-thin-encrypted-nvme StorageClass" }}
            {{- end }}
            - name: TUIST_KURA_THIN_ENROLLED_REGIONS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- with .Values.server.kuraEndpointUrls }}
            - name: TUIST_KURA_ENDPOINTS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- with .Values.server.kuraDedicatedGatewayAccounts }}
            - name: TUIST_KURA_DEDICATED_GATEWAY_ACCOUNTS
              value: {{ join "," . | quote }}
            {{- end }}
            {{- if .Values.kuraRuntime.image.tag }}
            - name: TUIST_KURA_RUNTIME_IMAGE_TAG
              value: {{ .Values.kuraRuntime.image.tag | quote }}
            {{- end }}
            {{- if .Values.kuraRuntime.rollout.expediteTag }}
            - name: TUIST_KURA_ROLLOUT_EXPEDITE_TAG
              value: {{ .Values.kuraRuntime.rollout.expediteTag | quote }}
            {{- end }}
            {{- if .Values.kuraRuntime.rollout.opsSlackWebhookSecret.name }}
            - name: TUIST_OPS_SLACK_WEBHOOK_URL
              valueFrom:
                secretKeyRef:
                  name: {{ .Values.kuraRuntime.rollout.opsSlackWebhookSecret.name | quote }}
                  key: {{ .Values.kuraRuntime.rollout.opsSlackWebhookSecret.key | quote }}
            {{- end }}
            # Absolute (trailing dot), like KURA_ANALYTICS_SERVER_URL: with
            # `ndots: 5` a Kura pod outside the control plane's region would
            # otherwise pay a WAN round trip to CoreDNS for every search
            # domain before the lookup that answers.
            - name: TUIST_KURA_TUIST_BASE_URL
              value: {{ printf "http://%s.%s.svc.cluster.local.:%v" (include "tuist.componentName" (dict "root" . "component" "server")) .Release.Namespace (.Values.server.service.port | default 80) | quote }}
            {{- if and (include "tuist.internalTLSKura" .) (eq (include "tuist.internalTLSMode" .) "use") }}
            # Wins over the plaintext URL unless TUIST_INTERNAL_TLS_CAP is set
            # (server.internalTLS.kura). Relative: Kura pods resolve with
            # ndots:2, and a trailing dot would reach the TLS hostname check.
            - name: TUIST_KURA_TUIST_TLS_URL
              value: {{ include "tuist.serverInternalURL" . | quote }}
            {{- end }}
            {{- $redisUrl := include "tuist.redisUrl" . }}
            {{- if and .Values.redis.enabled $redisUrl }}
            {{- if include "tuist.redisTLS" . }}
            - name: TUIST_REDIS_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: {{ include "tuist.redisTLSSecretName" . }}
                  key: password
            - name: TUIST_REDIS_CA_CERT_FILE
              value: /var/run/secrets/redis-ca/ca.crt
            {{- end }}
            - name: TUIST_REDIS_URL
              value: {{ $redisUrl | quote }}
            {{- end }}
            {{- if and .Values.observability.enabled (include "tuist.observabilityOtlpEndpoint" .) }}
            - name: OTEL_EXPORTER_OTLP_ENDPOINT
              value: {{ include "tuist.observabilityOtlpEndpoint" . | quote }}
            - name: TUIST_LOKI_URL
              value: "http://{{ include "tuist.componentName" (dict "root" . "component" "loki") }}:3100"
            {{- end }}
            {{- if .Values.server.kuraPeerFailoverIps }}
            - name: TUIST_KURA_PEER_FAILOVER_IPS
              value: "{{- range $i, $e := .Values.server.kuraPeerFailoverIps }}{{ if $i }},{{ end }}{{ $e.region }}={{ $e.ip }}{{- end }}"
            {{- end }}
            {{- include "tuist.opsClickHouseEnv" . | nindent 12 }}
            {{- include "tuist.clickhousePoolEnv" . | nindent 12 }}
            {{- include "tuist.clickhouseManagedEnv" . | nindent 12 }}
            {{- with .Values.server.extraEnv }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
            {{- if ne (.Values.server.externalSecrets.cacheGrant.item | default "") "" }}
            # Cache-signing grant key: read as an env var because
            # decrypt_secrets/0 is empty outside dev, so the getter takes it
            # from TUIST_CACHE_GRANT_PRIVATE_KEY. Synced from 1Password by the
            # server-external-secrets ExternalSecret.
            - name: TUIST_CACHE_GRANT_PRIVATE_KEY
              valueFrom:
                secretKeyRef:
                  name: {{ include "tuist.componentName" (dict "root" . "component" "server-external-secrets") }}
                  key: cache-grant-private-key
            {{- end }}{{- end }}
