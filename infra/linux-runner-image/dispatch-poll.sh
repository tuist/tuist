#!/usr/bin/env bash
# POSTs to the Tuist server's runner dispatch endpoint with the
# Pod's projected ServiceAccount token as Bearer to claim a job and
# obtain its JIT runner config.
#
# This is the Linux analog of `infra/runner-image/dispatch-poll.sh`
# (the macOS Tart VM version). The Linux side is shorter for a few
# reasons:
#
#   * No EXIT trap to halt a VM — the container exits when this
#     script returns, kubelet observes the container exit, the
#     RunnerPool reconciler reaps the Pod + sibling SA, a fresh
#     Pod boots on the next reconcile.
#   * No /etc/tuist.env staging step — kubelet projects env vars
#     from the Pod spec straight into the container, no shared-mount
#     bridge required.
#   * No SA token copy — the projected token lives at the standard
#     in-cluster path the moment the container starts.
#
# Runs in the `poller` init container — the only container that
# holds the SA token. On a claim it writes the minted JIT to
# TUIST_RUNNER_JIT_OUTPUT_PATH and exits 0; the sibling `runner`
# main container (no token) then reads it via run-job.sh and runs
# the one job, so untrusted workflow code never shares a container
# with the token.
#
# If TUIST_RUNNER_JIT_OUTPUT_PATH is unset, it execs ./run.sh in
# this same container instead. That branch is purely a rollout
# bridge: the runner image and the controller ship as independent
# artifacts, so during the (image-first) cutover a not-yet-upgraded
# controller runs this image as a single container with the env
# unset. Delete it once the split controller is live in every env.
#
# Server contract (matches the macOS image):
#   POST <url>
#     200 with { encoded_jit_config, pool, owner, cache_endpoint_url? }
#       → (TUIST_RUNNER_JIT_OUTPUT_PATH set, split-container shape):
#         stage the JIT for the sibling runner container; when
#         cache_endpoint_url is present, also stage it at
#         <jit>.cache-endpoint for run-job.sh to export as
#         TUIST_CACHE_ENDPOINT. Exit 0.
#       → (env unset, rollout bridge): export TUIST_CACHE_ENDPOINT when
#         cache_endpoint_url is present, then exec ./run.sh --jitconfig
#         <jit> --disableupdate (single job, ephemeral, no auto-upgrade)
#     204 → no work; sleep + retry
#     401/403 → auth failed; abort (the SA is GC'd or invalid)
#     410 → stale image; exit 0 without staging a JIT so the Pod
#           completes and the reconciler replaces it on the current
#           image
#     5xx / transport error → transient; sleep + retry

set -uo pipefail

: "${TUIST_RUNNER_DISPATCH_URL:?TUIST_RUNNER_DISPATCH_URL not set}"

# The internal API's TLS URL and its CA (server.internalTLS.runnerDispatch),
# for this script's own calls. TUIST_RUNNER_DISPATCH_URL stays plaintext: it
# names the report URL handed to the job, whose image cannot trust the CA.
DISPATCH_TARGET=${TUIST_RUNNER_DISPATCH_TLS_URL:-${TUIST_RUNNER_DISPATCH_URL}}
DISPATCH_TLS=()
if [ -n "${TUIST_RUNNER_DISPATCH_TLS_URL:-}" ] && [ -n "${TUIST_RUNNER_DISPATCH_CA_FILE:-}" ]; then
  DISPATCH_TLS=(--cacert "${TUIST_RUNNER_DISPATCH_CA_FILE}")
fi

# When set (the split Pod shape), the minted JIT is written here and
# this script never execs the runner — that's the sibling runner
# container's job. Unset falls back to exec'ing the runner in place
# (the rollout bridge described above).
JIT_OUTPUT_PATH=${TUIST_RUNNER_JIT_OUTPUT_PATH:-}

# Audience-scoped projected token (the controller wires this in via
# a projected volume with audience=tuist-runners-dispatch). Default
# automount is off on Linux runner Pods so this is the only token
# in the container. If a customer workflow exfiltrates the token,
# the apiserver accepts it ONLY against the dispatch audience — no
# replay against the Kubernetes API.
SA_TOKEN_PATH=${TUIST_RUNNER_SA_TOKEN_PATH:-/var/run/secrets/tuist-runner/token}
if [ ! -f "${SA_TOKEN_PATH}" ]; then
  echo "$(date -u +%FT%TZ) dispatch-poll: ${SA_TOKEN_PATH} missing; aborting"
  exit 1
fi
SA_TOKEN="$(cat "${SA_TOKEN_PATH}")"
if [ -z "${SA_TOKEN}" ]; then
  echo "$(date -u +%FT%TZ) dispatch-poll: SA token empty; aborting"
  exit 1
fi

# 2s interval matches the macOS image — close enough to "live" for
# customer dashboards without burning the dispatch endpoint. At
# this rate a warm pool of N Pods generates ~N/2 QPS server-side,
# which is negligible.
interval=2
# A runner that just booted usually did so for a job already queued, so its
# first few empty polls retry sooner: 10 of them, about 5 s.
boot_interval=0.5
boot_attempts=10
attempt=0

stage_cache_endpoint() {
  # When the server routes the account through a runner-local Kura
  # node, stage the URL next to the JIT so run-job.sh can export it
  # as TUIST_CACHE_ENDPOINT in the runner container. This is a
  # routing optimization: a staging failure degrades to the CLI's
  # default cache resolution, it does not strand the claimed job.
  cache_endpoint=$(jq -r '.cache_endpoint_url // empty' /tmp/dispatch.json)
  if [ -n "${cache_endpoint}" ]; then
    cache_endpoint_path="${JIT_OUTPUT_PATH}.cache-endpoint"
    cache_tmp="${cache_endpoint_path}.tmp"
    if { printf '%s' "${cache_endpoint}" >"${cache_tmp}" && chmod 0644 "${cache_tmp}" && mv -f "${cache_tmp}" "${cache_endpoint_path}"; }; then
      echo "$(date -u +%FT%TZ) dispatch-poll: cache endpoint staged at ${cache_endpoint_path}"
    else
      rm -f "${cache_tmp}" 2>/dev/null || true
      echo "$(date -u +%FT%TZ) dispatch-poll: failed to stage cache endpoint; runner will fall back to default cache resolution"
    fi
  fi
}

stage_setup_info() {
  # The server's "Set up job" groups for the runner's `.setup_info`,
  # linking the job to its Tuist dashboard page. run-job.sh copies the
  # staged file into the runner directory. Best-effort, like the cache
  # endpoint: a staging failure only drops the link.
  jq -e '.setup_info | type == "array"' /tmp/dispatch.json >/dev/null 2>&1 || return 0
  setup_info_path="${JIT_OUTPUT_PATH}.setup-info"
  setup_info_tmp="${setup_info_path}.tmp"
  if ! { jq '.setup_info' /tmp/dispatch.json >"${setup_info_tmp}" && chmod 0644 "${setup_info_tmp}" && mv -f "${setup_info_tmp}" "${setup_info_path}"; }; then
    rm -f "${setup_info_tmp}" 2>/dev/null || true
    echo "$(date -u +%FT%TZ) dispatch-poll: failed to stage setup info; the job will run without the Tuist link"
  fi
}

stage_cache_grant() {
  # Same job-scoped shared volume as the JIT; never print the signed grant.
  cache_grant=$(jq -r '.cache_signing_grant // empty' /tmp/dispatch.json)
  grant_path="${JIT_OUTPUT_PATH}.cache-grant"
  rm -f "${grant_path}"
  if [ -n "${cache_grant}" ]; then
    if ! { printf '%s' "${cache_grant}" >"${grant_path}.tmp" && chmod 0644 "${grant_path}.tmp" && mv -f "${grant_path}.tmp" "${grant_path}"; }; then
      rm -f "${grant_path}.tmp"
      echo "dispatch-poll: could not stage cache grant; using default shard storage"
    fi
  fi
}

# The runner container's job-started hook (run-job.sh) asks the host for the
# cache-signing grant of the job GitHub actually runs on it, which need not be
# the one claimed here, so dispatch stages none for a GitHub job. Running the
# runner in place (no JIT_OUTPUT_PATH) has no such hook.
dispatch_body='{}'
[ -n "${JIT_OUTPUT_PATH}" ] && dispatch_body='{"execution_grant":true}'

while true; do
  attempt=$((attempt + 1))
  # `-f` intentionally omitted so 4xx/5xx land in $http instead of
  # being swallowed as transport errors. `|| http="000"` then only
  # fires on actual transport failure (DNS, TCP, TLS, timeout).
  http=$(curl -sS -o /tmp/dispatch.json -w '%{http_code}' \
    --max-time 10 \
    --request POST \
    --header "Authorization: Bearer ${SA_TOKEN}" \
    --header "Content-Type: application/json" \
    --data "${dispatch_body}" \
    "${DISPATCH_TLS[@]}" \
    "${DISPATCH_TARGET}" 2>/dev/null) || http="000"

  case "${http}" in
    200)
      # A job created through the Tuist API: the server is its coordinator,
      # so the whole job, with its report token, is staged for the executor.
      if jq -e '.api_job' /tmp/dispatch.json >/dev/null; then
        if [ -z "${JIT_OUTPUT_PATH}" ]; then
          echo "API job dispatch requires the isolated poller container"
          exit 1
        fi
        api_path="${JIT_OUTPUT_PATH}.api-job.json"
        if ! { (umask 077; jq --arg report_url "${TUIST_RUNNER_DISPATCH_URL%/dispatch}/jobs" \
          '.api_job + {report_url: $report_url}' /tmp/dispatch.json >"${api_path}.tmp") &&
          chmod 0644 "${api_path}.tmp" && mv -f "${api_path}.tmp" "${api_path}"; }; then
          rm -f "${api_path}.tmp" 2>/dev/null || true
          echo "API job could not be staged"
          exit 1
        fi
        # Sidecars use the JIT path as their job-start marker.
        stage_cache_endpoint
        if ! printf 'api\n' >"${JIT_OUTPUT_PATH}"; then
          rm -f "${api_path}" 2>/dev/null || true
          echo "API job marker could not be staged"
          exit 1
        fi
        exit 0
      fi
      if jq -e '.gitlab_job' /tmp/dispatch.json >/dev/null; then
        if [ -z "${JIT_OUTPUT_PATH}" ]; then
          echo "GitLab dispatch requires the isolated poller container"
          exit 1
        fi
        gitlab_path="${JIT_OUTPUT_PATH}.gitlab.json"
        if ! { (umask 077; jq --arg report_url "${TUIST_RUNNER_DISPATCH_URL%/dispatch}/jobs" \
          '.gitlab_job + {report_url: $report_url}' /tmp/dispatch.json >"${gitlab_path}.tmp") &&
          chmod 0644 "${gitlab_path}.tmp" && mv -f "${gitlab_path}.tmp" "${gitlab_path}"; }; then
          rm -f "${gitlab_path}.tmp" 2>/dev/null || true
          echo "GitLab assignment could not be staged"
          exit 1
        fi
        # Sidecars use the JIT path as their job-start marker.
        stage_cache_endpoint
        if ! printf 'gitlab\n' >"${JIT_OUTPUT_PATH}"; then
          rm -f "${gitlab_path}" 2>/dev/null || true
          echo "GitLab assignment marker could not be staged"
          exit 1
        fi
        exit 0
      fi
      bitrise_secret=$(jq -r '.bitrise_intro_secret // empty' /tmp/dispatch.json)
      if [ -n "${bitrise_secret}" ]; then
        if [ -z "${JIT_OUTPUT_PATH}" ]; then
          echo "Bitrise dispatch requires the isolated poller container"
          exit 1
        fi
        # The pool's intro secret and the job-scoped report token, for
        # run-job.sh to connect the den agent with. Values are shell-quoted
        # because the intro secret's alphabet is not documented.
        bitrise_env_path="${JIT_OUTPUT_PATH}.bitrise-env"
        bitrise_tmp="${bitrise_env_path}.tmp"
        bitrise_report_token=$(jq -r '.bitrise_report_token // empty' /tmp/dispatch.json)
        if ! { (umask 077
          {
            printf 'BITRISE_DEN_AGENT_INTRO_SECRET=%q\n' "${bitrise_secret}"
            printf 'TUIST_RUNNER_REPORT_TOKEN=%q\n' "${bitrise_report_token}"
            printf 'TUIST_RUNNER_REPORT_URL=%q\n' "${TUIST_RUNNER_DISPATCH_URL%/dispatch}"
          } >"${bitrise_tmp}") &&
          chmod 0644 "${bitrise_tmp}" && mv -f "${bitrise_tmp}" "${bitrise_env_path}"; }; then
          rm -f "${bitrise_tmp}" 2>/dev/null || true
          echo "$(date -u +%FT%TZ) dispatch-poll: failed to stage bitrise env to ${bitrise_env_path}; aborting"
          exit 1
        fi
        # Sidecars use the JIT path as their job-start marker.
        stage_cache_endpoint
        if ! printf 'bitrise\n' >"${JIT_OUTPUT_PATH}"; then
          rm -f "${bitrise_env_path}" 2>/dev/null || true
          echo "$(date -u +%FT%TZ) dispatch-poll: bitrise marker could not be staged; aborting"
          exit 1
        fi
        echo "$(date -u +%FT%TZ) dispatch-poll: claimed bitrise build, staged for runner container"
        exit 0
      fi
      jit=$(jq -r '.encoded_jit_config // empty' /tmp/dispatch.json)
      # Buildkite's credential set. The server sends one or the other,
      # never both, so which is present selects the agent run-job.sh
      # launches. The report token is what the job's `pre-exit` hook
      # authenticates with: it is scoped to this one job, so unlike the
      # SA token it is safe to stage into the credential-free runner
      # container.
      bk_token=$(jq -r '.buildkite_acquisition_token // empty' /tmp/dispatch.json)
      bk_job_uuid=$(jq -r '.buildkite_job_uuid // empty' /tmp/dispatch.json)
      bk_report_token=$(jq -r '.buildkite_report_token // empty' /tmp/dispatch.json)
      if [ -z "${jit}" ] && [ -z "${bk_token}" ]; then
        echo "$(date -u +%FT%TZ) dispatch-poll: 200 but no runner credential; retrying"
        sleep "${interval}"
        continue
      fi
      if [ -n "${JIT_OUTPUT_PATH}" ] && [ -n "${bk_token}" ]; then
        # Buildkite staging. Same atomic-write discipline as the JIT
        # below, and the same fail-closed rule: the job is already
        # reserved server-side, so a silent staging failure would strand
        # it until the reservation lapses.
        #
        # The acquisition token and the report token go into one env file
        # the runner container sources, rather than separate files, so the
        # hook has a single thing to read on both fleets.
        bk_env_path="${JIT_OUTPUT_PATH}.buildkite-env"
        bk_tmp="${bk_env_path}.tmp"
        cache_endpoint=$(jq -r '.cache_endpoint_url // empty' /tmp/dispatch.json)
        cache_grant=$(jq -r '.cache_signing_grant // empty' /tmp/dispatch.json)
        {
          printf 'BUILDKITE_AGENT_TOKEN=%s\n' "${bk_token}"
          printf 'BUILDKITE_AGENT_ACQUIRE_JOB=%s\n' "${bk_job_uuid}"
          printf 'TUIST_RUNNER_REPORT_TOKEN=%s\n' "${bk_report_token}"
          printf 'TUIST_RUNNER_REPORT_URL=%s\n' "${TUIST_RUNNER_DISPATCH_URL%/dispatch}"
          [ -n "${cache_endpoint}" ] && printf 'TUIST_CACHE_ENDPOINT=%s\n' "${cache_endpoint}"
          [ -n "${cache_grant}" ] && printf 'TUIST_CACHE_SIGNING_GRANT=%s\n' "${cache_grant}"
        } >"${bk_tmp}" 2>/dev/null
        if ! { chmod 0644 "${bk_tmp}" && mv -f "${bk_tmp}" "${bk_env_path}"; }; then
          rm -f "${bk_tmp}" 2>/dev/null || true
          echo "$(date -u +%FT%TZ) dispatch-poll: failed to stage buildkite env to ${bk_env_path}; aborting"
          exit 1
        fi
        echo "$(date -u +%FT%TZ) dispatch-poll: claimed buildkite job ${bk_job_uuid}, staged for runner container"
        exit 0
      fi
      if [ -n "${JIT_OUTPUT_PATH}" ]; then
        # Stage the JIT for the sibling runner container and exit.
        # Write to a temp file + atomic rename so a partial write can
        # never be observed, and chmod 0644 so the non-root runner
        # user can read it regardless of this container's umask (the
        # JIT is the runner's own job credential, so in-Pod
        # readability is intended).
        #
        # Fail closed: the job is already claimed server-side at this
        # point, so a silent staging failure would strand it until
        # orphan recovery (~5 min). This script runs without errexit,
        # so check the write chain explicitly — on any failure, drop
        # the temp file and exit non-zero so the Pod fails visibly
        # instead of starting a runner with no JIT.
        tmp="${JIT_OUTPUT_PATH}.tmp"
        if ! { printf '%s' "${jit}" >"${tmp}" && chmod 0644 "${tmp}" && mv -f "${tmp}" "${JIT_OUTPUT_PATH}"; }; then
          rm -f "${tmp}" 2>/dev/null || true
          echo "$(date -u +%FT%TZ) dispatch-poll: failed to stage JIT to ${JIT_OUTPUT_PATH}; aborting"
          exit 1
        fi
        stage_cache_endpoint
        stage_cache_grant
        stage_setup_info
        echo "$(date -u +%FT%TZ) dispatch-poll: claimed, JIT staged for runner container"
        exit 0
      fi
      # Rollout-bridge single-container exec path: route the job's Tuist
      # cache at the account's private runner-cache Kura node when the
      # server includes it. Exported before exec so the GitHub Actions
      # runner — and every job step — inherits it; the Tuist CLI honors
      # TUIST_CACHE_ENDPOINT as a cache-endpoint override.
      cache_endpoint=$(jq -r '.cache_endpoint_url // empty' /tmp/dispatch.json)
      if [ -n "${cache_endpoint}" ]; then
        echo "$(date -u +%FT%TZ) dispatch-poll: routing cache to runner-local endpoint ${cache_endpoint}"
        export TUIST_CACHE_ENDPOINT="${cache_endpoint}"
      fi
      echo "$(date -u +%FT%TZ) dispatch-poll: dispatched, starting runner"
      # Forensic vitals (rollout-bridge single-container mode only; the
      # split Pod shape runs vitals from run-job.sh). Backgrounded so it
      # survives the exec and its last sample before a mid-job death
      # lands in the Pod logs. Guarded so a missing script never blocks.
      if [ -x /usr/local/bin/vitals.sh ]; then
        /usr/local/bin/vitals.sh &
      fi
      # `--jitconfig` makes the runner ephemeral (one job + exit).
      # `--disableupdate` pins to whatever runner version is baked
      # into the image; Renovate bumps RUNNER_VERSION in the
      # Dockerfile when a new release is out, which the release
      # pipeline turns into a fresh image + digest bump in helm
      # values. Auto-update would silently swap the runner mid-Pod
      # and race with GitHub's deprecation cadence on cold boot.
      #
      # Logs are captured server-side from GitHub's Actions Logs
      # API on `workflow_job: completed` (see
      # `Tuist.Runners.Workers.FetchLogsWorker`); the runner Pod
      # writes nothing to the ingest path.
      exec ./run.sh --jitconfig "${jit}" --disableupdate
      ;;
    204)
      # No work yet. Quiet log every 30th attempt (~once per
      # minute at 2s interval) so the container log doesn't
      # balloon on a warm Pod that's been idle for hours.
      [ $((attempt % 30)) -eq 0 ] && echo "$(date -u +%FT%TZ) dispatch-poll: warm standby (attempt=${attempt})"
      if [ "${attempt}" -le "${boot_attempts}" ]; then
        sleep "${boot_interval}"
      else
        sleep "${interval}"
      fi
      ;;
    401|403)
      echo "$(date -u +%FT%TZ) dispatch-poll: ${http} unauthorized; aborting"
      exit 1
      ;;
    410)
      # Server tells us this Pod is on a stale image and should
      # exit so the RunnerPoolReconciler can replace it with one
      # carrying the current `runnerImage` digest. Exit clean (0)
      # so kubelet records Completed, not Failed — the controller
      # treats both as "drained, recreate" but Completed avoids
      # the misleading CrashLoopBackOff backoff window.
      echo "$(date -u +%FT%TZ) dispatch-poll: 410 stale image; exiting for replacement"
      exit 0
      ;;
    *)
      echo "$(date -u +%FT%TZ) dispatch-poll: HTTP ${http} (attempt=${attempt}); retrying"
      sleep "${interval}"
      ;;
  esac
done
