{{- define "mdm.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}

{{- define "mdm.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := include "mdm.name" . -}}
{{- if contains $name .Release.Name -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{- define "mdm.labels" -}}
app.kubernetes.io/name: {{ include "mdm.name" . }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- range $key, $value := .Values.global.commonLabels }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end -}}

{{- define "mdm.selectorLabels" -}}
app.kubernetes.io/name: {{ include "mdm.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "mdm.pgClusterName" -}}
{{- default (printf "%s-pg" (include "mdm.fullname" .)) .Values.postgresql.clusterName -}}
{{- end -}}

{{- /* DATABASE DSN env shared by nanomdm and nanodep containers. CNPG
emits a `<cluster>-app` Secret whose `uri` key is a ready
postgresql:// URL for the bootstrap database/owner. */ -}}
{{- define "mdm.storageDSNEnv" -}}
{{- if .root.Values.postgresql.clientTLS -}}
- name: MDM_PG_URI
  valueFrom:
    secretKeyRef:
      name: {{ include "mdm.pgClusterName" .root }}-app
      key: uri
{{- /* lib/pq treats a DSN without sslmode as `require`: encrypted, but
any certificate is accepted. verify-full checks the server against CNPG's
CA and the URI's host (<cluster>-rw.<namespace>, which CNPG's server
certificate lists). The URI carries no query of its own. */}}
- name: {{ .name }}
  value: "$(MDM_PG_URI)?sslmode=verify-full&sslrootcert=/var/run/secrets/postgresql-ca/ca.crt"
{{- else -}}
- name: {{ .name }}
  valueFrom:
    secretKeyRef:
      name: {{ include "mdm.pgClusterName" .root }}-app
      key: uri
{{- end }}
{{- end -}}

{{- define "mdm.pgCAVolumeMount" -}}
{{- if .Values.postgresql.clientTLS -}}
- name: postgresql-ca
  mountPath: /var/run/secrets/postgresql-ca
  readOnly: true
{{- end }}
{{- end -}}

{{- define "mdm.pgCAVolume" -}}
{{- if .Values.postgresql.clientTLS -}}
# Only ca.crt from CNPG's `<cluster>-ca` Secret, never ca.key.
- name: postgresql-ca
  secret:
    secretName: {{ include "mdm.pgClusterName" . }}-ca
    items:
      - key: ca.crt
        path: ca.crt
{{- end }}
{{- end -}}

{{- define "mdm.podScheduling" -}}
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
{{- end -}}
