#!/usr/bin/env bash
# Exercises the Buildkite pre-exit hook's log upload against a local
# server that answers each log chunk from a script: a dropped connection
# (what Cloudflare reports as 520 when the origin closes without
# answering), a 5xx, a 4xx or 204. The hook is identical on the macOS
# and Linux fleets, so the test also holds the two copies in step.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
hook="$(pwd)/buildkite-hooks/pre-exit"

if ! cmp -s "${hook}" ../runner-image/buildkite-hooks/pre-exit; then
  echo "FAIL: the macOS and Linux pre-exit hooks differ"
  exit 1
fi
echo "ok: the macOS and Linux pre-exit hooks are identical"

work="$(mktemp -d)"
server_pid=""
cleanup() {
  [ -n "${server_pid}" ] && kill "${server_pid}" 2>/dev/null || true
  rm -rf "${work}"
}
trap cleanup EXIT

# The script holds one answer per line for successive /jobs/logs
# requests; past its end every chunk gets 204. Each request is recorded
# as "<first_line_number> <line count> <answer>".
cat >"${work}/server.py" <<'PY'
import http.server, json, sys

work = sys.argv[1]

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path.endswith("/jobs/finish"):
            self.send_response(204)
            self.end_headers()
            return
        with open(f"{work}/script") as f:
            script = f.read().split()
        with open(f"{work}/requests", "a+") as f:
            f.seek(0)
            index = len(f.readlines())
            answer = script[index] if index < len(script) else "204"
            payload = json.loads(body)
            f.write(f"{payload['first_line_number']} {len(payload['lines'])} {answer}\n")
        if answer == "drop":
            self.close_connection = True
            return
        self.send_response(int(answer))
        self.send_header("Content-Length", "0")
        self.end_headers()

server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
with open(f"{work}/port.tmp", "w") as f:
    f.write(str(server.server_address[1]))
import os
os.rename(f"{work}/port.tmp", f"{work}/port")
server.serve_forever()
PY
python3 -I "${work}/server.py" "${work}" &
server_pid=$!
for _ in $(seq 100); do
  [ -f "${work}/port" ] && break
  sleep 0.05
done
port="$(cat "${work}/port")"

# The hook's backoff sleeps are recorded instead of slept.
mkdir -p "${work}/bin"
cat >"${work}/bin/sleep" <<SH
#!/bin/sh
echo "\$1" >>"${work}/sleeps"
SH
chmod +x "${work}/bin/sleep"

# 12,000 lines are three chunks: 1-5000, 5001-10000, 10001-12000.
mkdir -p "${work}/state"
seq 12000 | sed 's/^/line /' >"${work}/state/job.log"
cat >"${work}/job.env" <<ENV
TUIST_RUNNER_REPORT_TOKEN=token
TUIST_RUNNER_REPORT_URL=http://127.0.0.1:${port}/api/internal/runners
ENV

run_hook() {
  # $@ answers for successive log chunk requests
  printf '%s\n' "$@" >"${work}/script"
  : >"${work}/requests"
  rm -f "${work}/sleeps"
  PATH="${work}/bin:${PATH}" \
    TUIST_RUNNER_STATE_DIR="${work}/state" \
    TUIST_RUNNER_JOB_ENV="${work}/job.env" \
    BUILDKITE_COMMAND_EXIT_STATUS=0 \
    bash "${hook}" >/dev/null 2>&1
}

expect_requests() {
  local expected
  expected="$(printf '%s\n' "$@")"
  if [ "$(cat "${work}/requests")" != "${expected}" ]; then
    echo "FAIL: expected requests:"
    echo "${expected}"
    echo "got:"
    cat "${work}/requests"
    exit 1
  fi
}

# Every chunk lands on the first try.
run_hook
expect_requests "1 5000 204" "5001 5000 204" "10001 2000 204"
test ! -e "${work}/sleeps"
echo "ok: a clean upload sends each chunk once"

# A connection the origin drops and a 520 behind it are transient: the
# chunk is sent again until it lands, and the next chunk follows it.
run_hook 204 drop 520 204
expect_requests "1 5000 204" "5001 5000 drop" "5001 5000 520" "5001 5000 204" "10001 2000 204"
echo "ok: a dropped connection and a 520 are retried"

# A 500 (the server's database pool exhausted on Dec 16) and a 429
# are retried too.
run_hook 500 429 204
expect_requests "1 5000 500" "1 5000 429" "1 5000 204" "5001 5000 204" "10001 2000 204"
echo "ok: a 500 and a 429 are retried"

# A 4xx is the server's answer, not a failure in transit: sending the
# same chunk again cannot change it.
run_hook 204 400 410
expect_requests "1 5000 204" "5001 5000 400" "10001 2000 410"
test ! -e "${work}/sleeps"
echo "ok: a 4xx is not retried"

# An origin that keeps failing gets five attempts per chunk with growing
# pauses, then the hook stops instead of spending as long again on each
# remaining chunk, and still exits 0.
run_hook 503 503 503 503 503
expect_requests "1 5000 503" "1 5000 503" "1 5000 503" "1 5000 503" "1 5000 503"
test "$(tr '\n' ' ' <"${work}/sleeps")" = "2 4 6 8 "
echo "ok: a chunk that keeps failing gives up after five attempts and ends the upload"
