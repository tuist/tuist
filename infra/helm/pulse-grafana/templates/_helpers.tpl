{{/*
Pulse's serving Certificate `pulse-tls` as JSON when pulseTLS is on and it is
Ready, otherwise "". Its Secret's `ca.crt` is the CA that signed what Pulse
serves now. Read with `lookup`: the deployer may read Certificates but not
Secrets in `observability`. On against a cluster where it is not Ready, the
render fails rather than send the dashboard password in plaintext; only
without a cluster (`helm template`, CI), where `lookup` returns nothing at
all, does it render the plaintext sources alone.
*/}}
{{- define "pulse-grafana.tlsCertificate" -}}
{{- if .Values.pulseTLS -}}
{{- $certificate := lookup "cert-manager.io/v1" "Certificate" .Release.Namespace "pulse-tls" -}}
{{- $ready := false -}}
{{- range (($certificate.status | default dict).conditions | default list) -}}
{{- if and (eq .type "Ready") (eq .status "True") }}{{ $ready = true }}{{ end -}}
{{- end -}}
{{- if and $ready ($certificate.spec | default dict).secretName -}}
{{- toJson $certificate -}}
{{- else if lookup "cert-manager.io/v1" "Certificate" .Release.Namespace "" -}}
{{- fail (printf "pulseTLS is on, but Certificate pulse-tls in %s is not Ready, so Grafana would query Pulse in plaintext. Wait for it to be Ready, or set pulseTLS=false (README.md, \"TLS to Pulse\")." .Release.Namespace) -}}
{{- end -}}
{{- end -}}
{{- end -}}

{{/* The two Pulse sources, over https verified against $PULSE_CA_CERT when `.tls`. */}}
{{- define "pulse-grafana.datasources" -}}
{{- $values := .root.Values -}}
{{- $url := $values.backend.url -}}
{{- if .tls }}{{ $url = replace "http://" "https://" $url }}{{ end -}}
apiVersion: 1
datasources:
  - name: Pulse Staging Metrics
    uid: pulse-staging-metrics
    type: prometheus
    access: proxy
    url: {{ printf "%s/v1/prometheus" $url | quote }}
    basicAuth: true
    basicAuthUser: dashboard
    isDefault: true
    editable: false
    jsonData:
      httpMethod: POST
      httpHeaderName1: x-pulse-db-name
      {{- if .tls }}
      tlsAuthWithCACert: true
      {{- end }}
    secureJsonData:
      basicAuthPassword: $PULSE_DASHBOARD_PASSWORD
      httpHeaderValue1: public
      {{- if .tls }}
      tlsCACert: $PULSE_CA_CERT
      {{- end }}
  - name: Pulse Staging SQL Logs Traces
    uid: pulse-staging-sql
    type: {{ $values.plugin.id }}
    access: proxy
    url: {{ $url | quote }}
    basicAuth: true
    basicAuthUser: dashboard
    editable: false
    jsonData:
      {{- if .tls }}
      {{- /* A bare host: the plugin verifies the certificate against `host` as given. */}}
      {{- $address := urlParse $url }}
      host: {{ $address.hostname | quote }}
      port: {{ last (splitList ":" $address.host) | int }}
      secure: true
      tlsAuthWithCACert: true
      {{- else }}
      host: {{ $url | quote }}
      {{- end }}
      defaultDatabase: public
      queryTimeout: "30"
      httpHeaderName1: x-pulse-db-name
      logs:
        defaultDatabase: public
        defaultTable: opentelemetry_logs
        timeColumn: timestamp
        messageColumn: body
        levelColumn: severity_text
        traceIdColumn: trace_id
        selectContextColumns: true
        contextColumns: [trace_id, span_id, resource_attributes]
      traces:
        defaultDatabase: public
        defaultTable: opentelemetry_traces
        startTimeColumn: timestamp
        traceIdColumn: trace_id
        spanIdColumn: span_id
        parentSpanIdColumn: parent_span_id
        serviceNameColumn: service_name
        operationNameColumn: span_name
        durationColumn: duration_nano
        durationUnit: nanoseconds
    secureJsonData:
      basicAuthPassword: $PULSE_DASHBOARD_PASSWORD
      httpHeaderValue1: public
      {{- if .tls }}
      tlsCACert: $PULSE_CA_CERT
      {{- end }}
{{- end -}}
