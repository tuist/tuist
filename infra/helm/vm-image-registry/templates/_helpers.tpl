{{- define "vmreg.name" -}}
{{- .Release.Name | trunc 50 | trimSuffix "-" -}}
{{- end -}}

{{- define "vmreg.selectorLabels" -}}
app.kubernetes.io/name: vm-image-registry
app.kubernetes.io/instance: {{ .root.Release.Name }}
app.kubernetes.io/component: {{ .role }}
{{- end -}}

{{- define "vmreg.labels" -}}
{{ include "vmreg.selectorLabels" . }}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version | replace "+" "_" }}
app.kubernetes.io/managed-by: {{ .root.Release.Service }}
{{- end -}}

{{/* Registry configuration for one role: "read" or "write". */}}
{{- define "vmreg.config" -}}
version: 0.1
log:
  level: info
  formatter: json
storage:
  s3:
    regionendpoint: {{ .root.Values.bucket.regionEndpoint | quote }}
    region: {{ .root.Values.bucket.region | quote }}
    bucket: {{ required "bucket.name is required" .root.Values.bucket.name | quote }}
    rootdirectory: {{ .root.Values.bucket.rootDirectory | quote }}
    forcepathstyle: true
    secure: true
    v4auth: true
    # 16 MiB parts. Tart splits disks into layers of at most 512 MiB, so a
    # layer is about 32 parts, and each upload in flight buffers up to two
    # parts: 64 MiB parts OOM-killed the write pod at 2 GiB.
    chunksize: 16777216
  redirect:
    disable: false
  cache:
    blobdescriptor: inmemory
  delete:
    enabled: {{ eq .role "write" }}
  maintenance:
    # distribution refuses to start with purging on unless all four are set.
    uploadpurging:
      enabled: {{ eq .role "write" }}
      age: 168h
      interval: 24h
      dryrun: false
    readonly:
      enabled: {{ eq .role "read" }}
http:
  addr: ":5000"
  debug:
    addr: ":5001"
health:
  storagedriver:
    enabled: true
    interval: 30s
    threshold: 3
{{- end -}}
