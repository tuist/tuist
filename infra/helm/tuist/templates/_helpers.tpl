{{/*
The chart name and the tuist release a resource belongs to. Names and
selector labels derive from both, so infra/helm/xcresult-processor and
infra/helm/runner-nodes, which render some of this chart's templates in Helm
releases of their own, give them the names and labels of the tuist release
they name in `tuistRelease`.
*/}}
{{- define "tuist.name" -}}
{{- default "tuist" .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "tuist.releaseName" -}}
{{- if has .Chart.Name (list "xcresult-processor" "runner-nodes" "cnpg-cluster") -}}
{{- required (printf "tuistRelease is required: the name of the tuist release whose objects the %s release installs" .Chart.Name) .Values.tuistRelease -}}
{{- else -}}
{{- .Release.Name -}}
{{- end -}}
{{- end -}}

{{- define "tuist.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" (include "tuist.releaseName" .) (include "tuist.name" .) | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "tuist.labels" -}}
app.kubernetes.io/name: {{ include "tuist.name" . }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/instance: {{ include "tuist.releaseName" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- range $key, $value := .Values.global.commonLabels }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end -}}

{{- define "tuist.selectorLabels" -}}
app.kubernetes.io/name: {{ include "tuist.name" . }}
app.kubernetes.io/instance: {{ include "tuist.releaseName" . }}
{{- end -}}

{{/*
Whether this render owns the xcresult processor's Deployment and PDB. With
`xcresultProcessor.ownRelease`, infra/helm/xcresult-processor renders them
and the tuist release leaves them out; otherwise the tuist release renders
them and the processor chart renders nothing.
*/}}
{{- define "tuist.rendersXcresultProcessor" -}}
{{- if and .Values.xcresultProcessor.enabled (eq (.Values.xcresultProcessor.ownRelease | default false) (eq .Chart.Name "xcresult-processor")) -}}
true
{{- end -}}
{{- end -}}

{{/*
Whether this render owns the DaemonSets that run on the Linux runner boxes:
sandboxd, its template installer, the cache-volumes agent and the KVM
plugins. With `runnerNodes.ownRelease`, infra/helm/runner-nodes renders them
and the tuist release leaves them out. That chart symlinks the templates
that hold them, so every other object in those templates renders only
outside it (`ne .Chart.Name "runner-nodes"`).
*/}}
{{- define "tuist.rendersRunnerNodeDaemonSets" -}}
{{- if eq ((.Values.runnerNodes).ownRelease | default false) (eq .Chart.Name "runner-nodes") -}}
true
{{- end -}}
{{- end -}}

{{/*
Whether this render owns the CloudNativePG Cluster. With
`postgresql.cnpg.ownRelease`, infra/helm/cnpg-cluster renders it and the tuist
release leaves it out. That chart symlinks postgresql-cnpg.yaml, so every
other object in it renders only outside it (`ne .Chart.Name "cnpg-cluster"`).
*/}}
{{- define "tuist.rendersCnpgCluster" -}}
{{- if eq (.Values.postgresql.cnpg.ownRelease | default false) (eq .Chart.Name "cnpg-cluster") -}}
true
{{- end -}}
{{- end -}}

{{/*
An Ingress's `annotations:` block. With `cloudflareOnly`, adds the
ingress-nginx source allowlist of `cloudflareIPRanges`, so the origin answers
403 to anything that did not come through Cloudflare. It fails rather than
render an empty list, which ingress-nginx would treat as no restriction.
Takes dict "root" ., "annotations" (map), "cloudflareOnly" (bool).
*/}}
{{- define "tuist.ingressAnnotations" -}}
{{- $annotations := deepCopy (.annotations | default dict) -}}
{{- if .cloudflareOnly -}}
{{- $ranges := .root.Values.cloudflareIPRanges | default list -}}
{{- if not $ranges -}}
{{- fail "cloudflareOnly requires cloudflareIPRanges" -}}
{{- end -}}
{{- if hasKey $annotations "nginx.ingress.kubernetes.io/whitelist-source-range" -}}
{{- fail "cloudflareOnly sets nginx.ingress.kubernetes.io/whitelist-source-range; remove it from the Ingress annotations" -}}
{{- end -}}
{{- $_ := set $annotations "nginx.ingress.kubernetes.io/whitelist-source-range" (join "," $ranges) -}}
{{- end -}}
{{- with $annotations }}
annotations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}

{{/*
NetworkPolicy peers for the Tailscale operator proxies that put one Service
on the tailnet: its own proxy (`tailscale.com/expose`) and, when it is served
by a ProxyGroup, that group's pods. Both are listed while a Service moves
between them. Other operator pods, such as the cluster subnet router, stay
out. Takes dict "namespace", "releaseNamespace", "service", "proxyGroup".
*/}}
{{- define "tuist.dataTailnetProxies" -}}
- namespaceSelector:
    matchLabels:
      kubernetes.io/metadata.name: {{ .namespace | quote }}
  podSelector:
    matchLabels:
      tailscale.com/parent-resource-type: svc
      tailscale.com/parent-resource-ns: {{ .releaseNamespace | quote }}
      tailscale.com/parent-resource: {{ .service | quote }}
{{- with .proxyGroup }}
- namespaceSelector:
    matchLabels:
      kubernetes.io/metadata.name: {{ $.namespace | quote }}
  podSelector:
    matchLabels:
      tailscale.com/parent-resource-type: proxygroup
      tailscale.com/parent-resource: {{ . | quote }}
{{- end }}
{{- end -}}

{{- define "tuist.componentLabels" -}}
{{ include "tuist.selectorLabels" .root }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{- define "tuist.componentName" -}}
{{ include "tuist.fullname" .root }}-{{ .component }}
{{- end -}}

{{/*
Fully qualified server image reference. server.image.tag is required: the
chart's .Chart.AppVersion pins the chart's own version (bumped alongside
templates), not the server image, which ships on its own 1.x release cadence
under ghcr.io/tuist/tuist. Falling back to AppVersion would render a tag that
does not exist and land the deployment in ImagePullBackOff — this fail is
loud instead. Every deploy pipeline sets the tag via --set at helm-upgrade
time (see .github/workflows/server-deployment.yml); self-hosters must set it
in their values file.

The Debian suite selects the `<tag>-trixie` build of the same commit
(OpenSSL 3.5, post-quantum TLS) for "trixie"; empty or "bookworm" keeps the
plain tag. It comes from `tuist.serverDebianSuite`.
*/}}
{{- define "tuist.serverImage" -}}
{{- $tag := .Values.server.image.tag | default "" -}}
{{- if eq $tag "" -}}
{{- fail "server.image.tag is required. The chart's .Chart.AppVersion does not track the server image (published under ghcr.io/tuist/tuist on a 1.x cadence). Pin an explicit tag, e.g. `server: { image: { tag: \"1.318.0\" } }`, matching a release from https://github.com/tuist/tuist/releases?q=server." -}}
{{- end -}}
{{- $suite := include "tuist.serverDebianSuite" . -}}
{{- if eq $suite "trixie" -}}
{{- $tag = printf "%s-trixie" $tag -}}
{{- else if ne $suite "bookworm" -}}
{{- fail (printf "server.image.debianSuite must be bookworm or trixie, not %q." $suite) -}}
{{- end -}}
{{- printf "%s:%s" .Values.server.image.repository $tag -}}
{{- end -}}

{{/* The server image's Debian suite: `server.image.debianSuite`, bookworm by default. */}}
{{- define "tuist.serverDebianSuite" -}}
{{- .Values.server.image.debianSuite | default "bookworm" -}}
{{- end -}}

{{/*
The CNPG operand image. An operator switch wins over the overlay: the
`TUIST_CNPG_IMAGE_TAG` key of the `<release>-server-overrides` ConfigMap,
which the chart never renders. An operator reverts the
operand by setting that key and patching the Cluster's `imageName` to the
same tag, and later deploys render the tag they set. Temporary: remove once
every environment runs the trixie operand.
*/}}
{{- define "tuist.cnpgImage" -}}
{{- $overrideName := include "tuist.componentName" (dict "root" . "component" "server-overrides") -}}
{{- $switches := lookup "v1" "ConfigMap" .Release.Namespace $overrideName -}}
{{- $tag := "" -}}
{{- if $switches -}}
{{- $tag = index ($switches.data | default dict) "TUIST_CNPG_IMAGE_TAG" | default "" -}}
{{- end -}}
{{/*
The switch is operator-owned but writable by anyone who can patch that
ConfigMap, and it renders into the Cluster's `imageName`, so validate it as a
container image tag (OCI spec) and nothing else. Without this a newline in the
value injects whole extra documents into the manifest the cluster-admin deploy
applies.
*/}}
{{- if and (ne $tag "") (not (regexMatch "^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$" $tag)) -}}
{{- fail (printf "TUIST_CNPG_IMAGE_TAG in the %s ConfigMap must be a valid image tag ([A-Za-z0-9_][A-Za-z0-9._-]{0,127}), got %q." $overrideName $tag) -}}
{{- end -}}
{{- printf "%s:%s" .Values.postgresql.cnpg.image.repository ($tag | default .Values.postgresql.cnpg.image.tag) -}}
{{- end -}}

{{/*
Name of the server migration Job. Stable when it runs as a Helm hook, and
scoped to the release revision when it runs as a regular Job, so that Helm
replaces it on upgrade instead of tripping the immutable `spec.template`.
*/}}
{{- define "tuist.serverMigrateJobName" -}}
{{- $base := include "tuist.componentName" (dict "root" . "component" "server-migrate") -}}
{{- if and (not .Values.server.migrationJob.asHook) .Values.server.migrationJob.namePerRevision -}}
{{- printf "%s-r%d" $base (int .Release.Revision) -}}
{{- else -}}
{{- $base -}}
{{- end -}}
{{- end -}}

{{/*
Service account name for an application component.
*/}}
{{- define "tuist.componentServiceAccountName" -}}
{{- $serviceAccount := index .root.Values .component "serviceAccount" -}}
{{- if $serviceAccount.create -}}
  {{- default (printf "%s-%s" (include "tuist.fullname" .root) .component) $serviceAccount.name -}}
{{- else -}}
  {{- default "default" $serviceAccount.name -}}
{{- end -}}
{{- end -}}

{{/*
Optional pod spec defaults shared across workloads.
*/}}
{{- define "tuist.podScheduling" -}}
{{- with .Values.global.imagePullSecrets }}
imagePullSecrets:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.global.nodeSelector }}
nodeSelector:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- with .Values.global.tolerations }}
tolerations:
  {{- toYaml . | nindent 2 }}
{{- end }}
{{- end }}

{{/*
Mac mini fleet names. "Fleet" stays as the human-facing label
for "a logical group of identical Mac minis" — CAPI doesn't ship
a Fleet primitive, but the concept is real, and it ties together
every resource that needs to share an identity:

  - the MachineDeployment + MachineSet + Machines that own host
    lifecycle
  - the ScalewayAppleSiliconMachineTemplate the deployment clones
    from
  - the per-fleet SSH-key Secret (`<fleetName>-ssh`)
  - the Node label `tuist.dev/fleet=<name>` and the Pod
    nodeSelector that pins workloads to the right fleet

Centralizing the name in this helper keeps macos-fleet.yaml
and the workload Deployments pinned to the
same value without copy-paste drift.

Defaults pin the existing xcresult fleet to its release-name-
derived value so a chart upgrade doesn't rename Mac minis (which
would otherwise force the operator to re-order hosts under
Scaleway's 24h-floor). Override `macosFleet.name` only on a
green-field cluster.
*/}}
{{- define "tuist.macosFleetName" -}}
{{- .Values.macosFleet.name | default (include "tuist.componentName" (dict "root" . "component" "macos-fleet")) -}}
{{- end -}}

{{- define "tuist.runnersFleetName" -}}
{{- .Values.runnersFleet.name | default (include "tuist.componentName" (dict "root" . "component" "runners-fleet")) -}}
{{- end -}}

{{- define "tuist.rackFleetName" -}}
{{- .Values.rackFleet.name | default (include "tuist.componentName" (dict "root" . "component" "rack-fleet")) -}}
{{- end -}}

{{/*
The `tuist.dev/fleet` a rack site's Nodes carry: the rack fleet's own name at
`rackFleet.site` and at every other site whose runners are on
(`tuist.rackSiteRunsRunners`), because the rack's runner pools span those sites;
at a site whose runners are off, its `nodeFleet`, by default
`<rack fleet>-<site>`, so no rack pool places a runner on its minis. Called with
(dict "root" $ "site" <site>).
*/}}
{{- define "tuist.rackSiteFleetName" -}}
{{- $root := .root -}}
{{- $fleet := include "tuist.rackFleetName" $root -}}
{{- if and (ne .site $root.Values.rackFleet.site) (ne (include "tuist.rackSiteRunsRunners" .) "true") -}}
{{- $site := get ($root.Values.rackFleet.sites | default dict) .site | default dict -}}
{{- $fleet = $site.nodeFleet | default (printf "%s-%s" $fleet .site) -}}
{{- if gt (len $fleet) 63 -}}
{{- fail (printf "rackFleet.sites.%s: the fleet %q is longer than a label value's 63 characters; set its nodeFleet" .site $fleet) -}}
{{- end -}}
{{- end -}}
{{- $fleet -}}
{{- end -}}

{{/*
"true" when rack site `.site` runs the rack's runners: `rackFleet.runners.enabled`
at `rackFleet.site`, and `rackFleet.sites.<site>.runners.enabled` at any other
site. The rack's runner pools are one per Xcode and shape and span every such
site, and a RunnerPool has one guest size, so a site whose runners are on runs
the rack's runner settings: its `runners` block may only repeat them, and the
render fails when it sets one differently (a different guest shape, rack shape,
stacked image or scaling), when the rack's own runners are off, or when it
names its own `nodeFleet`. Called with (dict "root" $ "site" <site>).
*/}}
{{- define "tuist.rackSiteRunsRunners" -}}
{{- $root := .root -}}
{{- $rack := $root.Values.rackFleet.runners | default dict -}}
{{- if eq .site $root.Values.rackFleet.site -}}
{{- dig "enabled" false $rack -}}
{{- else -}}
{{- $site := get ($root.Values.rackFleet.sites | default dict) .site | default dict -}}
{{- $runners := $site.runners | default dict -}}
{{- if dig "enabled" false $runners -}}
{{- if not (dig "enabled" false $rack) -}}
{{- fail (printf "rackFleet.sites.%s.runners.enabled needs rackFleet.runners.enabled: the rack's runner pools span every site whose runners are on" .site) -}}
{{- end -}}
{{- if $site.nodeFleet -}}
{{- fail (printf "rackFleet.sites.%s.nodeFleet is set, but the site's runners are on: its minis join the rack fleet that the rack's runner pools select" .site) -}}
{{- end -}}
{{- range $key := list "stackedImages" "autoscaling" "rollout" "xcodeOverrides" "guestShapes" "shapes" -}}
{{- if and (hasKey $runners $key) (ne (toJson (get $runners $key)) (toJson (get $rack $key))) -}}
{{- fail (printf "rackFleet.sites.%s.runners.%s differs from rackFleet.runners.%s: the rack's runner pools run one guest per Xcode and shape at every site whose runners are on, so drop it or make it the same" $.site $key $key) -}}
{{- end -}}
{{- end -}}
true
{{- else -}}
false
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
The rack fleet's sites as a JSON list of `{site, fleet}`: `rackFleet.site`
first, when set, then each key of `rackFleet.sites` in name order, each with
the fleet its Nodes carry (`tuist.rackSiteFleetName`).
*/}}
{{- define "tuist.rackSites" -}}
{{- $sites := list -}}
{{- with .Values.rackFleet.site -}}
{{- $sites = append $sites (dict "site" . "fleet" (include "tuist.rackFleetName" $)) -}}
{{- end -}}
{{- range $name := keys (.Values.rackFleet.sites | default dict) | sortAlpha -}}
{{- if eq $name $.Values.rackFleet.site -}}
{{- fail (printf "rackFleet.sites.%s is rackFleet.site; that site's settings are rackFleet's own" $name) -}}
{{- end -}}
{{- $sites = append $sites (dict "site" $name "fleet" (include "tuist.rackSiteFleetName" (dict "root" $ "site" $name))) -}}
{{- end -}}
{{- $sites | toJson -}}
{{- end -}}

{{- define "tuist.rackLinuxFleetName" -}}
{{- .Values.rackLinuxFleet.name | default (include "tuist.componentName" (dict "root" . "component" "rack-linux")) -}}
{{- end -}}

{{- define "tuist.buildersFleetName" -}}
{{- .Values.buildersFleet.name | default (include "tuist.componentName" (dict "root" . "component" "builders-fleet")) -}}
{{- end -}}

{{/*
Linux runner fleet name — the value of the
`node.cluster.x-k8s.io/pool=` label CAPI's label-sync propagates from
the runner MachineDeployment to each runner Node. The chart's Linux
RunnerPool CRs render this as `spec.fleetSelector`; the
runners-controller's podtemplate uses it as the Pod's nodeSelector
on the `node.cluster.x-k8s.io/pool=` key.

Cluster team-managed: the matching entry must exist in
`infra/k8s/clusters/cluster-<env>.yaml` under
`spec.topology.workers.machineDeployments[]` with
`metadata.labels.node.cluster.x-k8s.io/pool: <this value>`.

Defaults to `runners-linux` to match the convention in
`cluster-staging.yaml`. Override via `runnersFleetLinux.name` only
if the cluster topology uses a different pool name.
*/}}
{{- define "tuist.runnersFleetLinuxName" -}}
{{- .Values.runnersFleetLinux.name | default "runners-linux" -}}
{{- end -}}

{{/*
The Secret holding the object-storage credentials, which is not always the
same one. With `managedSecrets` the credentials are synced into their own
Secret by External Secrets and the chart never sees their values; without it
they are rendered into app-secrets from values. `server-deployment.yaml`
branches on this inline; anything else that needs those credentials has to
branch the same way, or it reads a key that exists and is empty.
*/}}
{{- define "tuist.objectStorageCredentialsSecretName" -}}
{{- if and (eq .Values.objectStorage.mode "external") .Values.objectStorage.external.managedSecrets -}}
{{ include "tuist.componentName" (dict "root" . "component" "object-storage-external-secrets") }}
{{- else -}}
{{ include "tuist.componentName" (dict "root" . "component" "app-secrets") }}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageEndpoint" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
http://{{ include "tuist.componentName" (dict "root" . "component" "object-storage") }}:9000
{{- else -}}
{{- .Values.objectStorage.external.endpoint -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageAccessKey" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.rootUser -}}
{{- else -}}
{{- .Values.objectStorage.external.accessKey -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageSecretKey" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.rootPassword -}}
{{- else -}}
{{- .Values.objectStorage.external.secretKey -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageRegion" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.region -}}
{{- else -}}
{{- .Values.objectStorage.external.region -}}
{{- end -}}
{{- end -}}

{{/*
S3 storage driver env for a CNCF `distribution` registry. Used by the
Docker Hub pull-through cache (registryCache). Kept as a helper rather
than inlined because the credential branching is fiddly and a second
registry component would need exactly the same env.

Call with the component's `s3` values:

  {{- include "tuist.registryStorageEnv" (dict "root" . "s3" .Values.registryCache.s3) | nindent 12 }}
*/}}
{{- define "tuist.registryStorageEnv" -}}
{{- $root := .root -}}
{{- $objectStorageAccessKey := include "tuist.objectStorageAccessKey" $root -}}
{{- $objectStorageSecretKey := include "tuist.objectStorageSecretKey" $root -}}
{{- $endpoint := .s3.endpoint | default (include "tuist.objectStorageEndpoint" $root) -}}
- name: REGISTRY_STORAGE
  value: s3
- name: REGISTRY_STORAGE_S3_REGION
  value: {{ .s3.region | default (include "tuist.objectStorageRegion" $root) | quote }}
- name: REGISTRY_STORAGE_S3_REGIONENDPOINT
  value: {{ $endpoint | quote }}
- name: REGISTRY_STORAGE_S3_FORCEPATHSTYLE
  value: "true"
# Embedded MinIO is plain http (:9000); external object stores
# (Tigris) are https. Drive TLS off the storage mode so the S3
# driver doesn't try to speak TLS to an http endpoint.
# An `s3.endpoint` override says its scheme itself.
- name: REGISTRY_STORAGE_S3_SECURE
  {{- if .s3.endpoint }}
  value: {{ ternary "true" "false" (hasPrefix "https://" $endpoint) | quote }}
  {{- else }}
  value: {{ ternary "false" "true" (eq $root.Values.objectStorage.mode "embedded") | quote }}
  {{- end }}
- name: REGISTRY_STORAGE_S3_BUCKET
  value: {{ .s3.bucket | quote }}
- name: REGISTRY_STORAGE_S3_ROOTDIRECTORY
  value: {{ .s3.rootDirectory | quote }}
{{- if .s3.existingSecret }}
# A store of its own, with its own keys (access-key-id, secret-access-key).
- name: REGISTRY_STORAGE_S3_ACCESSKEY
  valueFrom:
    secretKeyRef:
      name: {{ .s3.existingSecret }}
      key: access-key-id
- name: REGISTRY_STORAGE_S3_SECRETKEY
  valueFrom:
    secretKeyRef:
      name: {{ .s3.existingSecret }}
      key: secret-access-key
{{- else if and (eq $root.Values.objectStorage.mode "external") $root.Values.objectStorage.external.managedSecrets }}
# Managed envs: the real S3 creds live in the ESO-synced
# object-storage-external-secrets Secret. app-secrets carries
# only the (empty) values-supplied key, so the registry must read
# from here — same branch the server uses.
- name: REGISTRY_STORAGE_S3_ACCESSKEY
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" $root "component" "object-storage-external-secrets") }}
      key: object-storage-access-key
- name: REGISTRY_STORAGE_S3_SECRETKEY
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" $root "component" "object-storage-external-secrets") }}
      key: object-storage-secret-key
{{- else if and $objectStorageAccessKey $objectStorageSecretKey }}
- name: REGISTRY_STORAGE_S3_ACCESSKEY
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" $root "component" "app-secrets") }}
      key: object-storage-access-key
- name: REGISTRY_STORAGE_S3_SECRETKEY
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" $root "component" "app-secrets") }}
      key: object-storage-secret-key
{{- end }}
{{- end -}}

{{- define "tuist.objectStorageBucketDefault" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.buckets.default -}}
{{- else -}}
{{- .Values.objectStorage.external.buckets.default -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageBucketCache" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.buckets.cache -}}
{{- else -}}
{{- .Values.objectStorage.external.buckets.cache -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageBucketXcodeCache" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.buckets.xcodeCache -}}
{{- else -}}
{{- .Values.objectStorage.external.buckets.xcodeCache -}}
{{- end -}}
{{- end -}}

{{- define "tuist.objectStorageBucketRegistry" -}}
{{- if eq .Values.objectStorage.mode "embedded" -}}
{{- .Values.objectStorage.embedded.buckets.registry -}}
{{- else -}}
{{- .Values.objectStorage.external.buckets.registry -}}
{{- end -}}
{{- end -}}

{{- define "tuist.serverObjectStorageEnv" -}}
- name: TUIST_OBJECT_STORAGE_PROVIDER
  value: {{ .Values.server.storage.provider | quote }}
{{- if eq .Values.server.storage.provider "azure_blob" }}
- name: TUIST_AZURE_STORAGE_ACCOUNT_NAME
  value: {{ .Values.server.azureBlob.accountName | quote }}
- name: TUIST_AZURE_BLOB_CONTAINER_NAME
  value: {{ .Values.server.azureBlob.containerName | quote }}
{{- with .Values.server.azureBlob.endpoint }}
- name: TUIST_AZURE_BLOB_ENDPOINT
  value: {{ . | quote }}
{{- end }}
- name: TUIST_AZURE_BLOB_SERVICE_VERSION
  value: {{ .Values.server.azureBlob.serviceVersion | quote }}
{{- if .Values.server.azureBlob.accountKey }}
- name: TUIST_AZURE_STORAGE_ACCOUNT_KEY
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" . "component" "app-secrets") }}
      key: azure-blob-account-key
{{- end }}
{{- end }}
{{- end -}}

{{/*
CNPG generates `<cluster-name>-app` for the owner / migration role from
`bootstrap.initdb.owner`. Managed runtime roles use the password Secret
names declared in `managed.roles[].passwordSecret.name`.
*/}}
{{- define "tuist.cnpgClusterName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "pg") -}}
{{- end -}}

{{/*
The cluster clients use: `TUIST_PG_ACTIVE_CLUSTER` in the server overrides
ConfigMap when `postgresql.cnpg.activeEndpoint.enabled`, read with `lookup` so
a cutover set at runtime holds through deploys, else this chart's cluster.
See "PostgreSQL 18 blue/green migration" in infra/cnpg/README.md.
*/}}
{{- define "tuist.cnpgActiveCluster" -}}
{{- $active := "" -}}
{{- $overrideName := include "tuist.componentName" (dict "root" . "component" "server-overrides") -}}
{{- if .Values.postgresql.cnpg.activeEndpoint.enabled -}}
{{- $switches := lookup "v1" "ConfigMap" .Release.Namespace $overrideName -}}
{{- if $switches -}}
{{- $active = index ($switches.data | default dict) "TUIST_PG_ACTIVE_CLUSTER" | default "" -}}
{{- end -}}
{{- end -}}
{{/*
The switch is operator-owned but writable by anyone who can patch that
ConfigMap, and it becomes a CNPG cluster name, Service selector values and the
migration Secret name, so validate it as a DNS-1123 label and nothing else.
Without this a newline in the value injects whole extra documents into the
manifest the cluster-admin deploy applies, or silently repoints every DB client.
*/}}
{{- if and (ne $active "") (not (regexMatch "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" $active)) -}}
{{- fail (printf "TUIST_PG_ACTIVE_CLUSTER in the %s ConfigMap must be a DNS-1123 label ([a-z0-9] and -, <=63 chars), got %q." $overrideName $active) -}}
{{- end -}}
{{- if gt (len $active) 63 -}}
{{- fail (printf "TUIST_PG_ACTIVE_CLUSTER in the %s ConfigMap must be at most 63 characters, got %d." $overrideName (len $active)) -}}
{{- end -}}
{{- $active | default (include "tuist.cnpgClusterName" .) -}}
{{- end -}}

{{/* The owner Secret CNPG generates for the active cluster (migrations). */}}
{{- define "tuist.cnpgAppSecretName" -}}
{{- printf "%s-app" (include "tuist.cnpgActiveCluster" .) -}}
{{- end -}}

{{/*
Hosts clients dial: the chart-owned `pg-active` Services when
`activeEndpoint.enabled`, else the cluster's own Services. The `pg-active`
Services are rendered by postgresql-cnpg-active-services.yaml.
*/}}
{{- define "tuist.cnpgClientServiceRW" -}}
{{- if .Values.postgresql.cnpg.activeEndpoint.enabled -}}
{{- include "tuist.componentName" (dict "root" . "component" "pg-active-rw") -}}
{{- else -}}
{{- include "tuist.cnpgServiceRW" . -}}
{{- end -}}
{{- end -}}

{{- define "tuist.cnpgClientServicePooler" -}}
{{- if .Values.postgresql.cnpg.activeEndpoint.enabled -}}
{{- include "tuist.componentName" (dict "root" . "component" "pg-active-pooler-rw") -}}
{{- else -}}
{{- include "tuist.cnpgServicePooler" . -}}
{{- end -}}
{{- end -}}

{{- define "tuist.cnpgWebRoleSecretName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "pg-tuist-web") -}}
{{- end -}}

{{- define "tuist.cnpgServiceRW" -}}
{{- printf "%s-rw" (include "tuist.cnpgClusterName" .) -}}
{{- end -}}

{{- define "tuist.cnpgServiceRO" -}}
{{- printf "%s-ro" (include "tuist.cnpgClusterName" .) -}}
{{- end -}}

{{/*
CNPG clients connect over TLS and verify the server against the cluster's
self-signed CA (`<cluster>-ca`, which CNPG generates and renews). Only its
`ca.crt` key is mounted, never `ca.key`. The PgBouncer pooler presents the
cluster's `-rw` certificate, which does not list the pooler Service, so
pooled clients check the certificate against the `-rw` name instead. So do
all clients when they dial the `pg-active` Services, whose names no
certificate lists. Call with (dict "root" $ "pooled" <bool>).
*/}}
{{- define "tuist.cnpgTLSEnv" -}}
{{- $root := .root -}}
{{- if $root.Values.postgresql.cnpg.clientTLS }}
- name: TUIST_USE_SSL_FOR_DATABASE
  value: "1"
- name: TUIST_DATABASE_SSL_VERIFY
  value: "1"
- name: TUIST_DATABASE_SSL_CA_CERT_FILE
  value: /var/run/secrets/postgresql-ca/ca.crt
{{- if or .pooled $root.Values.postgresql.cnpg.activeEndpoint.enabled }}
- name: TUIST_DATABASE_SSL_SERVER_NAME
  value: {{ include "tuist.cnpgServiceRW" $root | quote }}
{{- end }}
{{- else }}
- name: TUIST_USE_SSL_FOR_DATABASE
  value: "0"
{{- end }}
{{- end -}}

{{/* "true" when the pod needs the CNPG CA mounted, empty otherwise. */}}
{{- define "tuist.cnpgCAMounted" -}}
{{- if and (eq .Values.postgresql.mode "cnpg") .Values.postgresql.cnpg.clientTLS -}}true{{- end -}}
{{- end -}}

{{- define "tuist.cnpgCAVolumeMount" -}}
- name: postgresql-ca
  mountPath: /var/run/secrets/postgresql-ca
  readOnly: true
{{- end -}}

{{/* No subPath, so the kubelet refreshes the file when CNPG renews the CA. */}}
{{- define "tuist.cnpgCAVolume" -}}
- name: postgresql-ca
  secret:
    secretName: {{ printf "%s-ca" (include "tuist.cnpgClusterName" .) }}
    items:
      - key: ca.crt
        path: ca.crt
{{- end -}}

{{/* CNPG names the Pooler's Service after the Pooler CR's metadata.name. */}}
{{- define "tuist.cnpgServicePooler" -}}
{{- printf "%s-pooler-rw" (include "tuist.cnpgClusterName" .) -}}
{{- end -}}

{{- define "tuist.externalPostgresqlHostEnv" -}}
TUIST_POSTGRESQL_HOST
{{- end -}}

{{- define "tuist.externalPostgresqlUsernameEnv" -}}
TUIST_POSTGRESQL_USERNAME
{{- end -}}

{{- define "tuist.externalPostgresqlPasswordEnv" -}}
TUIST_POSTGRESQL_PASSWORD
{{- end -}}

{{- define "tuist.externalPostgresqlSecretEnv" -}}
{{- if and (eq .Values.postgresql.mode "external") .Values.postgresql.external.existingSecret -}}
{{- $secretName := .Values.postgresql.external.existingSecret -}}
{{- $keys := .Values.postgresql.external.existingSecretKeys | default dict -}}
- name: {{ include "tuist.externalPostgresqlHostEnv" . }}
  valueFrom:
    secretKeyRef:
      name: {{ $secretName | quote }}
      key: {{ required "postgresql.external.existingSecretKeys.host is required when postgresql.external.existingSecret is set" $keys.host | quote }}
- name: {{ include "tuist.externalPostgresqlUsernameEnv" . }}
  valueFrom:
    secretKeyRef:
      name: {{ $secretName | quote }}
      key: {{ required "postgresql.external.existingSecretKeys.username is required when postgresql.external.existingSecret is set" $keys.username | quote }}
- name: {{ include "tuist.externalPostgresqlPasswordEnv" . }}
  valueFrom:
    secretKeyRef:
      name: {{ $secretName | quote }}
      key: {{ required "postgresql.external.existingSecretKeys.password is required when postgresql.external.existingSecret is set" $keys.password | quote }}
{{- end -}}
{{- end -}}

{{- define "tuist.databaseUrl" -}}
{{- if eq .Values.postgresql.mode "embedded" -}}
ecto://{{ .Values.postgresql.embedded.username }}:{{ .Values.postgresql.embedded.password }}@{{ include "tuist.componentName" (dict "root" . "component" "postgresql") }}:5432/{{ .Values.postgresql.embedded.database }}
{{- else if eq .Values.postgresql.mode "external" -}}
{{- if .Values.postgresql.external.existingSecret -}}
ecto://$({{ include "tuist.externalPostgresqlUsernameEnv" . }}):$({{ include "tuist.externalPostgresqlPasswordEnv" . }})@$({{ include "tuist.externalPostgresqlHostEnv" . }}):{{ .Values.postgresql.external.port }}/{{ .Values.postgresql.external.database }}
{{- else -}}
ecto://{{ .Values.postgresql.external.username }}:{{ .Values.postgresql.external.password }}@{{ .Values.postgresql.external.host }}:{{ .Values.postgresql.external.port }}/{{ .Values.postgresql.external.database }}
{{- end -}}
{{- else if eq .Values.postgresql.mode "cnpg" -}}
{{- fail "tuist.databaseUrl is not literal under postgresql.mode=cnpg — wire DATABASE_URL from the CNPG-generated Secret via envFrom or secretKeyRef instead." -}}
{{- end -}}
{{- end -}}

{{- define "tuist.databaseHost" -}}
{{- if eq .Values.postgresql.mode "embedded" -}}
{{ include "tuist.componentName" (dict "root" . "component" "postgresql") }}
{{- else if eq .Values.postgresql.mode "cnpg" -}}
{{ include "tuist.cnpgClientServiceRW" . }}
{{- else if eq .Values.postgresql.mode "external" -}}
{{- if .Values.postgresql.external.existingSecret -}}
$({{ include "tuist.externalPostgresqlHostEnv" . }})
{{- else -}}
{{- .Values.postgresql.external.host -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "tuist.databasePort" -}}
{{- if eq .Values.postgresql.mode "embedded" -}}
5432
{{- else if eq .Values.postgresql.mode "cnpg" -}}
5432
{{- else -}}
{{- .Values.postgresql.external.port -}}
{{- end -}}
{{- end -}}

{{- define "tuist.databaseName" -}}
{{- if eq .Values.postgresql.mode "embedded" -}}
{{- .Values.postgresql.embedded.database -}}
{{- else if eq .Values.postgresql.mode "cnpg" -}}
{{- .Values.postgresql.cnpg.database -}}
{{- else -}}
{{- .Values.postgresql.external.database -}}
{{- end -}}
{{- end -}}

{{- define "tuist.databaseUsername" -}}
{{- if eq .Values.postgresql.mode "embedded" -}}
{{- .Values.postgresql.embedded.username -}}
{{- else if eq .Values.postgresql.mode "cnpg" -}}
{{- .Values.postgresql.cnpg.owner -}}
{{- else if eq .Values.postgresql.mode "external" -}}
{{- if .Values.postgresql.external.existingSecret -}}
$({{ include "tuist.externalPostgresqlUsernameEnv" . }})
{{- else -}}
{{- .Values.postgresql.external.username -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "tuist.clickhouseUrl" -}}
{{- if eq .Values.clickhouse.mode "embedded" -}}
http://{{ include "tuist.componentName" (dict "root" . "component" "clickhouse") }}:8123/{{ .Values.clickhouse.embedded.database }}
{{- else -}}
{{- .Values.clickhouse.external.url -}}
{{- end -}}
{{- end -}}

{{/*
TUIST_CLICKHOUSE_URL env-var block. Emits a `value:` literal by default, or a
`valueFrom.secretKeyRef` pointing at clickhouse.external.existingSecret when
that field is set — the escape hatch for Vault-synced installs that don't
want ClickHouse credentials rendered into the manifest. Mutually exclusive
with `clickhouse.external.url`. Empty in `managed` mode, where
`tuist.clickhouseManagedEnv` supplies the URL instead.
*/}}
{{- define "tuist.clickhouseUrlEnv" -}}
{{- if ne .Values.clickhouse.mode "managed" -}}
{{- $existingSecret := "" -}}
{{- if eq .Values.clickhouse.mode "external" -}}
{{- $existingSecret = .Values.clickhouse.external.existingSecret | default "" -}}
{{- end -}}
{{- if ne $existingSecret "" -}}
{{- if ne (.Values.clickhouse.external.url | default "") "" -}}
{{- fail "clickhouse.external.existingSecret is mutually exclusive with clickhouse.external.url; pick one source for TUIST_CLICKHOUSE_URL." -}}
{{- end -}}
{{- $key := .Values.clickhouse.external.existingSecretKey | default "" -}}
{{- if eq $key "" -}}
{{- fail "clickhouse.external.existingSecretKey is required when clickhouse.external.existingSecret is set." -}}
{{- end }}
- name: TUIST_CLICKHOUSE_URL
  valueFrom:
    secretKeyRef:
      name: {{ $existingSecret | quote }}
      key: {{ $key | quote }}
{{- else }}
- name: TUIST_CLICKHOUSE_URL
  value: {{ include "tuist.clickhouseUrl" . | quote }}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
TUIST_SECRET_KEY_BASE env-var block. Points at the chart-managed app-secrets
Secret by default, or at server.secretKeyBaseExistingSecret when that field
is set — the escape hatch for Vault-synced installs. Mutually exclusive with
`server.secretKeyBase`.
*/}}
{{- define "tuist.secretKeyBaseEnv" -}}
{{- $existingSecret := .Values.server.secretKeyBaseExistingSecret | default "" -}}
{{- if ne $existingSecret "" -}}
{{- if ne (.Values.server.secretKeyBase | default "") "" -}}
{{- fail "server.secretKeyBaseExistingSecret is mutually exclusive with server.secretKeyBase; pick one source for TUIST_SECRET_KEY_BASE." -}}
{{- end -}}
{{- $key := .Values.server.secretKeyBaseExistingSecretKey | default "" -}}
{{- if eq $key "" -}}
{{- fail "server.secretKeyBaseExistingSecretKey is required when server.secretKeyBaseExistingSecret is set." -}}
{{- end }}
- name: TUIST_SECRET_KEY_BASE
  valueFrom:
    secretKeyRef:
      name: {{ $existingSecret | quote }}
      key: {{ $key | quote }}
{{- else }}
- name: TUIST_SECRET_KEY_BASE
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.componentName" (dict "root" . "component" "app-secrets") | quote }}
      key: server-secret-key-base
{{- end -}}
{{- end -}}

{{- define "tuist.clickhouseReadyUrl" -}}
{{- if or (eq .Values.clickhouse.mode "embedded") (eq .Values.clickhouse.mode "managed") -}}
http://{{ include "tuist.componentName" (dict "root" . "component" "clickhouse") }}:8123/ping
{{- else if .Values.clickhouse.external.pingUrl -}}
{{- .Values.clickhouse.external.pingUrl -}}
{{- else -}}
{{- .Values.clickhouse.external.url -}}
{{- end -}}
{{- end -}}

{{/* The Erlang distribution TLS mode in effect: "off" without clustering. */}}
{{- define "tuist.distributionTLSMode" -}}
{{- if .Values.server.cluster.enabled -}}{{ .Values.server.cluster.tls.mode | default "off" }}{{- else -}}off{{- end -}}
{{- end -}}

{{- define "tuist.distributionTLSSecretName" -}}
{{- .Values.server.cluster.tls.existingSecret | default (include "tuist.componentName" (dict "root" . "component" "server-cluster-tls")) -}}
{{- end -}}

{{/*
The internal API's TLS mode in effect (server.internalTLS): `mode`, capped by
the TUIST_INTERNAL_TLS_CAP key of the operator-owned server overrides
ConfigMap (server.runtimeOverrides; infra/mise/tasks/k8s/internal-tls-cap.sh).
The chart never renders that ConfigMap, so a cap set at runtime holds through
every later deploy. The server reads the same key through envFrom.
*/}}
{{- define "tuist.internalTLSMode" -}}
{{- if .Values.server.enabled -}}
{{- $mode := .Values.server.internalTLS.mode | default "off" -}}
{{- $overrideName := include "tuist.internalTLSOverrideName" . -}}
{{- $override := lookup "v1" "ConfigMap" .Release.Namespace $overrideName -}}
{{- $data := ($override | default dict).data | default dict -}}
{{- $cap := get $data "TUIST_INTERNAL_TLS_CAP" -}}
{{- if and (hasKey $data "TUIST_INTERNAL_TLS_CAP") (not (has $cap (list "off" "serve"))) -}}
{{- fail (printf "TUIST_INTERNAL_TLS_CAP in the %s ConfigMap must be off or serve, got %q." $overrideName $cap) -}}
{{- end -}}
{{- if eq $cap "off" -}}off{{- else if and (eq $cap "serve") (eq $mode "use") -}}serve{{- else -}}{{ $mode }}{{- end -}}
{{- else -}}off{{- end -}}
{{- end -}}

{{/*
Truthy when Kura's control plane takes part in internal TLS
(server.internalTLS.kura): from `serve` on, Kura may reach the TLS port and
the controller mounts the CA for instances the server moves to it.
*/}}
{{/* server.internalTLS.runnerDispatch, from `serve` on (CA and network policy). */}}
{{- define "tuist.internalTLSRunnerDispatch" -}}
{{- if and .Values.server.internalTLS.runnerDispatch .Values.runnersFleet.enabled (ne (include "tuist.internalTLSMode" .) "off") -}}true{{- end -}}
{{- end -}}

{{- define "tuist.internalTLSKura" -}}
{{- if and .Values.server.internalTLS.kura .Values.kuraController.enabled (ne (include "tuist.internalTLSMode" .) "off") -}}true{{- end -}}
{{- end -}}

{{/* The operator-owned server overrides ConfigMap (server.runtimeOverrides). */}}
{{- define "tuist.internalTLSOverrideName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "server-overrides") -}}
{{- end -}}

{{/*
Every key the server overrides ConfigMap may hold, with the values each
accepts: the switches the server reads by key (server-deployment.yaml and
tuist.pulseTLSEnv), and those
the chart reads with `lookup` (TUIST_CNPG_IMAGE_TAG, TUIST_PG_ACTIVE_CLUSTER).
Deploys refuse any other key or value (server-deployment.yaml).
*/}}
{{- define "tuist.serverOverridePatterns" -}}
{{- toJson (dict
  "TUIST_INTERNAL_TLS_CAP" "^(off|serve)$"
  "TUIST_SHARD_STORAGE_PRIVATE_TLS" "^off$"
  "TUIST_PULSE_TLS_OVERRIDE" "^off$"
  "TUIST_OPERATOR_GRANT_ALGORITHMS" "^[A-Za-z0-9-]+( *, *[A-Za-z0-9-]+)*$"
  "TUIST_CNPG_IMAGE_TAG" "^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$"
  "TUIST_PG_ACTIVE_CLUSTER" "^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$") -}}
{{- end -}}

{{- define "tuist.internalTLSSecretName" -}}
{{- .Values.server.internalTLS.existingSecret | default (include "tuist.componentName" (dict "root" . "component" "server-internal-tls")) -}}
{{- end -}}

{{/* ConfigMap with the internal API's CA (ca.crt), in every caller's namespace. */}}
{{- define "tuist.internalCAName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "server-internal-ca") -}}
{{- end -}}

{{/*
The internal API's CA and certificate as a dict of ca.crt, tls.crt and tls.key:
read back from the live Secret, or generated on the first install. Kept on
.Values so every template of one render sees the same CA.
*/}}
{{- define "tuist.internalTLSData" -}}
{{- $tls := .Values.server.internalTLS -}}
{{- if not (hasKey $tls "generatedData") -}}
{{- $name := include "tuist.internalTLSSecretName" . -}}
{{- $existing := lookup "v1" "Secret" .Release.Namespace $name -}}
{{- $data := dict -}}
{{- if $existing -}}
{{- range $key := list "ca.crt" "tls.crt" "tls.key" -}}
{{- $value := get ($existing.data | default dict) $key -}}
{{- if not $value -}}
{{- fail (printf "The %s Secret is missing %s. Restore it; a new CA would fail every caller that trusts the current one." $name $key) -}}
{{- end -}}
{{- $_ := set $data $key ($value | b64dec) -}}
{{- end -}}
{{- else if $tls.existingSecret -}}
{{- fail (printf "server.internalTLS.existingSecret %s was not found in %s; the chart reads its ca.crt to publish it." $name .Release.Namespace) -}}
{{- else -}}
{{- $server := include "tuist.componentName" (dict "root" . "component" "server") -}}
{{- $names := list $server (printf "%s.%s" $server .Release.Namespace) (printf "%s.%s.svc" $server .Release.Namespace) (printf "%s.%s.svc.cluster.local" $server .Release.Namespace) -}}
{{- $caKey := genPrivateKey "ecdsa" -}}
{{- $ca := genCAWithKey (printf "%s-internal-ca" $server) 3650 $caKey -}}
{{- $certKey := genPrivateKey "ecdsa" -}}
{{- $cert := genSignedCertWithKey (index $names 3) nil $names 3650 $ca $certKey -}}
{{- $data = dict "ca.crt" $ca.Cert "tls.crt" $cert.Cert "tls.key" $cert.Key -}}
{{- end -}}
{{- $_ := set $tls "generatedData" $data -}}
{{- end -}}
{{- toJson (get $tls "generatedData") -}}
{{- end -}}

{{/*
Base URL of the internal API for in-cluster callers: the server Service over
TLS in `use`, plaintext otherwise (byte for byte the URL callers had before).
*/}}
{{- define "tuist.serverInternalURL" -}}
{{- $server := include "tuist.componentName" (dict "root" . "component" "server") -}}
{{- if eq (include "tuist.internalTLSMode" .) "use" -}}
https://{{ $server }}.{{ .Release.Namespace }}.svc.cluster.local
{{- else -}}
http://{{ $server }}.{{ .Release.Namespace }}.svc.cluster.local:{{ .Values.server.service.port | default 80 }}
{{- end -}}
{{- end -}}

{{/*
How a caller in `use` trusts the CA: the ConfigMap mounted at this path and
SSL_CERT_DIR naming it after Go's default certificate directories. Go reads
every certificate in those directories on top of its default bundle, so the
caller still trusts the public CAs.
*/}}
{{- define "tuist.internalCAMountPath" -}}/var/run/secrets/tuist-server-internal-ca{{- end -}}

{{- define "tuist.internalCACertDirs" -}}
/etc/ssl/certs:/etc/pki/tls/certs:{{ include "tuist.internalCAMountPath" . }}
{{- end -}}

{{/*
A `use` caller's environment: its CA directories, and the internal API's URL
its arguments refer to (tuist.serverInternalURLArg), so an operator moves it
back to plaintext with `kubectl set env` (internal-tls-cap.sh).
*/}}
{{- define "tuist.internalCAEnv" -}}
- name: SSL_CERT_DIR
  value: {{ include "tuist.internalCACertDirs" . | quote }}
- name: TUIST_SERVER_INTERNAL_URL
  value: {{ include "tuist.serverInternalURL" . | quote }}
{{- end -}}

{{/* The internal API's URL in a `use` caller's arguments; the URL itself otherwise. */}}
{{- define "tuist.serverInternalURLArg" -}}
{{- if eq (include "tuist.internalTLSMode" .) "use" -}}$(TUIST_SERVER_INTERNAL_URL){{- else -}}{{ include "tuist.serverInternalURL" . }}{{- end -}}
{{- end -}}

{{- define "tuist.internalCAVolumeMount" -}}
- name: server-internal-ca
  mountPath: {{ include "tuist.internalCAMountPath" . }}
  readOnly: true
{{- end -}}

{{- define "tuist.internalCAVolume" -}}
- name: server-internal-ca
  configMap:
    name: {{ include "tuist.internalCAName" . }}
{{- end -}}

{{/* The embedded Valkey's TLS mode: "off" without an embedded Valkey. */}}
{{- define "tuist.redisTLSMode" -}}
{{- if and .Values.redis.enabled (eq .Values.redis.mode "embedded") -}}
{{- .Values.redis.embedded.tls.mode | default "off" -}}
{{- else -}}off{{- end -}}
{{- end -}}

{{/* "true" when the server talks to the embedded Valkey over TLS. */}}
{{- define "tuist.redisTLS" -}}
{{- if has (include "tuist.redisTLSMode" .) (list "use" "only") -}}true{{- end -}}
{{- end -}}

{{/*
Refuses a deploy that moves a staged TLS mode (an ordered list in which pods
only reach pods one step away) by more than one step from the live server
Deployment, or that moves it at all while the previous rollout has not
finished: the annotation changes when Helm applies the manifest, so until
every pod has rolled, pods of the step before may still run. lookup is empty
when rendering offline, which skips the check. `helm rollback` never renders
templates, so roll back one revision at a time.
Call with (dict "root" $ "modes" <list> "mode" <new mode> "annotation" <key>
"value" <values path, for messages> "allowJump" <bool>).
*/}}
{{- define "tuist.stagedModeGuard" -}}
{{- $root := .root -}}
{{- if not (has .mode .modes) -}}
{{- fail (printf "%s must be one of %s, got %q." .value (join ", " .modes) .mode) -}}
{{- end -}}
{{- $live := lookup "apps/v1" "Deployment" $root.Release.Namespace (include "tuist.componentName" (dict "root" $root "component" "server")) -}}
{{- if and $live (not .allowJump) -}}
{{- $liveMode := get ($live.metadata.annotations | default dict) .annotation | default "off" -}}
{{- if ne $liveMode .mode -}}
{{- $from := 0 -}}{{- $to := 0 -}}
{{- range $i, $m := .modes -}}{{- if eq $m $liveMode -}}{{- $from = $i -}}{{- end -}}{{- if eq $m $.mode -}}{{- $to = $i -}}{{- end -}}{{- end -}}
{{- if gt (sub (max $from $to) (min $from $to)) 1 -}}
{{- fail (printf "%s moves from %q to %q, more than one step: old and new pods could not reach each other during the roll. Deploy %q first, or set allowModeJump on a cluster that is not serving." .value $liveMode .mode (index .modes (ternary (add $from 1) (sub $from 1) (lt $from $to)))) -}}
{{- end -}}
{{- $status := $live.status | default dict -}}
{{- $replicas := get $status "replicas" | default 0 | int -}}
{{- if or (lt (get $status "observedGeneration" | default 0 | int64) ($live.metadata.generation | int64)) (ne (get $status "updatedReplicas" | default 0 | int) $replicas) (ne (get $status "availableReplicas" | default 0 | int) $replicas) -}}
{{- fail (printf "%s moves from %q to %q, but the server's previous rollout has not finished, so pods from before %q may still run. Wait for it (kubectl rollout status) and deploy again." .value $liveMode .mode $liveMode) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}


{{- define "tuist.redisTLSSecretName" -}}
{{- .Values.redis.embedded.tls.existingSecret | default (include "tuist.componentName" (dict "root" . "component" "redis-tls")) -}}
{{- end -}}

{{/*
The password is not in the URL: the server env defines TUIST_REDIS_PASSWORD
from the Secret first, and Kubernetes expands it here.
*/}}
{{- define "tuist.redisUrl" -}}
{{- if include "tuist.redisTLS" . -}}
rediss://default:$(TUIST_REDIS_PASSWORD)@{{ include "tuist.componentName" (dict "root" . "component" "redis-tls") }}:6380
{{- else if eq .Values.redis.mode "embedded" -}}
redis://{{ include "tuist.componentName" (dict "root" . "component" "redis") }}:6379
{{- else -}}
{{- .Values.redis.external.url -}}
{{- end -}}
{{- end -}}

{{- define "tuist.observabilityOtlpEndpoint" -}}
{{- if .Values.observability.enabled -}}
http://{{ include "tuist.componentName" (dict "root" . "component" "otel-collector") }}:4317
{{- end -}}
{{- end -}}

{{/*
Kura OAuth introspection client env vars. The values are sourced from
one of:

  1. An explicitly named Secret in this release's namespace when
     server.kuraIntrospection.secretName is set.

  2. The kura-shared-secrets Secret in this release's namespace when this
     release installs the kuraController (managed envs: one release runs
     both server and controller in their respective namespaces, the
     chart mirrors the Secret into the server namespace).

  3. The kura-shared-secrets Secret in this release's namespace when
     server.kuraIntrospection.useSharedSecret is true (preview envs:
     the kuraController is installed once at platform level into the
     `kura` namespace, and the deploy workflow copies the Secret into
     this release's namespace before installing the chart).

  4. The server-external-secrets ESO Secret when
     server.externalSecrets.kuraIntrospection.item is set.

*/}}
{{- define "tuist.kuraIntrospectionEnv" -}}
{{- $esoSecret := include "tuist.componentName" (dict "root" . "component" "server-external-secrets") -}}
{{- $kuraSharedSecret := "kura-shared-secrets" -}}
{{- $explicitSecret := .Values.server.kuraIntrospection.secretName | default "" -}}
{{- $useShared := or (and .Values.kuraController.enabled .Values.kuraController.sharedSecrets.enabled .Values.kuraController.sharedSecrets.kuraIntrospection.enabled) .Values.server.kuraIntrospection.useSharedSecret -}}
{{- if ne $explicitSecret "" }}
- name: KURA_CONTROL_PLANE_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $explicitSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_ID
- name: KURA_CONTROL_PLANE_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $explicitSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_SECRET
{{- else if $useShared }}
- name: KURA_CONTROL_PLANE_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $kuraSharedSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_ID
- name: KURA_CONTROL_PLANE_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $kuraSharedSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_SECRET
{{- else if ne (.Values.server.externalSecrets.kuraIntrospection.item | default "") "" }}
- name: KURA_CONTROL_PLANE_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $esoSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_ID
- name: KURA_CONTROL_PLANE_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $esoSecret | quote }}
      key: KURA_CONTROL_PLANE_CLIENT_SECRET
{{- end }}
{{- end }}

{{/*
License env vars. Resolves to one mutually exclusive source:
  1. ESO-managed Secret (server.externalSecrets.license.item or
     server.externalSecrets.license.certificateItem set) for managed
     environments that sync the license from 1Password.
  2. Chart-managed app-secrets Secret when server.license.key or
     server.license.certificateBase64 is inlined.
  3. Caller-managed Secret named by server.license.existingSecret, with
     per-field key names from server.license.existingSecretKeys. Use this
     when the license values are populated by an out-of-band flow (Vault,
     sealed-secrets, an ExternalSecret against a non-1Password store, …).
     A blank existingSecretKeys entry skips wiring that env var.
*/}}
{{- define "tuist.licenseEnv" -}}
{{- $appSecret := include "tuist.componentName" (dict "root" . "component" "app-secrets") -}}
{{- $esoSecret := include "tuist.componentName" (dict "root" . "component" "server-external-secrets") -}}
{{- $existingSecret := .Values.server.license.existingSecret | default "" -}}
{{- $existingKeys := .Values.server.license.existingSecretKeys | default dict -}}
{{- $useEsoKey := ne (.Values.server.externalSecrets.license.item | default "") "" -}}
{{- $useEsoCertificate := ne (.Values.server.externalSecrets.license.certificateItem | default "") "" -}}
{{- $useInlineKey := ne (.Values.server.license.key | default "") "" -}}
{{- $useInlineCertificate := ne (.Values.server.license.certificateBase64 | default "") "" -}}
{{- $useExistingKey := and (ne $existingSecret "") (ne (get $existingKeys "key" | default "") "") -}}
{{- $useExistingCertificate := and (ne $existingSecret "") (ne (get $existingKeys "certificateBase64" | default "") "") -}}
{{- if and $useEsoKey $useEsoCertificate -}}
{{- fail "server.externalSecrets.license.item and server.externalSecrets.license.certificateItem are mutually exclusive; pick one license source." -}}
{{- end -}}
{{- if and (or $useEsoKey $useEsoCertificate) (or $useInlineKey $useInlineCertificate) -}}
{{- fail "external and inline license settings are mutually exclusive; pick one license source." -}}
{{- end -}}
{{- if and $useInlineKey $useInlineCertificate -}}
{{- fail "server.license.key and server.license.certificateBase64 are mutually exclusive; pick one license source." -}}
{{- end -}}
{{- if and (ne $existingSecret "") (or $useEsoKey $useEsoCertificate $useInlineKey $useInlineCertificate) -}}
{{- fail "server.license.existingSecret is mutually exclusive with server.license.{key,certificateBase64} and with the server.externalSecrets.license path; pick one license source." -}}
{{- end -}}
{{- if and (ne $existingSecret "") (not (or $useExistingKey $useExistingCertificate)) -}}
{{- fail "server.license.existingSecret is set but neither existingSecretKeys.key nor existingSecretKeys.certificateBase64 names a key; give the chart a license source." -}}
{{- end -}}
{{- if not (or $useEsoKey $useEsoCertificate $useInlineKey $useInlineCertificate $useExistingKey $useExistingCertificate) -}}
{{- fail "no Tuist license source is configured; set exactly one online key or air-gapped certificate source." -}}
{{- end -}}
{{- /*
  Render BOTH the legacy, source-specific env names
  (`TUIST_LICENSE_KEY` / `TUIST_LICENSE_CERTIFICATE_BASE64`) AND the
  unified `TUIST_LICENSE` from the same Secret keys, so the server reads
  the license whichever name a caller or operator keeps using.

  The server's `Tuist.License.fetch_license/0` tries the legacy readers
  first (`license_key`, `license_certificate_base64`) and falls through
  to the unified `license_value` only when both come back nil. That
  makes the legacy variables the authoritative fallback in production:
  if a future bug on the `TUIST_LICENSE` dispatch regresses, the pod
  still boots because the legacy env is also set.

  The previous attempt at a single-env unification (#13750) left the
  pods crashing on canary without a captured log, so we are relanding
  the operator-facing unified name while keeping the belt-and-suspenders
  legacy names until the dispatch path is proven end-to-end.
*/}}
{{- if or $useEsoKey $useInlineKey $useExistingKey }}
- name: TUIST_LICENSE_KEY
  valueFrom:
    secretKeyRef:
      {{- if $useExistingKey }}
      name: {{ $existingSecret | quote }}
      key: {{ get $existingKeys "key" | quote }}
      {{- else }}
      name: {{ ternary $esoSecret $appSecret $useEsoKey | quote }}
      key: server-license-key
      {{- end }}
- name: TUIST_LICENSE
  valueFrom:
    secretKeyRef:
      {{- if $useExistingKey }}
      name: {{ $existingSecret | quote }}
      key: {{ get $existingKeys "key" | quote }}
      {{- else }}
      name: {{ ternary $esoSecret $appSecret $useEsoKey | quote }}
      key: server-license-key
      {{- end }}
{{- end }}
{{- if or $useEsoCertificate $useInlineCertificate $useExistingCertificate }}
- name: TUIST_LICENSE_CERTIFICATE_BASE64
  valueFrom:
    secretKeyRef:
      {{- if $useExistingCertificate }}
      name: {{ $existingSecret | quote }}
      key: {{ get $existingKeys "certificateBase64" | quote }}
      {{- else }}
      name: {{ ternary $esoSecret $appSecret $useEsoCertificate | quote }}
      key: server-license-certificate-base64
      {{- end }}
- name: TUIST_LICENSE
  valueFrom:
    secretKeyRef:
      {{- if $useExistingCertificate }}
      name: {{ $existingSecret | quote }}
      key: {{ get $existingKeys "certificateBase64" | quote }}
      {{- else }}
      name: {{ ternary $esoSecret $appSecret $useEsoCertificate | quote }}
      key: server-license-certificate-base64
      {{- end }}
{{- end }}
{{- end -}}

{{- define "tuist.serverHeadlessServiceName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "server-headless") -}}
{{- end -}}

{{- define "tuist.githubEnv" -}}
{{- if and .Values.server.enabled .Values.server.github.managedSecrets }}
{{- $secret := include "tuist.componentName" (dict "root" . "component" "github-external-secrets") -}}
- name: TUIST_GITHUB_APP_NAME
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-name
- name: TUIST_GITHUB_APP_ID
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-id
- name: TUIST_GITHUB_APP_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-client-id
- name: TUIST_GITHUB_APP_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-client-secret
- name: TUIST_GITHUB_APP_WEBHOOK_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-webhook-secret
- name: TUIST_GITHUB_APP_PRIVATE_KEY
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: app-private-key
{{- end }}
{{- end -}}

{{- define "tuist.googleEnv" -}}
{{- if and .Values.server.enabled .Values.server.google.managedSecrets }}
{{- $secret := include "tuist.componentName" (dict "root" . "component" "google-external-secrets") -}}
- name: TUIST_GOOGLE_OAUTH_CLIENT_ID
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: oauth-client-id
- name: TUIST_GOOGLE_OAUTH_CLIENT_SECRET
  valueFrom:
    secretKeyRef:
      name: {{ $secret | quote }}
      key: oauth-client-secret
{{- end }}
{{- end -}}

{{/*
envFrom entry for the consolidated server-config ExternalSecret. Every key in
that Secret is already a TUIST_* env var name, so a single secretRef wires the
whole runtime-secret set into the Server / Migration / Processor containers —
the replacement for decrypting priv/secrets/<env>.yml.enc. Emits nothing when
server.config.managedSecrets is off (self-hosted installs supply config their
own way).
*/}}
{{- define "tuist.serverConfigEnvFrom" -}}
{{- if and .Values.server.enabled .Values.server.config.managedSecrets }}
- secretRef:
    name: {{ include "tuist.componentName" (dict "root" . "component" "server-config-external-secrets") }}
{{- end }}
{{- end -}}

{{/*
Stable credential and desired identifiers for the managed ClickHouse operator
user. The migration job consumes the same values as the web server, so every
release converges the database user before the new pods start.
*/}}
{{- define "tuist.opsClickHouseSecretName" -}}
{{- .Values.server.config.opsClickHouse.existingSecret | default (include "tuist.componentName" (dict "root" . "component" "clickhouse-ops")) -}}
{{- end -}}

{{- define "tuist.opsClickHouseEnv" -}}
{{- if and .Values.server.enabled .Values.server.config.opsClickHouse.enabled }}
- name: TUIST_OPS_CLICKHOUSE_USERNAME
  value: {{ required "server.config.opsClickHouse.username is required when enabled" .Values.server.config.opsClickHouse.username | quote }}
- name: TUIST_OPS_CLICKHOUSE_ROLE
  value: {{ required "server.config.opsClickHouse.role is required when enabled" .Values.server.config.opsClickHouse.role | quote }}
- name: TUIST_OPS_CLICKHOUSE_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.opsClickHouseSecretName" . }}
      key: {{ .Values.server.config.opsClickHouse.passwordKey | default "password" | quote }}
{{- end }}
{{- end -}}

{{/*
The Grafana identity's name and role, for the migration Job that reconciles
it. Its password reaches the Job through the managed external secrets.
*/}}
{{- define "tuist.grafanaClickHouseEnv" -}}
{{- if and .Values.server.enabled .Values.server.config.grafanaClickHouse.enabled }}
{{- if not .Values.server.config.managedSecrets }}
{{- fail "server.config.grafanaClickHouse needs server.config.managedSecrets: its password comes from the managed external secrets." }}
{{- end }}
- name: TUIST_GRAFANA_CLICKHOUSE_USERNAME
  value: {{ required "server.config.grafanaClickHouse.username is required when enabled" .Values.server.config.grafanaClickHouse.username | quote }}
- name: TUIST_GRAFANA_CLICKHOUSE_ROLE
  value: {{ required "server.config.grafanaClickHouse.role is required when enabled" .Values.server.config.grafanaClickHouse.role | quote }}
{{- end }}
{{- end -}}

{{/*
ClickHouse repo pool sizes and the shared user memory budget are non-secret
operational knobs. Render them from chart values so the server, migration,
processor, and xcresult-processor pods stay aligned without relying on the
runtime secret bundle.
*/}}
{{- /*
The in-cluster ClickHouse, for every workload that reads or writes analytics.
*/ -}}
{{- define "tuist.clickhouseManagedEnv" -}}
{{- include "tuist.clickhouseManagedUrlEnvForKey" (dict "root" . "key" "url") }}
{{- end }}

{{/*
The same env, but reading the tailnet URL. Only for writers that are not on the
pod network: the macOS fleet's xcresult-processor runs in a Tart VM with a
tailnet address, so the in-cluster Service name in `url` does not resolve for
it. With `clickhouse.managed.xcresultProcessorUser` the keys come from that
user's Secret, so the processor's host is never granted `default`'s password.
*/}}
{{- define "tuist.clickhouseManagedTailnetEnv" -}}
{{- $secret := ternary (include "tuist.xcresultClickHouseSecretName" .) "" (eq (include "tuist.xcresultClickHouseUser" .) "true") }}
{{- if .Values.clickhouse.managed.tailscale.enabled }}
{{- include "tuist.clickhouseManagedUrlEnvForKey" (dict "root" . "key" "url-tailnet" "secret" $secret) }}
{{- else }}
{{- include "tuist.clickhouseManagedUrlEnvForKey" (dict "root" . "key" "url" "secret" $secret) }}
{{- end }}
{{- end }}

{{/*
"true" when the xcresult processors sign in to the in-cluster ClickHouse as
their own restricted user (`clickhouse.managed.xcresultProcessorUser`) rather
than `default`.
*/}}
{{- define "tuist.xcresultClickHouseUser" -}}
{{- $m := .Values.clickhouse.managed -}}
{{- if and .Values.server.enabled (eq .Values.clickhouse.mode "managed") $m.enabled $m.xcresultProcessorUser.enabled .Values.xcresultProcessor.enabled -}}
true
{{- end -}}
{{- end -}}

{{- define "tuist.xcresultClickHouseSecretName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "clickhouse-xcresult-credentials") -}}
{{- end -}}

{{/*
What the migration Job needs to create the xcresult processors' user and
converge its grants (`Tuist.Release`). Only the Job: the server has no use for
the password.
*/}}
{{- define "tuist.xcresultClickHouseEnv" -}}
{{- if eq (include "tuist.xcresultClickHouseUser" .) "true" }}
- name: TUIST_XCRESULT_CLICKHOUSE_USERNAME
  value: {{ required "clickhouse.managed.xcresultProcessorUser.username is required when enabled" .Values.clickhouse.managed.xcresultProcessorUser.username | quote }}
- name: TUIST_XCRESULT_CLICKHOUSE_ROLE
  value: {{ required "clickhouse.managed.xcresultProcessorUser.role is required when enabled" .Values.clickhouse.managed.xcresultProcessorUser.role | quote }}
- name: TUIST_XCRESULT_CLICKHOUSE_PASSWORD
  valueFrom:
    secretKeyRef:
      name: {{ include "tuist.xcresultClickHouseSecretName" . }}
      key: password
{{- end }}
{{- end -}}

{{/*
The name writers off the pod network dial the in-cluster ClickHouse at: the
full MagicDNS name, because the macOS VMs resolve tailnet names through a
resolver scoped to `.ts.net` (infra/xcresult-processor-image/tailscale-up.sh).
The bare name resolves only from a snapshot of peers taken at boot, which
never contains a Tailscale Service and keeps an old address after the name
moves to another device.
*/}}
{{- define "tuist.clickhouseTailnetHost" -}}
{{- include "tuist.tailnetFQDN" (dict "root" . "host" (required "clickhouse.managed.tailscale.hostname is required when tailscale.enabled is true" .Values.clickhouse.managed.tailscale.hostname)) }}
{{- end }}

{{/*
The same for the CNPG pooler the xcresult processor reaches over the tailnet.
*/}}
{{- define "tuist.poolerTailnetHost" -}}
{{- include "tuist.tailnetFQDN" (dict "root" . "host" (required "postgresql.cnpg.pooler.tailscale.hostname is required when tailscale.enabled is true" .Values.postgresql.cnpg.pooler.tailscale.hostname)) }}
{{- end }}

{{- define "tuist.tailnetFQDN" -}}
{{- $host := .host }}
{{- with .root.Values.macosFleet.tailscaleEgress.magicDNSSuffix }}
{{- $host = printf "%s.%s" $host . }}
{{- end }}
{{- $host }}
{{- end }}

{{/*
TUIST_CLICKHOUSE_URL for the in-cluster server as the system of record. Set as
`env`, which takes precedence over a URL an `envFrom` Secret may carry.

Not `optional`: a missing Secret has to keep the pod from starting rather than
let it fall back to another URL.
*/}}
{{- define "tuist.clickhouseManagedUrlEnvForKey" -}}
{{- $key := .key }}
{{- $secret := .secret }}
{{- with .root }}
{{- $secret = $secret | default (printf "%s-credentials" (include "tuist.componentName" (dict "root" . "component" "clickhouse"))) }}
{{- if eq .Values.clickhouse.mode "managed" }}
{{- if not .Values.clickhouse.managed.enabled }}
{{- fail "clickhouse.mode \"managed\" requires clickhouse.managed.enabled, which deploys the server it points at." }}
{{- end }}
- name: TUIST_CLICKHOUSE_URL
  valueFrom:
    secretKeyRef:
      name: {{ $secret }}
      key: {{ $key }}{{ if include "tuist.clickhouseTLSUsed" . }}-tls{{ end }}
{{- if include "tuist.clickhouseTLSUsed" . }}
{{- /*
PEM content rather than a mounted file: the xcresult processors run in Tart
VMs, which get env but no volumes. From the credentials Secret, not the TLS
one: a macOS host is granted every Secret its Pod's env names, and the TLS
Secret also holds the CA's key.
*/}}
- name: TUIST_CLICKHOUSE_CA_CERT_PEM
  valueFrom:
    secretKeyRef:
      name: {{ $secret }}
      key: ca.crt
{{- end }}
{{- end }}
{{- end }}
{{- end }}

{{/* The managed ClickHouse's TLS mode in effect: "off" without a managed server. */}}
{{- define "tuist.clickhouseTLSMode" -}}
{{- if .Values.clickhouse.managed.enabled -}}{{ .Values.clickhouse.managed.tls.mode | default "off" }}{{- else -}}off{{- end -}}
{{- end -}}

{{/* "true" once ClickHouse and Keeper serve their TLS ports. */}}
{{- define "tuist.clickhouseTLSServed" -}}
{{- if has (include "tuist.clickhouseTLSMode" .) (list "serve" "use" "only") -}}true{{- end -}}
{{- end -}}

{{/* "true" once clients, replicas and Keeper sessions use TLS. */}}
{{- define "tuist.clickhouseTLSUsed" -}}
{{- if has (include "tuist.clickhouseTLSMode" .) (list "use" "only") -}}true{{- end -}}
{{- end -}}

{{/* "true" while the NetworkPolicies still admit the plaintext ports. */}}
{{- define "tuist.clickhousePlaintextAdmitted" -}}
{{- if ne (include "tuist.clickhouseTLSMode" .) "only" -}}true{{- end -}}
{{- end -}}

{{/*
The OpenSSL contexts ClickHouse and Keeper serve with and dial their peers
with, from the TLS Secret mounted at /etc/clickhouse-tls. The client side
verifies the peer's certificate and name against the chart's CA and the
system store: the system store stays because the same context also dials
object storage (the backup disk). TLS 1.2 is the floor; OpenSSL negotiates
1.3 and its key exchange with every client in the chart.
*/}}
{{- define "tuist.clickhouseTLSOpenSSL" -}}
<openSSL>
  <server>
    <certificateFile>/etc/clickhouse-tls/tls.crt</certificateFile>
    <privateKeyFile>/etc/clickhouse-tls/tls.key</privateKeyFile>
    <verificationMode>none</verificationMode>
    <disableProtocols>sslv2,sslv3,tlsv1,tlsv1_1</disableProtocols>
    <preferServerCiphers>true</preferServerCiphers>
  </server>
  <client>
    <caConfig>/etc/clickhouse-tls/ca.crt</caConfig>
    <loadDefaultCAFile>true</loadDefaultCAFile>
    <verificationMode>strict</verificationMode>
    <extendedVerification>true</extendedVerification>
    <disableProtocols>sslv2,sslv3,tlsv1,tlsv1_1</disableProtocols>
    <invalidCertificateHandler>
      <name>RejectCertificateHandler</name>
    </invalidCertificateHandler>
  </client>
</openSSL>
{{- end -}}

{{- define "tuist.clickhouseTLSSecretName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "clickhouse-tls") -}}
{{- end -}}

{{/*
The ClickHouse TLS Secret's data as JSON: read back from the live Secret, or
generated. Cached on the values for the rest of the render, because the
credentials Secret copies `ca.crt` from it and a second generation would
make a different CA.
*/}}
{{- define "tuist.clickhouseTLSData" -}}
{{- $tls := .Values.clickhouse.managed.tls }}
{{- if not (hasKey $tls "_data") }}
{{- $name := include "tuist.clickhouseTLSSecretName" . }}
{{- $ns := .Release.Namespace }}
{{- $chName := include "tuist.componentName" (dict "root" . "component" "clickhouse") }}
{{- $keeperName := include "tuist.componentName" (dict "root" . "component" "clickhouse-keeper") }}
{{- $dns := list $chName (printf "%s.%s" $chName $ns) (printf "%s.%s.svc" $chName $ns) (printf "%s.%s.svc.cluster.local" $chName $ns) (printf "*.%s.svc" $ns) (printf "*.%s.svc.cluster.local" $ns) $keeperName "localhost" }}
{{- if .Values.clickhouse.managed.tailscale.enabled }}
{{- $dns = append $dns (include "tuist.clickhouseTailnetHost" .) }}
{{- end }}
{{- $sans := join "," $dns }}
{{- $existing := lookup "v1" "Secret" $ns $name }}
{{- $data := dict }}
{{- if $existing }}
  {{- range $key := list "ca.crt" "ca.key" "tls.crt" "tls.key" "sans" }}
    {{- $value := get ($existing.data | default dict) $key }}
    {{- if not $value }}
      {{- fail (printf "The existing %s Secret is missing %s. Restore it, or step clickhouse.managed.tls.mode back to off and delete the Secret to start over with a new CA." $name $key) }}
    {{- end }}
    {{- $_ := set $data $key ($value | b64dec) }}
  {{- end }}
  {{- if ne (get $data "sans") $sans }}
    {{- $ca := buildCustomCert (get $data "ca.crt" | b64enc) (get $data "ca.key" | b64enc) }}
    {{- $cert := genSignedCertWithKey $chName (list "127.0.0.1") $dns 3650 $ca (genPrivateKey "ecdsa") }}
    {{- $_ := set $data "tls.crt" $cert.Cert }}
    {{- $_ := set $data "tls.key" $cert.Key }}
    {{- $_ := set $data "sans" $sans }}
  {{- end }}
{{- else }}
  {{- $caKey := genPrivateKey "ecdsa" }}
  {{- $ca := genCAWithKey (printf "%s-ca" $chName) 3650 $caKey }}
  {{- $cert := genSignedCertWithKey $chName (list "127.0.0.1") $dns 3650 $ca (genPrivateKey "ecdsa") }}
  {{- $data = dict "ca.crt" $ca.Cert "ca.key" $caKey "tls.crt" $cert.Cert "tls.key" $cert.Key "sans" $sans }}
{{- end }}
{{- $_ := set $tls "_data" $data }}
{{- end }}
{{- get $tls "_data" | toJson -}}
{{- end -}}

{{- define "tuist.clickhousePoolEnv" -}}
{{- with .Values.clickhouse.poolSize }}
- name: TUIST_CLICKHOUSE_POOL_SIZE
  value: {{ . | quote }}
{{- end }}
{{- with .Values.clickhouse.bufferPoolSize }}
- name: TUIST_CLICKHOUSE_BUFFER_POOL_SIZE
  value: {{ . | quote }}
{{- end }}
{{- with .Values.clickhouse.maxMemoryUsageForUserBytes }}
- name: TUIST_CLICKHOUSE_MAX_MEMORY_USAGE_FOR_USER_BYTES
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{/*
Stripe price IDs. These are not secrets (just identifiers for the products in
Stripe), so they live in chart values as a readable plan -> category -> [ids]
map plus a top-level runner meter event name -> price id map instead of the
secret store. `Tuist.Environment.stripe_prices/1` reads TUIST_STRIPE_PRICES as
a JSON string, so the chart just JSON-encodes the map. Emits nothing when
server.stripe.prices is empty (self-hosted installs without Stripe).
*/}}
{{- define "tuist.stripePricesEnv" -}}
{{- with .Values.server.stripe.prices }}
- name: TUIST_STRIPE_PRICES
  value: {{ toJson . | quote }}
{{- end }}
{{- end -}}

{{/*
Mailing provider and identity. Credentials stay in the secret store. Empty sender
values are omitted so they do not override secrets-file configuration with "".
*/}}
{{- define "tuist.mailingEnv" -}}
{{- if not (has .Values.server.mailing.provider (list "mailgun" "ses")) }}
{{- fail "server.mailing.provider must be mailgun or ses" }}
{{- end }}
- name: TUIST_MAILING_PROVIDER
  value: {{ .Values.server.mailing.provider | quote }}
{{- if or (eq .Values.server.mailing.provider "ses") .Values.server.mailing.sesStartsAt }}
- name: TUIST_SES_REGION
  value: {{ required "server.mailing.sesRegion is required for SES" .Values.server.mailing.sesRegion | quote }}
{{- end }}
{{- with .Values.server.mailing.sesStartsAt }}
- name: TUIST_MAILING_SES_STARTS_AT
  value: {{ . | quote }}
{{- end }}
{{- with .Values.server.mailing.domain }}
- name: TUIST_MAILING_DOMAIN
  value: {{ . | quote }}
{{- end }}
{{- with .Values.server.mailing.fromAddress }}
- name: TUIST_MAILING_FROM_ADDRESS
  value: {{ . | quote }}
{{- end }}
{{- with .Values.server.mailing.replyToAddress }}
- name: TUIST_MAILING_REPLY_TO_ADDRESS
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{- /*
The in-cluster ClickHouse's users configuration: the `default` profile and the
`default` user. A named template because the StatefulSet hashes it into its
`checksum/config` annotation as well as the Secret rendering it, and the
Secret is mounted with `subPath`, which Kubernetes never refreshes, so a
profile change reaches the server only through a restart.
*/}}
{{/*
The managed ClickHouse's `default` cluster: one shard holding every replica,
each through its own Service on the native port. Replicas authenticate to
each other with the interserver secret and run forwarded queries as the user
who sent them, so `clusterAllReplicas('default', ...)` works for any user with
the `REMOTE` grant, without a password per replica.

`replicas` is passed in so the pod checksum can hash the cluster's shape
without its membership (see the checksum in clickhouse-managed.yaml).
*/}}
{{- define "tuist.clickhouseManagedClusterXml" -}}
<clickhouse>
  <remote_servers replace="replace">
    <default>
      <secret from_env="INTERSERVER_HTTP_PASSWORD"></secret>
      <shard>
        <internal_replication>true</internal_replication>
{{- range $i := until (int .replicas) }}
        <replica>
          <host>{{ $.name }}-{{ $i }}.{{ $.namespace }}.svc</host>
          {{- if $.securePort }}
          <port>{{ $.securePort }}</port>
          <secure>1</secure>
          {{- else }}
          <port>9000</port>
          {{- end }}
        </replica>
{{- end }}
      </shard>
    </default>
  </remote_servers>
</clickhouse>
{{- end }}

{{- /*
The managed server's config.d files other than the cluster definition. The pod
checksum hashes this rendering, so a change to any of them restarts the
replicas.
*/}}
{{- define "tuist.clickhouseManagedConfigFiles" }}
{{- $m := .Values.clickhouse.managed }}
{{- $keeperName := include "tuist.componentName" (dict "root" . "component" "clickhouse-keeper") }}
  # `{shard}` and `{replica}` are what a `Replicated*` engine expands when it
  # is created without explicit Keeper path arguments, and what the cloned
  # Cloud DDL expands when its explicit arguments are ignored (see
  # `database_replicated_allow_replicated_engine_arguments` below). The
  # replica macro is the pod's own name so a second replica added later
  # cannot collide with this one's Keeper path.
{{- if $m.backup.enabled }}
  # The backup destination, declared as a disk so that `BACKUP` names the disk
  # rather than the bucket and its credentials. A statement carrying those
  # would reach `system.query_log`, the server log, and every error message
  # that echoes the query back.
  #
  # The credentials are not in this file either: `from_env` reads them at
  # startup from the same Secret the application uses, so there is one copy of
  # them rather than a second that has to be kept in step.
  backups.xml: |
    <clickhouse>
      <storage_configuration>
        <disks>
          <backups>
            <type>s3_plain</type>
            <endpoint>{{ printf "%s/%s/%s/%s/" (include "tuist.objectStorageEndpoint" .) ($m.backup.bucket | default (include "tuist.objectStorageBucketDefault" .)) $m.backup.prefix .Release.Namespace }}</endpoint>
            <access_key_id from_env="BACKUP_S3_ACCESS_KEY_ID" />
            <secret_access_key from_env="BACKUP_S3_SECRET_ACCESS_KEY" />
            <region>{{ include "tuist.objectStorageRegion" . }}</region>
            <!--
              ClickHouse write-tests every S3 disk while it starts, and treats
              a failure as fatal: it refuses to boot. That is the wrong trade
              for a disk nothing serves queries from. It makes the database's
              availability depend on the backup bucket, so an expired key, a
              tightened policy or an unreachable endpoint takes the whole
              server down rather than the next backup.

              Skipping it moves that failure to where it belongs, the backup
              job, which fails visibly and on its own. This is not theoretical:
              the first deploy of this disk crash-looped the staging server
              with `Access Denied ... While checking access for disk backups`.
            -->
            <skip_access_check>true</skip_access_check>
          </backups>
        </disks>
      </storage_configuration>
      <backups>
        <allowed_disk>backups</allowed_disk>
      </backups>
    </clickhouse>
{{- end }}
  macros.xml: |
    <clickhouse>
      <macros>
        <shard>01</shard>
        <replica from_env="HOSTNAME"></replica>
      </macros>
    </clickhouse>
  keeper-client.xml: |
    <clickhouse>
      <zookeeper>
        <node>
          <host>{{ $keeperName }}</host>
          {{- if include "tuist.clickhouseTLSUsed" . }}
          <port>{{ $m.tls.keeperPort }}</port>
          <secure>1</secure>
          {{- else }}
          <port>{{ $m.keeper.clientPort }}</port>
          {{- end }}
        </node>
      </zookeeper>
    </clickhouse>
{{- if include "tuist.clickhouseTLSServed" . }}
  # HTTPS and native TLS beside the plaintext ports, and, from `use`, part
  # fetches over HTTPS: a replica registers in Keeper the scheme its peers
  # fetch from, so serving 9010 instead of 9009 moves its peers' fetches with
  # it, and a peer still on the previous step can follow it because every
  # replica's client context trusts the CA from `serve` on. The HTTPS
  # listener registers `interserver_https_host`, not `interserver_http_host`,
  # so it gets the replica's Service name too. ClickHouse refuses to start
  # with both interserver ports set, so `replication.xml` removes 9009, which
  # the image's own config.xml sets, from `use` on.
  #
  # Part fetches have no accept-both: a replica refuses to fetch from a peer
  # registered with the other scheme (INTERSERVER_SCHEME_DOESNT_MATCH). While
  # the StatefulSet rolls serve->use or back, parts written on one replica
  # wait in the other's queue until both have restarted, then catch up.
  # Queries and inserts keep working; a read can miss the newest parts
  # written on the other replica for that window.
  tls.xml: |
    <clickhouse>
      <https_port>{{ $m.tls.httpsPort }}</https_port>
      <tcp_port_secure>{{ $m.tls.nativePort }}</tcp_port_secure>
      {{- if include "tuist.clickhouseTLSUsed" . }}
      <interserver_https_port>{{ $m.tls.interserverPort }}</interserver_https_port>
      <interserver_https_host from_env="INTERSERVER_HTTP_HOST"></interserver_https_host>
      {{- end }}
      {{- include "tuist.clickhouseTLSOpenSSL" . | nindent 6 }}
    </clickhouse>
  # For `clickhouse-client --secure` (backups): verify the server against the CA.
  client-tls.xml: |
    <clickhouse>
      <openSSL>
        <client>
          <caConfig>/etc/clickhouse-tls/ca.crt</caConfig>
          <loadDefaultCAFile>false</loadDefaultCAFile>
          <verificationMode>strict</verificationMode>
          <invalidCertificateHandler>
            <name>RejectCertificateHandler</name>
          </invalidCertificateHandler>
        </client>
      </openSSL>
    </clickhouse>
{{- end }}
  # What replicas need from each other beyond the tables themselves.
  #
  # `interserver_http_host` is the address a replica registers in Keeper for
  # its peers to fetch parts from. The default is the pod's name under the
  # StatefulSet's governing Service, which resolves only when that Service is
  # headless, and this one is not; `serviceName` cannot change on a live
  # StatefulSet. So each replica gets a Service of its own, and registers that.
  #
  # The credentials make a part fetch present the same secret on both ends.
  # Without them anything in the cluster can read raw table data off 9009.
  #
  # Access entities live in Keeper rather than on each replica's disk, so the
  # ops role and user `Tuist.Release.migrate` creates through the Service exist
  # on every replica, not only the one the statement reached. The default
  # `local_directory` storage is dropped rather than kept alongside: an entity
  # left there satisfies `CREATE ... IF NOT EXISTS` on its own replica and is
  # never written to Keeper.
  #
  # The cost is that the server cannot start while Keeper is unreachable: the
  # replicated storage connects while access control is set up and the server
  # exits if it cannot, so a replica restarted during a Keeper outage restarts
  # until Keeper is back. A replica already running keeps serving the entities
  # it has through the outage.
  replication.xml: |
    <clickhouse>
      {{- if include "tuist.clickhouseTLSUsed" . }}
      <interserver_http_port remove="1"/>
      {{- else }}
      <interserver_http_port>9009</interserver_http_port>
      {{- end }}
      <interserver_http_host from_env="INTERSERVER_HTTP_HOST"></interserver_http_host>
      <interserver_http_credentials>
        <user>interserver</user>
        <password from_env="INTERSERVER_HTTP_PASSWORD"></password>
      </interserver_http_credentials>
      <user_directories replace="replace">
        <users_xml>
          <path>users.xml</path>
        </users_xml>
        <replicated>
          <zookeeper_path>/clickhouse/access/</zookeeper_path>
        </replicated>
      </user_directories>
    </clickhouse>
  settings.xml: |
    <clickhouse>
      <logger>
        <level>{{ $m.logLevel }}</level>
      </logger>
      <text_log>
        <level>{{ $m.logLevel }}</level>
      </text_log>
      {{- range $table := list "text_log" "query_log" "query_thread_log" "query_views_log" "trace_log" "metric_log" "asynchronous_metric_log" "part_log" }}
      <{{ $table }}>
        <ttl>event_date + INTERVAL {{ $m.systemLogTtlDays }} DAY DELETE</ttl>
      </{{ $table }}>
      {{- end }}
      <!-- Columns without an explicit codec compress with ZSTD(1) instead of LZ4. -->
      <compression>
        <case>
          <method>zstd</method>
          <level>1</level>
        </case>
      </compression>
      <!--
        The Prometheus endpoint ClickHouse serves itself. Alloy scrapes it
        through the pod annotations below; nothing else exposes replica queue
        depth, merge backlog or part counts.
      -->
      <prometheus>
        <endpoint>/metrics</endpoint>
        <port>{{ $m.metricsPort }}</port>
        <metrics>true</metrics>
        <events>true</events>
        <asynchronous_metrics>true</asynchronous_metrics>
        <errors>true</errors>
      </prometheus>
      <!--
        On SIGTERM, let the queries already running finish, for up to a
        minute, instead of the default five seconds. The pod's
        `terminationGracePeriodSeconds` covers this plus the `preStop` wait.
      -->
      <shutdown_wait_unfinished_queries>1</shutdown_wait_unfinished_queries>
      <shutdown_wait_unfinished>60</shutdown_wait_unfinished>
    </clickhouse>
{{- end }}

{{- define "tuist.clickhouseManagedUsersXml" -}}
<clickhouse>
  <profiles>
    <default>
      <!--
        Three settings that only matter inside a `Replicated` database,
        and each of which is load-bearing for the Cloud schema clone.

        `allow_only_replicated_engine` is the guard. Without it a CREATE
        that somehow reaches this database with a plain `MergeTree`
        engine succeeds and produces a table whose data lives on one
        replica only, which is invisible until a second replica exists
        and disagrees. With it, that CREATE fails outright. ClickHouse
        Cloud defaults this to 1 for the same reason.

        `allow_replicated_engine_arguments = 2` accepts the explicit
        Keeper path and replica arguments carried by DDL cloned from
        Cloud and substitutes the server defaults instead of honouring
        them. Cloud emits `('/clickhouse/tables/{uuid}/{shard}',
        '{replica}', ...)`, which is the same path this server would
        choose anyway; mode 1 would accept and honour it, and mode 0
        would reject the clone outright.

        `allow_heavy_create` permits `CREATE MATERIALIZED VIEW ...
        POPULATE`, which 14 of the ingest migrations use. It is off by
        default because such a statement holds the distributed DDL queue
        for as long as the backfill runs. That is acceptable here: the
        statements run during migration, not against live traffic.
      -->
      <database_replicated_allow_only_replicated_engine>1</database_replicated_allow_only_replicated_engine>
      <database_replicated_allow_replicated_engine_arguments>2</database_replicated_allow_replicated_engine_arguments>
      <database_replicated_allow_heavy_create>1</database_replicated_allow_heavy_create>

      <!--
        ClickHouse Cloud's settings, which the application's queries are
        written against. Cloud runs with `compatibility = 24.12`, which
        keeps the defaults of every setting that changed after that release,
        so a newer server without it answers some queries differently.

        The rest are what Cloud sets on top of that and the application
        depends on. The HTTP limits apply to how the driver sends a query:
        each parameter is a form field, and this server's defaults of 1,000
        fields and 131,072 bytes per field reject requests Cloud serves, as
        CLI authentication on canary did. Date parsing accepts the formats
        Cloud accepts. Large GROUP BY and ORDER BY spill to disk at 4 GiB,
        because `compatibility` turns off the ratio that would otherwise
        decide it. A read the client abandoned stops running. ALTERs return
        without waiting for their mutations, and tables and partitions up to
        1 TB can be dropped, so migrations behave as they do on Cloud.
      -->
      <compatibility>24.12</compatibility>
      <http_max_fields>1000000</http_max_fields>
      <http_max_field_name_size>131072</http_max_field_name_size>
      <http_max_field_value_size>13107200</http_max_field_value_size>
      <http_max_request_header_size>0</http_max_request_header_size>
      <date_time_input_format>best_effort</date_time_input_format>
      <max_bytes_before_external_group_by>4294967296</max_bytes_before_external_group_by>
      <max_bytes_before_external_sort>4294967296</max_bytes_before_external_sort>
      <cancel_http_readonly_queries_on_client_close>1</cancel_http_readonly_queries_on_client_close>
      <alter_sync>0</alter_sync>
      <replication_alter_partitions_sync>0</replication_alter_partitions_sync>
      <max_table_size_to_drop>1000000000000</max_table_size_to_drop>
      <max_partition_size_to_drop>1000000000000</max_partition_size_to_drop>

      <!--
        Inserts write on several threads and feed materialized views in
        parallel, as Cloud's default profile has them (26.4 reports
        `parallel_view_processing = true` and `max_insert_threads = 4`).
        The open-source defaults are one thread and one view at a time, and
        `test_case_runs` feeds about twenty views: production's backfill
        copied it at 31 to 55 thousand rows a second on one core of 30,
        against 300 to 800 thousand for tables without views. The same
        default governs the application's own buffer flushes once this
        server is the system of record.
      -->
      <parallel_view_processing>1</parallel_view_processing>
      <max_insert_threads>4</max_insert_threads>
    </default>

    <!--
      The backup CronJobs' own user, so a backup is bounded by its own
      budget rather than the application's. ClickHouse enforces
      `max_memory_usage_for_user` on one tracker per user, and the
      application sets that tracker's ceiling on every query it sends. A
      backup running as `default` therefore shares the application's
      budget, which production's nightly incremental outgrew at 10 GiB
      against 8.
    -->
    <backup>
      <profile>default</profile>
{{- with .backup.maxMemoryUsageForUserBytes }}
      <max_memory_usage_for_user>{{ . }}</max_memory_usage_for_user>
{{- end }}
    </backup>
  </profiles>
  <users>
    <default>
      <password>{{ .password }}</password>
      <networks>
        <ip>::/0</ip>
      </networks>
      <profile>default</profile>
      <quota>default</quota>
      <access_management>1</access_management>
    </default>
    <backup>
      <password>{{ .password }}</password>
      <networks>
        <ip>::/0</ip>
      </networks>
      <profile>backup</profile>
      <quota>default</quota>
    </backup>
  </users>
</clickhouse>
{{- end }}

{{/* Both platforms use one server-authenticated cache agent identity. */}}
{{- define "tuist.runnerCacheVolumesNamespace" -}}
{{- $mac := .Values.runnersFleet.namespace | default "tuist-runners" -}}
{{- $linux := .Values.runnersFleetLinux.namespace | default $mac -}}
{{- if .Values.runnersFleet.customCacheVolumes.enabled -}}
{{- if and .Values.runnersFleetLinux.enabled .Values.runnersFleetLinux.cacheVolumes.enabled (ne $mac $linux) -}}
{{- fail "macOS and Linux custom cache volumes must use the same runners namespace" -}}
{{- end -}}
{{- $mac -}}
{{- else -}}
{{- $linux -}}
{{- end -}}
{{- end -}}

{{/*
Resolve the effective Once events ingress config.

Returns a YAML dict callers decode with `fromYaml`:
    enabled, host, tlsSecretName, annotations, className, source

Precedence:
  - If BOTH `server.events.enabled` and `server.bazelEvents.enabled` are
    true, fail: operators mid-migration must pick one key before
    continuing so we don't silently keep the deprecated block alive.
  - If `server.events.enabled` is true -> use `server.events` (source =
    "server.events").
  - Else if `server.bazelEvents.enabled` is true -> use
    `server.bazelEvents` as the one-release deprecation path for
    #13184 adopters (source = "server.bazelEvents").
  - Else disabled.

The returned `source` is used by callers to name the right key in
`required`/`fail` error messages, so deprecated-key operators are not
told to fix a key they are not using.
*/}}
{{- define "tuist.serverEventsConfig" -}}
{{- $events := .Values.server.events | default dict -}}
{{- $bazel := .Values.server.bazelEvents | default dict -}}
{{- if and $events.enabled $bazel.enabled -}}
{{- fail "server.events.enabled and server.bazelEvents.enabled are mutually exclusive; the `bazelEvents` key is a one-release alias for `events` (#13184 migration), remove it from your values before enabling `events`." -}}
{{- end -}}
{{- $effective := dict "enabled" false "host" "" "tlsSecretName" "" "annotations" dict "className" "" "source" "server.events" -}}
{{- if $events.enabled -}}
{{- $effective = dict "enabled" true "host" ($events.host | default "") "tlsSecretName" ($events.tlsSecretName | default "") "annotations" ($events.annotations | default dict) "className" ($events.className | default "") "source" "server.events" -}}
{{- else if $bazel.enabled -}}
{{- $effective = dict "enabled" true "host" ($bazel.host | default "") "tlsSecretName" ($bazel.tlsSecretName | default "") "annotations" ($bazel.annotations | default dict) "className" ($bazel.className | default "") "source" "server.bazelEvents" -}}
{{- end -}}
{{- toYaml $effective -}}
{{- end -}}

{{/*
URL scheme the discovery doc should advertise for the Once events gRPC
endpoint: `grpcs` when TLS terminates at the ingress (any
`tlsSecretName` set), otherwise `grpc`. Keeps non-TLS self-hosted
installs from advertising a scheme their ingress cannot serve.

Takes the context root. Reads the same effective events config as the
Deployment and Ingress templates.
*/}}
{{- define "tuist.serverEventsScheme" -}}
{{- $events := include "tuist.serverEventsConfig" . | fromYaml -}}
{{- if $events.tlsSecretName -}}
grpcs
{{- else -}}
grpc
{{- end -}}
{{- end -}}

{{/*
The runner image for a catalog Xcode version: the `imageTag` its
`runnersFleet.xcodeOverrides` entry pins, else
`<runnersFleet.runnerImageRepository>@<digest>` with the digest
`runnersFleet.runnerImageDigests` resolves for it, else
`<runnersFleet.runnerImageRepository>:macos-<xcode-dashes>-<runnerImageSemver>`.
Deploys resolve the digests, so a release that re-tags an unchanged profile
leaves its pools' image as it was: the controller does not roll their Pods
and hosts keep the golden the ref names. The image is a property of the Xcode,
not of the fleet it runs on, so every pool that runs an Xcode (a rack's, an
explicit pool naming `xcodeVersion`) takes it from here
and follows a release together.
*/}}
{{- define "tuist.macosRunnerImage" -}}
{{- $root := .root -}}
{{- $xcodeVersion := .xcodeVersion | toString -}}
{{- $repo := $root.Values.runnersFleet.runnerImageRepository | default "" -}}
{{- $semver := $root.Values.runnersFleet.runnerImageSemver | default "" -}}
{{- $override := dig $xcodeVersion (dict) ($root.Values.runnersFleet.xcodeOverrides | default dict) -}}
{{- $digest := get ($root.Values.runnersFleet.runnerImageDigests | default dict) $xcodeVersion | default "" | toString -}}
{{- if not $repo -}}
  {{- fail "runnersFleet.runnerImageRepository required when runnersFleet.xcodeVersions is non-empty" -}}
{{- end -}}
{{- if dig "imageTag" "" $override -}}
  {{- printf "%s:%s" $repo $override.imageTag -}}
{{- else if $digest -}}
  {{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}
    {{- fail (printf "runnersFleet.runnerImageDigests[%s] is %q, not a sha256:<64 hex> manifest digest" $xcodeVersion $digest) -}}
  {{- end -}}
  {{- printf "%s@%s" $repo $digest -}}
{{- else if $semver -}}
  {{- printf "%s:macos-%s-%s" $repo ($xcodeVersion | replace "." "-") $semver -}}
{{- else -}}
  {{- fail (printf "runnersFleet.runnerImageSemver required when runnersFleet.xcodeVersions is non-empty and Xcode %s has no runnerImageDigests entry or imageTag override" $xcodeVersion) -}}
{{- end -}}
{{- end -}}

{{/*
The image macOS sandboxes boot by default, as JSON `{xcodeVersion, osVersion,
key}`: the runner catalog's default Xcode (`runnersFleet.xcodeVersions`,
`default: true`) on its default macOS release (`runnersFleet.macosVersions`,
Tahoe without one), the pair a runner profile gets when it names neither.
`key` is the image key that pair runs: on Tahoe the Xcode's own
(`tuist.macosSandboxImageKey`), on any other release the bundle of that
release holding it (`runnersFleet.macosVersions[].bundle`), whose
`xcode-select` default it has to be, since the `macos` template that boots it
selects no Xcode in the guest. The server reads the same defaults from the
runner catalog (`Tuist.Sandboxes.Xcode`), so sandboxes and runners cannot
disagree on them.
*/}}
{{- define "tuist.macosSandboxDefault" -}}
{{- $macos := .Values.sandboxes.macos -}}
{{- range (list "xcodeVersion" "xcodeVersions" "bundles") -}}
{{- if hasKey $macos . -}}
{{- fail (printf "sandboxes.macos.%s was removed: macOS sandboxes serve every runnersFleet image and default to the runner catalog's default Xcode and macOS release" .) -}}
{{- end -}}
{{- end -}}
{{- $xcodeVersion := "" -}}
{{- range (.Values.runnersFleet.xcodeVersions | default list) -}}
{{- if .default -}}
{{- $xcodeVersion = .xcodeVersion | toString -}}
{{- end -}}
{{- end -}}
{{- if not $xcodeVersion -}}
{{- fail "macOS sandboxes boot the runner catalog's default Xcode: mark one runnersFleet.xcodeVersions entry default" -}}
{{- end -}}
{{- $osVersion := "macos-26" -}}
{{- range (.Values.runnersFleet.macosVersions | default list) -}}
{{- if .default -}}
{{- $osVersion = .osVersion | toString -}}
{{- end -}}
{{- end -}}
{{- $key := "" -}}
{{- if eq $osVersion "macos-26" -}}
{{- $key = include "tuist.macosSandboxImageKey" (dict "root" . "xcodeVersion" $xcodeVersion) -}}
{{- else -}}
{{- range (include "tuist.macosBundles" . | fromJsonArray) -}}
{{- if and (not .flagged) (eq .osVersion $osVersion) (has $xcodeVersion .xcodeVersions) -}}
{{- if ne $xcodeVersion (last .xcodeVersions) -}}
{{- fail (printf "macOS sandboxes: the default Xcode %s is in %s but is not its default (%s), so the macos template would run the wrong Xcode" $xcodeVersion .name (last .xcodeVersions)) -}}
{{- end -}}
{{- $key = .name -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* Before a deploy resolves the bundle's digest it does not render; the
release's own image key then names the image by its semver tag, as an
unresolved catalog image does (`tuist.macosRunnerImage`). */ -}}
{{- if not $key -}}
{{- range (.Values.runnersFleet.macosVersions | default list) -}}
{{- if and (eq (.osVersion | toString) $osVersion) (or (not (hasKey . "xcodeVersions")) (has $xcodeVersion (default list .xcodeVersions))) -}}
{{- $key = .bundle | default (printf "%s-%s" $xcodeVersion $osVersion) | toString -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- if not $key -}}
{{- fail (printf "macOS sandboxes: the default release %s does not build the default Xcode %s (runnersFleet.macosVersions)" $osVersion $xcodeVersion) -}}
{{- end -}}
{{- dict "xcodeVersion" $xcodeVersion "osVersion" $osVersion "key" $key | toJson -}}
{{- end -}}

{{/*
The Xcodes macOS sandboxes serve with an image of their own, as a JSON array
of version strings: the default Xcode (`tuist.macosSandboxDefault`) first,
then every Tahoe image of the runner catalog (`tuist.macosCatalogImages`).
Each is a rack template, `macos-xcode-<xcode-dashes>`, that boots the Xcode's
Tahoe image; the Xcodes a bundle holds are served through
`tuist.macosSandboxBundles`. With `sandboxes.macos.image` set, sandboxes boot
only that image, as the default. The server validates `xcode_version` against
this list and the bundles' Xcodes (`TUIST_MACOS_SANDBOX_XCODE_VERSIONS`).
*/}}
{{- define "tuist.macosSandboxXcodeVersions" -}}
{{- $default := include "tuist.macosSandboxDefault" . | fromJson -}}
{{- $versions := list $default.xcodeVersion -}}
{{- if not .Values.sandboxes.macos.image -}}
{{- range (include "tuist.macosCatalogImages" . | fromJsonArray) -}}
{{- if contains "-macos-" .xcodeVersion -}}
{{- fail (printf "macOS sandboxes serve a release other than Tahoe only through its bundle (runnersFleet.macosVersions[].bundle), but %s is an image of its own" .xcodeVersion) -}}
{{- end -}}
{{- if not (has .xcodeVersion $versions) -}}
{{- $versions = append $versions .xcodeVersion -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- toJson $versions -}}
{{- end -}}

{{/*
The Xcode bundles macOS sandboxes serve, as a JSON array of `{name,
osVersion, xcodeVersions}`: every bundle runners render (`tuist.macosBundles`)
but one still behind the `runner_xcode_bundle_rollout` flag, whose Xcodes keep
their own images. Each Xcode of a bundle is a rack template,
`macos-<bundle>-xcode-<xcode-dashes>`, cloned from the bundle's stacked image;
the server picks one for every create of a bundled Xcode
(`Tuist.Sandboxes.Xcode`), and the claim selects the Xcode in the guest.
*/}}
{{- define "tuist.macosSandboxBundles" -}}
{{- $bundles := list -}}
{{- if not .Values.sandboxes.macos.image -}}
{{- range (include "tuist.macosBundles" . | fromJsonArray) -}}
{{- if not .flagged -}}
{{- $bundles = append $bundles . -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $rack := .Values.rackFleet.runners | default dict -}}
{{- if and $bundles (not (and (dig "enabled" false $rack) (dig "stackedImages" false $rack))) -}}
{{- fail "macOS sandboxes serve the runner bundles from a rack running stacked images (rackFleet.runners.stackedImages)" -}}
{{- end -}}
{{- $bundles | toJson -}}
{{- end -}}

{{/*
The image keys macOS sandbox templates boot, as a JSON array: the default's,
each served Xcode's Tahoe image and each served bundle. Their catalog pools
rank first in the rack's golden budget (`tuist.dev/macos-sandbox-template`),
which has to hold them all when set, so every rack host keeps the images
sandboxes clone from.
*/}}
{{- define "tuist.macosSandboxImageKeys" -}}
{{- $keys := list (include "tuist.macosSandboxDefault" . | fromJson).key -}}
{{- range (include "tuist.macosSandboxXcodeVersions" . | fromJsonArray) -}}
{{- with include "tuist.macosSandboxImageKey" (dict "root" $ "xcodeVersion" .) -}}
{{- $keys = append $keys . -}}
{{- end -}}
{{- end -}}
{{- range (include "tuist.macosSandboxBundles" . | fromJsonArray) -}}
{{- $keys = append $keys .name -}}
{{- end -}}
{{- $keys = uniq $keys -}}
{{- /* Only images a deploy resolved count: a render without digests has no
bundles, so it would count every bundled Xcode as an image of its own. */ -}}
{{- $digests := .Values.runnersFleet.runnerImageDigests | default dict -}}
{{- $resolved := list -}}
{{- range $keys -}}
{{- if get $digests . -}}
{{- $resolved = append $resolved . -}}
{{- end -}}
{{- end -}}
{{- $budget := int (dig "goldenBudget" 0 (.Values.rackFleet.runners | default dict)) -}}
{{- if and (gt $budget 0) (lt $budget (len $resolved)) -}}
{{- fail (printf "macOS sandboxes serve %d runner images (%s), which need rackFleet.runners.goldenBudget of at least %d to stay on every rack host" (len $resolved) (join ", " $resolved) (len $resolved)) -}}
{{- end -}}
{{- $keys | toJson -}}
{{- end -}}

{{/*
The Tahoe image key a macOS sandbox of Xcode `xcodeVersion` boots: the name of
the rendered, unflagged Tahoe bundle that holds it (`tuist.macosBundles`),
since a bundled Xcode has no image of its own, or else the Xcode's own catalog
image. A template of this key selects no Xcode in the guest, so a bundled
Xcode has one only as the bundle's `xcode-select` default, its last
(`infra/macos-xcode-image/AGENTS.md`); empty for any other, which boots its
bundle's `macos-<bundle>-xcode-*` template, and for an Xcode Tahoe runs no
image of.
*/}}
{{- define "tuist.macosSandboxImageKey" -}}
{{- $xcodeVersion := .xcodeVersion | toString -}}
{{- $key := "" -}}
{{- range (include "tuist.macosCatalogImages" .root | fromJsonArray) -}}
{{- if eq .xcodeVersion $xcodeVersion -}}
{{- $key = $xcodeVersion -}}
{{- end -}}
{{- end -}}
{{- range (include "tuist.macosBundles" .root | fromJsonArray) -}}
{{- if and (not .flagged) (eq .osVersion "macos-26") (has $xcodeVersion .xcodeVersions) -}}
{{- $key = ternary .name "" (eq $xcodeVersion (last .xcodeVersions)) -}}
{{- end -}}
{{- end -}}
{{- $key -}}
{{- end -}}

{{/*
The stacked runner image for a catalog Xcode version:
`<runnersFleet.runnerImageRepository>@<digest>` with the digest
`runnersFleet.runnerImageStackedDigests` resolves for it, or empty when it has
none or its `runnersFleet.xcodeOverrides` entry pins an `imageTag`, in which
case the pool runs `tuist.macosRunnerImage`.
*/}}
{{- define "tuist.macosRunnerStackedImage" -}}
{{- $root := .root -}}
{{- $xcodeVersion := .xcodeVersion | toString -}}
{{- $override := dig $xcodeVersion (dict) ($root.Values.runnersFleet.xcodeOverrides | default dict) -}}
{{- $digest := get ($root.Values.runnersFleet.runnerImageStackedDigests | default dict) $xcodeVersion | default "" | toString -}}
{{- if and $digest (not (dig "imageTag" "" $override)) -}}
  {{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}
    {{- fail (printf "runnersFleet.runnerImageStackedDigests[%s] is %q, not a sha256:<64 hex> manifest digest" $xcodeVersion $digest) -}}
  {{- end -}}
  {{- printf "%s@%s" $root.Values.runnersFleet.runnerImageRepository $digest -}}
{{- end -}}
{{- end -}}

{{/*
The candidate image of a catalog line (an Xcode or an Xcode bundle) on the
rack, or empty when the line has none: `<runnerImageRepository>@<digest>` with
the digest `runnersFleet.runnerImageCandidateStackedDigests` names for it when
its rack pool runs its stacked image, else the one
`runnersFleet.runnerImageCandidateDigests` names. A line with a candidate
renders a second rack pool on that image, `…-<line>-candidate`
(`templates/runner-pool.yaml`), and only accounts on the
`runner_image_candidate_rollout` flag dispatch to it, so a release reaches them
before it moves the line's own pool. The candidate takes the variant its line
runs, so it shares the line's base and slot in tart-kubelet's golden budget.
*/}}
{{- define "tuist.macosRunnerCandidateImage" -}}
{{- $root := .root -}}
{{- $line := .xcodeVersion | toString -}}
{{- $fleet := $root.Values.runnersFleet -}}
{{- $key := "runnerImageCandidateDigests" -}}
{{- if and (dig "stackedImages" false ($root.Values.rackFleet.runners | default dict)) (include "tuist.macosRunnerStackedImage" (dict "root" $root "xcodeVersion" $line)) -}}
{{- $key = "runnerImageCandidateStackedDigests" -}}
{{- end -}}
{{- $other := ternary "runnerImageCandidateDigests" "runnerImageCandidateStackedDigests" (eq $key "runnerImageCandidateStackedDigests") -}}
{{- $digest := get (get $fleet $key | default dict) $line | default "" | toString -}}
{{- if and (not $digest) (get (get $fleet $other | default dict) $line) -}}
  {{- fail (printf "runnersFleet.%s names a candidate for %s, whose rack pool runs the other variant; set runnersFleet.%s[%s]" $other $line $key $line) -}}
{{- end -}}
{{- if $digest -}}
  {{- if not (regexMatch "^sha256:[a-f0-9]{64}$" $digest) -}}
    {{- fail (printf "runnersFleet.%s[%s] is %q, not a sha256:<64 hex> manifest digest" $key $line $digest) -}}
  {{- end -}}
  {{- if dig $line "imageTag" "" ($fleet.xcodeOverrides | default dict) -}}
    {{- fail (printf "runnersFleet.%s[%s]: %s pins an imageTag and follows no release, so it takes no candidate" $key $line $line) -}}
  {{- end -}}
  {{- printf "%s@%s" $fleet.runnerImageRepository $digest -}}
{{- end -}}
{{- end -}}

{{/*
The rack's macOS catalog pools, as a list of `{name, site, fleet}` in JSON:
with `rackFleet.runners` enabled, every `runnersFleet.xcodeVersions` entry on
the catalog's default shape, plus each non-default shape `rackFleet.runners.shapes`
names. Each pool selects the rack fleet, so it spans every site whose runners
are on (`tuist.rackSiteRunsRunners`), and a queued job is bound to its Xcode and
shape, not to a site: the Node of the runner that claims it decides the site.
`site` is `rackFleet.site`, which names the pools
(`<release>-runner-pool-macos-<site>-<xcode-dashes>[-<shape>]`) and is the site
the server falls back to for a Node without a site label.
`templates/runner-pool.yaml` renders exactly these, and the server learns them
through TUIST_RUNNERS_SITE_POOLS, which is how it knows which profiles the rack
can serve. Empty unless the rack's runners are enabled, which does not need
`rackFleet.enabled`: an env whose rack hosts are lent to it by another env
(`rackFleet.borrow`) runs the pools without owning the hosts.
*/}}
{{/*
The RuntimeClass an exclusive-CPU Kata pool runs under, as JSON
`{name, memoryMiB}`. Its host cgroup is the budget plus podFixed, and the
guest's kernel memory and virtiofsd's page cache grow with the budget, so
podFixed is `kataContainers.podFixed.memory` (in Mi or Gi) plus
`kataContainers.exclusivePodFixedMemoryPercent` of the budget, rounded up to
256 MiB, and its podFixed CPU `kataContainers.exclusivePodFixedCPU` (default
`podFixed.cpu`). JSON `{name, memoryMiB, cpu}`. Called with `dict "root" $ "podMemMiB" <budget>`,
plus `"baseMemory"` (in Mi or Gi) to replace `kataContainers.podFixed.memory` for a pool whose
guest base is smaller; that class is named `kata-qemu-<size>-f<podFixed MiB>`.
*/}}
{{- define "tuist.kataExclusiveRuntimeClass" -}}
{{- $base := toString (.baseMemory | default .root.Values.kataContainers.podFixed.memory) -}}
{{- $baseMiB := 0 -}}
{{- if hasSuffix "Gi" $base -}}
{{- $baseMiB = mul (trimSuffix "Gi" $base | int) 1024 -}}
{{- else if hasSuffix "Mi" $base -}}
{{- $baseMiB = trimSuffix "Mi" $base | int -}}
{{- end -}}
{{- $podMemMiB := int .podMemMiB -}}
{{- $extraMiB := mul (div (add (div (mul $podMemMiB (int (.root.Values.kataContainers.exclusivePodFixedMemoryPercent | default 0))) 100) 255) 256) 256 -}}
{{- $name := ternary (printf "kata-qemu-%dg" (div $podMemMiB 1024)) (printf "kata-qemu-%dmi" $podMemMiB) (eq (mod $podMemMiB 1024) 0) -}}
{{- if .baseMemory -}}
{{- $name = printf "%s-f%d" $name (add $baseMiB $extraMiB) -}}
{{- end -}}
{{- $cpu := .root.Values.kataContainers.exclusivePodFixedCPU | default .root.Values.kataContainers.podFixed.cpu -}}
{{- dict "name" $name "memoryMiB" (add $baseMiB $extraMiB) "cpu" $cpu | toJson -}}
{{- end -}}

{{/*
Linux OS versions the shape pools run on, as a JSON array of
`{osVersion, tag, default, image, autoscaling}`. `runnersFleetLinux.osVersions`
lists them; exactly one carries `default: true` and runs
`runnersFleetLinux.shapeRunnerImage` under the shape-only pool names every
Linux pool had before profiles could pick an OS. Every other entry runs its
own image, `runnerImage` on the entry or the deploy-resolved
`runnersFleetLinux.osRunnerImages.<tag>` (`ubuntu-22-04`), and is left out
when neither is set: no pools render for it and the server does not offer
it, so a profile can never pick an OS without a pool behind it. An entry with
`externalImage: true` runs an image Tuist did not build, so its pools get the
runner agent from `runnersFleetLinux.agentImage`; it is left out the same way
while that or `runnersController.sidecarImage` is unset, since the agent's
Pods keep the dispatch token in the sidecars.
*/}}
{{/*
Whether each Linux shape renders its account-image pool: "true" or empty.
The server's TUIST_RUNNER_LINUX_IMAGE_POOLS follows the same answer, so a
profile can pick an account image only where a pool runs it.
*/}}
{{- define "tuist.runnersLinuxImagePools" -}}
{{- $values := .Values.runnersFleetLinux -}}
{{- if and $values.enabled $values.shapes (dig "accountImagePools" "enabled" false $values) $values.agentImage .Values.runnersController.sidecarImage -}}
true
{{- end -}}
{{- end -}}

{{/*
Whether the shapes' warm runners switch to a job's account image: "true" or
empty. The server's TUIST_RUNNER_LINUX_IMAGE_SWITCH follows the same answer.
*/}}
{{- define "tuist.runnersLinuxImageSwitch" -}}
{{- if and (include "tuist.runnersLinuxImagePools" .) (dig "accountImagePools" "switchWarmRunners" false .Values.runnersFleetLinux) -}}
true
{{- end -}}
{{- end -}}

{{- define "tuist.runnersLinuxOSVersions" -}}
{{- $values := .Values.runnersFleetLinux -}}
{{- $entries := $values.osVersions | default list -}}
{{- $defaults := 0 -}}
{{- $result := list -}}
{{- range $entries -}}
{{- $osVersion := required "runnersFleetLinux.osVersions[].osVersion required" .osVersion | toString -}}
{{- if not (regexMatch "^ubuntu-[0-9]{2}\\.[0-9]{2}$" $osVersion) -}}
{{- fail (printf "runnersFleetLinux.osVersions[].osVersion must look like ubuntu-24.04, got %s" $osVersion) -}}
{{- end -}}
{{- $tag := replace "." "-" $osVersion -}}
{{- $isDefault := dig "default" false . -}}
{{- $image := "" -}}
{{- if $isDefault -}}
{{- $defaults = add1 $defaults -}}
{{- $image = $values.shapeRunnerImage | default "" -}}
{{- else -}}
{{- $image = .runnerImage | default (get ($values.osRunnerImages | default dict) $tag) | default "" -}}
{{- end -}}
{{- $agentImage := "" -}}
{{- if dig "externalImage" false . -}}
{{- if $isDefault -}}
{{- fail "runnersFleetLinux.osVersions: the default entry cannot set externalImage" -}}
{{- end -}}
{{- $agentImage = and $.Values.runnersController.sidecarImage $values.agentImage | default "" -}}
{{- if not $agentImage -}}
{{- $image = "" -}}
{{- end -}}
{{- end -}}
{{- if and $isDefault (include "tuist.runnersLinuxImageSwitch" $) -}}
{{- $agentImage = $values.agentImage -}}
{{- end -}}
{{- if or $isDefault $image -}}
{{- $result = append $result (dict "osVersion" $osVersion "tag" $tag "default" $isDefault "image" $image "agentImage" $agentImage "autoscaling" (.autoscaling | default dict)) -}}
{{- end -}}
{{- end -}}
{{- if and $values.shapes (ne $defaults 1) -}}
{{- fail "runnersFleetLinux.osVersions must contain exactly one entry with default: true when runnersFleetLinux.shapes is non-empty" -}}
{{- end -}}
{{- $result | toJson -}}
{{- end -}}

{{/*
The part of a macOS pool name a catalog image key contributes: the key with
dots as dashes (`26.4.1` → `26-4-1`, `27.2-macos-27` → `27-2-macos-27`), except
that a beta channel in front of a macOS release shortens to `-b`
(`27.3-beta-macos-27` → `27-3-b-macos-27`). Spelled out, the site pool
`tuist-tuist-runner-pool-macos-ber1-27-3-beta-macos-27-16vcpu-48gb` is 65
characters, over the 63 a label value takes. Tahoe pools keep `-beta`, the
names queued jobs already carry. The server's `Catalog.pool_name/1` applies the
same rule. A bundle of a newer release shortens `bundle-` to `b`
(`bundle-27-macos-27` → `b27-macos-27`) for the same reason.
*/}}
{{- define "tuist.macosPoolTag" -}}
{{- regexReplaceAll "^bundle-(.+-macos-[0-9]+)$" (regexReplaceAll "-beta-(macos-[0-9]+)$" (replace "." "-" .) "-b-${1}") "b${1}" -}}
{{- end -}}

{{/*
The macOS catalog's images, as a JSON array of `{xcodeVersion, default}`: every
`runnersFleet.xcodeVersions` entry on every `runnersFleet.macosVersions`
release that builds it (all of them unless the release lists its
`xcodeVersions`). `xcodeVersion` is the image key a release publishes, its pool
is named after, and `runnerImageDigests` and `xcodeOverrides` are keyed by: the
Xcode alone on `macos-26` (Tahoe), which every image ran before profiles could
pick a macOS, and `<xcode>-<osVersion>` on any other release (`27.2-macos-27`,
`.github/scripts/runner-image-base.sh`). `default` marks the default Xcode on
the Tahoe image, whose pool keeps the `tuist.dev/xcode-default` label. Without
`macosVersions` the catalog is Tahoe alone. A Tahoe Xcode that a rendered
bundle holds (`tuist.macosBundles`) has no image of its own: its profiles run on
the bundle's pools, so it is left out here and renders no pool.
*/}}
{{- define "tuist.macosCatalogImages" -}}
{{- $releases := .Values.runnersFleet.macosVersions | default (list (dict "osVersion" "macos-26" "default" true)) -}}
{{- $bundled := list -}}
{{- range (include "tuist.macosBundles" . | fromJsonArray) -}}
{{- if not .flagged -}}
{{- $bundled = concat $bundled .xcodeVersions -}}
{{- end -}}
{{- end -}}
{{- $images := list -}}
{{- range $release := $releases -}}
{{- $osVersion := required "runnersFleet.macosVersions[].osVersion required" $release.osVersion | toString -}}
{{- if not (regexMatch "^macos-[0-9]+$" $osVersion) -}}
{{- fail (printf "runnersFleet.macosVersions[].osVersion must look like macos-27, got %s" $osVersion) -}}
{{- end -}}
{{- range $xcode := ($.Values.runnersFleet.xcodeVersions | default list) -}}
{{- $xcodeVersion := required "runnersFleet.xcodeVersions[].xcodeVersion required" $xcode.xcodeVersion | toString -}}
{{- /* A release served by a bundle (`bundle`, `tuist.macosBundles`) has no per-Xcode images. */ -}}
{{- if and (not $release.bundle) (or (not (hasKey $release "xcodeVersions")) (has $xcodeVersion (default list $release.xcodeVersions))) -}}
{{- if eq $osVersion "macos-26" -}}
{{- if not (has $xcodeVersion $bundled) -}}
{{- $images = append $images (dict "xcodeVersion" $xcodeVersion "default" (dig "default" false $xcode)) -}}
{{- end -}}
{{- else -}}
{{- $images = append $images (dict "xcodeVersion" (printf "%s-%s" $xcodeVersion $osVersion) "default" false) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $images | toJson -}}
{{- end -}}

{{/*
The macOS Xcode bundles (`runnersFleet.bundles`) whose rack pools render, as a
JSON array of `{name, xcodeVersions}`. A bundle is one image holding several
Xcodes of a catalog release (`infra/macos-xcode-image/AGENTS.md`), named like
its `infra/runner-image/profiles.json` entry (`bundle-27`). Its Xcodes must be
catalog Xcodes, since profiles naming them will route to it. A bundle renders
only once the deploy resolved its runner image (`runnersFleet
.runnerImageDigests`), which a runner image release listing it publishes, so
the chart can name a bundle before that release without a pool whose image
does not exist. A bundle of a release other than Tahoe names it (`osVersion:
macos-27`) and is keyed like its images, `<name>-<osVersion>`
(`bundle-27-macos-27`), built on that release's base
(`.github/scripts/runner-image-base.sh`). Such a release names the bundle
(`runnersFleet.macosVersions[].bundle`) and then has no per-Xcode images.
A `flagged` bundle is in rollout: only accounts on the server's
`runner_xcode_bundle_rollout` flag route to its pools, so its Xcodes keep
their own images and pools for everyone else.
*/}}
{{- define "tuist.macosBundles" -}}
{{- $catalog := list -}}
{{- range (.Values.runnersFleet.xcodeVersions | default list) -}}
{{- $catalog = append $catalog (.xcodeVersion | toString) -}}
{{- end -}}
{{- $digests := .Values.runnersFleet.runnerImageDigests | default dict -}}
{{- $bundles := list -}}
{{- range $bundle := (.Values.runnersFleet.bundles | default list) -}}
{{- $name := required "runnersFleet.bundles[].name required" $bundle.name | toString -}}
{{- if not (regexMatch "^bundle-[a-z0-9-]+$" $name) -}}
{{- fail (printf "runnersFleet.bundles[].name must look like bundle-27, got %s" $name) -}}
{{- end -}}
{{- $xcodes := list -}}
{{- range ($bundle.xcodeVersions | default list) -}}
{{- if not (has (. | toString) $catalog) -}}
{{- fail (printf "runnersFleet.bundles[%s] holds Xcode %s, which is not in runnersFleet.xcodeVersions" $name (. | toString)) -}}
{{- end -}}
{{- $xcodes = append $xcodes (. | toString) -}}
{{- end -}}
{{- if not $xcodes -}}
{{- fail (printf "runnersFleet.bundles[%s].xcodeVersions required" $name) -}}
{{- end -}}
{{- $osVersion := $bundle.osVersion | default "macos-26" | toString -}}
{{- $key := ternary $name (printf "%s-%s" $name $osVersion) (eq $osVersion "macos-26") -}}
{{- if get $digests $key -}}
{{- $bundles = append $bundles (dict "name" $key "osVersion" $osVersion "xcodeVersions" $xcodes "flagged" (dig "flagged" false $bundle)) -}}
{{- end -}}
{{- end -}}
{{- $bundles | toJson -}}
{{- end -}}

{{- define "tuist.rackCatalogPools" -}}
{{- $pools := list -}}
{{- if .Values.runnersFleet.enabled -}}
{{- range $placement := include "tuist.rackSites" . | fromJsonArray -}}
{{- $_ := include "tuist.rackSiteRunsRunners" (dict "root" $ "site" $placement.site) -}}
{{- end -}}
{{- $runners := .Values.rackFleet.runners | default dict -}}
{{- if dig "enabled" false $runners -}}
{{- $site := required "rackFleet.site is required when rackFleet.runners.enabled is true" .Values.rackFleet.site -}}
{{- $fleet := include "tuist.rackFleetName" . -}}
{{- $prefix := include "tuist.componentName" (dict "root" . "component" "runner-pool-macos") -}}
{{- $rackShapes := $runners.shapes | default dict -}}
{{- $poolKeys := list -}}
{{- range $xcode := (include "tuist.macosCatalogImages" . | fromJsonArray) -}}
{{- $poolKeys = append $poolKeys ($xcode.xcodeVersion | toString) -}}
{{- end -}}
{{- /* Xcode bundles' pools (`tuist.macosBundles`) are racked the same way, so profiles a flag routes to them reach them. */ -}}
{{- range $bundle := (include "tuist.macosBundles" . | fromJsonArray) -}}
{{- $poolKeys = append $poolKeys $bundle.name -}}
{{- end -}}
{{- range $key := $poolKeys -}}
{{- $xcodeTag := include "tuist.macosPoolTag" $key -}}
{{- $pools = append $pools (dict "name" (printf "%s-%s-%s" $prefix $site $xcodeTag) "site" $site "fleet" $fleet) -}}
{{- if include "tuist.macosRunnerCandidateImage" (dict "root" $ "xcodeVersion" $key) -}}
{{- $pools = append $pools (dict "name" (printf "%s-%s-%s-candidate" $prefix $site $xcodeTag) "site" $site "fleet" $fleet) -}}
{{- end -}}
{{- range $shape := ($.Values.runnersFleet.shapes | default list) -}}
{{- if not $shape.default -}}
{{- $shapeKey := printf "%dvcpu-%dgb" (int $shape.vcpus) (int $shape.memoryGb) -}}
{{- if hasKey $rackShapes $shapeKey -}}
{{- $pools = append $pools (dict "name" (printf "%s-%s-%s-%s" $prefix $site $xcodeTag $shapeKey) "site" $site "fleet" $fleet) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $pools | toJson -}}
{{- end -}}

{{/*
The Secret holding the credential this env's operator reaches a borrowing
env's RackHostLeases with: `rackFleet.borrowers.<env>`.
*/}}
{{- define "tuist.rackBorrowerSecret" -}}
{{- printf "%s-%s" (include "tuist.componentName" (dict "root" .root "component" "rack-borrower")) .env | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{/*
The identity a lending env's operator writes this env's RackHostLeases with.
*/}}
{{- define "tuist.rackLenderName" -}}
{{- include "tuist.componentName" (dict "root" . "component" "rack-lender") -}}
{{- end -}}

{{/*
The Secret a lent rack host's kubeconfig is synced into: the 1Password item's
name as a Kubernetes name, so a rotated kubeconfig (a new item) is a new
Secret, and the new name drifts the host onto it.
*/}}
{{- define "tuist.rackNodeKubeconfigSecret" -}}
{{- $item := required (printf "rackFleet.hosts[%s].nodeCluster.kubeconfigItem is required: the 1Password item holding the kubeconfig the other cluster issued" .host) .item -}}
{{- if not (regexMatch "^[A-Za-z0-9_]+$" $item) -}}
{{- fail (printf "rackFleet.hosts[%s].nodeCluster.kubeconfigItem %q must be letters, digits and underscores" .host $item) -}}
{{- end -}}
{{- $item | lower | replace "_" "-" | trunc 63 -}}
{{- end -}}

{{/*
The node pools that host node-local Kura cache volumes, as a JSON list of pool
names: the single OVH pool and every OVH or Vultr
fleet whose nodes carry the kura-cache taint. Fleets in those maps that are not
cache pools (the OVH Linux runner boxes) set their own taints and stay out, so
nothing privileged that targets this list lands on a box with no cache volumes.
Taints unset means the kura-cache taint, as in ovh-fleets.yaml and
vultr-fleets.yaml. Rack storage pools are not listed: nothing a deploy waits on
may run a pod on a rack node (see infra/rack-nodes/AGENTS.md).
*/}}
{{- define "tuist.kuraCachePools" -}}
{{- $pools := list -}}
{{- if .Values.ovhFleet.enabled -}}
{{- $pools = append $pools (.Values.ovhFleet.nodePool | default "kura-ovh") -}}
{{- end -}}
{{- range $key, $fleet := .Values.ovhFleets -}}
{{- if $fleet.enabled -}}
{{- range $taint := dig "machine" "nodeTaints" (list (dict "key" "tuist.dev/kura-cache")) $fleet -}}
{{- if eq $taint.key "tuist.dev/kura-cache" -}}
{{- $pools = append $pools ($fleet.nodePool | default (printf "kura-%s" $key)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- range $key, $fleet := .Values.vultrFleets -}}
{{- if $fleet.enabled -}}
{{- range $taint := dig "machine" "nodeTaints" (list (dict "key" "tuist.dev/kura-cache")) $fleet -}}
{{- if eq $taint.key "tuist.dev/kura-cache" -}}
{{- $pools = append $pools ($fleet.nodePool | default (printf "kura-%s" $key)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- $pools | toJson -}}
{{- end -}}

{{/*
The rack's VM image caches every site's hosts reach as tart-kubelet's
`--image-mirror` entries, comma-separated in the order of
`rackFleet.imageCache.nodes`: empty unless the caches run and the hosts are
routed through them. A node with a `site` is left to
`tuist.rackSiteImageMirrors`, and one with `route: false` runs unrouted. The
rack-nodes chart runs each cache at the same address and port.
*/}}
{{- define "tuist.rackImageMirrors" -}}
{{- $cache := .Values.rackFleet.imageCache | default dict -}}
{{- $mirrors := list -}}
{{- if and $cache.enabled $cache.routeHosts -}}
{{- $upstream := required "rackFleet.imageCache.upstream is required" $cache.upstream -}}
{{- range $node := (required "rackFleet.imageCache.nodes needs a node to route the hosts to" $cache.nodes) -}}
{{- $address := required (printf "rackFleet.imageCache.nodes[%s].address is required" $node.name) $node.address -}}
{{- if and (not $node.site) (ne (toString $node.route) "false") -}}
{{- $mirrors = append $mirrors (printf "%s=http://%s:%d" $upstream $address (int $cache.port)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- join "," $mirrors -}}
{{- end -}}

{{/*
The rack's VM image caches only one site's hosts reach, at a storage node's
machines address (`rackFleet.imageCache.nodes[].site`), as
`--rackhost-site-image-mirror` values, `<site>=<upstream>=<endpoint>`,
comma-separated in the order of `nodes`. The operator puts a site's ahead of
`tuist.rackImageMirrors` on that site's routed hosts.
*/}}
{{- define "tuist.rackSiteImageMirrors" -}}
{{- $cache := .Values.rackFleet.imageCache | default dict -}}
{{- $sites := append (keys (.Values.rackFleet.sites | default dict)) .Values.rackFleet.site -}}
{{- $mirrors := list -}}
{{- if and $cache.enabled $cache.routeHosts -}}
{{- range $node := $cache.nodes -}}
{{- if and $node.site (ne (toString $node.route) "false") -}}
{{- if not (has $node.site $sites) -}}
{{- fail (printf "rackFleet.imageCache.nodes[%s].site is %q, which is neither rackFleet.site nor a key of rackFleet.sites" $node.name $node.site) -}}
{{- end -}}
{{- $mirrors = append $mirrors (printf "%s=%s=http://%s:%d" $node.site $cache.upstream $node.address (int $cache.port)) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- join "," $mirrors -}}
{{- end -}}

{{/*
The rack hosts routed through the image caches, comma-separated, for
`--rackhost-image-mirror-hosts`. Each is a `rackFleet.hosts[].name`, or `*`
for every host; a name the inventory does not have fails the render rather
than routing nothing.
*/}}
{{- define "tuist.rackImageMirrorHosts" -}}
{{- $routed := .Values.rackFleet.imageCache.routeHosts | default list -}}
{{- if not (kindIs "slice" $routed) -}}
{{- fail "rackFleet.imageCache.routeHosts is a list of rackFleet.hosts[].name, or [\"*\"] for every host" -}}
{{- end -}}
{{- $known := list -}}
{{- range (.Values.rackFleet.hosts | default list) -}}
{{- $known = append $known .name -}}
{{- end -}}
{{- range $routed -}}
{{- if and (ne . "*") (not (has . $known)) -}}
{{- fail (printf "rackFleet.imageCache.routeHosts names %s, which is not in rackFleet.hosts" .) -}}
{{- end -}}
{{- end -}}
{{- join "," $routed -}}
{{- end -}}

{{/*
The CA bundle this release's Pulse clients verify Pulse against (pulseTLS in
values.yaml), or "" when there is none. Read from cert-manager's
CertificateRequests in pulseTLS.namespace, which hold only public
certificates, because no deployer may read the pulse release's Secrets:

- the CA that signed the certificate Pulse serves now (`status.ca` of the
  newest Ready request of Certificate `pulse-tls`). Without it the bundle is
  empty, so a client never gets https with nothing to verify against;
- the CA Certificate `pulse-tls-ca` holds now (`status.certificate` of its
  newest Ready request), when it differs: after the CA renews, Pulse keeps
  serving a certificate from the old CA until `pulse-tls` renews, so a
  client deployed in between trusts both.
*/}}
{{- define "tuist.pulseCABundle" -}}
{{- $requests := lookup "cert-manager.io/v1" "CertificateRequest" .Values.pulseTLS.namespace "" -}}
{{- $newest := dict -}}
{{- range $request := ($requests.items | default list) -}}
{{- $annotations := $request.metadata.annotations | default dict -}}
{{- $certificate := get $annotations "cert-manager.io/certificate-name" -}}
{{- $revision := get $annotations "cert-manager.io/certificate-revision" | default "0" | atoi -}}
{{- $ready := false -}}
{{- range (($request.status | default dict).conditions | default list) -}}
{{- if and (eq .type "Ready") (eq .status "True") }}{{ $ready = true }}{{ end -}}
{{- end -}}
{{- if and $ready (has $certificate (list "pulse-tls" "pulse-tls-ca")) (gt $revision (get (get $newest $certificate | default dict) "revision" | default -1 | int)) -}}
{{- $_ := set $newest $certificate (dict "revision" $revision "status" $request.status) -}}
{{- end -}}
{{- end -}}
{{- $bundle := list -}}
{{- with get $newest "pulse-tls" -}}
{{- $serving := .status.ca | default "" | b64dec | trim -}}
{{- if hasPrefix "-----BEGIN CERTIFICATE-----" $serving -}}
{{- $bundle = append $bundle $serving -}}
{{- with get $newest "pulse-tls-ca" -}}
{{- $current := .status.certificate | default "" | b64dec | trim -}}
{{- if and (hasPrefix "-----BEGIN CERTIFICATE-----" $current) (ne $current $serving) -}}
{{- $bundle = append $bundle $current -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- join "\n" $bundle -}}
{{- end -}}

{{/*
"true" when Pulse client `.client` (pulseTLS) is switched on and the CA was
found. Switched on against a cluster without the CA, the render fails: the
client would otherwise send its Pulse credentials in plaintext. Only without
a cluster (`helm template`, CI), where `lookup` returns nothing at all, does a
client that is switched on render as plaintext.
*/}}
{{- define "tuist.pulseTLS" -}}
{{- if get .root.Values.pulseTLS .client -}}
{{- if include "tuist.pulseCABundle" .root -}}
true
{{- else if lookup "cert-manager.io/v1" "CertificateRequest" .root.Values.pulseTLS.namespace "" -}}
{{- fail (printf "pulseTLS.%s is on, but no Ready CertificateRequest of Certificate pulse-tls in %s holds the CA Pulse serves with, so this client would talk to Pulse in plaintext. Wait for Certificate pulse-tls to be Ready, or set pulseTLS.%s=false (README.md, \"Pulse (`pulseTLS`)\")." .client .root.Values.pulseTLS.namespace .client) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/*
Env for Pulse client `.client` when it uses TLS (tuist.pulseTLS): the CA as
PEM content from ConfigMap `<release>-pulse-ca`, its hash, so a new CA rolls
the pods, and TUIST_PULSE_TLS_OVERRIDE from the operator-owned
`<release>-server-overrides`, whose `off` sends a restarted client back to
http without a deploy (Tuist.Environment.pulse_tls/0).
*/}}
{{- define "tuist.pulseTLSEnv" -}}
{{- if include "tuist.pulseTLS" . }}
- name: TUIST_PULSE_CA_CERT_PEM
  valueFrom:
    configMapKeyRef:
      name: {{ include "tuist.componentName" (dict "root" .root "component" "pulse-ca") }}
      key: ca.crt
- name: TUIST_PULSE_CA_SHA256
  value: {{ include "tuist.pulseCABundle" .root | sha256sum | trunc 16 | quote }}
- name: TUIST_PULSE_TLS_OVERRIDE
  valueFrom:
    configMapKeyRef:
      name: {{ include "tuist.componentName" (dict "root" .root "component" "server-overrides") }}
      key: TUIST_PULSE_TLS_OVERRIDE
      optional: true
{{- end }}
{{- end -}}

{{/*
The ExternalSecret template expression for a service's Pulse Sentry DSN (see
sentryPulse in values.yaml). Pass the service name and the ExternalSecret data
key holding the Pulse user's password.
*/}}
{{- define "tuist.sentryPulseDsn" -}}
{{- $p := .root.Values.sentryPulse -}}
http://{{ $p.user }}:{{ printf "{{ .%s | trim }}" .key }}@{{ $p.host }}/v1/sentry/{{ .service }}/1
{{- end }}

{{/*
Which keys Tuist.Vault holds and which one it encrypts new values with. Plain
env vars on every workload that reads the server config Secret, and on the
processors, which have Secrets of their own, rather than keys in those
Secrets, so changing either rolls the pods. A pod refuses to boot
while the synced Secret lacks a listed key, so no pod can be serving without a
key another pod writes with.
*/}}
{{- define "tuist.encryptionCurrentKeyEnv" -}}
{{- $keys := .Values.server.config.encryptionKeys -}}
{{- $ids := $keys.keyIds | default list -}}
{{- with $keys.currentKeyId }}
{{- if and $ids (not (has . $ids)) }}
{{- fail (printf "server.config.encryptionKeys.currentKeyId %q must be listed in keyIds, so every pod holds it before any pod writes with it." .) }}
{{- end }}
{{- if and (eq . "V1") (not $keys.legacyKey) }}
{{- fail "server.config.encryptionKeys.currentKeyId is V1, which legacyKey: false stops syncing." }}
{{- end }}
- name: TUIST_SECRET_KEY_ENCRYPTION_CURRENT_KEY
  value: {{ . | quote }}
{{- end }}
{{- if and (has "V1" $ids) (not $keys.legacyKey) }}
{{- fail "server.config.encryptionKeys.keyIds lists V1, which legacyKey: false stops syncing." }}
{{- end }}
{{- with $ids }}
- name: TUIST_SECRET_KEY_ENCRYPTION_KEY_IDS
  value: {{ join "," . | quote }}
{{- end }}
{{- end -}}

{{/*
A Kubernetes CPU quantity ("250m", "2", "1.5") in millicores.
*/}}
{{- define "tuist.milliCPU" -}}
{{- $cpu := toString . -}}
{{- if hasSuffix "m" $cpu -}}
{{- trimSuffix "m" $cpu | int -}}
{{- else -}}
{{- mulf (float64 $cpu) 1000 | int -}}
{{- end -}}
{{- end }}

{{/*
Annotations for an ExternalSecret the release needs synced before it changes
anything else. By default a pre-install/pre-upgrade hook: Helm re-creates it
on every upgrade and waits for ESO to fetch it, one ExternalSecret after
another. With externalSecretsPresync the deploy applies these itself before
the upgrade (.github/scripts/external-secrets-presync.sh), all at once, and
the release keeps them as ordinary resources.
Usage: include "tuist.externalSecretHook" (dict "root" $ "weight" "-10")
*/}}
{{- define "tuist.externalSecretHook" -}}
{{- if .root.Values.externalSecretsPresync -}}
tuist.dev/presync: "true"
{{- else -}}
helm.sh/hook: pre-install,pre-upgrade
{{- with .weight }}
helm.sh/hook-weight: {{ . | quote }}
{{- end }}
helm.sh/hook-delete-policy: before-hook-creation
{{- end }}
{{- end }}
