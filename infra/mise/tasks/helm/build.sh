#!/usr/bin/env bash
#MISE description="Build the Docker images for the local Helm deployment"

set -euo pipefail

REPO_ROOT="$(git rev-parse --show-toplevel)"

echo "==> Building tuist-server image..."
docker build \
    --target runner \
    --build-arg TUIST_HOSTED=0 \
    -t tuist-server:latest \
    -f "$REPO_ROOT/server/Dockerfile" \
    "$REPO_ROOT"

echo "==> Done. Image built:"
docker images --filter reference=tuist-server --format "table {{.Repository}}\t{{.Tag}}\t{{.Size}}"
