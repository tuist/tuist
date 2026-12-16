{{- /*
The fleet name the tuist chart's `tuist.rackLinuxFleetName` gives the same
values, with the tuist release named by `tuistRelease`.
*/ -}}
{{- define "rackNodes.fleetName" -}}
{{- $tuistFullname := .Values.fullnameOverride | default (printf "%s-%s" .Values.tuistRelease (.Values.nameOverride | default "tuist")) | trunc 63 | trimSuffix "-" -}}
{{- .Values.rackLinuxFleet.name | default (printf "%s-rack-linux" $tuistFullname) -}}
{{- end -}}

{{- define "rackNodes.labels" -}}
app.kubernetes.io/name: {{ .Chart.Name }}
helm.sh/chart: {{ .Chart.Name }}-{{ .Chart.Version | replace "+" "_" }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- range $key, $value := (dig "commonLabels" dict (.Values.global | default dict)) }}
{{ $key }}: {{ $value | quote }}
{{- end }}
{{- end -}}

{{- define "rackNodes.image" -}}
{{ .Values.macosFleet.image.repository }}:{{ .Values.macosFleet.image.tag | default "latest" }}
{{- end -}}

{{- define "rackNodes.imageCacheName" -}}
{{- $tuistFullname := .Values.fullnameOverride | default (printf "%s-%s" .Values.tuistRelease (.Values.nameOverride | default "tuist")) | trunc 63 | trimSuffix "-" -}}
{{- printf "%s-rack-image-cache" $tuistFullname -}}
{{- end -}}

{{- /*
The prewarm set's tags, as JSON: each Xcode's `imageTag` override, else
`macos-<xcode-dashes>-<runnerImageSemver>`, the tag whose digest the tuist
chart's `tuist.macosRunnerImage` names that Xcode's pools by, with `-stacked`
appended when `rackFleet.runners.stackedImages` makes the rack pools run
`tuist.macosRunnerStackedImage` instead (every catalog Xcode has a stacked
build, `infra/runner-image/stacked-builders.json`). The cache syncs
the tag, so its retention keeps the manifest, and serves a host's pull by
that digest from it. An Xcode outside the catalog fails the render rather than
prewarming an image no pool runs. Without a semver (a render outside a
deploy, which resolves it) an Xcode without an override is skipped.
*/ -}}
{{- /* Each `prewarm` Xcode: its tag in this release (empty without a semver), the retention pattern of its tags, and whether that pattern spans releases. */ -}}
{{- define "rackNodes.imageCachePrewarmTags" -}}
{{- $tags := list -}}
{{- $catalog := list -}}
{{- /* The tuist chart's `tuist.macosCatalogImages` keys: the Xcode on Tahoe, `<xcode>-<osVersion>` on a newer macOS. */ -}}
{{- $releases := .Values.runnersFleet.macosVersions | default (list (dict "osVersion" "macos-26")) -}}
{{- range $release := $releases -}}
{{- range $x := ($.Values.runnersFleet.xcodeVersions | default list) -}}
{{- $xcodeVersion := $x.xcodeVersion | toString -}}
{{- if or (not (hasKey $release "xcodeVersions")) (has $xcodeVersion (default list $release.xcodeVersions)) -}}
{{- if eq (toString $release.osVersion) "macos-26" -}}
{{- $catalog = append $catalog $xcodeVersion -}}
{{- else -}}
{{- $catalog = append $catalog (printf "%s-%s" $xcodeVersion $release.osVersion) -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- end -}}
{{- /* Xcode bundles (`runnersFleet.bundles`) are runner image profiles of their own name, `<name>-<osVersion>` on a newer macOS, like the tuist chart's `tuist.macosBundles`. */ -}}
{{- range $bundle := (.Values.runnersFleet.bundles | default list) -}}
{{- $osVersion := $bundle.osVersion | default "macos-26" | toString -}}
{{- $catalog = append $catalog (ternary ($bundle.name | toString) (printf "%s-%s" $bundle.name $osVersion) (eq $osVersion "macos-26")) -}}
{{- end -}}
{{- $overrides := .Values.runnersFleet.xcodeOverrides | default dict -}}
{{- $stacked := dig "stackedImages" false (.Values.rackFleet.runners | default dict) -}}
{{- range $xcode := (.Values.rackFleet.imageCache.prewarm | default list) -}}
{{- $xcode = $xcode | toString -}}
{{- if not (has $xcode $catalog) -}}
{{- fail (printf "rackFleet.imageCache.prewarm names Xcode %s, which is not in the macOS catalog (runnersFleet.xcodeVersions on runnersFleet.macosVersions) or runnersFleet.bundles" $xcode) -}}
{{- end -}}
{{- $suffix := ternary "-stacked" "" $stacked -}}
{{- $tag := dig $xcode "imageTag" "" $overrides -}}
{{- if $tag -}}
{{- $tags = append $tags (dict "tag" $tag "pattern" (printf "^%s$" (regexQuoteMeta $tag)) "releases" false) -}}
{{- else -}}
{{- /* A rack running stacked images pulls each Xcode's `-stacked` tag, not the standalone one. The pattern matches the Xcode's tag of every release, so it does not change with the semver. */ -}}
{{- $prefix := printf "macos-%s-" ($xcode | replace "." "-") -}}
{{- $pattern := printf "^%s[0-9]+\\.[0-9]+\\.[0-9]+%s$" (regexQuoteMeta $prefix) $suffix -}}
{{- with $.Values.runnersFleet.runnerImageSemver -}}
{{- $tag = printf "%s%s%s" $prefix . $suffix -}}
{{- end -}}
{{- $tags = append $tags (dict "tag" $tag "pattern" $pattern "releases" true) -}}
{{- end -}}
{{- end -}}
{{- /* Each profile's base, under the `base-<profile>` tag the runner image workflows keep it at in the same repository (.github/scripts/ghcr-mount-base.sh). zot reuses only the blobs the repository it syncs into holds, so with the base here the first runner image on a new base fetches its overlay instead of the whole base: 98 minutes for bundle-26 in release 0.80.0, 3 for 0.81.0. Appended last: the prewarm asks for each tag in turn, and a base's fetch is the long one. */ -}}
{{- range $xcode := (.Values.rackFleet.imageCache.prewarm | default list) -}}
{{- $xcode = $xcode | toString -}}
{{- if not (dig $xcode "imageTag" "" $overrides) -}}
{{- $base := printf "base-%s" ($xcode | replace "." "-") -}}
{{- $tags = append $tags (dict "tag" $base "pattern" (printf "^%s$" (regexQuoteMeta $base)) "releases" false) -}}
{{- end -}}
{{- end -}}
{{- $tags | uniq | toJson -}}
{{- end -}}

{{- /*
The Kura cache pools, as JSON: a copy of the tuist chart's `tuist.kuraCachePools`
over the same values. rack_chart_test.go keeps the two in step.
*/ -}}
{{- define "rackNodes.kuraCachePools" -}}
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
