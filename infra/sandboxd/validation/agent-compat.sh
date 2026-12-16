#!/usr/bin/env bash
# Runs the ops sandboxd sends a running sandbox (TestAgentCompat in
# internal/vsock) against sbx-agent as built from the working tree
# (`current`) and at the last few commits that changed it. A paused or archived sandbox keeps the agent it
# booted with, so today's daemon must still drive those. Agents run on
# loopback TCP (-listen tcp://), not in a VM: what this covers is the wire
# protocol and the exec/write_file/kill semantics, not the guest.
#
#   agent-compat.sh [COUNT]    COUNT older agent revisions, default 3
set -euo pipefail
count=${1:-3}
repo=$(git rev-parse --show-toplevel)
work=$(mktemp -d)
pids=()
cleanup() {
  for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT

agent_paths=(infra/sandbox-image/cmd/sbx-agent infra/sandbox-image/internal/agent
  infra/sandbox-image/internal/exec infra/sandbox-image/internal/protocol)
# The archived trees carry no mise config, so resolve the toolchain here.
gobin=$(cd "$repo/infra/sandboxd" && go env GOROOT)/bin/go
mapfile -t refs < <(git -C "$repo" log --format=%h -n "$count" HEAD -- "${agent_paths[@]}")
refs=(current "${refs[@]}")
mkdir -p "$work/data"
port=15100
spec=''
for ref in "${refs[@]}"; do
  src="$work/src-$ref"
  if [[ $ref == current ]]; then
    src=$repo
  else
    mkdir -p "$src"
    git -C "$repo" archive "$ref" infra/sandbox-image | tar -x -C "$src"
  fi
  (cd "$src/infra/sandbox-image" && GOWORK=off CGO_ENABLED=0 "$gobin" build \
    -ldflags "-X main.version=$ref" -o "$work/sbx-agent-$ref" ./cmd/sbx-agent)
  "$work/sbx-agent-$ref" -listen "tcp://127.0.0.1:$port" -workspace "$work/data" \
    > "$work/agent-$ref.log" 2>&1 &
  pids+=($!)
  spec+="${spec:+,}$ref=127.0.0.1:$port"
  port=$((port + 1))
done
echo "agents: $spec"
cd "$repo/infra/sandboxd"
SBX_AGENT_COMPAT=$spec SBX_AGENT_COMPAT_DIR="$work/data" \
  GOWORK=off go test -count=1 -v -run TestAgentCompat ./internal/vsock
