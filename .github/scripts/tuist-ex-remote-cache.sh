#!/usr/bin/env bash
# A seed and restore run must execute on separate fresh CI workers.
set -euo pipefail

phase=${1:?Expected seed or restore}
case "$phase" in seed|restore) ;; *) exit 2 ;; esac
: "${PROBE_EVIDENCE:?Evidence directory outside the consumer}"
if [ "$phase" = restore ]; then
  # A failed-job rerun can reuse a seed from an earlier workflow attempt.
  PROBE_NAMESPACE=$(cat "$PROBE_EVIDENCE/namespace.txt")
fi
: "${PROBE_NAMESPACE:?Use the unique seed namespace}"
: "${RUNNER_TEMP:?}"
: "${TUIST_CACHE_ENDPOINT:?The runner must provide its reachable live Kura endpoint}"
mkdir -p "$PROBE_EVIDENCE"
root="$RUNNER_TEMP/tuist-ex-remote-$phase"
test ! -e "$root"
mkdir -p "$root"
trap 'rm -rf "$root"' EXIT
cd "$root"
mix new consumer --app remote_cache_probe
cd consumer
cat > mix.exs <<'ELIXIR'
defmodule RemoteCacheProbe.MixProject do
  use Mix.Project
  def project do
    [app: :remote_cache_probe, version: "0.1.0", elixir: "~> 1.20",
     deps: [{:tuist_ex, "== 1.1.1", runtime: false}, {:nimble_options, "== 1.2.0"}],
     tuist: [project: "tuist/server", tags: ["mix-cross-worker-cache-verification"],
       cache: [dependencies: [:nimble_options], portable: true, inputs: ["probe-input.txt"],
         path: "../snapshots"]]]
  end
end
ELIXIR
printf '%s\n' "$PROBE_NAMESPACE" > probe-input.txt
if [ "$phase" = restore ]; then
  cmp probe-input.txt "$PROBE_EVIDENCE/namespace.txt"
  cp "$PROBE_EVIDENCE/mix.lock" mix.lock
fi
mix deps.get
if [ "$phase" = seed ]; then
  # Measure a locked checkout, like the restore worker and real CI. Hex writes
  # byte-different .hex metadata during initial resolution versus locked fetches,
  # even when the decoded metadata agrees; the SDK correctly keys source bytes.
  rm -rf deps
  mix deps.get
fi
if [ "$phase" = restore ]; then
  cmp mix.lock "$PROBE_EVIDENCE/mix.lock"
fi
# Load only the SDK subtree before discovering setup; ordinary task discovery
# would otherwise compile the dependency before its cache could be exercised.
mix do deps.compile tuist_ex --include-children + deps.loadpaths --no-compile --no-deps-check + tuist.setup --project tuist/server
test ! -e _build/dev/lib/nimble_options
test ! -e ../snapshots
printf '%s\n' "${RUNNER_NAME:-$(hostname)}" > "$PROBE_EVIDENCE/$phase-worker.txt"
pwd > "$PROBE_EVIDENCE/$phase-checkout.txt"
if [ "$phase" = restore ]; then
  if cmp -s "$PROBE_EVIDENCE/seed-worker.txt" "$PROBE_EVIDENCE/restore-worker.txt"; then
    echo 'Seed and restore must use distinct workers' >&2
    exit 1
  fi
  if cmp -s "$PROBE_EVIDENCE/seed-checkout.txt" "$PROBE_EVIDENCE/restore-checkout.txt"; then
    echo 'Seed and restore must use different checkout roots' >&2
    exit 1
  fi
fi
TUIST_DEBUG=1 mix compile 2>&1 | tee "$PROBE_EVIDENCE/$phase.log"
outcome=miss
if [ "$phase" = restore ]; then outcome=remote_hit; fi
key=$(sed -nE "s/^tuist cache: nimble_options $outcome ([a-f0-9]{64})$/\1/p" "$PROBE_EVIDENCE/$phase.log")
[[ "$key" =~ ^[a-f0-9]{64}$ ]]
if [ "$phase" = seed ]; then
  printf '%s\n' "$key" > "$PROBE_EVIDENCE/key.txt"
  cp probe-input.txt "$PROBE_EVIDENCE/namespace.txt"
  cp mix.lock "$PROBE_EVIDENCE/mix.lock"
  sha256sum _build/dev/lib/nimble_options/ebin/*.beam > "$PROBE_EVIDENCE/beams.sha256"
else
  test "$key" = "$(cat "$PROBE_EVIDENCE/key.txt")"
  if grep -q '^==> nimble_options$' "$PROBE_EVIDENCE/restore.log"; then
    echo 'Restore compiled NimbleOptions instead of reusing the remote artifact' >&2
    exit 1
  fi
  sha256sum -c "$PROBE_EVIDENCE/beams.sha256" | tee "$PROBE_EVIDENCE/restore-hashes.txt"
fi
mix run --no-start --no-compile -e \
  'true = NimbleOptions.validate!([retries: 3], retries: [type: :non_neg_integer]) == [retries: 3]; IO.puts("Library validation: OK")' \
  2>&1 | tee "$PROBE_EVIDENCE/$phase-runtime.txt"
