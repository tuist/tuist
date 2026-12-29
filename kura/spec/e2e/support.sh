# shellcheck shell=bash

PROJECT_ROOT="${KURA_PROJECT_ROOT:?missing KURA_PROJECT_ROOT}"

# Detach stdin (`docker compose exec` attaches the caller's stdin by default, unlike
# raw `docker exec`). Under shellspec the inherited stdin is wired into the
# executor->reporter pipeline, so an attached `compose exec` corrupts the descriptor
# the reporter reads from and crashes it ([reporter: 1]) even when examples pass.
# No `dc` subcommand we use reads stdin, so redirecting from /dev/null is safe.
#
# `--env-file` supplies compose interpolation values and COMPOSE_PROJECT_NAME from a
# per-suite file (populated via `suite_env`) instead of exported variables, so each
# suite stays scoped and never leaks settings into the shell process that shellspec
# shares across spec files.
dc() {
  docker compose --env-file "${COMPOSE_ENV_FILE}" "${COMPOSE_FILES[@]}" "$@" </dev/null
}

dc_container_id() {
  dc ps -q "$1"
}

compose_up() {
  if [ "${KURA_E2E_SKIP_BUILD:-0}" = "1" ]; then
    dc up -d "$@" >/dev/null 2>&1
  else
    dc up --build -d "$@" >/dev/null 2>&1
  fi
}

setup_suite_tmpdir() {
  SUITE_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kura-e2e.XXXXXX")"
  COMPOSE_ENV_FILE="${SUITE_TMP_DIR}/compose.env"
  : >"${COMPOSE_ENV_FILE}"
}

# Set NAME=VALUE as a non-exported shell variable for in-shell use and record it in
# the per-suite env file that `dc` feeds to `docker compose --env-file`. This replaces
# the previous `export`/`unset` pattern: values reach both docker compose and the spec
# body without leaking into the process environment shellspec shares across spec files,
# so suites no longer have to unset state to avoid bleeding into one another.
suite_env() {
  printf -v "$1" '%s' "$2"
  printf '%s=%s\n' "$1" "$2" >>"${COMPOSE_ENV_FILE}"
}

# Request ephemeral host ports for the given compose variables by recording each as 0
# in the suite env file. docker compose then publishes those container ports on a free
# host port chosen by the kernel, so parallel suites (`shellspec -j N`) can never clash
# on `port is already allocated`. Read the actual ports back after startup with
# resolve_http_node / resolve_host_port.
ephemeral_ports() {
  local name
  for name in "$@"; do
    suite_env "$name" 0
  done
}

# Print the host port docker compose published for SERVICE's CONTAINER_PORT.
# `docker compose port` prints e.g. "0.0.0.0:49153"; emit just the port number.
resolve_host_port() {
  dc port "$1" "$2" | head -n1 | sed 's/.*://'
}

# Resolve SERVICE's published client port (CONTAINER_PORT, default 4000 — kura's
# single co-hosted HTTP + h2c gRPC listener, so both cache and REAPI traffic ride
# one endpoint) into the shell vars <PREFIX>_PORT and
# <PREFIX>_URL, e.g. `resolve_http_node KURA_US kura-us` sets KURA_US_PORT and
# KURA_US_URL=http://localhost:<port>. Pass an explicit CONTAINER_PORT (e.g. 4000)
# to reach a dedicated listener instead. Call it after every `dc up`, `dc
# restart`, or `dc stop`+`dc up` of the service: an ephemeral host port is
# re-allocated on each container start (recreate AND plain restart change it).
resolve_http_node() {
  local prefix="$1" service="$2" container_port="${3:-4000}" port
  port="$(resolve_host_port "$service" "$container_port")"
  if [ -z "$port" ]; then
    report_stopped_service "$service"
  fi
  printf -v "${prefix}_PORT" '%s' "$port"
  printf -v "${prefix}_URL" 'http://localhost:%s' "$port"
}

# Print why SERVICE's container is not running to stderr, which shellspec
# attaches to the failing example.
report_stopped_service() {
  local service="$1" container
  container="$(dc ps -aq "$service" | head -n1)"
  if [ -z "$container" ]; then
    printf '%s has no container\n' "$service" >&2
    return 0
  fi
  docker inspect --format \
    "${service}: status={{.State.Status}} exit_code={{.State.ExitCode}} oom_killed={{.State.OOMKilled}} error={{.State.Error}}" \
    "$container" >&2
  dc logs --no-color --tail 40 "$service" >&2
}

compose_teardown() {
  if [ -n "${SUITE_TMP_DIR:-}" ] && [ -d "${SUITE_TMP_DIR}" ]; then
    dc logs --no-color >"${SUITE_TMP_DIR}/compose.log" 2>&1 || true
  fi
  dc down -v --remove-orphans >/dev/null 2>&1 || true
  if [ -n "${SUITE_TMP_DIR:-}" ] && [ -d "${SUITE_TMP_DIR}" ]; then
    rm -rf "${SUITE_TMP_DIR}"
  fi
}

capture_into() {
  local __var="$1"
  shift
  local __output
  __output="$("$@" 2>&1)"
  local __status=$?
  printf -v "$__var" '%s' "$__output"
  return "$__status"
}

status_only() {
  curl -sS -o /dev/null -w "%{http_code}" "$@"
}

container_status() {
  docker inspect --format '{{.State.Status}}' "$(dc_container_id "$1")"
}

container_restart_count() {
  docker inspect --format '{{.RestartCount}}' "$(dc_container_id "$1")"
}

container_oom_killed() {
  docker inspect --format '{{.State.OOMKilled}}' "$(dc_container_id "$1")"
}

container_memory_event() {
  dc exec -T "$1" awk -v event="$2" '$1 == event { print $2 }' /sys/fs/cgroup/memory.events
}

run_parallel_http_gets() {
  local url="$1"
  local workers="$2"
  local iterations="$3"
  local failures=0
  local pids=()

  for worker in $(seq 1 "$workers"); do
    (
      for _ in $(seq 1 "$iterations"); do
        curl -fsS --max-time 20 -o /dev/null "$url" || exit 1
      done
    ) &
    pids+=("$!")
  done

  for pid in "${pids[@]}"; do
    if ! wait "$pid"; then
      failures=1
    fi
  done

  return "$failures"
}

run_parallel_http_posts() {
  local url="$1"
  local path="$2"
  local workers="$3"
  local iterations="$4"
  local failures=0
  local status
  local pids=()

  for worker in $(seq 1 "$workers"); do
    (
      for _ in $(seq 1 "$iterations"); do
        status="$(status_only -X POST \
          "$url" \
          -H "content-type: application/octet-stream" \
          --data-binary "@$path")"
        [ "$status" = 204 ] || exit 1
      done
    ) &
    pids+=("$!")
  done

  for pid in "${pids[@]}"; do
    if ! wait "$pid"; then
      failures=1
    fi
  done

  return "$failures"
}

wait_for_http() {
  local url="$1"
  local attempts="${2:-90}"
  local sleep_seconds="${3:-2}"

  for _ in $(seq 1 "$attempts"); do
    if curl -fsS "$url" >/dev/null 2>&1; then
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for %s\n' "$url" >&2
  return 1
}

# `/up` alone only proves the process is alive: the bootstrap listener answers it
# with 200 throughout store recovery while every cache route is short-circuited
# with a plain-text 503 that never reaches the serving router or its metrics
# middleware, so traffic driven at that point is neither served nor counted.
# Gate on `/ready` before seeding or measuring a node. Joining nodes observed
# mid-backfill are deliberately excluded: their readiness latches on ring
# fullness, so those waits stay on `/up`.
wait_for_node_ready() {
  wait_for_http "$1/up" 60 1 || return 1
  wait_for_status "$1/ready" 200 90 1 >/dev/null || return 1
}

wait_for_status() {
  local url="$1"
  local expected_status="$2"
  local attempts="${3:-45}"
  local sleep_seconds="${4:-2}"
  local actual_status

  for _ in $(seq 1 "$attempts"); do
    actual_status="$(status_only "$url" 2>/dev/null || true)"
    if [ "$actual_status" = "$expected_status" ]; then
      printf '%s' "$actual_status"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for %s to return %s (last status %s)\n' "$url" "$expected_status" "${actual_status:-unknown}" >&2
  return 1
}

# Like wait_for_status but forwards trailing arguments to status_only (and thus
# curl), so callers can attach an auth header or method. The extension suite needs
# this: every cache request must carry a Bearer token, so the bare wait_for_status
# (which only sends an unauthenticated GET) can never reach a 2xx there.
wait_for_status_with() {
  local url="$1"
  local expected_status="$2"
  shift 2
  local attempts=45
  local sleep_seconds=2
  local actual_status

  for _ in $(seq 1 "$attempts"); do
    actual_status="$(status_only "$url" "$@" 2>/dev/null || true)"
    if [ "$actual_status" = "$expected_status" ]; then
      printf '%s' "$actual_status"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for %s to return %s (last status %s)\n' "$url" "$expected_status" "${actual_status:-unknown}" >&2
  return 1
}

wait_for_head_status() {
  local url="$1"
  local expected_status="$2"
  local attempts="${3:-45}"
  local sleep_seconds="${4:-2}"
  local actual_status

  for _ in $(seq 1 "$attempts"); do
    actual_status="$(status_only -I "$url" 2>/dev/null || true)"
    if [ "$actual_status" = "$expected_status" ]; then
      printf '%s' "$actual_status"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for HEAD %s to return %s (last status %s)\n' "$url" "$expected_status" "${actual_status:-unknown}" >&2
  return 1
}

wait_for_contains() {
  local url="$1"
  local needle="$2"
  local attempts="${3:-45}"
  local sleep_seconds="${4:-2}"
  local body

  for _ in $(seq 1 "$attempts"); do
    body="$(curl -fsS "$url" 2>/dev/null || true)"
    if [[ "$body" == *"$needle"* ]]; then
      printf '%s' "$body"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for [%s] in %s\n' "$needle" "$url" >&2
  return 1
}

wait_for_all_contains() {
  local url="$1"
  shift
  local attempts=45
  local sleep_seconds=2
  local body
  local needle
  local matched

  for _ in $(seq 1 "$attempts"); do
    body="$(curl -fsS "$url" 2>/dev/null || true)"
    matched=1
    for needle in "$@"; do
      if [[ "$body" != *"$needle"* ]]; then
        matched=0
        break
      fi
    done
    if [ -n "$body" ] && [ "$matched" -eq 1 ]; then
      printf '%s' "$body"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for [%s] in %s\n' "$*" "$url" >&2
  return 1
}

# Sum the samples of one Prometheus family scraped from NODE_URL/metrics.
# METRIC is the full family name (e.g. kura_backfill_applied_bytes_total);
# FILTER, when given, is a substring the sample's label set must contain
# (e.g. 'decision="present"'). Prints an integer; an unscrapable node or an
# untouched family sums to 0. A rendered sample may carry one extra `_total`
# beyond the registered name (the prometheus_client crate appends the counter
# suffix even when the registration already ends in `_total`), so both
# spellings are accepted — callers always pass the registered name.
metric_sum() {
  local url="$1" metric="$2" filter="${3:-}"
  curl -fsS "${url}/metrics" 2>/dev/null | awk -v metric="$metric" -v filter="$filter" '
    index($0, metric) == 1 {
      rest = substr($0, length(metric) + 1)
      sub(/^_total/, "", rest)
      tail = substr(rest, 1, 1)
      if (tail != "{" && tail != " ") { next }
      if (filter != "" && index($0, filter) == 0) { next }
      sum += $NF
    }
    END { printf "%.0f", sum + 0 }'
}

# Poll metric_sum until it reaches THRESHOLD; print the value that satisfied
# the wait. Pass an empty FILTER to sum the whole family.
wait_for_metric_ge() {
  local url="$1" metric="$2" filter="$3" threshold="$4" attempts="${5:-45}" sleep_seconds="${6:-2}"
  local value

  for _ in $(seq 1 "$attempts"); do
    value="$(metric_sum "$url" "$metric" "$filter")"
    if [ "${value:-0}" -ge "$threshold" ]; then
      printf '%s' "$value"
      return 0
    fi
    sleep "$sleep_seconds"
  done

  printf 'Timed out waiting for %s%s on %s to reach %s (last value %s)\n' \
    "$metric" "${filter:+\{$filter\}}" "$url" "$threshold" "${value:-0}" >&2
  return 1
}

# Sample URL SAMPLES times, SLEEP_SECONDS apart, and print how many samples
# returned a status other than EXPECTED. 0 means the status held for the whole
# window — the readiness-latch specs use this to assert /ready never regresses
# across a peer flap.
count_status_regressions() {
  local url="$1" expected="$2" samples="$3" sleep_seconds="$4"
  local regressions=0 status

  for _ in $(seq 1 "$samples"); do
    status="$(status_only "$url" 2>/dev/null || true)"
    if [ "$status" != "$expected" ]; then
      regressions=$((regressions + 1))
    fi
    sleep "$sleep_seconds"
  done

  printf '%s' "$regressions"
}

new_marker() {
  python3 - <<'PY'
import secrets
print(secrets.token_hex(8))
PY
}

extract_upload_id() {
  printf '%s' "$1" | sed -E 's/.*"upload_id":"([^"]+)".*/\1/'
}

jwt_for_namespace() {
  # An optional second argument, true or false, sets the grants' `clean` flag.
  # Without it the token looks like one from a server that predates the flag.
  local namespace_id="$1"
  python3 - "$namespace_id" "${2:-}" <<'PYEOF'
import base64
import hashlib
import hmac
import json
import sys

def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()

namespace_id = sys.argv[1]
header = {"alg": "HS256", "typ": "JWT"}
# `scopes` marks a token whose bare project handles are not themselves
# authorization; the grants below are what the node reads.
payload = {
    "sub": "user-1",
    "type": "user",
    "scopes": ["project_cache_write"],
    "cache_grants": {
        "project": {
            "read": ["default/" + namespace_id],
            "write": ["default/" + namespace_id],
        }
    },
    "exp": 4000000000,
}
if sys.argv[2]:
    payload["cache_grants"]["project"]["clean"] = json.loads(sys.argv[2])

header_b64 = b64url(json.dumps(header, separators=(",", ":")).encode())
payload_b64 = b64url(json.dumps(payload, separators=(",", ":")).encode())
signing_input = (header_b64 + "." + payload_b64).encode()
signature = hmac.new(b"kura-auth-jwt-secret", signing_input, hashlib.sha256).digest()
print(header_b64 + "." + payload_b64 + "." + b64url(signature))
PYEOF
}

create_bazel_workspace() {
  local dir="$1"
  local marker="$2"

  mkdir -p "$dir"
  cat >"$dir/MODULE.bazel" <<'EOF'
module(name = "kura_bazel_demo")
EOF
  cat >"$dir/BUILD.bazel" <<EOF
genrule(
    name = "hello",
    outs = ["hello.txt"],
    cmd = "echo ${marker} > \$@",
)
EOF
}

bazel_build() {
  local dir="$1"
  local grpc_port="$2"
  local instance_name="$3"
  local bazel_path
  bazel_path="$(mise exec -- which bazel)"

  (
    cd "$dir"
    "$bazel_path" \
      build //:hello \
      --remote_cache="grpc://127.0.0.1:${grpc_port}" \
      --remote_instance_name="${instance_name}" \
      --remote_upload_local_results=true \
      --remote_download_outputs=all \
      --show_result=0 \
      --noshow_loading_progress \
      --noshow_progress
  )
}

create_chunked_bazel_workspace() {
  local dir="$1"
  local marker="$2"

  mkdir -p "$dir"
  printf '%s\n' 'module(name = "kura_bazel_chunking_demo")' >"$dir/MODULE.bazel"
  printf '%s\n' \
    'genrule(' \
    '    name = "large_output",' \
    '    outs = ["large-output.bin"],' \
    "    cmd = \"printf '${marker}' > \$@ && dd if=/dev/zero bs=1048576 count=8 >> \$@ 2>/dev/null\"," \
    ')' >"$dir/BUILD.bazel"
}

bazel_build_chunked() {
  local dir="$1"
  local grpc_port="$2"
  local instance_name="$3"
  local upload_local_results="${4:-true}"
  local bazel_path
  bazel_path="$(mise exec -- which bazel)"

  (
    cd "$dir"
    "$bazel_path" \
      build //:large_output \
      --remote_cache="grpc://127.0.0.1:${grpc_port}" \
      --remote_instance_name="${instance_name}" \
      --experimental_remote_cache_chunking \
      --remote_upload_local_results="${upload_local_results}" \
      --remote_download_outputs=all \
      --show_result=0 \
      --noshow_loading_progress \
      --noshow_progress
  )
}

create_buck_workspace() {
  local dir="$1"
  local grpc_port="$2"
  local marker="$3"
  local instance_name="$4"
  local buck2_path
  buck2_path="$(mise exec -- which buck2)"

  mkdir -p "$dir"
  (
    cd "$dir"
    "$buck2_path" init --git >/dev/null 2>&1
    mkdir -p platforms
    cat > platforms/defs.bzl <<'EOF'
def _impl(ctx):
    configuration = ConfigurationInfo(constraints = {}, values = {})

    platform = ExecutionPlatformInfo(
        label = ctx.label.raw_target(),
        configuration = configuration,
        executor_config = CommandExecutorConfig(
            local_enabled = True,
            remote_enabled = False,
            remote_cache_enabled = True,
            allow_cache_uploads = True,
            use_limited_hybrid = False,
        ),
    )

    return [DefaultInfo(), ExecutionPlatformRegistrationInfo(platforms = [platform])]

platforms = rule(attrs = {}, impl = _impl)
EOF
    cat > platforms/BUCK <<'EOF'
load(":defs.bzl", "platforms")
platforms(name = "platforms")
EOF
    cat > .buckconfig.local <<EOF
[build]
  execution_platforms = root//platforms:platforms

[buck2_re_client]
  action_cache_address = grpc://127.0.0.1:${grpc_port}
  cas_address = grpc://127.0.0.1:${grpc_port}
  engine_address = grpc://127.0.0.1:${grpc_port}
  tls = false
  instance_name = ${instance_name}
EOF
    cat > BUCK <<EOF
genrule(
    name = "hello_world",
    out = "out.txt",
    cmd = "echo ${marker} > \$OUT",
    cacheable = True,
    labels = ["network_access"],
)
EOF
  )
}

buck_build() {
  local dir="$1"
  local isolation_dir="$2"
  local buck2_path
  buck2_path="$(mise exec -- which buck2)"

  (
    cd "$dir"
    "$buck2_path" build //:hello_world --show-output --console=simple --isolation-dir "${isolation_dir}"
  )
}

kill_buck2() {
  local buck2_path
  buck2_path="$(mise exec -- which buck2 2>/dev/null || true)"
  if [ -n "$buck2_path" ]; then
    "$buck2_path" killall >/dev/null 2>&1 || true
  fi
}

kill_bazel_servers() {
  pkill -f 'bazel\(bazel-' >/dev/null 2>&1 || true
}

generate_peer_tls_material() {
  mkdir -p "${KURA_MTLS_CERT_DIR}"

  cat >"${KURA_MTLS_CERT_DIR}/openssl.cnf" <<'EOF'
[req]
distinguished_name = req_distinguished_name
prompt = no

[req_distinguished_name]
CN = kura-peer

[peer_cert]
basicConstraints = CA:false
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth, clientAuth
subjectAltName = @alt_names

[alt_names]
DNS.1 = kura-us.kura.internal
DNS.2 = kura-eu.kura.internal
DNS.3 = kura-ap.kura.internal
DNS.4 = kura-ring.kura.internal
DNS.5 = private-us.kura.internal
DNS.6 = private-eu.kura.internal
DNS.7 = private-ap.kura.internal
DNS.8 = kura-ap-sibling.kura.internal
DNS.9 = private-ap-sibling.kura.internal
EOF
  if [ -n "${1:-}" ]; then
    printf 'IP.1 = %s\n' "$1" >>"${KURA_MTLS_CERT_DIR}/openssl.cnf"
  fi

  openssl genrsa -out "${KURA_MTLS_CERT_DIR}/ca.key" 2048 >/dev/null 2>&1
  openssl req -x509 -new -nodes \
    -key "${KURA_MTLS_CERT_DIR}/ca.key" \
    -sha256 \
    -days 3650 \
    -out "${KURA_MTLS_CERT_DIR}/ca.pem" \
    -subj "/CN=kura-peer-ca" >/dev/null 2>&1

  openssl genrsa -out "${KURA_MTLS_CERT_DIR}/peer.key" 2048 >/dev/null 2>&1
  openssl req -new \
    -key "${KURA_MTLS_CERT_DIR}/peer.key" \
    -out "${KURA_MTLS_CERT_DIR}/peer.csr" \
    -config "${KURA_MTLS_CERT_DIR}/openssl.cnf" >/dev/null 2>&1
  openssl x509 -req \
    -in "${KURA_MTLS_CERT_DIR}/peer.csr" \
    -CA "${KURA_MTLS_CERT_DIR}/ca.pem" \
    -CAkey "${KURA_MTLS_CERT_DIR}/ca.key" \
    -CAcreateserial \
    -out "${KURA_MTLS_CERT_DIR}/peer.pem" \
    -days 3650 \
    -sha256 \
    -extfile "${KURA_MTLS_CERT_DIR}/openssl.cnf" \
    -extensions peer_cert >/dev/null 2>&1
}
