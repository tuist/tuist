# shellcheck shell=bash

Describe 'Kura runtime safety'
  Include spec/e2e/support.sh
  Skip if 'native Kura binary is not configured' test -z "${KURA_RUNTIME_TEST_BIN:-}"

  setup_nodes() {
    setup_suite_tmpdir
    NODE_PID=()
    # Hold the node and discovery sockets together so their ports are distinct.
    local ports
    ports=$(node -e '
      const net = require("node:net");
      const listeners = Array.from({ length: 5 }, () => net.createServer());
      Promise.all(listeners.map(s => new Promise(resolve => s.listen(0, "127.0.0.1", resolve))))
        .then(() => { console.log(listeners.map(s => s.address().port).join(" ")); listeners.forEach(s => s.close()); });
    ') || return 1
    read -r -a NODE_PORTS <<< "$ports"
    printf -v SOURCE 'http://127.0.0.1:%s' "${NODE_PORTS[0]}"
    printf -v DESTINATION 'http://127.0.0.1:%s' "${NODE_PORTS[2]}"
  }

  start_node() {
    local id=$1 peer_scheme=$2
    shift 2
    env -i PATH="$PATH" RUST_LOG=warn \
      KURA_PORT="${NODE_PORTS[id * 2]}" KURA_INTERNAL_PORT="${NODE_PORTS[id * 2 + 1]}" \
      KURA_NODE_URL="$peer_scheme://127.0.0.1:${NODE_PORTS[id * 2 + 1]}" \
      KURA_TENANT_ID=default KURA_REGION=local \
      KURA_DATA_DIR="$SUITE_TMP_DIR/data-$id" KURA_TMP_DIR="$SUITE_TMP_DIR/tmp-$id" \
      KURA_MEMORY_SOFT_LIMIT_BYTES=536870912 KURA_MEMORY_HARD_LIMIT_BYTES=805306368 \
      KURA_METADATA_STORE_READ_CACHE_BYTES=16777216 KURA_METADATA_STORE_WRITE_BUFFER_POOL_BYTES=16777216 \
      KURA_METADATA_STORE_WRITE_BUFFER_BYTES=4194304 KURA_METADATA_STORE_MAX_OPEN_FILES=256 \
      KURA_FILE_DESCRIPTOR_POOL_SIZE=256 KURA_OTEL_SERVICE_NAME=runtime-test \
      KURA_OTEL_DEPLOYMENT_ENVIRONMENT=local KURA_RELAXED_DURABILITY_SYNC_INTERVAL_MS=0 \
      "$@" "$KURA_RUNTIME_TEST_BIN" </dev/null >>"$SUITE_TMP_DIR/node-$id.log" 2>&1 &
    NODE_PID[id]=$!
  }

  kill_node() {
    local id=$1 status=0
    kill -KILL "${NODE_PID[id]}" || return 1
    wait "${NODE_PID[id]}" 2>/dev/null || status=$?
    unset 'NODE_PID[id]'
    [ "$status" -eq 137 ]
  }

  teardown_nodes() {
    local pid
    for pid in "${NODE_PID[@]}"; do
      kill -KILL "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    done
    rm -rf "${SUITE_TMP_DIR:?}"
  }

  run_case() {
    "$@" && return 0
    tail -n 25 "$SUITE_TMP_DIR/"*.log >&2
    return 1
  }

  artifact_url() {
    printf '%s/api/cache/cas/%s?tenant_id=default&namespace_id=ios' "$1" "$2"
  }

  upload() {
    local url=$1 payload=$2
    shift 2
    status_only --max-time 15 -X POST -H 'content-type: application/octet-stream' \
      --data-binary "@$payload" "$@" "$url"
  }

  exact_download() {
    local url=$1 expected=$2
    shift 2
    local code
    code=$(curl -sS --max-time 5 -o "$SUITE_TMP_DIR/download" -w '%{http_code}' "$@" "$url") || return 1
    [ "$code" = 200 ] && cmp "$expected" "$SUITE_TMP_DIR/download"
  }

  strict_writes_survive() {
    local id key pids=()
    start_node 0 http
    wait_for_node_ready "$SOURCE" || return 1
    head -c 262147 /dev/urandom >"$SUITE_TMP_DIR/first" || return 1
    head -c 393221 /dev/urandom >"$SUITE_TMP_DIR/second" || return 1
    for id in first second retry; do
      key=$id
      [ "$id" != retry ] || key=first
      upload "$(artifact_url "$SOURCE" "$key")" "$SUITE_TMP_DIR/$key" >"$SUITE_TMP_DIR/$id.status" &
      pids+=("$!")
    done
    local result=0 pid
    for pid in "${pids[@]}"; do wait "$pid" || result=1; done
    kill_node 0 || return 1
    [ "$result" = 0 ] || return 1
    for id in first second retry; do
      [ "$(cat "$SUITE_TMP_DIR/$id.status")" = 204 ] || return 1
    done

    start_node 0 http
    wait_for_node_ready "$SOURCE" || return 1
    for key in first second; do
      exact_download "$(artifact_url "$SOURCE" "$key")" "$SUITE_TMP_DIR/$key" || return 1
    done
  }

  denied_reads_do_not_expose_artifacts() {
    local mode=$1 url missing token range code transport
    local -a headers
    start_node 0 http KURA_ACCELERATED_FILE_SERVING_MODE="$mode" KURA_AUTH_ENABLED=true \
      KURA_AUTH_TUIST_URL=http://127.0.0.1:1 KURA_AUTH_JWT_ALGORITHM=HS256 \
      KURA_AUTH_JWT_SECRET=kura-auth-jwt-secret RUST_LOG=info KURA_REQUEST_LOG_SAMPLE_RATE=1
    wait_for_node_ready "$SOURCE" || return 1
    url=$(artifact_url "$SOURCE" protected)
    missing=$(artifact_url "$SOURCE" absent)
    token=$(jwt_for_namespace ios) || return 1
    head -c 262147 /dev/urandom >"$SUITE_TMP_DIR/protected" || return 1
    [ "$(upload "$url" "$SUITE_TMP_DIR/protected" -H "Authorization: Bearer $token")" = 204 ] || return 1
    for transport in accelerated fallback; do
      headers=(--http1.1)
      # The redirect opt-in selects the production fallback router, even for a
      # file-backed HTTP/1.1 GET. No redirects are configured in this fixture.
      [ "$transport" != fallback ] || headers+=(-H 'x-tuist-accept-endpoint-redirect: 1')
      exact_download "$url" "$SUITE_TMP_DIR/protected" "${headers[@]}" \
        -H "Authorization: Bearer $token" || return 1
      for range in '' 'Range: bytes=1-4' 'Range: bytes=999999-'; do
        # An empty -H argument adds no header. An unsatisfiable range would
        # disclose the full size in Content-Range if checked before auth.
        code=$(curl -sS --max-time 5 "${headers[@]}" -H "$range" \
          -o "$SUITE_TMP_DIR/denied" -D "$SUITE_TMP_DIR/headers" -w '%{http_code}' "$url") || return 1
        [ "$code" = 401 ] || { printf '%s %s %s: expected 401, got %s\n' "$mode" "$transport" "$range" "$code" >&2; return 1; }
        code=$(curl -sS --max-time 5 "${headers[@]}" -H "$range" \
          -o "$SUITE_TMP_DIR/absent" -w '%{http_code}' "$missing") || return 1
        [ "$code" = 401 ] || return 1
        # The error carries only the same message the caller gets for a miss.
        cmp "$SUITE_TMP_DIR/denied" "$SUITE_TMP_DIR/absent" || return 1
        if grep -Eiq '^(etag|content-range):|^content-length: *262147' "$SUITE_TMP_DIR/headers"; then
          cat "$SUITE_TMP_DIR/headers" >&2
          return 1
        fi
        code=$(status_only --max-time 5 "${headers[@]}" -H "$range" -H "Authorization: Bearer $token" \
          "${url/tenant_id=default/tenant_id=other}") || return 1
        [ "$code" = 403 ] || return 1
      done
    done
    # Prove the three existing-artifact requests were refused by the fast
    # path itself; a silently disabled accelerator would also return 401s.
    jq -es '[.[] | select(."kura.response.serving_path" == "accelerated_denial" and
      ."http.response.status_code" == 401)] | length == 3' "$SUITE_TMP_DIR/node-0.log" >/dev/null
  }

  # The Helm chart's defaults set no authorization. Reads and writes stay open for the installs that rely on it.
  open_node() {
    local url clean announced=$1 clean_status=$2
    shift 2
    start_node 0 http "$@"
    wait_for_node_ready "$SOURCE" || return 1
    url=$(artifact_url "$SOURCE" open)
    clean="$SOURCE/api/cache/clean?tenant_id=default&namespace_id=ios"
    head -c 1024 /dev/urandom >"$SUITE_TMP_DIR/open" || return 1
    [ "$(upload "$url" "$SUITE_TMP_DIR/open")" = 204 ] || return 1
    [ "$(status_only --max-time 5 -X DELETE "$clean")" = "$clean_status" ] || return 1
    if [ "$clean_status" = 403 ]; then
      exact_download "$url" "$SUITE_TMP_DIR/open" || return 1
    else
      [ "$(status_only --max-time 5 "$url")" = 404 ] || return 1
    fi
    [ "$(jq -s '[.[] | select(.level == "WARN" and (.message | contains("Authorization is off")))] | length' \
      "$SUITE_TMP_DIR/node-0.log")" = "$announced" ]
  }

  # Every CI run holds a token that writes, so writing alone must not empty the cache.
  cleaning_follows_the_clean_flag() {
    local flag=$1 clean_status=$2 url token
    start_node 0 http KURA_AUTH_TUIST_URL=http://127.0.0.1:1 \
      KURA_AUTH_JWT_ALGORITHM=HS256 KURA_AUTH_JWT_SECRET=kura-auth-jwt-secret
    wait_for_node_ready "$SOURCE" || return 1
    url=$(artifact_url "$SOURCE" kept)
    token="Authorization: Bearer $(jwt_for_namespace ios "$flag")" || return 1
    head -c 1024 /dev/urandom >"$SUITE_TMP_DIR/kept" || return 1
    [ "$(upload "$url" "$SUITE_TMP_DIR/kept" -H "$token")" = 204 ] || return 1
    [ "$(status_only --max-time 5 -X DELETE -H "$token" \
      "$SOURCE/api/cache/clean?tenant_id=default&namespace_id=ios")" = "$clean_status" ] || return 1
    if [ "$clean_status" = 403 ]; then
      exact_download "$url" "$SUITE_TMP_DIR/kept" -H "$token"
    else
      [ "$(status_only --max-time 5 -H "$token" "$url")" = 404 ]
    fi
  }

  migration_call() {
    curl --fail-with-body -sS --max-time 10 "${PEER_CURL[@]}" -H 'content-type: application/json' \
      --data "$2" "$SOURCE_PEER/_internal/migration/$1"
  }

  wait_for_bridge() {
    local request=$1 receipt id
    for ((id=0; id<100; id++)); do
      receipt=$(migration_call prepare "$request" 2>/dev/null) &&
        jq -e '.ready' <<< "$receipt" >/dev/null && return 0
      sleep 0.1
    done
    migration_call prepare "$request" >&2
    return 1
  }

  incarnation() {
    curl -fsS --max-time 5 "$1/status/rollout" | jq -er '.connection_incarnation | strings | select(length > 0)'
  }

  migration_reproves_after_restart() {
    KURA_MTLS_CERT_DIR="$SUITE_TMP_DIR/tls"
    generate_peer_tls_material 127.0.0.1 || return 1
    local -a PEER_CURL=(--cacert "$KURA_MTLS_CERT_DIR/ca.pem" --cert "$KURA_MTLS_CERT_DIR/peer.pem" --key "$KURA_MTLS_CERT_DIR/peer.key")
    local -a tls=(KURA_INTERNAL_TLS_CA_CERT_PATH="$KURA_MTLS_CERT_DIR/ca.pem"
      KURA_INTERNAL_TLS_CERT_PATH="$KURA_MTLS_CERT_DIR/peer.pem" KURA_INTERNAL_TLS_KEY_PATH="$KURA_MTLS_CERT_DIR/peer.key")
    local SOURCE_PEER="https://127.0.0.1:${NODE_PORTS[1]}"
    local destination_peer="https://127.0.0.1:${NODE_PORTS[3]}"
    local control="http://127.0.0.1:${NODE_PORTS[4]}"
    local -a mesh=(KURA_MESH_PEERS_SYNC=true KURA_CONTROL_PLANE_URL="$control"
      KURA_CONTROL_PLANE_CLIENT_SECRET=test)
    # Let the destination subscribe to the source's feed before arming. After
    # the crash, hold back its pull link until the new incarnation declines proof.
    touch "$SUITE_TMP_DIR/allow-pull" || return 1
    node -e '
      const [port, source, destination, allowPull] = process.argv.slice(1);
      const { existsSync } = require("node:fs");
      require("node:http").createServer((req, res) => {
        const isSource = req.headers.authorization === "Basic " + Buffer.from("source:test").toString("base64");
        const peers = isSource ? [destination] : existsSync(allowPull) ? [source] : [];
        res.writeHead(200, { "Content-Type": "application/json" });
        res.end(JSON.stringify({ peers, refresh_interval_seconds: 1 }));
      }).listen(Number(port), "127.0.0.1");
    ' "${NODE_PORTS[4]}" "$SOURCE_PEER" "$destination_peer" "$SUITE_TMP_DIR/allow-pull" \
      </dev/null >"$SUITE_TMP_DIR/discovery.log" 2>&1 &
    NODE_PID[2]=$!
    wait_for_http "$control" 30 0.1 || return 1
    start_node 0 https "${tls[@]}" "${mesh[@]}" KURA_CONTROL_PLANE_CLIENT_ID=source
    start_node 1 https "${tls[@]}" "${mesh[@]}" KURA_CONTROL_PLANE_CLIENT_ID=destination
    wait_for_node_ready "$SOURCE" && wait_for_node_ready "$DESTINATION" || return 1

    local source_id old_id new_id prepare_request rebind_request receipt key url writer
    source_id=$(incarnation "$SOURCE") && old_id=$(incarnation "$DESTINATION") || return 1
    prepare_request=$(jq -nc --arg source "$source_id" --arg url "$destination_peer" --arg dest "$old_id" \
      '{incarnation:$source, target:{url:$url, incarnation:$dest}}') || return 1
    wait_for_bridge "$prepare_request" || return 1
    head -c 262159 /dev/urandom >"$SUITE_TMP_DIR/interrupted" || return 1
    head -c 262169 /dev/urandom >"$SUITE_TMP_DIR/rebound" || return 1
    [ "$(upload "$(artifact_url "$SOURCE" proven)" "$SUITE_TMP_DIR/rebound")" = 204 ] || return 1
    exact_download "$(artifact_url "$DESTINATION" proven)" "$SUITE_TMP_DIR/rebound" || return 1

    # Block the old incarnation before the write. Observe the local commit
    # through the public API before replacing the peer at the same address.
    kill -STOP "${NODE_PID[1]}" || return 1
    rm "$SUITE_TMP_DIR/allow-pull" || return 1
    url=$(artifact_url "$SOURCE" interrupted)
    upload "$url" "$SUITE_TMP_DIR/interrupted" >"$SUITE_TMP_DIR/interrupted.status" &
    writer=$!
    if ! wait_for_status "$url" 200 30 0.1 >/dev/null; then
      wait "$writer" || true
      return 1
    fi
    kill_node 1 || return 1
    start_node 1 https "${tls[@]}" "${mesh[@]}" KURA_CONTROL_PLANE_CLIENT_ID=destination
    wait "$writer" || return 1
    [ "$(cat "$SUITE_TMP_DIR/interrupted.status")" = 503 ] || return 1
    wait_for_node_ready "$DESTINATION" || return 1
    new_id=$(incarnation "$DESTINATION") || return 1
    [ "$new_id" != "$old_id" ] || return 1
    # A fresh key prevents a prior proof from covering the write.
    url=$(artifact_url "$SOURCE" rebound)
    [ "$(upload "$url" "$SUITE_TMP_DIR/rebound")" = 503 ] || return 1

    rebind_request=$(jq -c --arg dest "$new_id" '. + {replacement:(.target | .incarnation=$dest)}' <<< "$prepare_request") || return 1
    receipt=$(migration_call rebind "$rebind_request") || return 1
    jq -e --arg dest "$new_id" '.target.incarnation == $dest and .ready == false' <<< "$receipt" >/dev/null || return 1
    [ "$(status_only --max-time 5 "$(artifact_url "$DESTINATION" interrupted)")" = 404 ] || return 1
    prepare_request=$(jq -c '.target=.replacement | del(.replacement)' <<< "$rebind_request") || return 1
    [ "$(upload "$url" "$SUITE_TMP_DIR/rebound")" = 503 ] || return 1
    touch "$SUITE_TMP_DIR/allow-pull" || return 1
    wait_for_bridge "$prepare_request" || return 1
    [ "$(upload "$url" "$SUITE_TMP_DIR/rebound")" = 204 ] || return 1
    head -c 262183 /dev/urandom >"$SUITE_TMP_DIR/new" || return 1
    [ "$(upload "$(artifact_url "$SOURCE" new)" "$SUITE_TMP_DIR/new")" = 204 ] || return 1
    # No poll after the successful acknowledgment: the destination must
    # already be able to return the exact bytes for every post-pin write.
    for key in interrupted rebound new; do
      exact_download "$(artifact_url "$DESTINATION" "$key")" "$SUITE_TMP_DIR/$key" || return 1
    done
  }

  BeforeEach 'setup_nodes'
  AfterEach 'teardown_nodes'

  It 'recovers acknowledged strict writes after SIGKILL, including a concurrent retry'
    When call run_case strict_writes_survive
    The status should be success
  End

  It 'keeps denied full and ranged reads private in sendfile and its fallback'
    When call run_case denied_reads_do_not_expose_artifacts sendfile
    The status should be success
  End

  It 'keeps denied full and ranged reads private in splice and its fallback'
    When call run_case denied_reads_do_not_expose_artifacts splice
    The status should be success
  End

  It 'warns that a default node is open and refuses to clean its cache'
    When call run_case open_node 1 403
    The status should be success
  End

  It 'stays quiet about a node opened on purpose and cleans its cache'
    When call run_case open_node 0 204 KURA_AUTH_ENABLED=false
    The status should be success
  End

  It 'refuses to clean for a token that may only write, and keeps the artifacts'
    When call run_case cleaning_follows_the_clean_flag false 403
    The status should be success
  End

  It 'cleans for a token whose grants allow it'
    When call run_case cleaning_follows_the_clean_flag true 204
    The status should be success
  End

  It 'cleans for a writer whose server predates the clean flag'
    When call run_case cleaning_follows_the_clean_flag '' 204
    The status should be success
  End

  It 'refuses migration acknowledgments until a restarted destination is rebound and proved'
    When call run_case migration_reproves_after_restart
    The status should be success
  End
End
