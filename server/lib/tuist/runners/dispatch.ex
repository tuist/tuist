defmodule Tuist.Runners.Dispatch do
  @moduledoc """
  Webhook handler for `workflow_job` events from GitHub.

  Handles three action values:

    * `queued` / `waiting` — INSERTs a `runner_jobs` row
      (status='queued') in ClickHouse only when the job is missing.
      A polling Pod's next dispatch claim will pick it up. GitHub can
      redeliver these states after cancellation, so a late duplicate
      must not regress an already claimed/running/completed job.
    * `completed` — UPDATEs the matching row via RMT (status='completed',
      conclusion, completed_at).

  Flow for `queued`:

    1. Resolve the Tuist account. The authoritative link is the
       webhook's `installation.id` → `github_app_installations`
       row → `account_id`. A delivery from an installation with no
       row resolves to no account, never to the account whose handle
       matches the repository owner: the App is public, so an
       organization login says nothing about who owns a handle.
    2. Reject if this deployment doesn't offer runners
       (`Environment.runners_available?/0`: self-hosted canary and
       production servers don't).
    3. LIST RunnerPool CRs in the runners namespace and find the
       one whose `spec.dispatchLabel` is in the workflow_job's
       `labels` array. Reject when nothing matches (the
       workflow_job is targeting another runner provider).
    4. Enqueue a ClickHouse row with the full workflow_job
       metadata so the customer UI can surface it.

  Returns `{:ok, :queued}` / `{:ok, :completed}` / `:ignored` /
  `{:error, reason}`. The webhook handler always responds 200.
  """

  alias Tuist.Accounts
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Images.Image
  alias Tuist.KeyValueStore
  alias Tuist.Kubernetes.Client
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.Catalog
  alias Tuist.Runners.Claims
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.JobSteps
  alias Tuist.Runners.Profile
  alias Tuist.Runners.Profiles
  alias Tuist.Runners.RunnerSessions
  alias Tuist.Runners.Telemetry
  alias Tuist.Runners.Workers.FetchLogsWorker
  alias Tuist.Runners.WorkflowJobs
  alias Tuist.VCS

  require Logger

  # RunnerPool CRs change only on operator action (helm upgrade). At
  # 0.14 req/sec webhook traffic, 30 s of caching cuts K8s LIST load
  # to ~2/min while keeping post-deploy propagation under a minute.
  @pools_cache_ttl_ms 30_000

  # Account lookups by installation are cached to keep the webhook path
  # off Postgres. Runner availability isn't part of the cached value;
  # it's evaluated per call via `Environment.runners_available?/0`.
  @account_cache_ttl_ms 60_000

  @doc """
  Handle a `workflow_job` webhook payload. Branches on `action`.

  `account_id` is the account of the installation row whose own webhook
  secret verified the delivery (GitHub Enterprise Server). Such a sender
  writes the payload itself, so the account comes from that row and never
  from the payload. Without it the delivery was verified with the github.com
  App's secret, and the account is resolved from the github.com installation
  row for `installation_id`, and to none when that installation has no row.
  """
  def handle_webhook(payload, installation_id, account_id \\ nil)

  def handle_webhook(%{"action" => "queued"} = payload, installation_id, account_id) when is_integer(installation_id) do
    result = handle_queued(payload, %{id: installation_id, account_id: account_id})
    emit_webhook_telemetry("queued", result)
    result
  end

  def handle_webhook(%{"action" => "waiting"} = payload, installation_id, account_id) when is_integer(installation_id) do
    result = handle_waiting(payload, %{id: installation_id, account_id: account_id})
    emit_webhook_telemetry("waiting", result)
    result
  end

  def handle_webhook(%{"action" => "in_progress"} = payload, installation_id, account_id)
      when is_integer(installation_id) do
    result = handle_in_progress(payload, %{id: installation_id, account_id: account_id})
    emit_webhook_telemetry("in_progress", result)
    result
  end

  def handle_webhook(%{"action" => "completed"} = payload, installation_id, account_id)
      when is_integer(installation_id) do
    result = handle_completed(payload, %{id: installation_id, account_id: account_id})
    emit_webhook_telemetry("completed", result)
    result
  end

  def handle_webhook(payload, _installation_id, _account_id) do
    action = Map.get(payload, "action", "<none>")
    job = Map.get(payload, "workflow_job", %{})
    labels = Map.get(job, "labels", [])
    repo = payload |> Map.get("repository", %{}) |> Map.get("full_name", "")

    Logger.info(
      "runners: workflow_job action=#{action} (labels=#{inspect(labels)}); ignored",
      repo: repo
    )

    :ignored
  end

  defp emit_webhook_telemetry(action, result) do
    :telemetry.execute(
      Telemetry.event_name_webhook(),
      %{count: 1},
      %{action: action, outcome: webhook_outcome(result)}
    )
  end

  # Each ignore branch carries its own reason so `tuist_runners_webhook_count_total`
  # can distinguish "K8s LIST timed out" (infra) from "user's runs-on doesn't match"
  # (user-config) from "account has runners disabled" (paywall). The previous flat
  # `outcome="ignored"` made a real apiserver outage look identical to a typo.
  defp webhook_outcome({:ok, kind}), do: Atom.to_string(kind)
  defp webhook_outcome({:ignored, reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp webhook_outcome(:ignored), do: "ignored"
  defp webhook_outcome({:error, reason}) when is_atom(reason), do: Atom.to_string(reason)
  defp webhook_outcome(_), do: "unknown"

  @doc """
  Counts `count` jobs of `provider` that were not queued for `reason`
  (`:allowance_exhausted` or `:runners_disabled`), or were parked because
  their runner credential cannot be minted until the account acts
  (`:account_mint_failed`, `:repository_mint_failed`), or were refused
  because a personal account owns their repository, which GitHub never lets
  the App register a runner for (`:repository_not_org_owned`: not queued from
  a github.com webhook, or finished as `refused` when its mint failed), on
  `tuist_runners_dispatch_refused_count`. A job over its account's
  concurrency limit is queued instead and waits as withheld work.

  The counter has no series until its first event on a server replica, and
  every deploy resets it, so an absent series means no refusals since the
  replicas started.
  """
  def report_refused(provider, reason, count \\ 1) when is_binary(provider) and is_atom(reason) do
    :telemetry.execute(Telemetry.event_name_dispatch_refused(), %{count: count}, %{
      provider: provider,
      reason: Atom.to_string(reason)
    })
  end

  @doc """
  Makes the parked jobs (`WorkflowJobs.hold_dispatch/2`) of the account
  behind a GitHub App installation dispatchable again. Called on the
  `installation.new_permissions_accepted` webhook: a job parked because the
  installation lacked a permission the App requests can run as soon as the
  customer accepts it, instead of waiting out its park. A personal-account
  repository's 403 is not such a case: the Tuist App never requests the
  permission it would need. `account_id` is the account of the
  installation row whose secret verified the delivery, nil for github.com.
  Returns the number of jobs released.
  """
  def release_dispatch_holds(installation_id, account_id) when is_integer(installation_id) do
    case resolve_account(%{id: installation_id, account_id: account_id}) do
      nil ->
        0

      account ->
        released = WorkflowJobs.release_dispatch_holds(account.id)

        if released > 0 do
          Logger.info("runners: installation accepted new permissions; released parked jobs",
            account: account.name,
            installation_id: installation_id,
            released: released
          )
        end

        released
    end
  end

  # Only an account with no paid plan is ever blocked: exceeding the
  # allowance is precisely what a paid account is billed for.
  defp check_allowance(account) do
    if Allowance.exhausted?(account), do: {:error, {:allowance_exhausted, account.id}}, else: :ok
  end

  # GitHub never lets the Tuist App register a runner for a repository a
  # personal account owns (see `Tuist.GitHub.Client.generate_jit_config/3`),
  # so queueing its job would only claim runners that fail to mint. Decided
  # here for github.com deliveries only: they are signed with the Tuist App's
  # secret, so the owner type is GitHub's word. A GHES delivery's sender
  # controls the payload and its App may hold the permission; dispatch still
  # refuses those jobs when the mint fails.
  defp check_repository_owner(%{account_id: account_id}, _repo) when is_integer(account_id), do: :ok

  defp check_repository_owner(_installation, %{"owner" => %{"type" => "User"}}), do: {:error, :repository_not_org_owned}

  defp check_repository_owner(_installation, _repo), do: :ok

  defp handle_queued(payload, installation) do
    handle_queueable(payload, installation, &Jobs.enqueue_if_missing/1)
  end

  defp handle_waiting(payload, installation) do
    handle_queueable(payload, installation, &Jobs.enqueue_if_missing/1)
  end

  defp handle_queueable(payload, installation, enqueue_fun) do
    job = Map.get(payload, "workflow_job", %{})
    repo = Map.get(payload, "repository", %{})
    full_name = Map.get(repo, "full_name", "")
    {owner, _repo_name} = parse_full_name(full_name)
    requested = Map.get(job, "labels", [])

    with {:ok, account} <- fetch_enabled_account(installation),
         :ok <- check_allowance(account),
         {:ok, target} <- resolve_dispatch_target(account, requested),
         :ok <- check_repository_owner(installation, repo),
         :ok <- enqueue_fun.(enqueue_attrs(account, target, full_name, job)) do
      Logger.info("runners: enqueued",
        account: account.name,
        repo: full_name,
        installation_id: installation.id,
        sender: sender_login(payload),
        fleet: target.pool_name,
        dispatch_label: target.requested_dispatch_label,
        workflow_job_id: Map.get(job, "id")
      )

      {:ok, :queued}
    else
      {:error, :no_account} ->
        # The sender is who triggered the job on GitHub. With no account
        # behind the installation it is the one name that says who is
        # sending work at us.
        Logger.info("runners: no account for webhook installation; ignoring",
          installation_id: installation.id,
          sender: sender_login(payload),
          owner: owner,
          repo: full_name,
          requested_labels: requested
        )

        {:ignored, :no_account}

      {:error, {:allowance_exhausted, account_id}} ->
        # Logged loudly and distinctly because nothing tells the
        # customer: the job simply stays queued on GitHub until it times
        # out, which looks exactly like a capacity shortage from their
        # side. This line is the only way to tell the two apart.
        Logger.info(
          "runners: free runner allowance of #{Allowance.free_monthly_minutes(:macos)} macOS minutes exhausted, " <>
            "not dispatching; job will stay queued on GitHub until it times out",
          account_id: account_id,
          owner: owner,
          repo: full_name,
          workflow_job_id: Map.get(job, "id")
        )

        report_refused("github", :allowance_exhausted)
        {:ignored, :allowance_exhausted}

      {:error, :runners_disabled} ->
        Logger.info("runners: runners not enabled for account; ignoring",
          owner: owner,
          repo: full_name
        )

        report_refused("github", :runners_disabled)
        {:ignored, :runners_disabled}

      {:error, :repository_not_org_owned} ->
        # Like an exhausted allowance, nothing tells the customer: the job
        # stays queued on GitHub until GitHub cancels it a day later.
        Logger.info(
          "runners: repository is not owned by a GitHub organization, which Tuist runners require; " <>
            "not dispatching",
          owner: owner,
          repo: full_name,
          workflow_job_id: Map.get(job, "id")
        )

        report_refused("github", :repository_not_org_owned)
        {:ignored, :repository_not_org_owned}

      {:error, :no_matching_pool} ->
        # Legacy pool fallback path: nothing matched the requested
        # label. Same outcome as :no_matching_profile but kept as a
        # distinct telemetry tag so we can see how often workflows
        # still rely on direct-pool labels vs profiles.
        Logger.info(
          "runners: workflow_job has no matching pool; ignoring (labels=#{inspect(requested)})",
          owner: owner,
          repo: full_name
        )

        {:ignored, :no_matching_pool}

      {:error, :no_pools} ->
        Logger.error("runners: no RunnerPool CRs in cluster; ignoring", repo: full_name)
        {:ignored, :no_pools}

      {:error, :ambiguous_pool} ->
        # The chart's render-time check failed and two pools claim
        # the same dispatchLabel. Surface as ignored so the webhook
        # handler still returns 200 (GitHub won't retry for us, so
        # fixing the chart is the operator action). The loud
        # Logger.error inside `match_pool/1` gives ops something
        # to alert on.
        {:ignored, :ambiguous_pool}

      {:error, reason} ->
        Logger.error("runners: failed to enqueue webhook job",
          repo: full_name,
          workflow_job_id: Map.get(job, "id"),
          reason: inspect(reason)
        )

        {:error, reason}
    end
  end

  # `workflow_job.in_progress` is the first event that carries the
  # `runner_name` GitHub actually placed the job on. GitHub assigns
  # queued jobs to any label-eligible runner independently of the
  # server's claim, so this is the only real-time proof of the
  # runner↔job binding. We record it (fixing metrics attribution and
  # measuring how often the claim was wrong) but never re-enqueue or
  # re-claim off it — the job is already executing.
  defp handle_in_progress(payload, installation) do
    job = Map.get(payload, "workflow_job", %{})
    workflow_job_id = Map.get(job, "id")
    runner_name = Map.get(job, "runner_name", "") || ""

    with true <- is_integer(workflow_job_id) and runner_name != "",
         {:ok, account} <- webhook_account(installation) do
      record_execution(runner_name, workflow_job_id, account.id)
    else
      _ -> :ignored
    end
  end

  # The account that owns the runners this webhook can speak for. A
  # `runner_name` is only meaningful within the account that minted it —
  # every other account controls the names of its own self-hosted
  # runners — so attribution and release must be scoped to the account
  # the delivery authenticates as, never matched globally by name.
  defp webhook_account(installation) do
    case resolve_account(installation) do
      nil -> {:error, :no_account}
      account -> {:ok, account}
    end
  end

  @doc """
  Records that GitHub placed `executed_workflow_job_id` on `runner_name`
  within `account_id`, as reported by a `workflow_job.in_progress` webhook or
  read back from GitHub's API. Safe to repeat for the same pair.
  """
  # Binds the runner→job proof onto the live claim (drives metrics
  # attribution while the job runs) and the durable session (the
  # backstop that outlives the pod). The claim and session agree in
  # the common case; when they disagree — or when only one is still
  # present — we surface `:mismatch` so it's never silently the
  # weaker `:matched`.
  def record_execution(runner_name, executed_workflow_job_id, account_id) do
    claim_outcome = Claims.record_execution(runner_name, executed_workflow_job_id, account_id)
    session_outcome = RunnerSessions.record_execution(runner_name, executed_workflow_job_id, account_id)
    :ok = WorkflowJobs.record_execution(runner_name, executed_workflow_job_id, account_id)

    claim_outcome
    |> displaced_requeued_jobs()
    |> report_displaced_requeues(runner_name)

    report_displaced_hand_over(claim_outcome, runner_name)

    outcome = combine_attribution(claim_attribution(claim_outcome), session_outcome)

    case outcome do
      :mismatch ->
        Logger.info("runners: claim/execution mismatch",
          runner_name: runner_name,
          workflow_job_id: executed_workflow_job_id
        )

        {:ok, :mismatch}

      :matched ->
        {:ok, :matched}

      :unknown_runner ->
        # Neither a live claim nor a session carries this runner_name.
        # Expected for a runner minted by another provider, or a
        # dropped/very-late webhook whose rows are long gone.
        {:ignored, :unknown_runner}
    end
  end

  # Drops the displaced-job payload so both stores' outcomes combine as
  # the same bare atoms.
  defp claim_attribution({:mismatch, _displaced}), do: :mismatch
  defp claim_attribution(outcome), do: outcome

  # The runner took a different job than its claim was minted for, so the
  # job it was minted for is running nowhere — and nothing else will say
  # so, because GitHub never re-announces a job it still considers queued.
  # `Claims.record_execution/3` detaches it from the claim and returns it to
  # the queue in one transaction, leaving the Pod its slot for the job it
  # actually took. Without that the job waits for the Pod to stop, which
  # measured a 5-minute median on macOS. Reported here because this is where
  # the rest of the mismatch telemetry lives.
  defp displaced_requeued_jobs({:mismatch, %{workflow_job_id: workflow_job_id, requeued: true}}), do: [workflow_job_id]

  defp displaced_requeued_jobs(_claim_outcome), do: []

  defp report_displaced_requeues(workflow_job_ids, runner_name) do
    Enum.each(workflow_job_ids, fn workflow_job_id ->
      Logger.info("runners: re-queued job displaced by the runner shuffle",
        runner_name: runner_name,
        workflow_job_id: workflow_job_id
      )

      :telemetry.execute(
        Telemetry.event_name_recovery(),
        %{count: 1},
        %{kind: "displaced_job_requeued"}
      )
    end)
  end

  defp report_displaced_hand_over({:mismatch, %{workflow_job_id: workflow_job_id, handed_to: pod_name}}, runner_name) do
    Logger.info("runners: handed job displaced by the runner shuffle to an idle claim",
      runner_name: runner_name,
      workflow_job_id: workflow_job_id,
      pod: pod_name
    )

    :telemetry.execute(
      Telemetry.event_name_recovery(),
      %{count: 1},
      %{kind: "displaced_job_handed_over"}
    )
  end

  defp report_displaced_hand_over(_claim_outcome, _runner_name), do: :ok

  # A real `:matched`/`:mismatch` from either store beats
  # `:unknown_runner`; a `:mismatch` anywhere wins over `:matched`
  # (the claim can be gone while the durable session still proves the
  # divergence, or vice-versa).
  defp combine_attribution(:mismatch, _), do: :mismatch
  defp combine_attribution(_, :mismatch), do: :mismatch
  defp combine_attribution(:matched, _), do: :matched
  defp combine_attribution(_, :matched), do: :matched
  defp combine_attribution(_, _), do: :unknown_runner

  defp handle_completed(payload, installation) do
    job = Map.get(payload, "workflow_job", %{})
    workflow_job_id = Map.get(job, "id")
    conclusion = Map.get(job, "conclusion", "") || ""
    runner_name = Map.get(job, "runner_name", "") || ""
    repository = payload |> Map.get("repository", %{}) |> Map.get("full_name", "")

    if is_integer(workflow_job_id) do
      # Attribution and claim release are scoped to the account this
      # delivery authenticates as; a runner name is only ours to act on
      # within the account that minted it. Without an account we can
      # still transition the customer-facing job row, but must touch no
      # runner state.
      account_id =
        case webhook_account(installation) do
          {:ok, account} -> account.id
          {:error, _} -> nil
        end

      # Backstop attribution before we free the claim: a dropped
      # `in_progress` still gets the runner→job binding recorded on
      # the durable session here. `runner_name` is null for a job
      # cancelled while still queued (no runner ever ran it), so this
      # is a no-op for that class.
      case record_session_execution(runner_name, workflow_job_id, account_id, job) do
        :ok ->
          mark_completed(payload, workflow_job_id, conclusion, account_id, raw_steps(job), installation, repository)

        {:error, reason} ->
          # Leave the delivery unacknowledged so it retries. The billable
          # job window is recorded nowhere else, and a session missing
          # either bound bills nothing, so acknowledging here would turn a
          # transient Postgres failure into permanently lost usage.
          {:error, reason}
      end
    else
      :ignored
    end
  end

  # No runner name means nothing ran (a job cancelled while queued), and no
  # account means this delivery authenticates as nobody we can attribute to
  # — neither is a failure, and neither has a window to record.
  defp record_session_execution("", _workflow_job_id, _account_id, _job), do: :ok
  defp record_session_execution(_runner_name, _workflow_job_id, nil, _job), do: :ok

  defp record_session_execution(runner_name, workflow_job_id, account_id, job) do
    case RunnerSessions.record_execution(runner_name, workflow_job_id, account_id, job_execution_window(job)) do
      {:error, changeset} -> {:error, {:session_execution_write_failed, inspect(changeset.errors)}}
      _outcome -> :ok
    end
  end

  # GitHub's own bounds for the job, which is what the customer is
  # charged for. The Pod that ran it boots before this window and tears
  # down after it, and that overhead is ours rather than theirs. Missing
  # or unparseable timestamps yield an empty window, which bills nothing.
  defp job_execution_window(job) do
    %{
      started_at: parse_step_time(Map.get(job, "started_at")),
      ended_at: parse_step_time(Map.get(job, "completed_at"))
    }
  end

  defp mark_completed(payload, workflow_job_id, conclusion, account_id, raw_steps, installation, repository) do
    runner_name = payload |> Map.get("workflow_job", %{}) |> Map.get("runner_name", "") || ""

    Jobs.with_workflow_job_ordering_lock(workflow_job_id, fn ->
      # Free the PG cap slot FIRST. The customer's next dispatch
      # poll (potentially seconds away) sees the freed inflight
      # count immediately rather than waiting on the stale-claims
      # worker. The ordering lock below only serializes webhook
      # transitions for this workflow_job so a concurrent queued
      # redelivery cannot resurrect the completion row.
      #
      # Release by EXECUTOR, not by the completed job's id: the Pod that
      # claimed this job is not necessarily the one that ran it. Freeing
      # by job id would release a slot still held by a runner executing
      # someone else's claim, under-counting the account's live runners.
      # A job cancelled while queued has no runner_name — nothing ran, so
      # nothing is released; the claiming Pod keeps its slot until it stops
      # (idle timeout → pod-stop → `Claims.release_by_pod_name/1`). Note
      # `OrphanedRunnersWorker` cannot reach this class: `Jobs.complete/2`
      # below flips the ClickHouse row to `completed`, and the worker only
      # lists rows still `running` — so the watchdog is what frees it.
      # `complete_by_runner_name/3` also hands back any job still bound to a
      # claim it frees, which at a completion means the `in_progress` that
      # would normally have detached it never arrived. The runner is
      # finished, so that job ran nowhere.
      if account_id do
        %{requeued: requeued} = Claims.complete_by_runner_name(runner_name, account_id, workflow_job_id)
        report_displaced_requeues(requeued, runner_name)
      end

      # A delivery completes only a job of the account it resolved to (for a
      # bound delivery, its installation row's). A GitHub Enterprise Server
      # sender picks `workflow_job.id` itself, so it could name another
      # account's job, or queue a github.com job's id first and then receive
      # that job's completion and steps.
      case Jobs.complete(workflow_job_id, conclusion, account_id: account_id) do
        {:ok, %{account_id: account_id}} ->
          record_completed_steps_and_logs(
            workflow_job_id,
            account_id,
            raw_steps,
            installation.id,
            repository,
            conclusion
          )

        {:error, :not_found} ->
          # The completed delivery can arrive before the queued delivery.
          # If this job targets one of our pools, write a completion row now
          # so a late queued redelivery cannot resurrect canceled work.
          case record_completed_without_queued(payload, conclusion, installation) do
            {:ok, account_id} ->
              record_completed_steps_and_logs(
                workflow_job_id,
                account_id,
                raw_steps,
                installation.id,
                repository,
                conclusion
              )

            other ->
              other
          end

        {:error, :account_mismatch} ->
          {:ignored, :account_mismatch}

        # Any other failure of the completion write (a rolled-back
        # transaction, an ordering lock we could not take) is transient, so
        # the reason goes back to the worker for a retry.
        {:error, reason} ->
          {:error, reason}
      end
    end)
  end

  defp record_completed_steps_and_logs(workflow_job_id, account_id, raw_steps, installation_id, repository, conclusion) do
    # Persist steps after marking the job complete: the row's
    # `account_id` is the denormalisation key on the step row, and
    # an empty list (cancelled jobs sometimes ship no steps) is a
    # safe no-op. Webhook retries collapse on the RMT key.
    :ok = JobSteps.record(build_step_rows(workflow_job_id, account_id, raw_steps))

    # Fetch the full job log from GitHub's Actions Logs API and
    # ingest it into `runner_job_logs`. The Logs API is the only
    # stable source of step output — the runner Pod's stdout
    # carries only Listener lifecycle, the Worker diag log only
    # framework noise, and step content streams directly from the
    # .NET Worker to GitHub's `ResultsLog`. See
    # `Tuist.Runners.Workers.FetchLogsWorker`.
    enqueue_log_fetch(workflow_job_id, account_id, installation_id, repository, raw_steps)

    Logger.info("runners: completed",
      workflow_job_id: workflow_job_id,
      conclusion: conclusion
    )

    {:ok, :completed}
  end

  defp record_completed_without_queued(payload, conclusion, installation) do
    job = Map.get(payload, "workflow_job", %{})
    repo = Map.get(payload, "repository", %{})
    full_name = Map.get(repo, "full_name", "")
    requested = Map.get(job, "labels", [])

    with {:ok, account} <- fetch_enabled_account(installation),
         {:ok, target} <- resolve_dispatch_target(account, requested),
         :ok <- Jobs.record_completed(enqueue_attrs(account, target, full_name, job), conclusion) do
      {:ok, account.id}
    else
      {:error, reason}
      when reason in [
             :no_account,
             :runners_disabled,
             :no_matching_pool,
             :no_pools,
             :ambiguous_pool
           ] ->
        {:ignored, reason}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp enqueue_log_fetch(_workflow_job_id, _account_id, _installation_id, "", _raw_steps) do
    # Cancelled / synthetic workflow_jobs sometimes ship without a
    # repository field. Without it we can't address the Logs API.
    :ok
  end

  defp enqueue_log_fetch(_workflow_job_id, _account_id, _installation_id, _repository, []) do
    # A completed job that reports no steps never executed: either it
    # was `skipped` by an `if:` gate, or `cancelled` while still queued
    # so no runner ever picked it up. GitHub uploads no log archive for
    # that class, and its Logs API answers 404 forever — not the
    # ~30 s finalisation window the fetch worker retries through. Left
    # unfiltered, every one of these burns all five attempts before
    # discarding. A job cancelled mid-run does report its steps and
    # does have a (partial) log, so it still goes through.
    :ok
  end

  defp enqueue_log_fetch(workflow_job_id, account_id, installation_id, repository, _raw_steps) do
    %{
      workflow_job_id: workflow_job_id,
      account_id: account_id,
      installation_id: installation_id,
      repository: repository
    }
    |> FetchLogsWorker.new()
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.warning("runners: failed to enqueue log fetch: #{inspect(reason)}",
          workflow_job_id: workflow_job_id
        )

        :ok
    end
  end

  defp enqueue_attrs(account, target, full_name, job) do
    %{
      workflow_job_id: get_integer(job, "id"),
      account_id: account.id,
      fleet_name: target.pool_name,
      requested_dispatch_label: target.requested_dispatch_label,
      runner_image: Map.get(target, :runner_image),
      platform: Atom.to_string(target.platform),
      vcpus: target.vcpus,
      memory_gb: target.memory_gb,
      repository: full_name,
      workflow_run_id: get_integer(job, "run_id"),
      workflow_name: get_string(job, "workflow_name"),
      run_attempt: get_integer(job, "run_attempt", 1),
      job_name: get_string(job, "name"),
      head_branch: get_string(job, "head_branch"),
      head_sha: get_string(job, "head_sha"),
      github_created_at: parse_step_time(Map.get(job, "created_at"))
    }
  end

  @doc """
  Resolve a webhook's `(account, requested_labels)` into the pool
  name to enqueue against and the customer-facing dispatch label
  to stamp on the runner at JIT-mint time.

  Resolution order:

    1. **Profile** — an account-scoped profile (`<Profile.prefix()><name>`,
       e.g. `tuist-foo` on production, `tuist-staging-foo` on staging)
       maps to its platform's pool — Linux shape pool or macOS
       Xcode-version pool. The common path. The auto-bootstrapped
       `linux` and `macos` default profiles mean `<prefix>linux` /
       `<prefix>macos` (`tuist-linux` / `tuist-macos` on production,
       env-prefixed elsewhere) resolve here too — no separate legacy
       alias path needed. A macOS profile gets the rack pool for the same
       Xcode and shape (`Catalog.site_pool_name/1`), and waits there while
       every site is down. The rack pool spans every site whose runners
       are on, so the job names no site: the Node of the runner that
       claims it decides (`Sites.claim_site/2`).
    2. **Legacy pool match** — `spec.dispatchLabel` matched against a
       Helm-rendered `RunnerPool`. Backstop for any out-of-rotation
       pool the operator manually renders via `runnersFleet.pools[]`
       (e.g. an Xcode the catalog has removed but customer workflows
       still pin).
  """
  def resolve_dispatch_target(account, requested_labels) when is_list(requested_labels) do
    with {:error, :no_matching_profile} <- resolve_profile(account, requested_labels) do
      resolve_legacy_pool(account, requested_labels)
    end
  end

  defp resolve_profile(account, requested_labels) do
    case Profiles.match_for_dispatch(account, requested_labels) do
      {:ok, %Profile{} = profile} ->
        {:ok,
         %{
           pool_name: profile_pool_name(account, profile),
           requested_dispatch_label: Profile.dispatch_label(profile),
           platform: profile.platform,
           vcpus: profile.vcpus,
           memory_gb: profile.memory_gb,
           runner_image: profile_runner_image(profile)
         }}

      {:error, :no_matching_profile} = err ->
        err
    end
  end

  # A profile runs on the rack pool of the bundle that holds its Xcode
  # (`Catalog.bundle_site_pool_name/1`); the claim selects the profile's Xcode
  # inside it. A profile whose Xcode or shape no site racks keeps its catalog
  # name, which no RunnerPool serves, so its job waits until the rack runs
  # that pool.
  defp profile_pool_name(account, %{platform: :macos} = profile) do
    pool = bundle_pool_name(account, profile) || Catalog.site_pool_name(profile)
    candidate_pool_name(account, pool) || trial_pool_name(account, pool) || pool || Catalog.pool_name(profile)
  end

  # A Linux shape's pool has a candidate only while a Linux runner image
  # rollout has it open, and only for the default Ubuntu release's pool.
  defp profile_pool_name(account, profile) do
    pool = Catalog.pool_name(profile)
    candidate_pool_name(account, pool) || pool
  end

  # A profile that selects an account image runs its digest-pinned source on
  # the shape's `-images` pool (`Catalog.pool_name/1`); the job row records it
  # so dispatch hands the job only to a runner Pod of that image.
  defp profile_runner_image(%Profile{account_image: %Image{source: source}}), do: source
  defp profile_runner_image(_profile), do: nil

  # A line whose next runner image is in rollout runs it on a second rack pool
  # beside its own, `<pool>-candidate` (`runnersFleet.runnerImageCandidateDigests`),
  # on its default shape only. Once a runner image rollout owns that pool
  # (`ImageRollouts.candidate_routing/2`), it decides: the accounts whose wave
  # started take it, and nobody once the rollout ended. Before any rollout
  # owns it, the accounts on `runner_image_candidate_rollout` do. Every other account, and
  # every other shape, keeps the line's own pool. A runner of the line's own
  # pool also takes the candidate's queued jobs
  # (`Catalog.claimable_fleet_names/1`), so a routed job never waits on the
  # candidate while the line has a warm runner.
  defp candidate_pool_name(account, pool) do
    with candidate when is_binary(candidate) <- Catalog.candidate_pool_name(pool),
         true <- candidate_routed?(account, candidate) do
      candidate
    else
      _ -> nil
    end
  end

  # A line can run a shape trial on its default shape, `<pool>-trial-<n>vcpu`
  # (`rackFleet.runners.trialPools`): the line's image on a bigger guest. The
  # accounts on `runner_shape_trial` queue there, after any image candidate
  # their rollout wave routes them to. The job keeps the profile's shape, so
  # billing and concurrency limits do not change. The line's own pool also
  # takes the trial's queued jobs and counts them as its demand, so a routed
  # job never waits for a trial runner.
  defp trial_pool_name(account, pool) do
    with trial when is_binary(trial) <- Catalog.trial_pool_name(pool),
         true <- FeatureFlags.runner_shape_trial_enabled?(account) do
      trial
    else
      _ -> nil
    end
  end

  defp candidate_routed?(account, candidate) do
    case ImageRollouts.candidate_routing(account.id, candidate) do
      :none -> FeatureFlags.runner_image_candidate_rollout_enabled?(account)
      routed? -> routed?
    end
  end

  # A bundle in rollout (`flagged`) takes only accounts on
  # `runner_xcode_bundle_rollout`; its Xcodes keep their own pools for the rest.
  defp bundle_pool_name(account, profile) do
    case Catalog.macos_bundle(profile) do
      %{flagged: true} ->
        if FeatureFlags.runner_xcode_bundle_rollout_enabled?(account), do: Catalog.bundle_site_pool_name(profile)

      _ ->
        Catalog.bundle_site_pool_name(profile)
    end
  end

  defp resolve_legacy_pool(_account, requested_labels) do
    case match_pool(requested_labels) do
      {:ok, %{name: name, dispatch_label: label} = pool} ->
        {:ok,
         %{
           pool_name: name,
           requested_dispatch_label: label,
           platform: pool.platform,
           vcpus: pool.vcpus,
           memory_gb: pool.memory_gb
         }}

      {:error, _} = err ->
        err
    end
  end

  @doc """
  Looks up the `RunnerPool` whose `spec.dispatchLabel` appears in
  `requested_labels` (a workflow_job's `labels` array). Returns
  `{:ok, %{name: pool_name, dispatch_label: label}}` on a single
  match, `{:error, :no_matching_pool}` when nothing matches, or
  `{:error, :no_pools}` when the LIST itself returns empty (the
  chart is misconfigured — `runnersFleet.enabled` true with no
  pools rendered).

  Exposed so `Tuist.Runners.dispatch_for_sa/3` can resolve the
  Pod's dispatch label at JIT-mint time (the SA's pool label
  gives the pool name; this function maps name → label).
  """
  def match_pool(requested_labels) when is_list(requested_labels) do
    needle_set = MapSet.new(requested_labels, &String.downcase/1)

    case list_runner_pools_cached() do
      {:ok, []} ->
        {:error, :no_pools}

      {:ok, items} ->
        items
        |> Enum.reject(&(get_in(&1, ["metadata", "labels", "tuist.dev/network-cohort"]) == "vrack"))
        |> Enum.map(&pool_summary/1)
        |> Enum.reject(&is_nil/1)
        |> Enum.filter(fn %{dispatch_label: label} ->
          MapSet.member?(needle_set, String.downcase(label))
        end)
        |> case do
          [] ->
            {:error, :no_matching_pool}

          [pool] ->
            {:ok, pool}

          duplicates ->
            # Two RunnerPools share the same `spec.dispatchLabel`.
            # K8s list ordering isn't a routing contract — accepting
            # the first match means a workflow_job could boot the
            # wrong image depending on apiserver state. The chart
            # is meant to enforce uniqueness at render time, so this
            # is a misconfiguration; fail loud rather than serve a
            # nondeterministic answer.
            Logger.error("runners: duplicate dispatchLabel across RunnerPools — refusing to route",
              labels: requested_labels,
              pools: Enum.map(duplicates, & &1.name)
            )

            {:error, :ambiguous_pool}
        end

      {:error, _reason} ->
        {:error, :no_pools}
    end
  end

  @doc """
  GETs the RunnerPool by name and returns its dispatch label +
  the OS/arch runner labels to stamp at JIT-mint time. Used by
  the dispatch path so the runner registers with both the
  customer-routing label (`dispatch_label`) and the
  platform-identification labels GitHub's UI surfaces.
  """
  def pool_summary_by_name(pool_name) when is_binary(pool_name) do
    case Client.get_runner_pool(namespace(), pool_name) do
      {:ok, cr} ->
        case pool_summary(cr) do
          %{} = summary -> {:ok, summary}
          nil -> {:error, :no_dispatch_label}
        end

      {:error, _} = err ->
        err
    end
  end

  # Resolve by installation, the authoritative link the customer
  # established at connect time. Enablement is checked once the account
  # resolves.
  defp fetch_enabled_account(installation) do
    case resolve_account(installation) do
      nil ->
        {:error, :no_account}

      account ->
        if Environment.runners_available?() do
          {:ok, account}
        else
          {:error, :runners_disabled}
        end
    end
  end

  # A delivery verified by an installation row's own secret is bound to that
  # row's account. Its sender controls every payload field, including the
  # installation id and the repository owner, so neither may pick the account.
  defp resolve_account(%{account_id: account_id}) when is_integer(account_id) do
    cached_account([__MODULE__, :account_by_id, account_id], fn ->
      case Accounts.get_account_by_id(account_id) do
        {:ok, account} -> account
        _ -> nil
      end
    end)
  end

  # A github.com delivery is signed with the Tuist App's secret, so its
  # installation id is GitHub's word, and only the installation row says
  # which account that installation belongs to. The repository owner's
  # login used to stand in when no row existed, but the App is public:
  # anyone can install it on an organization whose login equals another
  # account's handle and skip the setup callback, and its deliveries then
  # queued work, bound runners and recorded billable windows for that
  # account. An installation without a row could never mint a runner
  # either (`Tuist.Runners` mints through the account's installation row),
  # so the fallback served no legitimate delivery.
  defp resolve_account(%{id: installation_id}), do: account_by_installation_cached(installation_id)

  # We deliberately do NOT cache `{:error, _}` returns from the K8s
  # client. A transient apiserver hiccup should retry on the next
  # webhook, not pin every dispatch attempt to the same error for
  # 30 s. The successful `{:ok, items}` shape is the only one that
  # gets memoised.
  defp list_runner_pools_cached do
    cache_key = [__MODULE__, :pools, namespace()]
    cache_opts = [cache: __MODULE__.cache_name()]

    case KeyValueStore.get(cache_key, cache_opts) do
      nil ->
        case Client.list_runner_pools(namespace()) do
          {:ok, _items} = ok ->
            KeyValueStore.put(cache_key, ok, Keyword.put(cache_opts, :ttl, @pools_cache_ttl_ms))
            ok

          error ->
            error
        end

      cached ->
        cached
    end
  end

  # Resolves and caches the account a GitHub App installation belongs
  # to, keyed by `installation_id`. This is the authoritative link
  # (`github_app_installations.account_id`), so it works even when the
  # customer's Tuist handle differs from their GitHub org login. Same
  # caching contract as every account cache here: only successful resolutions
  # are memoised, and enablement is re-evaluated per webhook by the
  # caller.
  defp account_by_installation_cached(installation_id) when is_integer(installation_id) do
    cached_account([__MODULE__, :account_by_installation, installation_id], fn ->
      account_for_installation(installation_id)
    end)
  end

  defp account_by_installation_cached(_), do: nil

  defp cached_account(cache_key, lookup) do
    cache_opts = [cache: __MODULE__.cache_name()]

    case KeyValueStore.get(cache_key, cache_opts) do
      nil ->
        case lookup.() do
          nil ->
            nil

          account ->
            KeyValueStore.put(cache_key, account, Keyword.put(cache_opts, :ttl, @account_cache_ttl_ms))
            account
        end

      cached ->
        cached
    end
  end

  # Only github.com deliveries reach this lookup, and installation ids are
  # unique per host only: a GitHub Enterprise Server row can carry any id
  # its server assigns, including one a github.com installation uses.
  defp account_for_installation(installation_id) do
    with {:ok, %{account_id: account_id}} <-
           VCS.get_github_app_installation_by_installation_id(installation_id, client_url: VCS.default_client_url()),
         {:ok, account} <- Accounts.get_account_by_id(account_id) do
      account
    else
      _ -> nil
    end
  end

  @doc """
  Name of the Cachex instance backing the dispatch caches. Returns
  the application-wide `:tuist` cache in prod; tests can `stub/3`
  this to point at a per-test Cachex started via `start_supervised!`
  so cache state never leaks across parallel cases.
  """
  def cache_name, do: :tuist

  # A warm macOS sandbox pool runs no CI: a job routed to it would queue with
  # nothing polling for it, and queued macOS CI closes every sandbox grant.
  defp pool_summary(%{"metadata" => %{"labels" => %{"tuist.dev/macos-sandbox-warm" => "true"}}}), do: nil

  defp pool_summary(%{"metadata" => %{"name" => name} = metadata, "spec" => %{"dispatchLabel" => label} = spec})
       when is_binary(name) and is_binary(label) and label != "" do
    platform = extract_pool_platform(spec)
    default_shape = Catalog.default_shape(platform) || %{vcpus: 1, memory_gb: 1}

    %{
      name: name,
      dispatch_label: label,
      runner_labels: extract_runner_labels(spec),
      platform: platform,
      vcpus: extract_pool_vcpus(spec, default_shape.vcpus),
      memory_gb: extract_pool_memory_gb(spec, default_shape.memory_gb),
      xcode_version: extract_pool_xcode_version(metadata),
      xcode_bundle: get_in(metadata, ["labels", "tuist.dev/xcode-bundle"])
    }
  end

  defp pool_summary(_), do: nil

  # The chart labels every pool that runs a catalog Xcode image with that
  # Xcode's catalog version (`27.0`, `27.2-beta`). Pools on a hand-picked
  # image have no label and answer `nil`.
  defp extract_pool_xcode_version(%{"labels" => %{"tuist.dev/xcode-version" => version}})
       when is_binary(version) and version != "", do: version

  defp extract_pool_xcode_version(_metadata), do: nil

  # `runnerLabels` is required on every RunnerPool CR (the chart
  # renders it from `pools[].runnerLabels`, defaulting per-OS in
  # the template). We filter non-string/empty entries defensively
  # but no longer fall back to a hard-coded triple — a CR reaching
  # this code with an empty list is a chart bug and should surface,
  # not get silently rewritten to the macOS default.
  defp extract_runner_labels(%{"runnerLabels" => labels}) when is_list(labels) do
    Enum.filter(labels, &(is_binary(&1) and &1 != ""))
  end

  defp extract_runner_labels(_), do: []

  defp extract_pool_platform(%{"os" => "linux"}), do: :linux
  defp extract_pool_platform(_), do: :macos

  defp extract_pool_vcpus(%{"podCPUMilli" => cpu_milli}, _default) when is_integer(cpu_milli) and cpu_milli > 0,
    do: div(cpu_milli + 999, 1000)

  defp extract_pool_vcpus(_spec, default), do: default

  defp extract_pool_memory_gb(%{"podMemoryMB" => memory_mb}, _default) when is_integer(memory_mb) and memory_mb > 0,
    do: div(memory_mb + 1023, 1024)

  defp extract_pool_memory_gb(_spec, default), do: default

  defp namespace, do: Environment.runners_namespace()

  defp sender_login(payload) do
    case Map.get(payload, "sender") do
      %{"login" => login} when is_binary(login) -> login
      _ -> nil
    end
  end

  defp parse_full_name(full_name) when is_binary(full_name) do
    case String.split(full_name, "/", parts: 2) do
      [owner, repo] -> {owner, repo}
      _ -> {"", ""}
    end
  end

  # GitHub only populates the workflow_job's `steps` array on the
  # `completed` event. We keep only entries with a usable name so a
  # malformed payload doesn't leak placeholder rows.
  defp raw_steps(job) do
    case Map.get(job, "steps") do
      steps when is_list(steps) -> Enum.filter(steps, &valid_step?/1)
      _ -> []
    end
  end

  defp valid_step?(%{"name" => name}) when is_binary(name) and name != "", do: true
  defp valid_step?(_), do: false

  # Convert each raw GitHub step into a `runner_job_steps` row,
  # parsing the ISO timestamps into DateTime values the CH driver can
  # bind to `DateTime64(6, 'UTC')`.
  defp build_step_rows(workflow_job_id, account_id, raw_steps) do
    Enum.map(raw_steps, fn step ->
      %{
        workflow_job_id: workflow_job_id,
        account_id: account_id,
        number: get_integer(step, "number"),
        name: get_string(step, "name"),
        status: get_string(step, "status"),
        conclusion: get_string(step, "conclusion"),
        started_at: parse_step_time(Map.get(step, "started_at")),
        completed_at: parse_step_time(Map.get(step, "completed_at"))
      }
    end)
  end

  # Step start / finish timestamps arrive as ISO-8601 strings or
  # `null`. `DateTime64(6)` requires microsecond precision, so we
  # promote the parsed value to 6-digit microseconds (mirrors the
  # log ingest path).
  defp parse_step_time(value) when is_binary(value) and value != "" do
    case DateTime.from_iso8601(value) do
      {:ok, %DateTime{microsecond: {us, _}} = dt, _offset} -> %{dt | microsecond: {us, 6}}
      _ -> nil
    end
  end

  defp parse_step_time(_), do: nil

  defp get_integer(map, key, default \\ 0) do
    case Map.get(map, key) do
      v when is_integer(v) -> v
      _ -> default
    end
  end

  defp get_string(map, key, default \\ "") do
    case Map.get(map, key) do
      v when is_binary(v) -> v
      _ -> default
    end
  end
end
