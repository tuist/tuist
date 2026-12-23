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
awk '/^  run_executor buildkite-agent start/ {
       copying = 1
       sub(/run_executor buildkite-agent/, "\"${BUILDKITE_AGENT_TEST_BINARY}\"")
     }
     copying { print }
     copying && /--disconnect-after-job$/ { exit }' run-job.sh > "${fixtures}/launch-buildkite.sh"
export BUILDKITE_AGENT_TEST_BINARY="${fixtures}/buildkite-agent"
export TUIST_RUNNER_STATE_DIR="${fixtures}/state"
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

# The bundle has no Buildkite or Bitrise agent. A warm runner on Tuist's image
# starts from the bundle and must take both, and their hooks, from the image.
image="${fixtures}/image"
mkdir -p "${image}/bin" "${image}/jit"
for name in buildkite-agent bitrise-den-agent; do
  printf '#!/usr/bin/env bash\necho "%s $*" > "${AGENT_CALL}"\n' "${name}" > "${image}/bin/${name}"
done
chmod +x "${image}/bin/"*
printf 'BUILDKITE_AGENT_TOKEN=t\nBUILDKITE_AGENT_ACQUIRE_JOB=j\n' > "${image}/buildkite-env"
printf 'BITRISE_DEN_AGENT_INTRO_SECRET=s\n' > "${image}/bitrise-env"
for provider in buildkite bitrise; do
  rm -f "${image}"/jit/*
  cp "${image}/${provider}-env" "${image}/jit/jit.${provider}-env"
  (cd / && env -i PATH="${image}/bin:/usr/bin:/bin" HOME="${image}" TMPDIR="${image}" \
    TUIST_AGENT_ROOT="${agent}" TUIST_RUNNER_JIT_PATH="${image}/jit/jit" \
    TUIST_RUNNER_STATE_DIR="${image}/state" TUIST_RUNNER_SHELL_WORKDIR="${image}/work" \
    AGENT_CALL="${image}/${provider}-call" bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
done
grep -q '^buildkite-agent start .*--hooks-path /usr/local/share/tuist/buildkite-hooks ' "${image}/buildkite-call"
grep -q '^bitrise-den-agent connect ' "${image}/bitrise-call"
grep -qF 'do_on_build_start: /usr/local/share/tuist/bitrise-hooks/build-start' "${image}/.bitrise/agent-config.yml"
rm -f /tmp/tuist-bitrise-agent.log /tmp/tuist-runner-job-started /tmp/tuist-runner-watchdog.pid
echo "ok: with the agent bundle, Buildkite and Bitrise jobs start the image's own agents and hooks"

# Every provider's executor runs as a child, so the job's caches are handed
# back after it exits, with its exit code kept. The client stub records whether
# the executor had already finished when each teardown step ran.
teardown="${fixtures}/teardown"
mkdir -p "${teardown}/bin" "${teardown}/jit"
cat > "${teardown}/bin/tuist-cache-volume" <<'CLIENT'
#!/usr/bin/env bash
if [ -e "${EXECUTOR_DONE}" ]; then state=after; else state=during; fi
printf '%s %s\n' "$1" "${state}" >> "${TEARDOWN_CALLS}"
CLIENT
cat > "${teardown}/executor" <<'EXECUTOR'
#!/usr/bin/env bash
if [ -n "${EXECUTOR_STRAGGLER:-}" ]; then
  # Exits at once, leaving a process that stops only when told and one that
  # ignores SIGTERM and has to be killed; with "setsid", in their own sessions.
  launch=()
  [ "${EXECUTOR_STRAGGLER}" = setsid ] && launch=(setsid)
  "${launch[@]}" bash -c 'trap "sleep 0.5; touch \"${EXECUTOR_DONE}\"; exit 0" TERM; sleep 30 & wait' &
  "${launch[@]}" bash -c 'trap "" TERM; sleep 30' &
  sleep 0.2
  exit 7
fi
if [ -n "${EXECUTOR_READY:-}" ]; then
  # Cancelling takes a moment and ends with the executor's own code, not 143.
  # The signal that started it is recorded.
  cancel() { echo "$1" > "${EXECUTOR_DONE}.signal"; sleep 1; touch "${EXECUTOR_DONE}"; exit 42; }
  trap 'cancel TERM' TERM
  trap 'cancel QUIT' QUIT
  touch "${EXECUTOR_READY}"
  sleep 30 &
  wait
fi
touch "${EXECUTOR_DONE}"
exit "${EXECUTOR_EXIT:-0}"
EXECUTOR
chmod +x "${teardown}/bin/tuist-cache-volume" "${teardown}/executor"
for name in tuist-job-runner tuist-gitlab-runner buildkite-agent bitrise-den-agent; do
  ln -sf ../executor "${teardown}/bin/${name}"
done
mkdir -p "${teardown}/state"
printf '{}\n' > "${teardown}/state/.tuist-checkout.json"

run_provider() { # staged-file contents...
  rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done"
  "$@"
  set +e
  (cd / && env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
    TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_RUNNER_STATE_DIR="${teardown}/bk" \
    TUIST_RUNNER_SHELL_WORKDIR="${teardown}/work" TMPDIR="${teardown}" \
    TUIST_DOCKER_CACHE=1 TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" \
    EXECUTOR_EXIT=7 bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
  provider_rc=$?
  set -e
}
stage_api() { echo '{}' > "${teardown}/jit/jit.api-job.json"; }
stage_gitlab() { echo '{}' > "${teardown}/jit/jit.gitlab.json"; }
stage_buildkite() { printf 'BUILDKITE_AGENT_TOKEN=t\nBUILDKITE_AGENT_ACQUIRE_JOB=j\n' > "${teardown}/jit/jit.buildkite-env"; }
stage_bitrise() { printf 'BITRISE_DEN_AGENT_INTRO_SECRET=s\n' > "${teardown}/jit/jit.bitrise-env"; }
for provider in api gitlab buildkite bitrise; do
  run_provider "stage_${provider}"
  test "${provider_rc}" = 7
  printf -- '--docker-teardown after\n' | cmp - "${teardown}/calls"
done
echo "ok: API, GitLab, Buildkite and Bitrise jobs hand back their Docker cache after the executor, keeping its exit code, and export no checkout"

# With cache volumes routed, every provider also hands back its volumes, after
# the Docker teardown removed the containers that could still hold them.
rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done"
stage_api
set +e
(cd / && env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
  TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_RUNNER_STATE_DIR="${teardown}/bk" \
  TUIST_RUNNER_SHELL_WORKDIR="${teardown}/work" TMPDIR="${teardown}" \
  TUIST_DOCKER_CACHE=1 TUIST_CACHE_VOLUME_URL=http://127.0.0.1:1 TEARDOWN_CALLS="${teardown}/calls" \
  EXECUTOR_DONE="${teardown}/done" EXECUTOR_EXIT=7 bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
provider_rc=$?
set -e
test "${provider_rc}" = 7
printf -- '--checkout during\n--docker-teardown after\n--volume-teardown after\n--checkout-export after\n' | cmp - "${teardown}/calls"
echo "ok: an API job with cache volumes routed mounts its cached checkout first, then hands its volumes back after its Docker cache and exports its checkout"

# A Bitrise build gets the routing in the job env file its step reads, since
# what the agent passes through to a build is not documented.
rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done" "${teardown}/.bitrise/tuist-runner-job.env"
stage_bitrise
set +e
(cd / && env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
  TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_RUNNER_STATE_DIR="${teardown}/bk" \
  TUIST_RUNNER_SHELL_WORKDIR="${teardown}/work" TMPDIR="${teardown}" \
  TUIST_CACHE_VOLUME_URL=http://127.0.0.1:1 TUIST_CACHE_VOLUME_POD=pod-1 TUIST_CACHE_VOLUME_UID=uid-1 \
  TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" EXECUTOR_EXIT=7 \
  bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
provider_rc=$?
set -e
test "${provider_rc}" = 7
printf -- '--volume-teardown after\n' | cmp - "${teardown}/calls"
grep -Fx 'TUIST_CACHE_VOLUME_URL=http://127.0.0.1:1' "${teardown}/.bitrise/tuist-runner-job.env" >/dev/null
grep -Fx 'TUIST_CACHE_VOLUME_POD=pod-1' "${teardown}/.bitrise/tuist-runner-job.env" >/dev/null
grep -Fx 'TUIST_CACHE_VOLUME_UID=uid-1' "${teardown}/.bitrise/tuist-runner-job.env" >/dev/null
rm -f /tmp/tuist-bitrise-agent.log /tmp/tuist-runner-job-started /tmp/tuist-runner-watchdog.pid
echo "ok: a Bitrise build's job env file carries the cache volume routing and the build hands its volumes back"

# Pod deletion's SIGTERM reaches the executor, the teardown waits for it to
# finish cancelling instead of racing it, and its own exit code is kept.
for provider in api gitlab buildkite bitrise; do
  rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done" "${teardown}/ready"
  "stage_${provider}"
  (cd / && exec env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
    TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_RUNNER_STATE_DIR="${teardown}/bk" \
    TUIST_RUNNER_SHELL_WORKDIR="${teardown}/work" TMPDIR="${teardown}" TUIST_DOCKER_CACHE=1 \
    TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" \
    EXECUTOR_READY="${teardown}/ready" bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1) &
  job_pid=$!
  for _ in $(seq 1 100); do [ -e "${teardown}/ready" ] && break; sleep 0.1; done
  test -e "${teardown}/ready"
  kill -TERM "${job_pid}"
  set +e
  wait "${job_pid}"
  provider_rc=$?
  set -e
  test "${provider_rc}" = 42
  printf -- '--docker-teardown after\n' | cmp - "${teardown}/calls"
  # buildkite-agent only finishes the job on SIGTERM; SIGQUIT cancels it.
  expected=TERM
  [ "${provider}" = buildkite ] && expected=QUIT
  test "$(cat "${teardown}/done.signal")" = "${expected}"
done
rm -f /tmp/tuist-bitrise-agent.log /tmp/tuist-runner-job-started /tmp/tuist-runner-watchdog.pid
echo "ok: pod deletion cancels every provider's job (Buildkite by SIGQUIT) and the teardown runs once it has exited"

# A SIGTERM during setup, before any executor starts, is held and stops the
# executor as soon as it starts; the job still hands back its caches. The `id`
# stub stands in for setup work and announces that setup is under way.
rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done" "${teardown}/ready"
cat > "${teardown}/bin/id" <<'ID'
#!/usr/bin/env bash
touch "${SETUP_STARTED}"
sleep 1
echo 1000
ID
chmod +x "${teardown}/bin/id"
stage_gitlab
SECONDS=0
(cd / && exec env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
  TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_DOCKER_CACHE=1 TMPDIR="${teardown}" \
  TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" \
  EXECUTOR_READY="${teardown}/ready" SETUP_STARTED="${teardown}/setup" \
  bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1) &
job_pid=$!
for _ in $(seq 1 100); do [ -e "${teardown}/setup" ] && break; sleep 0.1; done
test -e "${teardown}/setup"
kill -TERM "${job_pid}"
set +e
wait "${job_pid}"
provider_rc=$?
set -e
rm -f "${teardown}/bin/id" "${teardown}/setup"
# The executor may die before installing its own handler, so either code fits.
case "${provider_rc}" in 42 | 143) ;; *) false ;; esac
test "${SECONDS}" -lt 10
test "$(cut -d' ' -f1 "${teardown}/calls")" = "--docker-teardown"
echo "ok: a SIGTERM during setup is held, stops the executor at once, and the teardown still runs"

# What a job leaves in its executor's process group is stopped before the
# teardown, within the sweep's few seconds.
rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done"
stage_api
SECONDS=0
set +e
(cd / && exec env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
  TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_DOCKER_CACHE=1 TMPDIR="${teardown}" \
  TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" EXECUTOR_STRAGGLER=1 \
  bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
provider_rc=$?
set -e
test "${provider_rc}" = 7
test "${SECONDS}" -lt 5
printf -- '--docker-teardown after\n' | cmp - "${teardown}/calls"
echo "ok: processes left in the executor's group are stopped before the teardown"

# In the container, as PID 1, the sweep reaches every leftover process, also
# ones that started their own session. Needs an unprivileged PID namespace.
if unshare --user --map-root-user --pid --fork --mount-proc true 2>/dev/null; then
  rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done"
  stage_api
  SECONDS=0
  set +e
  (cd / && exec unshare --user --map-root-user --pid --fork --mount-proc env -i PATH=/usr/bin:/bin \
    HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" \
    TUIST_DOCKER_CACHE=1 TMPDIR="${teardown}" TEARDOWN_CALLS="${teardown}/calls" \
    EXECUTOR_DONE="${teardown}/done" EXECUTOR_STRAGGLER=setsid \
    bash -c 'echo $$ > "$1"; exec bash "$2"' sh "${teardown}/pid1" "${OLDPWD}/run-job.sh" >/dev/null 2>&1)
  provider_rc=$?
  set -e
  test "$(cat "${teardown}/pid1")" = 1
  test "${provider_rc}" = 7
  test "${SECONDS}" -lt 5
  printf -- '--docker-teardown after\n' | cmp - "${teardown}/calls"
  echo "ok: as PID 1 the teardown waits for leftovers in other sessions too"
else
  echo "skip: no unprivileged PID namespace; the PID 1 sweep is untested here"
fi

# GitHub: run.sh as actions/runner ships it in RUNNER_MANUALLY_TRAP_SIG mode
# puts the Listener in its own group, turns its first signal into the
# Listener's SIGINT cancel, then drops its trap and waits. The Listener here
# cancels on SIGINT only. A second SIGTERM (pod deletion after the idle
# watchdog) must not reach run.sh, or it dies mid-cancel and the teardown races
# the Listener.
mkdir -p "${teardown}/actions-runner"
cat > "${teardown}/actions-runner/run.sh" <<'RUNNER'
#!/usr/bin/env bash
[ "${RUNNER_MANUALLY_TRAP_SIG:-}" = 1 ] || exit 99
set -m
trap 'kill -INT -$PID' INT TERM
"$(dirname "$0")/listener" &
PID=$!
wait $PID
trap - INT TERM
wait $PID
exit $?
RUNNER
cat > "${teardown}/actions-runner/listener" <<'LISTENER'
#!/usr/bin/env bash
trap 'kill "${sleeper}"; sleep 1; touch "${EXECUTOR_DONE}"; exit 42' INT
touch "${EXECUTOR_READY}"
sleep 30 &
sleeper=$!
wait
exit 7
LISTENER
chmod +x "${teardown}/actions-runner/run.sh" "${teardown}/actions-runner/listener"
rm -f "${teardown}"/jit/* "${teardown}/calls" "${teardown}/done" "${teardown}/ready"
echo jit > "${teardown}/jit/jit"
SECONDS=0
(cd / && exec env -i PATH=/usr/bin:/bin HOME="${teardown}" TUIST_AGENT_ROOT="${teardown}" \
  TUIST_RUNNER_JIT_PATH="${teardown}/jit/jit" TUIST_DOCKER_CACHE=1 TMPDIR="${teardown}" \
  TEARDOWN_CALLS="${teardown}/calls" EXECUTOR_DONE="${teardown}/done" \
  EXECUTOR_READY="${teardown}/ready" bash "${OLDPWD}/run-job.sh" >/dev/null 2>&1) &
job_pid=$!
for _ in $(seq 1 100); do [ -e "${teardown}/ready" ] && break; sleep 0.1; done
test -e "${teardown}/ready"
kill -TERM "${job_pid}"
sleep 0.3
kill -TERM "${job_pid}"
set +e
wait "${job_pid}"
provider_rc=$?
set -e
rm -f /tmp/tuist-runner-job-started /tmp/tuist-runner-job-started-hook.sh /tmp/tuist-runner-watchdog.pid
test "${provider_rc}" = 42
test "${SECONDS}" -lt 10
printf -- '--docker-teardown after\n--checkout-export after\n' | cmp - "${teardown}/calls"
echo "ok: on GitHub two SIGTERMs give the Listener one SIGINT cancel, and the teardown waits for it"

