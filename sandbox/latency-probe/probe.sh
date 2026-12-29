#!/usr/bin/env bash
# Times `tuist sandbox exec true` and HTTP requests through `tuist sandbox port-forward` from this machine, for each
# CLI given as label=path, against one macOS sandbox it creates and deletes. Run it from a machine in the region to
# measure, such as a Vultr Sydney VM for New Zealand customers:
#
#   TUIST_URL=https://staging.tuist.dev TUIST_TOKEN=... ./probe.sh old=/opt/tuist-old/tuist new=/opt/tuist-new/tuist
#
# Needs curl, jq and bc. The sandbox serves a static file on port 3200 with python3.
set -u
: "${TUIST_TOKEN:?set TUIST_TOKEN to a token that can create sandboxes in ACCOUNT}"
export TUIST_URL="${TUIST_URL:-https://tuist.dev}" TUIST_TOKEN
ACCOUNT="${ACCOUNT:-tuist}"
ROUNDS="${ROUNDS:-2}"
REQUESTS="${REQUESTS:-12}"
EXECS="${EXECS:-5}"
first="${1#*=}"

echo "== network: $(curl -s https://ipinfo.io/json | jq -r '.city+", "+.country') to $TUIST_URL"
for _ in 1 2 3; do
  curl -s -o /dev/null -w "ready: connect %{time_connect} tls %{time_appconnect} total %{time_total}\n" "$TUIST_URL/ready"
  sleep 1
done

ID=$("$first" sandbox create --account "$ACCOUNT" --platform macos --json 2>/tmp/probe-create.err | jq -r .id)
[ -n "$ID" ] && [ "$ID" != null ] || { cat /tmp/probe-create.err; exit 1; }
echo "sandbox $ID"
trap '"$first" sandbox delete "$ID" --account "$ACCOUNT" --yes >/dev/null 2>&1' EXIT
"$first" sandbox exec "$ID" --account "$ACCOUNT" -- 'mkdir -p /tmp/www && echo ok > /tmp/www/index.html && (cd /tmp/www && nohup python3 -m http.server 3200 >/tmp/www.log 2>&1 &); sleep 1' >/dev/null

port=18080
for round in $(seq 1 "$ROUNDS"); do
  for pair in "$@"; do
    label="${pair%%=*}"; bin="${pair#*=}"
    echo "== $label round $round: exec true"
    for _ in $(seq 1 "$EXECS"); do
      s=$(date +%s.%N); "$bin" sandbox exec "$ID" --account "$ACCOUNT" -- true >/dev/null 2>&1
      echo "exec $(echo "$(date +%s.%N) - $s" | bc)"
    done
    port=$((port + 1))
    "$bin" sandbox port-forward "$ID" "$port:3200" --account "$ACCOUNT" >/tmp/probe-forward.log 2>&1 &
    pid=$!
    sleep 8
    echo "== $label round $round: port-forward"
    for _ in $(seq 1 "$REQUESTS"); do
      curl -s -o /dev/null -w "request %{http_code} %{time_total}\n" "http://127.0.0.1:$port/index.html"
    done
    kill "$pid"; wait "$pid" 2>/dev/null
  done
done
