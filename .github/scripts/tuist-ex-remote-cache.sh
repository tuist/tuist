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
# Record hashes, not values, of the public SDK's modeled inputs. This keeps a
# cross-worker miss diagnosable without logging environment or configuration.
cat > "$root/key-diagnostics.exs" <<'ELIXIR'
Mix.Task.run("deps.loadpaths", ["--no-compile", "--no-deps-check"])
Code.ensure_loaded!(TuistEx.Cache.Key)
flatten = fn walk, path, value ->
  own = [{path, TuistEx.Cache.Key.digest(value)}]
  children = cond do
    is_map(value) -> Enum.map(value, fn {k, v} -> {inspect(k), v} end)
    is_tuple(value) -> value |> Tuple.to_list() |> Enum.with_index() |> Enum.map(fn {v, i} -> {to_string(i), v} end)
    is_list(value) -> value |> Enum.with_index() |> Enum.map(fn {v, i} -> {to_string(i), v} end)
    true -> []
  end
  own ++ Enum.flat_map(children, fn {k, v} -> walk.(walk, path <> "/" <> k, v) end)
end
destination = Path.join(System.fetch_env!("PROBE_EVIDENCE"), hd(System.argv()) <> "-inputs.txt")
tracer = spawn(fn ->
  loop = fn loop ->
    receive do
      {:trace, _, :call, {TuistEx.Cache.Key, :build, [inputs]}} when tuple_size(inputs) == 7 and elem(inputs, 1) == :nimble_options ->
        lines = flatten.(flatten, "inputs", inputs) |> Enum.sort() |> Enum.map(fn {p, h} -> p <> " " <> h <> "\n" end)
        File.write!(destination, lines)
        loop.(loop)
      {:flush, caller} -> send(caller, :flushed)
      _ -> loop.(loop)
    end
  end
  loop.(loop)
end)
:erlang.trace_pattern({TuistEx.Cache.Key, :build, 1}, true, [:local])
:erlang.trace(:all, true, [:call, {:tracer, tracer}])
# mix run's --no-compile initialization has already visited these tasks.
Mix.Task.reenable("compile")
Mix.Task.reenable("tuist.compile")
Mix.Task.run("compile", [])
:erlang.trace(:all, false, [:call])
reference = :erlang.trace_delivered(:all)
receive do {:trace_delivered, :all, ^reference} -> :ok end
send(tracer, {:flush, self()})
receive do :flushed -> :ok end
ELIXIR
TUIST_DEBUG=1 mix run --no-compile --no-deps-check --no-start "$root/key-diagnostics.exs" "$phase" 2>&1 | tee "$PROBE_EVIDENCE/$phase.log"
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
