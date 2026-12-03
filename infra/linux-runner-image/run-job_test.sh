#!/usr/bin/env bash
set -euo pipefail

unset TUIST_CACHE_VOLUME_URL TUIST_CACHE_VOLUME_POD TUIST_CACHE_VOLUME_UID TUIST_CACHE_SIGNING_GRANT

cd "$(dirname "${BASH_SOURCE[0]}")"
fixtures="$(mktemp -d)"
trap 'rm -rf "${fixtures}"' EXIT

# Exercise the actual heredoc, including its two expansion phases,
# without starting a runner or touching its shared /tmp watchdog files.
awk '/^cat >"\$\{JOB_STARTED_HOOK\}" <<HOOK$/ { copying = 1 }
     copying { print }
     copying && /^HOOK$/ { exit }' run-job.sh > "${fixtures}/generate-hook.sh"
test -s "${fixtures}/generate-hook.sh"
export JOB_STARTED_HOOK="${fixtures}/job-started.sh"
export JOB_STARTED_MARKER="${fixtures}/job-started"
export WATCHDOG_PID_FILE="${fixtures}/watchdog.pid"
export CACHE_VOLUME_BIN="${fixtures}/tuist-cache-volume"
cat > "${CACHE_VOLUME_BIN}" <<'CLIENT'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${CHECKOUT_CALLS}"
if [ "$1" = --grant ]; then
  [ -n "${HOST_GRANT:-}" ] && printf '%s\n' "${HOST_GRANT}"
  exit "${HOST_GRANT_EXIT:-0}"
fi
exit "${CHECKOUT_EXIT:-0}"
CLIENT
chmod +x "${CACHE_VOLUME_BIN}"
export CHECKOUT_CALLS="${fixtures}/checkout-calls"
env -u GITHUB_ENV -u TUIST_CACHE_ENDPOINT bash -eu "${fixtures}/generate-hook.sh"
bash -n "${JOB_STARTED_HOOK}"

export GITHUB_ENV="${fixtures}/job env"
printf 'EXISTING_VALUE=preserved\n' > "${GITHUB_ENV}"
cp "${GITHUB_ENV}" "${fixtures}/expected"
env -u TUIST_CACHE_ENDPOINT bash -eu "${JOB_STARTED_HOOK}"
test -f "${JOB_STARTED_MARKER}"
cmp "${fixtures}/expected" "${GITHUB_ENV}"
echo "ok: a job without a cache endpoint preserves the environment"

export TUIST_CACHE_ENDPOINT="http://kura-test-eu.kura.svc.cluster.local:4000"
bash -eu "${JOB_STARTED_HOOK}"
printf 'TUIST_CACHE_ENDPOINT=%s\n' "${TUIST_CACHE_ENDPOINT}" >> "${fixtures}/expected"
cmp "${fixtures}/expected" "${GITHUB_ENV}"
echo "ok: the runtime endpoint is appended to the runtime environment file"

export TUIST_CACHE_SIGNING_GRANT="signed.runner.grant"
bash -eu "${JOB_STARTED_HOOK}" > "${fixtures}/grant-mask"
grep -qx '::add-mask::signed.runner.grant' "${fixtures}/grant-mask"
grep -qx 'TUIST_CACHE_SIGNING_GRANT=signed.runner.grant' "${GITHUB_ENV}"
unset TUIST_CACHE_SIGNING_GRANT
echo "ok: the dispatch grant reaches GitHub container steps"

# An environment-file failure must not prevent the watchdog latch or
# turn otherwise successful builds into failures.
rm "${JOB_STARTED_MARKER}"
GITHUB_ENV="${fixtures}/missing/env" bash -eu "${JOB_STARTED_HOOK}" > "${fixtures}/warning" 2>&1
test -f "${JOB_STARTED_MARKER}"
grep -q '::warning::Could not publish' "${fixtures}/warning"
echo "ok: a failed environment write is visible and leaves the job running"

export TUIST_CACHE_VOLUME_URL="http://runner-cache-volumes:8090"
export TUIST_CACHE_VOLUME_POD="pod-test"
export TUIST_CACHE_VOLUME_UID="uid-test"
: > "${GITHUB_ENV}"
bash -eu "${JOB_STARTED_HOOK}"
grep -qx "TUIST_CACHE_VOLUME_URL=${TUIST_CACHE_VOLUME_URL}" "${GITHUB_ENV}"
grep -qx "TUIST_CACHE_VOLUME_POD=${TUIST_CACHE_VOLUME_POD}" "${GITHUB_ENV}"
grep -qx "TUIST_CACHE_VOLUME_UID=${TUIST_CACHE_VOLUME_UID}" "${GITHUB_ENV}"
echo "ok: cache-volume settings reach container job steps"

# The host answers for the job GitHub actually runs here, whatever dispatch staged.
export TUIST_CACHE_SIGNING_GRANT="dispatch.grant"
: > "${GITHUB_ENV}"
HOST_GRANT="host.grant" bash -eu "${JOB_STARTED_HOOK}" > "${fixtures}/grant-mask"
grep -qx '::add-mask::host.grant' "${fixtures}/grant-mask"
grep -qx 'TUIST_CACHE_SIGNING_GRANT=host.grant' "${GITHUB_ENV}"
! grep -q 'dispatch.grant' "${GITHUB_ENV}" || exit 1
echo "ok: the executed job's grant replaces the one dispatch staged"

: > "${GITHUB_ENV}"
bash -eu "${JOB_STARTED_HOOK}" > "${fixtures}/grant-mask"
! grep -q 'TUIST_CACHE_SIGNING_GRANT' "${GITHUB_ENV}" || exit 1
! grep -q 'grant' "${fixtures}/grant-mask" || exit 1
echo "ok: a job the host grants nothing (a fork's) gets no grant"

: > "${GITHUB_ENV}"
HOST_GRANT_EXIT=1 bash -eu "${JOB_STARTED_HOOK}" > /dev/null
grep -qx 'TUIST_CACHE_SIGNING_GRANT=dispatch.grant' "${GITHUB_ENV}"
unset TUIST_CACHE_SIGNING_GRANT
echo "ok: a host that cannot answer leaves an older poller's dispatch grant"

# Replay the actual Buildkite staging block, then source the global hook with
# a sanitized environment just as buildkite-agent does.
awk '/^  BUILDKITE_JOB_ENV_PATH=\$\(mktemp/ { copying = 1 }
     copying { print }
     copying && /^  done$/ { exit }' run-job.sh > "${fixtures}/stage-volume-env.sh"
export BUILDKITE_ENV_PATH="${fixtures}/buildkite-env"
printf 'export EXISTING_BUILD_SETTING=preserved\n' > "${BUILDKITE_ENV_PATH}"
chmod 0444 "${BUILDKITE_ENV_PATH}"
export TMPDIR="${fixtures}"
source "${fixtures}/stage-volume-env.sh"
test "$(wc -l < "${BUILDKITE_ENV_PATH}" | tr -d ' ')" = 1
env -i PATH="$PATH" TUIST_RUNNER_JOB_ENV="${BUILDKITE_JOB_ENV_PATH}" TUIST_RUNNER_STATE_DIR="${fixtures}/state" \
  bash -ec 'source buildkite-hooks/environment; test "$EXISTING_BUILD_SETTING" = preserved; test "$TUIST_CACHE_VOLUME_URL" = "http://runner-cache-volumes:8090"; test "$TUIST_CACHE_VOLUME_POD" = "pod-test"; test "$TUIST_CACHE_VOLUME_UID" = "uid-test"'
echo "ok: Buildkite restores cache-volume routing after environment sanitization"

env -i PATH="$PATH" TUIST_RUNNER_JOB_ENV="${fixtures}/missing-env" TUIST_RUNNER_STATE_DIR="${fixtures}/state" \
  NODE_OPTIONS=--max-old-space-size=512 \
  bash -ec 'source buildkite-hooks/environment; test "$NODE_OPTIONS" = "--max-old-space-size=512 --use-openssl-ca"; test "$SSL_CERT_FILE" = /etc/ssl/certs/ca-certificates.crt; test "$PIP_CERT" = "$SSL_CERT_FILE"; test "$REQUESTS_CA_BUNDLE" = "$SSL_CERT_FILE"'
echo "ok: Buildkite jobs restore image trust settings without losing Node options"

env -i PATH="$PATH" TUIST_RUNNER_JOB_ENV="${fixtures}/missing-env" TUIST_RUNNER_STATE_DIR="${fixtures}/state" \
  NODE_OPTIONS=--max-old-space-size=512 \
  bash -ec 'source ../runner-image/buildkite-hooks/environment; test "$NODE_OPTIONS" = "--max-old-space-size=512 --use-openssl-ca"; test "$SSL_CERT_FILE" = /etc/ssl/cert.pem; test "$SSL_CERT_DIR" = /var/empty; test "$PIP_CERT" = "$SSL_CERT_FILE"; test "$REQUESTS_CA_BUNDLE" = "$SSL_CERT_FILE"'
echo "ok: macOS Buildkite jobs restore the guest PEM store and disable fallback CA directories"

# Run the production launch command with an agent stub. The standalone binary
# has no packaged config to supply a plugin checkout directory.
awk '/^  exec "\$\{AGENT_BIN\}\/buildkite-agent" start/ {
       copying = 1
       sub(/"\$\{AGENT_BIN\}\/buildkite-agent"/, "\"${BUILDKITE_AGENT_TEST_BINARY}\"")
     }
     copying { print }
     copying && /--disconnect-after-job$/ { exit }' run-job.sh > "${fixtures}/launch-buildkite.sh"
export BUILDKITE_AGENT_TEST_BINARY="${fixtures}/buildkite-agent"
export TUIST_RUNNER_STATE_DIR="${fixtures}/state"
export AGENT_SHARE=/usr/local/share/tuist
cat > "${BUILDKITE_AGENT_TEST_BINARY}" <<'AGENT'
#!/usr/bin/env bash
set -euo pipefail
plugins_path=
while [ "$#" -gt 0 ]; do
  if [ "$1" = --plugins-path ]; then
    plugins_path=$2
    shift
  fi
  shift
done
test -n "$plugins_path"
test "$plugins_path" = "${TUIST_RUNNER_STATE_DIR}/plugins"
mkdir -p "$plugins_path"
touch "$plugins_path/checkout-probe"
AGENT
chmod +x "${BUILDKITE_AGENT_TEST_BINARY}"
bash -eu "${fixtures}/launch-buildkite.sh"
test -f "${TUIST_RUNNER_STATE_DIR}/plugins/checkout-probe"
echo "ok: Buildkite receives a writable job-local plugin checkout directory"

# The hook mounts the job's cached checkout only where cache volumes are routed,
# and a failing client never fails the job.
rm -f "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo env -u TUIST_CACHE_VOLUME_URL bash -eu "${JOB_STARTED_HOOK}"
test ! -e "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo CHECKOUT_EXIT=1 bash -eu "${JOB_STARTED_HOOK}"
grep -qx -- "--checkout /home/runner/work/repo/repo" "${CHECKOUT_CALLS}"
echo "ok: the job-start hook asks for a cached checkout of the workspace"

# The hook moves dockerd onto a Docker cache volume only where the sidecar
# supports it, concurrently with the checkout, and a failing client never fails
# the job.
rm -f "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo env -u TUIST_DOCKER_CACHE bash -eu "${JOB_STARTED_HOOK}"
! grep -qx -- "--docker" "${CHECKOUT_CALLS}"
rm -f "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo TUIST_DOCKER_CACHE=1 CHECKOUT_EXIT=1 bash -eu "${JOB_STARTED_HOOK}"
grep -qx -- "--docker" "${CHECKOUT_CALLS}"
grep -qx -- "--checkout /home/runner/work/repo/repo" "${CHECKOUT_CALLS}"
echo "ok: the job-start hook asks for the Docker cache beside the checkout"

# The hook hands the host the job's OIDC token before any attach, only when the
# runner offers one, and a failing client never fails the job.
rm -f "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo env -u ACTIONS_ID_TOKEN_REQUEST_URL bash -eu "${JOB_STARTED_HOOK}"
! grep -qx -- "--prove-execution" "${CHECKOUT_CALLS}"
rm -f "${CHECKOUT_CALLS}"
GITHUB_WORKSPACE=/home/runner/work/repo/repo ACTIONS_ID_TOKEN_REQUEST_URL=https://token.example CHECKOUT_EXIT=1 bash -eu "${JOB_STARTED_HOOK}"
test "$(head -n 1 "${CHECKOUT_CALLS}")" = "--prove-execution"
grep -qx -- "--checkout /home/runner/work/repo/repo" "${CHECKOUT_CALLS}"
echo "ok: the job-start hook presents the job's OIDC token before attaching"

# A custom job image carries no Tuist agent: the controller copies the agent
# bundle into TUIST_AGENT_ROOT and the runner must start from there, with the
# image's own /usr/local and /home/runner untouched.
agent="${fixtures}/agent"
mkdir -p "${agent}/bin" "${agent}/actions-runner" "${fixtures}/relocated"
cat > "${agent}/actions-runner/run.sh" <<'RUNNER'
#!/usr/bin/env bash
printf '%s|%s|%s\n' "$PWD" "$*" "${PATH%%:*}" > "${RELOCATED_RESULT}"
RUNNER
chmod +x "${agent}/actions-runner/run.sh"
echo relocated-jit > "${fixtures}/relocated/jit"
echo '[]' > "${fixtures}/relocated/jit.setup-info"
(cd / && env -i PATH=/usr/bin:/bin HOME="${fixtures}" RELOCATED_RESULT="${fixtures}/relocated/result" \
  TUIST_AGENT_ROOT="${agent}" TUIST_RUNNER_JIT_PATH="${fixtures}/relocated/jit" \
  bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
rm -f /tmp/tuist-runner-job-started /tmp/tuist-runner-job-started-hook.sh /tmp/tuist-runner-watchdog.pid
test "$(cat "${fixtures}/relocated/result")" = "${agent}/actions-runner|--jitconfig relocated-jit --disableupdate|${agent}/bin"
test -f "${agent}/actions-runner/.setup_info"
echo "ok: a relocated agent root runs the runner from the agent bundle"
