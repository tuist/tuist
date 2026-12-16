#!/usr/bin/env bash
# Tests trusted-proxies-preflight.sh against a fake kubectl.

set -euo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/trusted-proxies-preflight.sh"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/slices"

# Answers `get endpointslices -l kubernetes.io/service-name=<svc>` with
# $scratch/slices/<namespace>_<svc>.json, an empty list when that file is
# missing, and fails when it holds "fail".
cat > "$scratch/bin/kubectl" <<BASH
#!/usr/bin/env bash
namespace="" service=""
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    -n) namespace="\$2"; shift ;;
    -l) service="\${2#kubernetes.io/service-name=}"; shift ;;
  esac
  shift
done
file="$scratch/slices/\${namespace}_\${service}.json"
if [ ! -f "\$file" ]; then echo '{"items":[]}'; exit 0; fi
if [ "\$(cat "\$file")" = fail ]; then exit 1; fi
cat "\$file"
BASH
chmod +x "$scratch/bin/kubectl"
export PATH="$scratch/bin:$PATH"

values() {
  printf '%s\n' "$@" > "$scratch/values.yaml"
}

slices() {
  local file="$scratch/slices/$1.json"; shift
  jq -cn --args '{items: [{endpoints: [$ARGS.positional[] | {addresses: [.]}]}]}' "$@" > "$file"
}

pass=0
expect() {
  local want="$1" description="$2"; shift 2
  local got=0
  "$SCRIPT" "$@" > "$scratch/out" 2>&1 || got=$?
  if [ "$got" != "$want" ]; then
    echo "FAIL: $description (exit $got, want $want)"
    cat "$scratch/out"
    exit 1
  fi
  pass=$((pass + 1))
}

values 'server: {trustedProxies: [peers.platform.svc.cluster.local]}'
expect 1 "a missing Service fails the deploy" "$scratch/values.yaml"

slices platform_peers
expect 1 "a Service with no endpoint addresses fails the deploy" "$scratch/values.yaml"

slices platform_peers 192.168.8.90 192.168.13.227
expect 0 "a Service with addresses passes" "$scratch/values.yaml"
grep -q "platform/peers: 2 address" "$scratch/out"

values 'server: {trustedProxies: [peers.platform.svc.cluster.local.]}'
expect 0 "a trailing dot names the same Service" "$scratch/values.yaml"

echo fail > "$scratch/slices/platform_peers.json"
expect 1 "an unreadable Service fails the deploy" "$scratch/values.yaml"

values 'server: {trustedProxies: [10.0.0.0/8, 192.168.8.90, ingress.example.com]}'
expect 0 "addresses, CIDRs and external names need no endpoints" "$scratch/values.yaml"
grep -q "ingress.example.com is not an in-cluster Service name" "$scratch/out"

values 'server: {trustedProxies: [peers.platform.svc.cluster.local]}'
printf 'server: {trustedProxies: []}\n' > "$scratch/override.yaml"
expect 0 "a later values file that empties the list wins" "$scratch/values.yaml" "$scratch/override.yaml"

printf 'server: {}\n' > "$scratch/empty.yaml"
expect 0 "no trusted proxies passes" "$scratch/empty.yaml"

expect 2 "no values files is a usage error"

echo "trusted-proxies-preflight: $pass passed"
