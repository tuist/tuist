#!/usr/bin/env bash
# Announce immutable Layer 1 bases separately from runner release readiness.
# Usage: runner-image-base-announce.sh <namespace> <images-json> [released-json]
# images-json maps `<profile>.stacked` to a base in the runner repository.
# released-json maps the same keys to the base each profile's latest published
# runner image release is stacked on. A base equal to it is left out: hosts
# already hold it through that release's stacked image, and a plain pull of it
# writes a second, standalone copy of the whole base (130 to 220 GB). On
# 2026-12-07 announcing all four unchanged bases left every rack host at the
# 15% free floor, where cache admission refused every background download.
set -euo pipefail

namespace="${1:?namespace required}"
images="${2:?images JSON required}"
released="${3:-}"
[ -n "$released" ] || released='{}'
profiles="$(jq -c . "${PROFILES_FILE:-infra/runner-image/profiles.json}")"
name=tuist-upcoming-runner-bases

jq -e --argjson profiles "$profiles" '
  type == "object" and all(to_entries[];
    (.key | sub("\\.stacked$"; "")) as $profile
    | .key == ($profile + ".stacked") and ($profiles | index($profile)) != null
      and (.value | test("^ghcr.io/tuist/tuist-runner@sha256:[a-f0-9]{64}$")))' <<< "$images" >/dev/null

jq -e 'type == "object" and all(.[]; type == "string")' <<< "$released" >/dev/null

existing="$(kubectl --request-timeout=30s -n "$namespace" get configmap "$name" --ignore-not-found -o json)"
[ -n "$existing" ] || existing='{}'

# A tag that has not published yet keeps the previously announced base, unless
# a release now carries it.
# This ConfigMap has its own serialized writer; it never edits runner images
# or the timestamps the deployment's staging gate uses.
# Each write records the workflow run and commit that made it
# (`tuist.dev/announced-by-run`, `tuist.dev/announced-from-commit`), so an
# announcement can be traced to a run without the API server's audit log.
jq -n --arg namespace "$namespace" --arg name "$name" --argjson images "$images" \
  --argjson existing "$existing" --argjson profiles "$profiles" --argjson released "$released" \
  --arg run "${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-tuist/tuist}/actions/runs/${GITHUB_RUN_ID:-local}/attempts/${GITHUB_RUN_ATTEMPT:-1}" \
  --arg commit "${GITHUB_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}" '{
    apiVersion: "v1", kind: "ConfigMap",
    metadata: {name: $name, namespace: $namespace,
      labels: {"tuist.dev/upcoming-runner-bases": "true"},
      annotations: {"tuist.dev/announced-by-run": $run, "tuist.dev/announced-from-commit": $commit}},
    data: (($existing.data // {} | with_entries(select(
      .key as $key | any($profiles[]; $key == (. + ".stacked"))))) + $images
      | with_entries(select(.value != $released[.key])))}' |
  kubectl --request-timeout=30s apply --server-side --field-manager=runner-image-base-announce --force-conflicts -f -
