#!/usr/bin/env bash
# Entrypoint for the `runner` main container in the token-isolation
# Pod shape. This container holds NO ServiceAccount token: the
# sibling `poller` init container is the one that claims a job and
# mints the JIT, then stages it on a shared emptyDir. kubelet only
# starts this container after the poller init container has exited,
# so by the time we run here the JIT (if any) is already fully
# written — there is nothing to poll or wait for.
#
# This is the half of dispatch-poll.sh that runs the actual job,
# split into its own credential-free container so untrusted workflow
# code never shares a process namespace with the dispatch token.
#
#   JIT present → run ./run.sh --jitconfig <jit> --disableupdate
#                 (single job, ephemeral, no auto-upgrade).
#   JIT absent  → the poller exited without a claim (HTTP 410 stale
#                 image, or an auth/transport abort). Nothing to run;
#                 exit 0 so the Pod completes and the RunnerPool
#                 reconciler replaces it.

set -uo pipefail

# Every provider's executor runs as a child rather than being exec'ed, so
# post_job runs after it. This script is the container's PID 1, which ignores
# any signal it has no handler for, so the forwarding trap is installed first;
# a signal that arrives before an executor starts is held and forwarded as
# soon as it does. Only the first signal is forwarded: a second one (pod
# deletion after the idle watchdog, or the reverse) would kill GitHub's run.sh,
# which drops its trap after the first, mid-cancel.
# executor_stop_signal is what makes the executor cancel its job now: SIGTERM
# for most, but buildkite-agent takes a first SIGTERM as "finish the job, then
# stop", which outlives the pod's grace period, and cancels on SIGQUIT.
executor_pid=""
executor_stop_signal=TERM
signal_pending=""
forward_signal() {
  [ -n "${signal_pending}" ] && return
  signal_pending=1
  [ -n "${executor_pid}" ] && kill "-${executor_stop_signal}" "${executor_pid}" 2>/dev/null || true
}
trap forward_signal TERM INT

# Starts an executor in the background, in its own process group: with job
# control on, it does not inherit SIGINT as ignored (the Actions runner cancels
# on SIGINT), and wait_executor can find what it leaves behind.
start_executor() { # command...
  set -m
  "$@" &
  executor_pid=$!
  set +m
  [ -n "${signal_pending}" ] && kill "-${executor_stop_signal}" "${executor_pid}" 2>/dev/null || true
}

# Whether anything the job started is still running once its executor has
# exited. As the container's PID 1 that is every other process in the
# container, whatever group or session it put itself in; elsewhere (tests)
# only the executor's group.
leftovers() {
  if [ "$$" = 1 ]; then
    local p
    for p in /proc/[0-9]*; do
      [ "${p#/proc/}" = 1 ] || return 0
    done
    return 1
  fi
  kill -0 -- "-${executor_pid}" 2>/dev/null
}
signal_leftovers() { # signal
  if [ "$$" = 1 ]; then
    kill "-$1" -1 2>/dev/null
    # Steps may have run processes as root through sudo; bounded, since the job
    # could have replaced sudo.
    [ "$(id -u)" = 0 ] || timeout 5 sudo -n kill "-$1" -1 2>/dev/null
  else
    kill "-$1" -- "-${executor_pid}" 2>/dev/null
  fi
  return 0
}

# Waits until the executor and its process group are gone, and leaves its exit
# code in rc. `wait` returns as soon as a trapped signal arrives (128+15);
# returning then would let this script exit and the runtime SIGKILL the
# executor mid-cleanup, while under exec it had the full grace period to cancel
# and report. What the job left running (leftovers) gets 3s after a SIGTERM and
# is then killed, so nothing of the job writes while post_job runs, and the
# sweep does not eat the pod's grace period. Containers the job started live in
# the DinD sidecar; --docker-teardown removes them.
wait_executor() {
  wait "${executor_pid}"
  rc=$?
  while kill -0 "${executor_pid}" 2>/dev/null; do
    wait "${executor_pid}"
    rc=$?
  done
  if leftovers; then
    signal_leftovers CONT
    signal_leftovers TERM
    for _ in $(seq 1 30); do
      leftovers || break
      sleep 0.1
    done
    signal_leftovers KILL
  fi
  executor_pid=""
}

# Hold job steps at RLIMIT_NOFILE 1048576 whatever the Kata guest hands out:
# Kata 4.4's guest gives soft=hard=2^30, and runtimes that size tables from
# the limit then allocate at start (every BEAM took about 2.1 GB for its port
# table, so a few Mix processes ran an 8 GB runner out of memory). Lowering
# needs no privilege; a guest below the limit keeps its own.
ulimit -n 1048576 2>/dev/null || true

JIT_PATH=${TUIST_RUNNER_JIT_PATH:-/var/lib/tuist-runner/jit}

# Where Tuist's runner agent lives. The stock runner image carries it under
# /usr/local and /home/runner/actions-runner. A job image the customer chose
# does not: the controller copies the agent image's bundle into a volume and
# names it in TUIST_AGENT_ROOT, so the image itself runs unchanged.
if [ -n "${TUIST_AGENT_ROOT:-}" ]; then
  AGENT_BIN="${TUIST_AGENT_ROOT}/bin"
  AGENT_SHARE="${TUIST_AGENT_ROOT}/share"
  RUNNER_ROOT="${TUIST_AGENT_ROOT}/actions-runner"
  # The job's checkout and Docker cache state, kept outside the image's home
  # (tuist-cache-volume's runnerStateFile).
  STATE_HOME="${TUIST_AGENT_ROOT}/state"
  export PATH="${AGENT_BIN}:${PATH}"
  # The Actions runner is .NET and aborts at start without ICU, which stock
  # Ubuntu and Debian images lack. Only those images get invariant
  # globalization: the runner hands its environment to the job's steps.
  if ! compgen -G "/usr/lib/*/libicuuc.so.*" >/dev/null && ! compgen -G "/usr/lib/libicuuc.so.*" >/dev/null; then
    export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT="${DOTNET_SYSTEM_GLOBALIZATION_INVARIANT:-1}"
  fi
  # Most images run as root, which the runner refuses without this. Their
  # jobs run as root then, as GitHub's container jobs do, inside the VM. An
  # image that sets its own USER keeps it.
  if [ "$(id -u)" = 0 ]; then
    export RUNNER_ALLOW_RUNASROOT=1
  fi
  # Stock images such as ubuntu:24.04 ship no CA bundle, so the runner could
  # not reach GitHub. They get the agent's, which the job's steps inherit.
  if [ -z "${SSL_CERT_FILE:-}" ] && [ ! -s /etc/ssl/certs/ca-certificates.crt ] \
    && [ ! -s /etc/pki/tls/certs/ca-bundle.crt ] && [ ! -s /etc/ssl/cert.pem ]; then
    export SSL_CERT_FILE="${AGENT_SHARE}/ca-certificates.crt"
  fi
else
  AGENT_BIN=/usr/local/bin
  RUNNER_ROOT=/home/runner/actions-runner
  STATE_HOME=/home/runner
fi
# The Buildkite and Bitrise agents and their hooks ship in Tuist's runner image
# alone, not in the agent bundle, and a warm runner of that image can start from
# the bundle. So those jobs take the agent from PATH and the hooks from the
# image's /usr/local/share/tuist, never from AGENT_BIN.

# Dispatch is the only source of this attestation. An untrusted job receives
# no grant and must not inherit one from the image environment.
unset TUIST_CACHE_SIGNING_GRANT
if [ -s "${JIT_PATH}.cache-grant" ]; then
  export TUIST_CACHE_SIGNING_GRANT="$(cat "${JIT_PATH}.cache-grant")"
fi

# Optional: route the job's Tuist cache at the account's per-job
# endpoint when dispatch-poll.sh staged one. The CLI honors
# TUIST_CACHE_ENDPOINT as a cache-endpoint override; exporting before
# launch propagates it to the runner process. The job-start hook below
# also publishes it to GitHub's job environment for container steps.
# Falls back to default cache resolution when the file is absent.
CACHE_ENDPOINT_PATH="${JIT_PATH}.cache-endpoint"
if [ -s "${CACHE_ENDPOINT_PATH}" ]; then
  cache_endpoint="$(cat "${CACHE_ENDPOINT_PATH}")"
  if [ -n "${cache_endpoint}" ]; then
    echo "$(date -u +%FT%TZ) run-job: routing cache to runner-local endpoint ${cache_endpoint}"
    export TUIST_CACHE_ENDPOINT="${cache_endpoint}"
  fi
fi

CACHE_VOLUME_BIN="${AGENT_BIN}/tuist-cache-volume"
CHECKOUT_STATE="${STATE_HOME}/.tuist-checkout.json"

# Hands the job's caches back to the host once its executor has exited,
# whichever CI provider ran it. After the job and outside its billed time; it
# never affects the exit code. Each step does nothing when the job attached
# nothing it covers.
post_job() { # [checkout]
  # Clean the job's Docker cache volume and hand it back, or report that a job
  # without one used Docker.
  if [ "${TUIST_DOCKER_CACHE:-}" = "1" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
    "${CACHE_VOLUME_BIN}" --docker-teardown || true
  fi
  # Unmount the job's cache volumes, which the mount broker loop-mounted in
  # this VM, and report each beside its image; the host publishes none without.
  if [ -n "${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
    "${CACHE_VOLUME_BIN}" --volume-teardown || true
  fi
  # Hand the host what the job's checkout added; the host verifies it and
  # builds the next cached checkout from it. Only GitHub and API jobs get a
  # checkout grant, and the state file is job-writable, so other providers skip
  # it rather than pack a tree the host will refuse.
  if [ "${1:-}" = checkout ] && [ -s "${CHECKOUT_STATE}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
    "${CACHE_VOLUME_BIN}" --checkout-export || true
  fi
}

run_executor() {
  start_executor "$@"
  wait_executor
}

if [ -s "${JIT_PATH}.api-job.json" ]; then
  [ -x "${AGENT_BIN}/vitals.sh" ] && "${AGENT_BIN}/vitals.sh" &
  api_builds="${TUIST_RUNNER_SHELL_WORKDIR:-/home/runner/work}"
  api_checkout="${api_builds}/checkout"
  api_export=""
  # Mount the repository's cached checkout where tuist-job-runner checks out,
  # so its fetch sends only what changed since the host's master. The host
  # decides whether there is one; any miss leaves the directory empty and the
  # job clones as before.
  if [ -n "${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
    "${CACHE_VOLUME_BIN}" --checkout "${api_checkout}" || true
    api_export=checkout
  fi
  run_executor "${AGENT_BIN}/tuist-job-runner" --job-file "${JIT_PATH}.api-job.json" \
    --builds-dir "${api_builds}" --checkout-dir "${api_checkout}"
  post_job ${api_export:+"${api_export}"}
  exit "${rc}"
fi

if [ -s "${JIT_PATH}.gitlab.json" ]; then
  [ -x "${AGENT_BIN}/vitals.sh" ] && "${AGENT_BIN}/vitals.sh" &
  run_executor "${AGENT_BIN}/tuist-gitlab-runner" --job-file "${JIT_PATH}.gitlab.json" \
    --builds-dir "${TUIST_RUNNER_SHELL_WORKDIR:-/home/runner/work}"
  post_job
  exit "${rc}"
fi

BITRISE_ENV_PATH="${JIT_PATH}.bitrise-env"

# Bitrise branch. The den agent connects to the claimed build's pool with
# the staged intro secret, and Bitrise hands it any build of that pool, so,
# as on GitHub, it can wait for a build a sibling already took.
# `--single-task` stops it after its first build and the idle watchdog stops
# one that never gets one. The build start hook named in the agent config
# reports the build the agent took and latches the watchdog.
if [ -s "${BITRISE_ENV_PATH}" ]; then
  set -a
  # shellcheck disable=SC1090
  source "${BITRISE_ENV_PATH}"
  set +a

  if [ -z "${BITRISE_DEN_AGENT_INTRO_SECRET:-}" ]; then
    echo "$(date -u +%FT%TZ) run-job: bitrise env staged but incomplete; aborting"
    exit 1
  fi

  BITRISE_HOME="${HOME:-/home/runner}/.bitrise"
  BITRISE_JOB_STARTED_MARKER=/tmp/tuist-runner-job-started
  BITRISE_WATCHDOG_PID_FILE=/tmp/tuist-runner-watchdog.pid
  rm -f "${BITRISE_JOB_STARTED_MARKER}" "${BITRISE_WATCHDOG_PID_FILE}"
  mkdir -p "${BITRISE_HOME}" "${TUIST_RUNNER_SHELL_WORKDIR:-/home/runner/work}/bitrise"
  cat >"${BITRISE_HOME}/agent-config.yml" <<AGENT_CONFIG
bitrise_dirs:
  BITRISE_DATA_HOME_DIR: ${TUIST_RUNNER_SHELL_WORKDIR:-/home/runner/work}/bitrise
hooks:
  do_on_build_start: /usr/local/share/tuist/bitrise-hooks/build-start
AGENT_CONFIG
  (
    umask 077
    {
      printf 'TUIST_RUNNER_REPORT_TOKEN=%s\n' "${TUIST_RUNNER_REPORT_TOKEN:-}"
      printf 'TUIST_RUNNER_REPORT_URL=%s\n' "${TUIST_RUNNER_REPORT_URL:-}"
      printf 'TUIST_RUNNER_JOB_STARTED_MARKER=%s\n' "${BITRISE_JOB_STARTED_MARKER}"
      printf 'TUIST_RUNNER_WATCHDOG_PID_FILE=%s\n' "${BITRISE_WATCHDOG_PID_FILE}"
      # Pod-local cache volume routing for the cache-volume step, which reads
      # it from here when the agent did not pass it through to the build.
      for volume_var in TUIST_CACHE_VOLUME_URL TUIST_CACHE_VOLUME_POD TUIST_CACHE_VOLUME_UID; do
        if [ -n "${!volume_var:-}" ]; then
          printf '%s=%s\n' "${volume_var}" "${!volume_var}"
        fi
      done
    } >"${BITRISE_HOME}/tuist-runner-job.env"
  ) || echo "$(date -u +%FT%TZ) run-job: failed to stage the bitrise job env; the build will run unattributed"
  unset TUIST_RUNNER_REPORT_TOKEN

  if [ -x "${AGENT_BIN}/vitals.sh" ]; then
    "${AGENT_BIN}/vitals.sh" &
  fi

  # The agent logs `Current task` the moment Bitrise assigns it a build,
  # seconds before the build start hook runs, so that line latches the
  # watchdog too. Its output is teed so it still reaches the Pod logs.
  BITRISE_AGENT_LOG=/tmp/tuist-bitrise-agent.log
  : >"${BITRISE_AGENT_LOG}"

  echo "$(date -u +%FT%TZ) run-job: connecting bitrise agent"
  start_executor bitrise-den-agent connect \
    --server https://exec.bitrise.io \
    --single-task \
    --tracking-id "$(hostname)" > >(tee -a "${BITRISE_AGENT_LOG}") 2>&1
  agent_pid="${executor_pid}"
  unset BITRISE_DEN_AGENT_INTRO_SECRET

  idle_timeout="${TUIST_RUNNER_IDLE_TIMEOUT_SECONDS:-0}"
  if [ "${idle_timeout}" -gt 0 ] 2>/dev/null; then
    (
      waited=0
      while [ "${waited}" -lt "${idle_timeout}" ]; do
        [ -e "${BITRISE_JOB_STARTED_MARKER}" ] && exit 0
        grep -q '"msg":"Current task' "${BITRISE_AGENT_LOG}" 2>/dev/null && exit 0
        kill -0 "${agent_pid}" 2>/dev/null || exit 0
        sleep 1
        waited=$((waited + 1))
      done
      grep -q '"msg":"Current task' "${BITRISE_AGENT_LOG}" 2>/dev/null && exit 0
      echo "$(date -u +%FT%TZ) run-job: no bitrise build assigned within ${idle_timeout}s; terminating idle agent"
      kill -TERM $$ 2>/dev/null || true # forward_signal, so it is sent once
    ) &
    printf '%s' "$!" >"${BITRISE_WATCHDOG_PID_FILE}" 2>/dev/null || true
  fi

  wait_executor
  echo "$(date -u +%FT%TZ) run-job: bitrise agent exited ${rc}"
  post_job
  exit "${rc}"
fi

BUILDKITE_ENV_PATH="${JIT_PATH}.buildkite-env"

# Buildkite branch. The poller stages a credential file instead of a JIT
# when the claimed job came from a customer's Buildkite cluster.
#
# None of the GitHub idle-watchdog machinery below applies here. An
# acquisition token names one job UUID, so the assignment already
# happened server-side before this container started: the agent either
# takes that job or exits. There is no window in which a registered agent
# waits to be given work, which is the whole hazard that watchdog bounds.
if [ -s "${BUILDKITE_ENV_PATH}" ]; then
  set -a
  # shellcheck disable=SC1090
  source "${BUILDKITE_ENV_PATH}"
  set +a

  if [ -z "${BUILDKITE_AGENT_TOKEN:-}" ] || [ -z "${BUILDKITE_AGENT_ACQUIRE_JOB:-}" ]; then
    echo "$(date -u +%FT%TZ) run-job: buildkite env staged but incomplete; aborting"
    exit 1
  fi

  # The poller-owned file is read-only to the runner. Make a private copy
  # before adding pod-local routing for the agent's sanitized environment.
  BUILDKITE_JOB_ENV_PATH=$(mktemp "${TMPDIR:-/tmp}/tuist-buildkite-env.XXXXXX")
  cat "${BUILDKITE_ENV_PATH}" > "${BUILDKITE_JOB_ENV_PATH}"
  for volume_var in TUIST_CACHE_VOLUME_URL TUIST_CACHE_VOLUME_POD TUIST_CACHE_VOLUME_UID; do
    if [ -n "${!volume_var:-}" ]; then
      printf 'export %s=%q\n' "$volume_var" "${!volume_var}" >> "${BUILDKITE_JOB_ENV_PATH}"
    fi
  done

  # The hooks read their settings from here rather than from the
  # environment: the agent sanitizes the job environment, so what this
  # process exports does not necessarily reach a hook.
  export TUIST_RUNNER_JOB_ENV="${BUILDKITE_JOB_ENV_PATH}"
  export TUIST_RUNNER_STATE_DIR="${TUIST_RUNNER_STATE_DIR:-/tmp/tuist-runner}"
  mkdir -p "${TUIST_RUNNER_STATE_DIR}" 2>/dev/null || true

  if [ -x "${AGENT_BIN}/vitals.sh" ]; then
    "${AGENT_BIN}/vitals.sh" &
  fi

  echo "$(date -u +%FT%TZ) run-job: acquiring buildkite job ${BUILDKITE_AGENT_ACQUIRE_JOB}"
  executor_stop_signal=QUIT
  run_executor buildkite-agent start \
    --name "$(hostname)" \
    --hooks-path /usr/local/share/tuist/buildkite-hooks \
    --plugins-path "${TUIST_RUNNER_STATE_DIR}/plugins" \
    --build-path "${TUIST_RUNNER_SHELL_WORKDIR:-/home/runner/work}" \
    --enable-job-log-tmpfile \
    --job-log-path "${TUIST_RUNNER_STATE_DIR}" \
    --disconnect-after-job
  post_job
  exit "${rc}"
fi

if [ ! -s "${JIT_PATH}" ]; then
  echo "$(date -u +%FT%TZ) run-job: no JIT staged at ${JIT_PATH}; nothing to run"
  exit 0
fi

jit="$(cat "${JIT_PATH}")"
# Fail closed: -s above proved the file is non-empty, but a failed
# read (I/O error, racing truncation) must not feed an empty
# --jitconfig into the runner, which would fail to register and
# silently burn the already-claimed job. Abort visibly instead.
if [ -z "${jit}" ]; then
  echo "$(date -u +%FT%TZ) run-job: JIT at ${JIT_PATH} unreadable/empty; aborting"
  exit 1
fi
echo "$(date -u +%FT%TZ) run-job: JIT staged, starting runner"
# The runner prints `.setup_info` as groups in the job's "Set up job"
# step; the poller stages the server's group, which links the job to its
# Tuist dashboard page.
if [ -s "${JIT_PATH}.setup-info" ]; then
  cp "${JIT_PATH}.setup-info" "${RUNNER_ROOT}/.setup_info" 2>/dev/null ||
    echo "$(date -u +%FT%TZ) run-job: could not install setup info; the job will run without the Tuist link"
fi
# Forensic vitals for this job's lifetime. Backgrounded so it keeps
# sampling until the container (and microVM) dies; its last line
# before a mid-job death lands in the Pod logs, the only trail left
# once the VM is reaped. Guarded so a missing script (older image)
# never blocks the runner.
if [ -x "${AGENT_BIN}/vitals.sh" ]; then
  "${AGENT_BIN}/vitals.sh" &
fi

# Idle watchdog. GitHub assigns a queued job to any label-eligible
# runner, not necessarily the one the server minted for it, so this
# runner can register and then wait indefinitely for a job GitHub ran
# on a sibling. The watchdog terminates it after
# TUIST_RUNNER_IDLE_TIMEOUT_SECONDS so the Pod completes and the
# reconciler recycles it. A runner holding a job has written the
# JOB_STARTED marker (via the runner's own hook) and is never touched.
# 0 / unset disables the watchdog.
# The job-start signal must be irreversible: everything under /tmp is
# writable by the workflow, so a job that removes the marker (a broad
# `rm -rf /tmp/*` cleanup step is enough) must not be able to make
# itself look idle and get killed mid-run. Two independent latches:
#
#   1. The hook kills the watchdog outright. It runs before any workflow
#      step, so by the time job code executes there is no watchdog left
#      to mislead — deleting anything afterwards is inert.
#   2. The watchdog polls for the marker and exits the moment it sees
#      it, rather than reading it once at the deadline. This covers the
#      hook failing to resolve the pid, and once it has exited a later
#      deletion cannot bring it back.
#
# Neither latch can be undone from inside the job, which is the property
# that matters: the workflow can only ever make the watchdog give up
# earlier, never make it fire on a live job.
JOB_STARTED_MARKER=/tmp/tuist-runner-job-started
JOB_STARTED_HOOK=/tmp/tuist-runner-job-started-hook.sh
WATCHDOG_PID_FILE=/tmp/tuist-runner-watchdog.pid
rm -f "${JOB_STARTED_MARKER}" "${WATCHDOG_PID_FILE}"
cat >"${JOB_STARTED_HOOK}" <<HOOK
#!/usr/bin/env bash
# ACTIONS_RUNNER_HOOK_JOB_STARTED: the ephemeral runner runs this the
# instant GitHub hands it a job, before any workflow step. Cancel the
# idle watchdog permanently, then drop the marker as a backstop.
touch "${JOB_STARTED_MARKER}" 2>/dev/null || true
_wpid="\$(cat "${WATCHDOG_PID_FILE}" 2>/dev/null || true)"
[ -n "\${_wpid}" ] && kill "\${_wpid}" 2>/dev/null || true
# Docker job steps only receive GitHub's explicit job environment,
# not arbitrary variables inherited by the runner process. GITHUB_ENV
# is created when this hook executes, not when run-job.sh writes it.
if [ -n "\${TUIST_CACHE_ENDPOINT:-}" ]; then
  if ! printf 'TUIST_CACHE_ENDPOINT=%s\\n' "\${TUIST_CACHE_ENDPOINT}" >> "\${GITHUB_ENV}"; then
    echo "::warning::Could not publish the runner cache endpoint to the job environment"
  fi
fi
for _var in TUIST_CACHE_VOLUME_URL TUIST_CACHE_VOLUME_POD TUIST_CACHE_VOLUME_UID; do
  _value="\${!_var:-}"
  if [ -n "\${_value}" ]; then
    printf '%s=%s\\n' "\${_var}" "\${_value}" >> "\${GITHUB_ENV}"
  fi
done
# Hand the host the job's GitHub OIDC token before the attaches below, so the
# server learns which job this runner runs without waiting for GitHub's report.
# The runner offers a token only to jobs granted id-token: write.
if [ -n "\${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] && [ -n "\${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
  "${CACHE_VOLUME_BIN}" --prove-execution || true
fi
# GitHub runs any queued job its labels match on this runner, not necessarily
# the one dispatch claimed it for, so the cache-signing grant comes from the
# host for the job it actually runs: none for a fork's pull request. Only a host
# that cannot say leaves a grant dispatch staged (an older poller's).
if [ -n "\${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
  if _grant="\$("${CACHE_VOLUME_BIN}" --grant)"; then
    TUIST_CACHE_SIGNING_GRANT="\${_grant}"
  fi
fi
if [ -n "\${TUIST_CACHE_SIGNING_GRANT:-}" ]; then
  # GitHub prints GITHUB_ENV values in later step headers. Register the
  # credential before publishing it to that environment.
  printf '::add-mask::%s\\n' "\${TUIST_CACHE_SIGNING_GRANT}"
  printf 'TUIST_CACHE_SIGNING_GRANT=%s\\n' "\${TUIST_CACHE_SIGNING_GRANT}" >> "\${GITHUB_ENV}"
fi
# Move dockerd onto the repository's Docker cache volume before the runner
# pulls job and service containers, beside the cached checkout and within its
# window. Any miss leaves dockerd on the job's ephemeral data root.
if [ "\${TUIST_DOCKER_CACHE:-}" = "1" ] && [ -n "\${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
  "${CACHE_VOLUME_BIN}" --docker &
  _docker_pid=\$!
fi
# Mount the job's cached checkout at its workspace before the first step, so a
# stock actions/checkout reuses it instead of cloning. The host decides whether
# there is one; any miss leaves the workspace empty and the job checks out as
# before.
if [ -n "\${GITHUB_WORKSPACE:-}" ] && [ -n "\${TUIST_CACHE_VOLUME_URL:-}" ] && [ -x "${CACHE_VOLUME_BIN}" ]; then
  "${CACHE_VOLUME_BIN}" --checkout "\${GITHUB_WORKSPACE}" || true
fi
if [ -n "\${_docker_pid:-}" ]; then
  wait "\${_docker_pid}" || true
fi
exit 0
HOOK
chmod +x "${JOB_STARTED_HOOK}"
export ACTIONS_RUNNER_HOOK_JOB_STARTED="${JOB_STARTED_HOOK}"
# After the job's steps, annotate a job that ran the VM out of memory or came
# close, so its author sees the cause instead of an unexplained exit 137.
if [ -x "${AGENT_BIN}/memory-report.sh" ]; then
  export ACTIONS_RUNNER_HOOK_JOB_COMPLETED="${AGENT_BIN}/memory-report.sh"
fi

idle_timeout="${TUIST_RUNNER_IDLE_TIMEOUT_SECONDS:-0}"

# RUNNER_PERFLOG makes the Listener append a `MessageReceived_<type>` line to
# `<dir>/Runner.perf` the instant a message arrives from GitHub, before it
# acknowledges the assignment and before it fetches the job body. That is
# seconds ahead of Runner.Worker, and it is the earliest local evidence that
# this runner has been given work.
#
# The Listener's poll loop returns nothing on an idle timeout, so the file
# stays empty until GitHub actually routes something here. Only the two
# job-request message types count; a refresh or cancel message is not an
# assignment.
RUNNER_PERF_DIR="${RUNNER_ROOT}/_perf"
RUNNER_PERF_FILE="${RUNNER_PERF_DIR}/Runner.perf"
rm -rf "${RUNNER_PERF_DIR}"
export RUNNER_PERFLOG="${RUNNER_PERF_DIR}"
# 404/409/422 on the job fetch make the Listener skip the message and go back
# to waiting, so a received message does not always become a Worker. Bound how
# long the watchdog defers on one.
WORKER_GRACE_SECONDS=60
job_message_received() {
  grep -q 'MessageReceived_PipelineAgentJobRequest\|MessageReceived_RunnerJobRequest' \
    "${RUNNER_PERF_FILE}" 2>/dev/null
}

cd "${RUNNER_ROOT}" || exit 1
# Without RUNNER_MANUALLY_TRAP_SIG, run.sh dies on SIGTERM and leaves the
# Listener running; with it, run.sh sends the Listener SIGINT, which cancels
# the job and deregisters, and waits for it. Job steps see it too; it holds no
# secret.
start_executor env RUNNER_MANUALLY_TRAP_SIG=1 ./run.sh --jitconfig "${jit}" --disableupdate
runner_pid="${executor_pid}"

if [ "${idle_timeout}" -gt 0 ] 2>/dev/null; then
  (
    waited=0
    while [ "${waited}" -lt "${idle_timeout}" ]; do
      # Latch and stand down for good the first time work is observed.
      [ -e "${JOB_STARTED_MARKER}" ] && exit 0
      kill -0 "${runner_pid}" 2>/dev/null || exit 0
      sleep 1
      waited=$((waited + 1))
    done
    # Both process-level latches trail the assignment. The Listener
    # acknowledges the job, fetches its body over HTTP and only then forks
    # Runner.Worker, with the job-started hook later still, so a check at the
    # deadline reads "idle" for a runner GitHub has already, irrevocably,
    # given work to. Killing it there marks that job failed rather than
    # re-queuing it, and GitHub then spends ten minutes waiting out the job's
    # lock before anyone learns it died.
    #
    # Deferring on the Listener's own record of the inbound message covers
    # that gap, because that record predates the acknowledgment rather than
    # trailing it. What stays exposed is the interval between the last read
    # and the signal below, not the fetch.
    worker_wait=0
    while :; do
      [ -e "${JOB_STARTED_MARKER}" ] && exit 0
      pgrep -f "Runner.Worker" >/dev/null 2>&1 && exit 0
      kill -0 "${runner_pid}" 2>/dev/null || exit 0
      job_message_received || break
      [ "${worker_wait}" -ge "${WORKER_GRACE_SECONDS}" ] && break
      sleep 1
      worker_wait=$((worker_wait + 1))
    done
    echo "$(date -u +%FT%TZ) run-job: no job assigned within ${idle_timeout}s; terminating idle runner"
    kill -TERM $$ 2>/dev/null || true # forward_signal, so it is sent once
  ) &
  watchdog_pid=$!
  printf '%s' "${watchdog_pid}" >"${WATCHDOG_PID_FILE}" 2>/dev/null || true
fi

wait_executor
[ -n "${watchdog_pid:-}" ] && kill "${watchdog_pid}" 2>/dev/null || true
post_job checkout
exit "${rc}"
