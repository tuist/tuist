#!/usr/bin/env bash
# Announce immutable Layer 1 bases separately from runner release readiness.
# Usage: runner-image-base-announce.sh <namespace> <images-json>
# images-json maps `<profile>.stacked` to a base in the runner repository.
set -euo pipefail

namespace="${1:?namespace required}"
images="${2:?images JSON required}"
profiles="$(jq -c . "${PROFILES_FILE:-infra/runner-image/profiles.json}")"
name=tuist-upcoming-runner-bases

jq -e --argjson profiles "$profiles" '
  type == "object" and all(to_entries[];
    (.key | sub("\\.stacked$"; "")) as $profile
    | .key == ($profile + ".stacked") and ($profiles | index($profile)) != null
      and (.value | test("^ghcr.io/tuist/tuist-runner@sha256:[a-f0-9]{64}$")))' <<< "$images" >/dev/null

existing="$(kubectl --request-timeout=30s -n "$namespace" get configmap "$name" --ignore-not-found -o json)"
[ -n "$existing" ] || existing='{}'

# A tag that has not published yet keeps the previously announced base.
# This ConfigMap has its own serialized writer; it never edits runner images
# or the timestamps the deployment's staging gate uses.
jq -n --arg namespace "$namespace" --arg name "$name" --argjson images "$images" \
  --argjson existing "$existing" --argjson profiles "$profiles" '{
    apiVersion: "v1", kind: "ConfigMap",
    metadata: {name: $name, namespace: $namespace,
      labels: {"tuist.dev/upcoming-runner-bases": "true"}},
    data: (($existing.data // {} | with_entries(select(
      .key as $key | any($profiles[]; $key == (. + ".stacked"))))) + $images)}' |
  kubectl --request-timeout=30s apply --server-side --field-manager=runner-image-base-announce --force-conflicts -f -
