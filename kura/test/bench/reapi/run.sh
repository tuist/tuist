#!/usr/bin/env bash
# Reproducible Kura REAPI gRPC latency, throughput, and four-axis resource benchmark.
#
# Measures:
#   1. Single-stream TTFB (c=1, conns=1) for ByteStream.Read (identity + ZSTD),
#      GetCapabilities, GetActionResult (OK + NOT_FOUND), FindMissingBlobs (50 digests),
#      and BatchReadBlobs (identity + ZSTD).
#   2. Concurrent throughput & latency (c=16, conns=4) across mixed and per-RPC profiles.
#   3. All four Kura resource budgets from kura/AGENTS.md:
#      - Memory: peak and 12s-settled anonymous RSS, jemalloc allocated/resident, pressure state, sheds
#      - CPU: process CPU milliseconds per 10k requests
#      - Disk: /proc/<pid>/io read/write deltas and data volume size
#      - Egress: payload bytes delivered over gRPC
#
# Usage:
#   ./kura/test/bench/reapi/run.sh [--bin PATH] [--compare BASELINE CANDIDATE]
#                                  [--buildbarn PATH] [--replay-ops 25000]
#                                  [--duration 4s] [--mixed-duration 8s] [--no-auth]
#                                  [--seed-dir DIR --manifest PATH]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KURA_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"

BIN=""
BASELINE_BIN=""
CANDIDATE_BIN=""
BUILDBARN_BIN=""
TTFB_DURATION="${TTFB_DURATION:-3s}"
RPC_DURATION="${RPC_DURATION:-4s}"
MIXED_DURATION="${MIXED_DURATION:-8s}"
REPLAY_OPS="${REPLAY_OPS:-25000}"
SETTLE_SECONDS="${SETTLE_SECONDS:-12}"
CONCURRENCY="${CONCURRENCY:-16}"
CONNS="${CONNS:-4}"
BLOBS="${BLOBS:-2000}"
ACTIONS="${ACTIONS:-400}"
OUTPUTS_PER_ACTION="${OUTPUTS_PER_ACTION:-10}"
USE_AUTH="true"
EXTERNAL_SEED_DIR=""
EXTERNAL_MANIFEST=""
HTTP_PORT="${BENCH_HTTP_PORT:-18088}"
GRPC_PORT="${BENCH_GRPC_PORT:-18089}"
INTERNAL_PORT="${BENCH_INTERNAL_PORT:-14000}"
AUTH_PORT="${BENCH_AUTH_PORT:-18090}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bin)
      BIN="$2"; shift 2 ;;
    --compare)
      BASELINE_BIN="$2"; CANDIDATE_BIN="$3"; shift 3 ;;
    --buildbarn)
      BUILDBARN_BIN="$2"; shift 2 ;;
    --replay-ops)
      REPLAY_OPS="$2"; shift 2 ;;
    --duration)
      RPC_DURATION="$2"; shift 2 ;;
    --mixed-duration)
      MIXED_DURATION="$2"; shift 2 ;;
    --ttfb-duration)
      TTFB_DURATION="$2"; shift 2 ;;
    --settle-seconds)
      SETTLE_SECONDS="$2"; shift 2 ;;
    --blobs)
      BLOBS="$2"; shift 2 ;;
    --actions)
      ACTIONS="$2"; shift 2 ;;
    --no-auth)
      USE_AUTH="false"; shift ;;
    --seed-dir)
      EXTERNAL_SEED_DIR="$2"; shift 2 ;;
    --manifest)
      EXTERNAL_MANIFEST="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,23p' "$0"; exit 0 ;;
    *)
      echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kura-reapi-bench.XXXXXX")"
AUTH_PID=""
KURA_PID=""
KURA_PROC_PID=""
TEMP_CGROUP=""
CGROUP_MEMORY_MAX_BYTES="${CGROUP_MEMORY_MAX_BYTES:-8589934592}"

cleanup() {
  if [[ -n "$KURA_PROC_PID" ]]; then
    kill "$KURA_PROC_PID" 2>/dev/null || true
  fi
  if [[ -n "$KURA_PID" ]]; then
    kill "$KURA_PID" 2>/dev/null || true
    wait "$KURA_PID" 2>/dev/null || true
  fi
  if [[ -n "$AUTH_PID" ]]; then
    kill "$AUTH_PID" 2>/dev/null || true
    wait "$AUTH_PID" 2>/dev/null || true
  fi
  if [[ -n "$TEMP_CGROUP" ]]; then
    sudo -n rmdir "$TEMP_CGROUP" 2>/dev/null || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT

# On Linux outside a memory-bounded container, Kura requires a readable
# /sys/fs/cgroup/memory.max. Create a disposable cgroup v2 leaf if needed.
USE_TEMP_CGROUP="false"
if [[ "$(uname -s)" == "Linux" ]]; then
  if [[ ! -r /sys/fs/cgroup/memory.max ]] || [[ "$(cat /sys/fs/cgroup/memory.max 2>/dev/null || true)" == "max" ]]; then
    if command -v unshare >/dev/null 2>&1 && command -v setpriv >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      TEMP_CGROUP="/sys/fs/cgroup/kura-bench-$$"
      sudo -n mkdir -p "$TEMP_CGROUP"
      echo "$CGROUP_MEMORY_MAX_BYTES" | sudo -n tee "$TEMP_CGROUP/memory.max" >/dev/null
      USE_TEMP_CGROUP="true"
    fi
  fi
fi

# Build Go REAPI client
CLIENT_BIN="$WORK_DIR/kura-reapi-bench"
echo "Building REAPI benchmark client..."
(cd "$SCRIPT_DIR/client" && GOWORK=off go build -o "$CLIENT_BIN" .)

# Build Kura binary if neither --bin nor --compare was given
if [[ -z "$BIN" && -z "$BASELINE_BIN" ]]; then
  echo "Building kura (release)..."
  (cd "$KURA_DIR" && mise exec -- cargo build --release --bin kura)
  BIN="$KURA_DIR/target/release/kura"
fi

# Start auth mock if auth is enabled
if [[ "$USE_AUTH" == "true" ]]; then
  "$CLIENT_BIN" -auth-mock "127.0.0.1:$AUTH_PORT" &
  AUTH_PID=$!
  for _ in $(seq 1 50); do
    if curl -fsS "http://127.0.0.1:$AUTH_PORT/api/auth/introspect" >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
fi

start_kura() {
  local bin="$1"
  local data_dir="$2"
  local log_file="$3"
  mkdir -p "$data_dir/tmp"

  local env_args=(
    "KURA_TENANT_ID=bench"
    "KURA_NODE_ID=bench-node-1"
    "KURA_NODE_URL=http://127.0.0.1:$INTERNAL_PORT"
    "KURA_REGION=us-east-1"
    "KURA_DATA_DIR=$data_dir"
    "KURA_TMP_DIR=$data_dir/tmp"
    "KURA_PORT=$HTTP_PORT"
    "KURA_GATEWAY_GRPC_PORT=$GRPC_PORT"
    "KURA_INTERNAL_PORT=$INTERNAL_PORT"
    "KURA_OTEL_SERVICE_NAME=kura-bench"
    "KURA_OTEL_DEPLOYMENT_ENVIRONMENT=bench"
    "KURA_CAS_CAPACITY_BYTES=4294967296"
    "RUST_LOG=warn"
  )
  if [[ "$USE_AUTH" == "true" ]]; then
    env_args+=("KURA_AUTHORIZATION_URL=http://127.0.0.1:$AUTH_PORT")
  else
    env_args+=("KURA_AUTH_ENABLED=false")
  fi

  local pidfile="$WORK_DIR/kura.pid"
  rm -f "$pidfile"

  if [[ "$USE_TEMP_CGROUP" == "true" ]]; then
    local uid gid
    uid="$(id -u)"
    gid="$(id -g)"
    sudo -n env "${env_args[@]}" bash -c '
      cg="$1"; uid="$2"; gid="$3"; pidfile="$4"; bin="$5"
      echo $$ > "$cg/cgroup.procs"
      exec unshare -m bash -c "
        mount --bind \"\$1\" /sys/fs/cgroup
        echo \$\$ > \"\$4\"
        exec setpriv --reuid=\"\$2\" --regid=\"\$3\" --init-groups \"\$5\"
      " -- "$cg" "$uid" "$gid" "$pidfile" "$bin"
    ' -- "$TEMP_CGROUP" "$uid" "$gid" "$pidfile" "$bin" >"$log_file" 2>&1 &
  else
    env "${env_args[@]}" bash -c 'echo $$ > "$1"; exec "$2"' -- "$pidfile" "$bin" >"$log_file" 2>&1 &
  fi
  KURA_PID=$!

  for _ in $(seq 1 150); do
    if curl -fsS "http://127.0.0.1:$HTTP_PORT/ready" >/dev/null 2>&1; then
      KURA_PROC_PID="$(cat "$pidfile" 2>/dev/null || echo "$KURA_PID")"
      return 0
    fi
    if ! kill -0 "$KURA_PID" 2>/dev/null; then
      echo "Kura exited prematurely; log:" >&2
      cat "$log_file" >&2
      exit 1
    fi
    sleep 0.1
  done
  echo "Timed out waiting for Kura /ready; log:" >&2
  cat "$log_file" >&2
  exit 1
}

stop_kura() {
  if [[ -n "$KURA_PROC_PID" ]]; then
    kill "$KURA_PROC_PID" 2>/dev/null || true
  fi
  if [[ -n "$KURA_PID" ]]; then
    kill "$KURA_PID" 2>/dev/null || true
    wait "$KURA_PID" 2>/dev/null || true
  fi
  KURA_PID=""
  KURA_PROC_PID=""
}

proc_cpu_ms() {
  local pid="$1"
  if [[ -r "/proc/$pid/stat" ]]; then
    local hz ticks
    hz="$(getconf CLK_TCK)"
    ticks="$(awk '{print $14 + $15}' "/proc/$pid/stat")"
    awk -v t="$ticks" -v hz="$hz" 'BEGIN { printf "%.0f", (t * 1000.0) / hz }'
  else
    echo 0
  fi
}

proc_anon_rss_mb() {
  local pid="$1"
  if [[ -r "/proc/$pid/status" ]]; then
    awk '/^RssAnon:/ { printf "%.1f", $2 / 1024.0; found=1 } END { if (!found) print "0.0" }' "/proc/$pid/status"
  else
    echo "0.0"
  fi
}

proc_io_kb() {
  local pid="$1"
  local field="$2"
  if [[ -r "/proc/$pid/io" ]]; then
    awk -v f="${field}:" '$1 == f { printf "%.0f", $2 / 1024.0; found=1 } END { if (!found) print "0" }' "/proc/$pid/io"
  else
    echo 0
  fi
}

scrape_metric() {
  local name="$1"
  curl -fsS "http://127.0.0.1:$HTTP_PORT/metrics" 2>/dev/null \
    | awk -v m="$name" '$1 == m || index($1, m"{") == 1 { sum += $NF } END { printf "%.0f", sum + 0 }'
}

# Seed once so comparisons run against byte-identical on-disk corpora
SEED_DIR="$WORK_DIR/seed-data"
MANIFEST="$WORK_DIR/manifest.json"
if [[ -n "$EXTERNAL_SEED_DIR" ]]; then
  SEED_DIR="$EXTERNAL_SEED_DIR"
  MANIFEST="$EXTERNAL_MANIFEST"
else
  SEED_BIN="${BASELINE_BIN:-$BIN}"
  echo "Seeding corpus ($BLOBS blobs, $ACTIONS actions x $OUTPUTS_PER_ACTION outputs)..."
  start_kura "$SEED_BIN" "$SEED_DIR" "$WORK_DIR/seed.log"
  "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth="$USE_AUTH" \
    -blobs "$BLOBS" -actions "$ACTIONS" -outputs-per-action "$OUTPUTS_PER_ACTION" \
    -manifest "$MANIFEST" -seed-only
  stop_kura
fi

run_suite() {
  local label="$1"
  local bin="$2"
  local run_data="$WORK_DIR/run-$label"
  rm -rf "$run_data"
  cp -a "$SEED_DIR" "$run_data"

  echo ""
  echo "========================================================================"
  echo "BENCHMARK: $label ($bin)"
  echo "========================================================================"
  start_kura "$bin" "$run_data" "$WORK_DIR/kura-$label.log"

  echo "--- Single-stream TTFB (c=1, conns=1, ${TTFB_DURATION} each, auth=${USE_AUTH}) ---"
  for m in cap gar gar-miss fmb read read-zstd batch-id batch-zstd; do
    "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth="$USE_AUTH" -skip-seed \
      -manifest "$MANIFEST" -mode "$m" -c 1 -conns 1 -d "$TTFB_DURATION" \
      | awk 'NR>=3'
  done

  echo ""
  echo "--- Fixed-work Bazel REAPI replay (${REPLAY_OPS} ops, c=${CONCURRENCY}, conns=${CONNS}, auth=${USE_AUTH}) ---"
  local rcpu0 rcpu1 rout
  rcpu0="$(proc_cpu_ms "$KURA_PROC_PID")"
  rout="$("$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth="$USE_AUTH" -skip-seed \
    -manifest "$MANIFEST" -mode replay -ops "$REPLAY_OPS" -c "$CONCURRENCY" -conns "$CONNS")"
  rcpu1="$(proc_cpu_ms "$KURA_PROC_PID")"
  echo "[replay] $(echo "$rout" | sed -n '1p') cpu_ms=$((rcpu1 - rcpu0))"
  echo "$rout" | awk 'NR>=2'

  echo ""
  echo "--- Sustained mixed load (c=${CONCURRENCY}, conns=${CONNS}, ${MIXED_DURATION}, auth=${USE_AUTH}) ---"
  local cpu0 io_r0 io_w0
  cpu0="$(proc_cpu_ms "$KURA_PROC_PID")"
  io_r0="$(proc_io_kb "$KURA_PROC_PID" read_bytes)"
  io_w0="$(proc_io_kb "$KURA_PROC_PID" write_bytes)"

  # Background 1Hz peak memory/pressure sampler during mixed load
  local sample_file="$WORK_DIR/samples-$label.txt"
  : >"$sample_file"
  (
    while kill -0 "$KURA_PROC_PID" 2>/dev/null; do
      local anon jalloc jres pstate sheds
      anon="$(proc_anon_rss_mb "$KURA_PROC_PID")"
      jalloc="$(awk -v b="$(scrape_metric kura_jemalloc_allocated_bytes)" 'BEGIN { printf "%.1f", b/1048576.0 }')"
      jres="$(awk -v b="$(scrape_metric kura_jemalloc_resident_bytes)" 'BEGIN { printf "%.1f", b/1048576.0 }')"
      pstate="$(scrape_metric kura_memory_pressure_state)"
      sheds="$(scrape_metric kura_capacity_sheds_total_total)"
      echo "$anon $jalloc $jres $pstate $sheds" >>"$sample_file"
      sleep 1
    done
  ) &
  local sampler_pid=$!

  "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth="$USE_AUTH" -skip-seed \
    -manifest "$MANIFEST" -mode mixed -c "$CONCURRENCY" -conns "$CONNS" -d "$MIXED_DURATION"

  kill "$sampler_pid" 2>/dev/null || true
  wait "$sampler_pid" 2>/dev/null || true

  local cpu1 io_r1 io_w1 disk_mb
  cpu1="$(proc_cpu_ms "$KURA_PROC_PID")"
  io_r1="$(proc_io_kb "$KURA_PROC_PID" read_bytes)"
  io_w1="$(proc_io_kb "$KURA_PROC_PID" write_bytes)"
  disk_mb="$(du -sm "$run_data" | awk '{print $1}')"

  awk -v cpu="$((cpu1 - cpu0))" -v rkb="$((io_r1 - io_r0))" -v wkb="$((io_w1 - io_w0))" -v disk="$disk_mb" '
    {
      if ($1 > peak_anon) peak_anon = $1
      if ($2 > peak_jalloc) peak_jalloc = $2
      if ($3 > peak_jres) peak_jres = $3
      if ($4 > max_pressure) max_pressure = $4
      sheds = $5
    }
    END {
      printf "resources_mixed: cpu_ms=%d disk_read_kb=%d disk_write_kb=%d data_dir_mb=%d peak_anon_rss_mb=%.1f peak_jemalloc_alloc_mb=%.1f peak_jemalloc_res_mb=%.1f max_pressure_tier=%d capacity_sheds=%d\n",
        cpu, rkb, wkb, disk, peak_anon+0, peak_jalloc+0, peak_jres+0, max_pressure+0, sheds+0
    }
  ' "$sample_file"

  echo ""
  echo "--- Per-RPC sustained throughput (c=${CONCURRENCY}, conns=${CONNS}, ${RPC_DURATION} each) ---"
  for m in gar gar-miss fmb read read-zstd batch-id batch-zstd cap; do
    local c0 c1 out
    c0="$(proc_cpu_ms "$KURA_PROC_PID")"
    out="$("$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth="$USE_AUTH" -skip-seed \
      -manifest "$MANIFEST" -mode "$m" -c "$CONCURRENCY" -conns "$CONNS" -d "$RPC_DURATION")"
    c1="$(proc_cpu_ms "$KURA_PROC_PID")"
    local total_reqs cpu_delta cpu_per_10k
    total_reqs="$(echo "$out" | awk 'NR==1 { split($1, a, "="); print a[2] }')"
    cpu_delta="$((c1 - c0))"
    cpu_per_10k="$(awk -v c="$cpu_delta" -v n="$total_reqs" 'BEGIN { if (n>0) printf "%.1f", (c*10000.0)/n; else print "0.0" }')"
    echo "[$m] $(echo "$out" | sed -n '1p') cpu_ms=${cpu_delta} cpu_ms_per_10k=${cpu_per_10k}"
    echo "$out" | awk 'NR>=3'
  done

  echo ""
  echo "--- Settled idle memory (${SETTLE_SECONDS}s after load) ---"
  sleep "$SETTLE_SECONDS"
  local s_anon s_jalloc s_jres
  s_anon="$(proc_anon_rss_mb "$KURA_PROC_PID")"
  s_jalloc="$(awk -v b="$(scrape_metric kura_jemalloc_allocated_bytes)" 'BEGIN { printf "%.1f", b/1048576.0 }')"
  s_jres="$(awk -v b="$(scrape_metric kura_jemalloc_resident_bytes)" 'BEGIN { printf "%.1f", b/1048576.0 }')"
  echo "settled_${SETTLE_SECONDS}s: anon_rss_mb=${s_anon} jemalloc_alloc_mb=${s_jalloc} jemalloc_res_mb=${s_jres}"

  stop_kura
}

run_buildbarn_suite() {
  local bb_bin="$1"
  local bb_dir="$WORK_DIR/run-buildbarn"
  mkdir -p "$bb_dir"/{cs,cms,ac}/persistent_state
  local bb_cfg="$bb_dir/storage.json"
  local bb_log="$WORK_DIR/buildbarn.log"

  cat >"$bb_cfg" <<EOF
{
  "grpcServers": [{
    "listenAddresses": ["127.0.0.1:${GRPC_PORT}"],
    "authenticationPolicy": { "allow": {} }
  }],
  "maximumMessageSizeBytes": 33554432,
  "supportedCompressors": ["ZSTD"],
  "contentAddressableStorageServer": {
    "contentAddressableStorage": {
      "chunkStorage": {
        "existenceCaching": {
          "backend": {
            "local": {
              "keyLocationMap": {
                "onBlockDevice": {
                  "file": {
                    "path": "${bb_dir}/cs/key_location_map",
                    "sizeBytes": 16777216
                  }
                },
                "maximumGetAttempts": 16,
                "maximumPutAttempts": 64
              },
              "oldBlocks": 8,
              "currentBlocks": 24,
              "newBlocks": 3,
              "blocksOnBlockDevice": {
                "source": {
                  "file": {
                    "path": "${bb_dir}/cs/blocks",
                    "sizeBytes": 536870912
                  }
                },
                "spareBlocks": 3
              },
              "persistent": {
                "stateDirectoryPath": "${bb_dir}/cs/persistent_state",
                "minimumEpochInterval": "300s"
              },
              "chunkingParameters": {
                "minChunkSizeBytes": 262144,
                "horizonSizeBytes": 2097152
              }
            }
          },
          "existenceCache": {
            "cacheSize": 1000000,
            "cacheDuration": "60s",
            "cacheReplacementPolicy": "LEAST_RECENTLY_USED"
          }
        }
      },
      "chunkMappingStorage": {
        "local": {
          "keyLocationMap": {
            "onBlockDevice": {
              "file": {
                "path": "${bb_dir}/cms/key_location_map",
                "sizeBytes": 1048576
              }
            },
            "maximumGetAttempts": 16,
            "maximumPutAttempts": 64
          },
          "oldBlocks": 8,
          "currentBlocks": 24,
          "newBlocks": 1,
          "blocksOnBlockDevice": {
            "source": {
              "file": {
                "path": "${bb_dir}/cms/blocks",
                "sizeBytes": 20971520
              }
            },
            "spareBlocks": 3
          },
          "persistent": {
            "stateDirectoryPath": "${bb_dir}/cms/persistent_state",
            "minimumEpochInterval": "300s"
          }
        }
      }
    },
    "getAuthorizer": { "allow": {} },
    "putAuthorizer": { "allow": {} },
    "findMissingAuthorizer": { "allow": {} },
    "maximumChunkCount": 100000
  },
  "actionCache": {
    "backend": {
      "completenessChecking": {
        "backend": {
          "local": {
            "keyLocationMap": {
              "onBlockDevice": {
                "file": {
                  "path": "${bb_dir}/ac/key_location_map",
                  "sizeBytes": 1048576
                }
              },
              "maximumGetAttempts": 16,
              "maximumPutAttempts": 64
            },
            "oldBlocks": 8,
            "currentBlocks": 24,
            "newBlocks": 1,
            "blocksOnBlockDevice": {
              "source": {
                "file": {
                  "path": "${bb_dir}/ac/blocks",
                  "sizeBytes": 20971520
                }
              },
              "spareBlocks": 3
            },
            "persistent": {
              "stateDirectoryPath": "${bb_dir}/ac/persistent_state",
              "minimumEpochInterval": "300s"
            }
          }
        },
        "maximumTotalTreeSizeBytes": 67108864
      }
    },
    "getAuthorizer": { "allow": {} },
    "putAuthorizer": { "allow": {} }
  }
}
EOF

  echo ""
  echo "========================================================================"
  echo "BENCHMARK: buildbarn ($bb_bin)"
  echo "========================================================================"
  "$bb_bin" "$bb_cfg" >"$bb_log" 2>&1 &
  KURA_PID=$!
  KURA_PROC_PID=$KURA_PID

  for _ in $(seq 1 100); do
    if (exec 3<>"/dev/tcp/127.0.0.1/$GRPC_PORT") 2>/dev/null; then
      exec 3>&-
      break
    fi
    if ! kill -0 "$KURA_PID" 2>/dev/null; then
      echo "Buildbarn exited prematurely; log:" >&2
      cat "$bb_log" >&2
      exit 1
    fi
    sleep 0.1
  done

  echo "Seeding Buildbarn with identical corpus ($BLOBS blobs, $ACTIONS actions x $OUTPUTS_PER_ACTION outputs)..."
  local bb_manifest="$WORK_DIR/bb-manifest.json"
  "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth=false \
    -blobs "$BLOBS" -actions "$ACTIONS" -outputs-per-action "$OUTPUTS_PER_ACTION" \
    -manifest "$bb_manifest" -seed-only

  echo "--- Single-stream TTFB (c=1, conns=1, ${TTFB_DURATION} each, auth=false) ---"
  for m in cap gar gar-miss fmb read read-zstd batch-id batch-zstd; do
    "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth=false -skip-seed \
      -manifest "$bb_manifest" -mode "$m" -c 1 -conns 1 -d "$TTFB_DURATION" \
      | awk 'NR>=3'
  done

  echo ""
  echo "--- Fixed-work Bazel REAPI replay (${REPLAY_OPS} ops, c=${CONCURRENCY}, conns=${CONNS}, auth=false) ---"
  local rcpu0 rcpu1 rout
  rcpu0="$(proc_cpu_ms "$KURA_PROC_PID")"
  rout="$("$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth=false -skip-seed \
    -manifest "$bb_manifest" -mode replay -ops "$REPLAY_OPS" -c "$CONCURRENCY" -conns "$CONNS")"
  rcpu1="$(proc_cpu_ms "$KURA_PROC_PID")"
  echo "[replay] $(echo "$rout" | sed -n '1p') cpu_ms=$((rcpu1 - rcpu0))"
  echo "$rout" | awk 'NR>=2'

  echo ""
  echo "--- Sustained mixed load (c=${CONCURRENCY}, conns=${CONNS}, ${MIXED_DURATION}, auth=false) ---"
  local cpu0 io_r0 io_w0
  cpu0="$(proc_cpu_ms "$KURA_PROC_PID")"
  io_r0="$(proc_io_kb "$KURA_PROC_PID" read_bytes)"
  io_w0="$(proc_io_kb "$KURA_PROC_PID" write_bytes)"
  "$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth=false -skip-seed \
    -manifest "$bb_manifest" -mode mixed -c "$CONCURRENCY" -conns "$CONNS" -d "$MIXED_DURATION"
  local cpu1 io_r1 io_w1 peak_anon
  cpu1="$(proc_cpu_ms "$KURA_PROC_PID")"
  io_r1="$(proc_io_kb "$KURA_PROC_PID" read_bytes)"
  io_w1="$(proc_io_kb "$KURA_PROC_PID" write_bytes)"
  peak_anon="$(proc_anon_rss_mb "$KURA_PROC_PID")"
  echo "resources_mixed: cpu_ms=$((cpu1 - cpu0)) disk_read_kb=$((io_r1 - io_r0)) disk_write_kb=$((io_w1 - io_w0)) anon_rss_mb=${peak_anon}"

  echo ""
  echo "--- Per-RPC sustained throughput (c=${CONCURRENCY}, conns=${CONNS}, ${RPC_DURATION} each) ---"
  for m in gar gar-miss fmb read read-zstd batch-id batch-zstd cap; do
    local c0 c1 out
    c0="$(proc_cpu_ms "$KURA_PROC_PID")"
    out="$("$CLIENT_BIN" -addr "127.0.0.1:$GRPC_PORT" -auth=false -skip-seed \
      -manifest "$bb_manifest" -mode "$m" -c "$CONCURRENCY" -conns "$CONNS" -d "$RPC_DURATION")"
    c1="$(proc_cpu_ms "$KURA_PROC_PID")"
    local total_reqs cpu_delta cpu_per_10k
    total_reqs="$(echo "$out" | awk 'NR==1 { split($1, a, "="); print a[2] }')"
    cpu_delta="$((c1 - c0))"
    cpu_per_10k="$(awk -v c="$cpu_delta" -v n="$total_reqs" 'BEGIN { if (n>0) printf "%.1f", (c*10000.0)/n; else print "0.0" }')"
    echo "[$m] $(echo "$out" | sed -n '1p') cpu_ms=${cpu_delta} cpu_ms_per_10k=${cpu_per_10k}"
    echo "$out" | awk 'NR>=3'
  done

  stop_kura
}

if [[ -n "$BASELINE_BIN" ]]; then
  run_suite "baseline" "$BASELINE_BIN"
  run_suite "candidate" "$CANDIDATE_BIN"
else
  run_suite "kura" "$BIN"
fi

if [[ -n "$BUILDBARN_BIN" ]]; then
  run_buildbarn_suite "$BUILDBARN_BIN"
fi
