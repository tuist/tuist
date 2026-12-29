#!/usr/bin/env bash
set -euo pipefail
export HELM_NAMESPACE=${NAMESPACE:?} HELM_RELEASE_NAME=tuist
server=tuist-tuist-server
job=$server-migrate
k=(kubectl -n "$NAMESPACE")
if [[ $1 == endpoints ]]; then
    "${k[@]}" get endpointslices -l "kubernetes.io/service-name=$server" -o json |
        jq -e '[.items[].endpoints[] | select(.conditions.ready) | .targetRef.uid] | unique | length == 8'
    exit
fi
chart=$(mktemp -d)
trap 'rm -rf "$chart"' EXIT

# Only deploy the server, its Service and the migration hooks. Keep the
# production rollout policy, labels and hook ordering, but use the local
# smoke image instead of licensed binaries, secrets and node constraints.
mkdir "$chart/templates"
printf 'apiVersion: v2\nname: rollout\nversion: 0.1.0\n' > "$chart/Chart.yaml"
helm template tuist ../tuist -f ../tuist/values-managed-common.yaml \
    -f ../tuist/values-managed-production.yaml -f ../tuist/values-ci.yaml > "$chart/rendered"
export REPLICAS
REPLICAS=$(yq -e 'select(.kind == "HorizontalPodAutoscaler" and .spec.scaleTargetRef.name == "tuist-tuist-server") | .spec.maxReplicas' "$chart/rendered")
yq -e 'select(.metadata.name == "tuist-tuist-server" and .kind == "Service")' "$chart/rendered" > "$chart/templates/service.yaml"
yq -e 'select(.metadata.name == "tuist-tuist-server" and .kind == "Deployment") |
    .spec.replicas = env(REPLICAS) |
    .spec.template.metadata.labels.version = "{{ .Values.version }}" |
    .spec.template.spec = load("server-pod.yaml")' "$chart/rendered" > "$chart/templates/server.yaml"
yq -e 'select(.metadata.name == "tuist-tuist-server-migrate" and .kind == "ServiceAccount")' "$chart/rendered" > "$chart/templates/account.yaml"
yq -e 'select(.metadata.name == "tuist-tuist-server-migrate" and .kind == "Job") |
    .spec.backoffLimit = 0 |
    .spec.template.spec = (load("migration-pod.yaml") * {"serviceAccountName": .spec.template.spec.serviceAccountName})' "$chart/rendered" > "$chart/templates/migrate.yaml"
rm "$chart/rendered"

upgrade=(helm upgrade tuist "$chart" --timeout 90s)
case $1 in
    install) helm install tuist "$chart" --no-hooks --set version=original ;;
    interrupt)
        "${upgrade[@]}" --set version=blocked &
        pid=$!
        trap 'kill -KILL "$pid" 2>/dev/null || true; rm -rf "$chart"' EXIT
        "${k[@]}" wait --for=create "job/$job" --timeout=30s
        "${k[@]}" wait --for=jsonpath='{.status.active}'=1 "job/$job" --timeout=30s
        "${k[@]}" wait --for=condition=Ready pod -l "job-name=$job" --timeout=30s
        "${k[@]}" get deploy "$server" -o json | jq -e '.spec.template.metadata.labels.version == "original"'
        if "${upgrade[@]}" --set version=other > "$chart/overlap" 2>&1; then exit 1; fi
        grep 'another operation' "$chart/overlap"
        kill -KILL "$pid"
        wait "$pid" || [[ $? == 137 ]]
        trap 'rm -rf "$chart"' EXIT
        helm list --pending -q | grep -x tuist
        yq -er '.jobs.deploy.steps[] | select(.name == "Recover interrupted Helm releases") | .run' \
            ../../../.github/workflows/server-deployment.yml | bash
        helm list --deployed -q | grep -x tuist
        ;;
    fail)
        "${k[@]}" create service externalname clickhouse --external-name="${CLICKHOUSE_HOST:?}"
        if "${upgrade[@]}" --rollback-on-failure --set version=fail > "$chart/failure" 2>&1; then exit 1; fi
        cat "$chart/failure"
        grep -q 'rolled back' "$chart/failure"
        uid=$("${k[@]}" get "job/$job" -o jsonpath='{.metadata.uid}')
        "${k[@]}" get pod -l "batch.kubernetes.io/controller-uid=$uid" -o json |
            jq -e '.items[0].status.containerStatuses[0].state.terminated.exitCode == 42'
        ;;
    stalled|healthy) "${upgrade[@]}" --set version="$1" ;;
    *) exit 1 ;;
esac
