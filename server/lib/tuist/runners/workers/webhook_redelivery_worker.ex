defmodule Tuist.Runners.Workers.WebhookRedeliveryWorker do
  @moduledoc """
  Asks GitHub to redeliver `workflow_job` webhook deliveries that
  failed (status_code outside 2xx) within the lookback window.

  The webhook is the only path that inserts a row into CH
  `runner_jobs`. `OrphanedRunnersWorker` reconciles rows already in
  `status='running'` — neither it nor the normal dispatch path can
  recover a `workflow_job.queued` (or `.completed`) delivery GitHub
  failed to deliver to us in the first place.

  Algorithm (mirrors GitHub's documented pattern at
  https://docs.github.com/en/webhooks/using-webhooks/automatically-redelivering-failed-deliveries-for-a-github-app-webhook):

    1. For each App in `Tuist.VCS.list_github_apps/0` (the global
       github.com App plus any per-installation GHES manifest-flow
       Apps), `GET /app/hook/deliveries` paginated across the
       `@lookback_minutes` window.
    2. Filter to `event="workflow_job"`.
    3. Group attempts by `guid`. A GUID is constant across the
       original delivery and any redelivery attempts of the same
       logical event.
    4. For each GUID whose attempts include no successful one,
       `POST /app/hook/deliveries/{id}/attempts` on the most recent
       attempt. GitHub re-fires through that App's webhook URL.

  ## Why list all deliveries instead of `?status=failure`

  GitHub does support a server-side `status=failure` filter, but
  using it breaks GUID-based dedup: a successful redelivery from a
  previous cycle has `status="OK"` and gets filtered out, so the
  recovery worker never sees it
  and we'd re-redeliver the same GUID until it aged out. GitHub's
  documented pattern fetches all and groups locally for exactly
  this reason.

  ## Why redeliver instead of inserting locally

  Redelivery goes through the same `handle_workflow_job` path as a
  fresh webhook. No separate code path to maintain, no risk of
  recovery-side enqueue diverging from webhook-side enqueue, no
  payload reconstruction.

  ## Cost shape

  App-wide endpoint per App, single call per page. Independent of
  repo or installation count under an App — a customer with 1000
  repos costs the same as one with 10. Multiple Apps (github.com +
  GHES manifest-flow Apps) multiply linearly, but the App count is
  small.

  Emits `tuist_runners_recovery_count{kind="redelivered"}` per
  successful redelivery request.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.Runners.Telemetry
  alias Tuist.VCS

  require Logger

  @lookback_minutes 15

  @impl Oban.Worker
  def perform(_job) do
    threshold = DateTime.add(DateTime.utc_now(), -@lookback_minutes * 60, :second)

    requested =
      Enum.reduce(VCS.list_github_apps(), 0, fn app, acc -> acc + redeliver_for_app(app, threshold) end)

    if requested > 0 do
      Logger.warning("runners: requested webhook redeliveries", count: requested)
    end

    :ok
  end

  defp redeliver_for_app(%{credentials: creds, api_url: api_url} = app, threshold) do
    opts = [credentials: creds, api_url: api_url, client_url: Map.get(app, :client_url)]

    threshold
    |> fetch_pages(opts, %{})
    |> Enum.count(fn
      {_, :delivered} -> false
      {_, {:failed, latest}} -> redeliver(latest, creds, api_url)
    end)
  end

  defp fetch_pages(threshold, opts, acc) do
    case GitHubClient.list_app_hook_deliveries(opts) do
      {:ok, %{meta: %{next_url: next_url}, deliveries: deliveries}} ->
        # Pages are ordered newest-first. Stop as soon as a page's
        # last entry is older than `threshold` — every subsequent
        # page is older still.
        acc =
          for %{event: "workflow_job", delivered_at: %DateTime{} = at} = delivery <- deliveries,
              not DateTime.before?(at, threshold),
              reduce: acc do
            states -> Map.put(states, delivery.guid, transition(states[delivery.guid], delivery))
          end

        if next_url == nil or has_pre_threshold?(deliveries, threshold) do
          acc
        else
          fetch_pages(threshold, Keyword.put(opts, :next_url, next_url), acc)
        end

      {:error, reason} ->
        Logger.warning("runners: webhook redelivery list failed; will retry next tick",
          reason: inspect(reason)
        )

        # A missing page could contain a successful attempt for any GUID.
        %{}
    end
  end

  defp has_pre_threshold?(deliveries, threshold) do
    Enum.any?(deliveries, fn
      %{delivered_at: %DateTime{} = at} -> DateTime.before?(at, threshold)
      _ -> false
    end)
  end

  # A success is terminal, regardless of page or attempt order.
  defp transition(:delivered, _), do: :delivered
  defp transition(_, %{status: "OK"}), do: :delivered
  defp transition(_, %{status_code: code}) when code in 200..299, do: :delivered
  defp transition(nil, delivery), do: {:failed, delivery}

  defp transition({:failed, latest} = state, delivery) do
    if DateTime.after?(delivery.delivered_at, latest.delivered_at), do: {:failed, delivery}, else: state
  end

  defp redeliver(latest, creds, api_url) do
    case GitHubClient.redeliver_app_hook_delivery(latest.id, credentials: creds, api_url: api_url) do
      :ok ->
        Logger.warning("runners: redelivered failed webhook",
          delivery_id: latest.id,
          action: latest.action,
          installation_id: latest.installation_id
        )

        :telemetry.execute(Telemetry.event_name_recovery(), %{count: 1}, %{kind: "redelivered"})
        true

      {:error, reason} ->
        Logger.warning("runners: redelivery request failed; will retry next tick",
          delivery_id: latest.id,
          reason: inspect(reason)
        )

        false
    end
  end
end
