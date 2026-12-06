{{- define "symptoms.fullname" -}}
{{- if .Values.fullnameOverride -}}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- .Release.Name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}

{{- define "symptoms.labels" -}}
app.kubernetes.io/name: symptoms
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{- define "symptoms.selectorLabels" -}}
app.kubernetes.io/name: symptoms
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}

{{- define "symptoms.serviceAccountName" -}}
{{ include "symptoms.fullname" . }}
{{- end -}}

{{- define "symptoms.pgClusterName" -}}
{{ include "symptoms.fullname" . }}-pg
{{- end -}}

{{- define "symptoms.runtimeSecretName" -}}
{{ include "symptoms.fullname" . }}-runtime
{{- end -}}

{{- define "symptoms.environment" -}}
{{- $environment := required "environment is required (staging, canary or production)" .Values.environment -}}
{{- if not (has $environment (list "staging" "canary" "production")) -}}
{{- fail (printf "environment must be staging, canary or production, not %q" $environment) -}}
{{- end -}}
{{- $environment -}}
{{- end -}}

{{/*
The CA bundle the evaluator verifies Pulse against, or "" when there is none:
the CA that signed the certificate Pulse serves now (`status.ca` of the newest
Ready request of Certificate `pulse-tls`), plus the CA `pulse-tls-ca` holds now
when it renewed and differs. Read from cert-manager's CertificateRequests,
which hold only public certificates. Same as tuist.pulseCABundle in
infra/helm/tuist.
*/}}
{{- define "symptoms.pulseCABundle" -}}
{{- $requests := lookup "cert-manager.io/v1" "CertificateRequest" .Values.pulse.namespace "" -}}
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

{{/* "true" when pulse.tls is on and the Pulse CA was found. */}}
{{- define "symptoms.pulseTLS" -}}
{{- if and .Values.pulse.tls (include "symptoms.pulseCABundle" .) }}true{{ end -}}
{{- end -}}
